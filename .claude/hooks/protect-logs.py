#!/usr/bin/env python3
# Logik des Log-Schutzes. Einstieg ist protect-logs.sh, dort steht der ganze Kopfkommentar
# (was, warum, Lücken, Lauf). Kurz: Vor jeder Dateiänderung durch Claude Code (Write, Edit,
# MultiEdit), Codex (apply_patch) oder Pi (PiEdit, siehe pi_ersetzen) berechnet das Skript den neuen Inhalt jeder betroffenen
# Datei und vergleicht ihn mit dem Inhalt auf der Platte:
#
#   decisions/log.md, brainstorms/tageslog/*.md   nur anhängen (alter Inhalt bleibt Präfix,
#                                                  ganze Zeilen samt Zeilenende)
#   wiki/log.md                                    alte nicht leere Zeilen bleiben, in Reihenfolge
#   wiki/**/*.md, Abschnitt "## Verlauf"           dasselbe, nur innerhalb des Abschnitts
#   raw/** außer raw/index.md                      bestehende Dateien bleiben, wie sie sind
#   .om/config.json                                logSchutz und sessionFlush bleiben, wie sie sind
#
# Zusätzlich: Neue Zeilen in wiki/log.md und im Verlauf dürfen keinen HTML-Kommentar und keinen
# Codeblock öffnen oder schließen (sonst verschwinden alte Einträge aus der Anzeige). Ein
# bestehendes Tageslog wird nur per Edit ergänzt, nie ganz neu geschrieben (Rennen mit dem
# Flush im Hintergrund). Große Patches auf geschützte Dateien und Prüfungen, die länger als
# das Zeitbudget dauern, sperren, damit das Zeitlimit des Hooks (10 s) nie durchlässt.
#
# Ausgang: 0 erlaubt, 2 gesperrt (Meldung auf stderr, beginnt mit "Log-Schutz: ").
# Mit --klasse <pfad> nur die Schutzklassen der Datei ausgeben (für format-after-edit.sh).
# Mit HOOK_AUSGABE=json kommt die Sperre als JSON auf stdout, Ausgang 0.
# Nur Standardbibliothek, Python 3.6 oder neuer.
# Tests: bash .claude/hooks/tests/test-protect-logs.sh
import json
import os
import re
import signal
import subprocess
import sys
import time
import unicodedata

PREFIX = "Log-Schutz: "
WERKZEUGE = ("Write", "Edit", "MultiEdit", "PiEdit", "apply_patch")
VERLAUF = "## Verlauf"
UNKLAR = object()  # Inhalt lässt sich nicht sicher berechnen
SCHALTER = ("logSchutz", "sessionFlush")
# Zeilenanfänge, die alte Einträge verstecken können (Kommentar, Codeblock, HTML-Block,
# Verarbeitungsanweisung), Groß- und Kleinschreibung egal; dazu Zeichen, die irgendwo in der
# Zeile einen Kommentar öffnen (HTML, Obsidian %%).
VERSTECKEN = ("<!--", "-->", "```", "~~~", "<?", "%%", "<style", "<script", "<template",
              "<details", "<textarea", "<noscript", "<iframe", "<object")
VERSTECKEN_IRGENDWO = ("<!--", "%%")
MAX_PATCH = 256 * 1024     # Zeichen im Patch, wenn er eine geschützte Datei berührt
MAX_DATEI = 20000          # Zeilen einer geschützten Datei, auf die ein Patch passen soll
MAX_STUECK = 2000          # Zeilen eines Hunks auf eine geschützte Datei
ZEITBUDGET = 7.0           # Sekunden; das Zeitlimit des Hooks liegt bei 10 s


class Gesperrt(Exception):
    pass


def sperren(text):
    raise Gesperrt(PREFIX + text)


# --- Eingabe, Wurzel, Schalter ---

def werkzeug_aus_text(roh):
    """tool_name aus kaputtem JSON, nur wenn er ohne Escape dasteht; sonst None."""
    m = re.search(r'"tool_name"\s*:\s*"([^"\\]*)"', roh)
    return m.group(1) if m else None


def projektwurzeln(cwd):
    """Projektwurzel einmal wie angegeben und einmal mit aufgelösten Symlinks."""
    basis = os.environ.get("CLAUDE_PROJECT_DIR") or ""
    if not basis:
        start = cwd if cwd and os.path.isdir(cwd) else os.getcwd()
        try:
            basis = subprocess.run(
                ["git", "rev-parse", "--show-toplevel"], cwd=start, stdout=subprocess.PIPE,
                stderr=subprocess.DEVNULL, universal_newlines=True, timeout=5,
            ).stdout.strip()
        except (OSError, subprocess.SubprocessError):
            basis = ""
        basis = basis or start
    lex = os.path.normpath(os.path.abspath(basis))
    real = os.path.realpath(basis)
    return [lex] if lex == real else [lex, real]


def schutz_aus(wurzeln):
    for w in wurzeln:
        try:
            with open(os.path.join(w, ".om", "config.json"), encoding="utf-8") as f:
                daten = json.load(f)
        except (OSError, ValueError):
            continue
        if isinstance(daten, dict) and daten.get("logSchutz") == "aus":
            return True
    return False


# --- Pfade und Klassen ---

def aufloesen(pfad, cwd):
    if not isinstance(pfad, str) or not pfad or "\x00" in pfad:
        sperren("Ein Dateipfad fehlt oder ist unlesbar, deshalb ist die Änderung gesperrt.")
    if not os.path.isabs(pfad):
        if not cwd:
            sperren("Der Pfad %s ist relativ, aber die Eingabe nennt kein cwd." % pfad)
        pfad = os.path.join(cwd, pfad)
    return os.path.normpath(pfad), os.path.realpath(pfad)


def falten(t):
    """Name so gefaltet, wie ihn ein Dateisystem ohne Groß- und Kleinschreibung vergleicht
    (NFKC plus casefold: ſ wird s, K wird k, ß wird ss)."""
    return unicodedata.normalize("NFKC", unicodedata.normalize("NFKC", t).casefold())


def teile(pfad):
    return [t for t in os.path.normcase(pfad).split(os.sep) if t]


def relativ(pfad, wurzel):
    """Pfad relativ zur Wurzel mit / als Trenner, Namen gefaltet verglichen; sonst None.
    Zweite Linie für Dateien, die es noch nicht gibt; zuerst zählt identitaet()."""
    p, w = teile(pfad), teile(wurzel)
    if len(p) <= len(w) or any(falten(a) != falten(b) for a, b in zip(p, w)):
        return None
    return "/".join(p[len(w):])


def klasse(rel):
    # Windows ignoriert Punkte und Leerzeichen am Namensende, ":" leitet einen Datenstrom ein.
    r = "/".join(falten(t.split(":", 1)[0]).rstrip(". ") for t in rel.split("/"))
    if r == "decisions/log.md":
        return "anhaengen"
    if r.startswith("brainstorms/tageslog/") and r.endswith(".md"):
        return "tageslog"
    if r == ".om/config.json":
        return "schalter"
    if r == "wiki/log.md":
        return "teilfolge"
    if r.startswith("wiki/") and r.endswith(".md"):
        return "verlauf"
    if r.startswith("raw/") and r != "raw/index.md":
        return "raw"
    return None


# Bekannte Namen je Ordner (relativ zur Wurzel); identitaet() vergleicht damit.
BEKANNT = {
    "": ("wiki", "raw", "decisions", "brainstorms", ".om"),
    "decisions": ("log.md",),
    "brainstorms": ("tageslog",),
    "wiki": ("log.md",),
    "raw": ("index.md",),
    ".om": ("config.json",),
}
GESCHUETZTE_DATEIEN = ("decisions/log.md", "wiki/log.md", ".om/config.json")


def kennung(pfad):
    """(Gerät, Inode) der Datei oder des Ordners, Symlinks verfolgt; None, wenn es ihn nicht gibt."""
    try:
        st = os.stat(pfad)
    except (OSError, ValueError):
        return None
    return (st.st_dev, st.st_ino)


def identitaet(pfad, wurzeln):
    """Pfad relativ zur Wurzel in kanonischen Namen, bestimmt über die Dateiidentität: Jeder
    bestehende Teil wird mit den bekannten geschützten Namen am selben Ort verglichen
    (gleiche Kennung heißt gleicher Name), so zählt auch deciſions/ oder DECISIONS/ als
    decisions/. Ein Hartlink auf eine geschützte Datei gilt als diese Datei. Teile, die es
    noch nicht gibt, gehen gefaltet weiter. None, wenn der Pfad nicht unter einer Wurzel liegt."""
    wk = {}
    for w in wurzeln:
        k = kennung(w)
        if k is not None:
            wk.setdefault(k, w)
    if not wk:
        return None
    namen, p = [], pfad
    while True:
        k = kennung(p)
        if k in wk:
            wurzel = wk[k]
            break
        kopf, name = os.path.split(p)
        if not name or kopf == p:
            return None
        namen.insert(0, name)
        p = kopf
    if not namen:
        return None
    eigen = kennung(pfad)
    if eigen is not None:
        for g in GESCHUETZTE_DATEIEN:
            if kennung(os.path.join(wurzel, *g.split("/"))) == eigen:
                return g
    kanon, ist = [], p
    for name in namen:
        ist = os.path.join(ist, name)
        k = kennung(ist)
        treffer = None
        if k is not None:
            for b in BEKANNT.get("/".join(kanon), ()):
                if kennung(os.path.join(wurzel, *(kanon + [b]))) == k:
                    treffer = b
                    break
        kanon.append(treffer or falten(name))
    return "/".join(kanon)


def klassen(lex, real, wurzeln):
    """Alle Schutzklassen, die für die Datei gelten, je mit dem Anzeigepfad. Zuerst über die
    Dateiidentität, dann über den gefalteten Namen (für Dateien, die es noch nicht gibt)."""
    gefunden = {}
    for p in (lex, real):
        kandidaten = [identitaet(p, wurzeln)] + [relativ(p, w) for w in wurzeln]
        for rel in kandidaten:
            k = klasse(rel) if rel else None
            if k and k not in gefunden:
                gefunden[k] = rel
    return gefunden


def lesen(real):
    if not os.path.lexists(real):
        return None
    if not os.path.isfile(real):
        return UNKLAR
    try:
        with open(real, "rb") as f:
            return f.read().decode("utf-8", "surrogateescape")
    except OSError:
        return UNKLAR


# --- Regeln ---

def lf(text):
    return text.replace("\r\n", "\n")


def zeilen(text):
    return [z.rstrip() for z in lf(text).split("\n") if z.strip()]


def verlaufszeilen(text):
    """Nicht leere Zeilen aller Abschnitte "## Verlauf", in Reihenfolge; None ohne Abschnitt."""
    erg, drin, gefunden = [], False, False
    for z in lf(text).split("\n"):
        if z.startswith("## "):
            drin = z.rstrip() == VERLAUF
            gefunden = gefunden or drin
            continue
        if drin and z.strip():
            erg.append(z.rstrip())
    return erg if gefunden else None


def teilfolge(alt, neu):
    it = iter(neu)
    return all(any(a == n for n in it) for a in alt)


def versteckt(alte, neue):
    """Erste neue Zeile, die einen Kommentar oder Codeblock öffnet oder schließt; sonst None."""
    rest = {}
    for z in alte:
        rest[z] = rest.get(z, 0) + 1
    for z in neue:
        if rest.get(z):
            rest[z] -= 1
        elif z.strip().lower().startswith(VERSTECKEN) or any(v in z for v in VERSTECKEN_IRGENDWO):
            return z.strip()
    return None


def schalterwerte(text):
    """Wirksame Werte von logSchutz und sessionFlush: True heißt "aus"."""
    try:
        d = json.loads(text) if isinstance(text, str) else None
    except ValueError:
        d = None
    return tuple(isinstance(d, dict) and d.get(s) == "aus" for s in SCHALTER)


def regel(k, rel, alt, neu, ganz=False):
    if k == "schalter":
        if neu is UNKLAR or alt is UNKLAR:
            sperren(unklar_text(rel))
        if schalterwerte(alt) != schalterwerte(neu):
            sperren("%s: Die Schalter logSchutz und sessionFlush ändert nur ein Mensch, von Hand "
                    "oder mit ./.claude/scripts/om-config.sh. Andere Felder bleiben änderbar." % rel)
        return
    if alt is None:
        return  # neue Datei
    if k == "raw":
        sperren("%s ist eine Quelle unter raw/ und bleibt unverändert. Neue Dateien unter raw/ "
                "sind erlaubt, raw/index.md bleibt änderbar." % rel)
    if alt is UNKLAR:
        sperren("%s ist geschützt, lässt sich aber nicht lesen. Deshalb ist die Änderung gesperrt." % rel)
    if k == "verlauf":
        alte = verlaufszeilen(alt)
        if not alte:
            return
        if neu is None:
            sperren("%s hat Verlaufszeilen und lässt sich nicht löschen oder verschieben." % rel)
        if neu is UNKLAR:
            sperren(unklar_text(rel))
        neue = verlaufszeilen(neu) or []
        if not teilfolge(alte, neue):
            sperren("%s: Die Zeilen im Abschnitt „## Verlauf“ bleiben unverändert und in ihrer "
                    "Reihenfolge, der Abschnitt behält seinen Namen. Neue Verlaufszeilen dürfen "
                    "dazu. Korrektur als neue Verlaufszeile ergänzen." % rel)
        verstecken_pruefen(rel, alte, neue)
        return
    if neu is None:
        sperren("%s ist ein Log und lässt sich nicht löschen oder verschieben." % rel)
    if neu is UNKLAR:
        sperren(unklar_text(rel))
    a, n = lf(alt), lf(neu)
    if k == "teilfolge":
        if not teilfolge(zeilen(a), zeilen(n)):
            sperren("%s ist ein Log. Bestehende Zeilen bleiben, neue Zeilen dürfen dazu. "
                    "Korrektur als neue Zeile ergänzen." % rel)
        verstecken_pruefen(rel, zeilen(a), zeilen(n))
        return
    if k == "tageslog" and ganz:
        sperren("%s besteht schon und wird nicht ganz neu geschrieben, weil der Flush im "
                "Hintergrund gerade anhängen kann. Zum Anhängen Edit verwenden (Codex: Update "
                "File)." % rel)
    if a == "" or n == a or n.startswith(a if a.endswith("\n") else a + "\n"):
        return
    sperren("%s ist ein Log. Bestehende Zeilen bleiben, neue Zeilen kommen nur ans Ende. "
            "Korrektur als neue Zeile anhängen." % rel)


def verstecken_pruefen(rel, alte, neue):
    z = versteckt(alte, neue)
    if z is not None:
        sperren("%s: Die neue Zeile „%s“ öffnet oder schließt einen Kommentar oder Codeblock und "
                "würde alte Einträge verstecken. Einträge als normale Zeilen ergänzen." % (rel, z[:40]))


def unklar_text(rel):
    return ("Die Änderung an %s lässt sich nicht sicher prüfen (Text nicht wörtlich oder nicht "
            "eindeutig gefunden). Datei neu lesen und mit eindeutigem Text wiederholen." % rel)


# --- Zustand aller berührten Dateien ---

class Stand:
    def __init__(self, cwd, wurzeln):
        self.cwd, self.wurzeln = cwd, wurzeln
        self.orig, self.neu, self.info, self.ganz = {}, {}, {}, set()

    def datei(self, pfad):
        """Schlüssel ist die Dateiidentität (Gerät, Inode), für neue Dateien der echte Pfad. So
        teilen sich zwei Schreibweisen derselben Datei (deciſions/, DECISIONS/, Hartlink) einen
        Zustand, und zwei verschiedene Dateien bleiben getrennt."""
        lex, real = aufloesen(pfad, self.cwd)
        k = kennung(real) if os.path.isfile(real) else None
        key = k if k is not None else os.path.normcase(real)
        if key not in self.orig:
            self.orig[key] = self.neu[key] = lesen(real)
            self.info[key] = (lex, real)
        return key

    def klassen(self, key):
        lex, real = self.info[key]
        return klassen(lex, real, self.wurzeln)

    def pruefen(self):
        for key in self.info:
            for k, rel in self.klassen(key).items():
                regel(k, rel, self.orig[key], self.neu[key], key in self.ganz)

    def zuruecksetzen(self):
        self.neu = dict(self.orig)
        self.ganz = set()


# --- Claude Code ---

def text_feld(d, name, pflicht=True):
    v = d.get(name)
    if v is None and not pflicht:
        return None
    if not isinstance(v, str):
        sperren("Feld %s fehlt oder ist kein Text, deshalb ist die Änderung gesperrt." % name)
    return v


def ersetzen(inhalt, e):
    alt, neu = lf(text_feld(e, "old_string")), lf(text_feld(e, "new_string"))
    alle = e.get("replace_all", False)
    if not isinstance(alle, bool):
        sperren("Feld replace_all ist kein Wahrheitswert, deshalb ist die Änderung gesperrt.")
    if inhalt is None:
        return neu if alt == "" else None
    if inhalt is UNKLAR:
        return UNKLAR
    t = lf(inhalt)
    if alt == "":
        return neu  # wie Write: ganze Datei neu
    if alt not in t:
        return UNKLAR
    return t.replace(alt, neu) if alle else t.replace(alt, neu, 1)


def pi_ersetzen(inhalt, edits):
    """edit von Pi 1.10.0 (edit-diff.js, applyEditsToNormalizedContent): Jede Ersetzung wird im
    ursprünglichen Inhalt gesucht und an ihrer ursprünglichen Stelle eingesetzt, nicht nacheinander.
    Nachgerechnet wird nur der eindeutige wörtliche Fall. Braucht Pi seine unscharfe Suche
    (Leerraum, typografische Zeichen), mehrere Treffer oder überlappende Stellen, ist das
    Ergebnis UNKLAR und eine geschützte Datei gesperrt."""
    paare = [(lf(text_feld(e, "old_string")), lf(text_feld(e, "new_string"))) for e in edits]
    if inhalt is None or inhalt is UNKLAR:
        return inhalt  # ohne Datei scheitert Pi selbst
    bom = "\ufeff" if inhalt.startswith("\ufeff") else ""
    t = lf(inhalt[len(bom):])
    stellen = []
    for alt, neu in paare:
        if alt == "" or t.count(alt) != 1:
            return UNKLAR
        stellen.append((t.find(alt), len(alt), neu))
    stellen.sort()
    for (a, n, _), (b, _, _) in zip(stellen, stellen[1:]):
        if a + n > b:
            return UNKLAR
    for o, n, neu in reversed(stellen):
        t = t[:o] + neu + t[o + n:]
    return bom + t


def claude(werkzeug, ti, st):
    key = st.datei(ti.get("file_path"))
    if werkzeug == "Write":
        st.neu[key] = text_feld(ti, "content")
        st.ganz.add(key)
    elif werkzeug == "PiEdit":
        edits = ti.get("edits")
        if not isinstance(edits, list) or not edits or not all(isinstance(e, dict) for e in edits):
            sperren("Feld edits fehlt oder ist keine Liste von Änderungen, deshalb ist die Änderung gesperrt.")
        st.neu[key] = pi_ersetzen(st.orig[key], edits)
    else:
        edits = [ti] if werkzeug == "Edit" else ti.get("edits")
        if not isinstance(edits, list) or not edits or not all(isinstance(e, dict) for e in edits):
            sperren("Feld edits fehlt oder ist keine Liste von Änderungen, deshalb ist die Änderung gesperrt.")
        inhalt = st.orig[key]
        for e in edits:
            if e.get("old_string") == "":
                st.ganz.add(key)  # leerer old_string schreibt die ganze Datei neu
            inhalt = ersetzen(inhalt, e)
        st.neu[key] = inhalt
    st.pruefen()


# --- Codex apply_patch ---

def patch_lesen(text):
    """Zerlegt einen Patch wie Codex. Liefert Abschnitte (art, pfad, ziel, daten)."""
    roh = [z[:-1] if z.endswith("\r") else z for z in text.split("\n")]
    anfang = [i for i, z in enumerate(roh) if z.strip() == "*** Begin Patch"]
    ende = [i for i, z in enumerate(roh) if z.strip() == "*** End Patch"]
    if not anfang or not ende or ende[-1] <= anfang[0]:
        sperren("Der Patch hat kein *** Begin Patch / *** End Patch und ist nicht prüfbar.")
    z = roh[anfang[0] + 1:ende[-1]]
    i, teile = 0, []
    while i < len(z):
        kopf = z[i].strip()
        if kopf == "":
            i += 1
        elif kopf.startswith("*** Add File: "):
            pfad, i, inhalt = kopf[14:], i + 1, []
            while i < len(z) and z[i].startswith("+"):
                inhalt.append(z[i][1:] + "\n")
                i += 1
            teile.append(("add", pfad, None, "".join(inhalt)))
        elif kopf.startswith("*** Delete File: "):
            teile.append(("delete", kopf[17:], None, None))
            i += 1
        elif kopf.startswith("*** Update File: "):
            pfad, ziel, i = kopf[17:], None, i + 1
            if i < len(z) and z[i].startswith("*** Move to: "):
                ziel, i = z[i][13:], i + 1
            stuecke = []
            while i < len(z):
                if z[i].strip() == "":
                    i += 1
                    continue
                if z[i].startswith("***"):
                    break
                stueck, i = stueck_lesen(z, i, not stuecke)
                stuecke.append(stueck)
            if not stuecke and ziel is None:
                sperren("Update File ohne Änderung für %s, der Patch ist nicht prüfbar." % pfad)
            teile.append(("update", pfad, ziel, stuecke))
        else:
            sperren("Die Patch-Zeile „%s“ ist unbekannt, der Patch ist nicht prüfbar." % kopf[:80])
    return teile


def stueck_lesen(z, i, erstes):
    kontext = None
    if z[i] == "@@":
        i += 1
    elif z[i].startswith("@@ "):
        kontext, i = z[i][3:], i + 1
    elif not erstes:
        sperren("Im Patch fehlt eine @@-Zeile, er ist nicht prüfbar.")
    alt, neu, eof, n = [], [], False, 0
    while i < len(z):
        s = z[i]
        if s == "*** End of File":
            eof, i, n = True, i + 1, n + 1
            break
        if s == "" or s[0] == " ":
            alt.append(s[1:])
            neu.append(s[1:])
        elif s[0] == "+":
            neu.append(s[1:])
        elif s[0] == "-":
            alt.append(s[1:])
        else:
            break
        i, n = i + 1, n + 1
    if n == 0:
        sperren("Ein Abschnitt im Patch ist leer, der Patch ist nicht prüfbar.")
    return (kontext, alt, neu, eof), i


class Suche:
    """Fundstellen wie Codex (erst wörtlich, dann ohne Leerraum am Zeilenende), aber nur
    eindeutig: Mehrere Treffer gelten als nicht gefunden. Sucht mit str.find im ganzen Text
    statt Zeile für Zeile, damit große Logs nicht quadratisch lange dauern."""

    def __init__(self, z):
        self.z, self.index = z, {}

    def variante(self, nr):
        if nr not in self.index:
            z = self.z if nr == 0 else [x.rstrip() for x in self.z]
            anfang, pos = [], 0
            for x in z:
                anfang.append(pos)  # Position des "\n" vor Zeile i
                pos += len(x) + 1
            anfang.append(pos)
            self.index[nr] = (z, "\n" + "\n".join(z) + "\n", anfang, {p: i for i, p in enumerate(anfang)})
        return self.index[nr]

    def finden(self, muster, start, eof):
        zeit_pruefen()
        n = len(muster)
        if n == 0:
            return start
        if n > len(self.z):
            return None
        for nr in (0, 1):
            z, text, anfang, zeile_an = self.variante(nr)
            m = muster if nr == 0 else [x.rstrip() for x in muster]
            if eof:
                o = len(z) - n
                if z[o:] == m:
                    return o
                continue
            nadel = "\n" + "\n".join(m) + "\n"
            erster = text.find(nadel, anfang[min(start, len(z))])
            if erster < 0:
                continue
            if text.find(nadel, erster + 1) >= 0:
                return None
            return zeile_an[erster]
        return None


def anwenden(inhalt, stuecke):
    if not isinstance(inhalt, str):
        return UNKLAR
    z = inhalt.split("\n")
    if z and z[-1] == "":
        z.pop()
    pos, ersetzungen, suche = 0, [], Suche(z)
    for kontext, alt, neu, eof in stuecke:
        if kontext is not None:
            o = suche.finden([kontext], pos, False)
            if o is None:
                return UNKLAR
            pos = o + 1
        if not alt:
            ersetzungen.append((len(z) - 1 if z and z[-1] == "" else len(z), 0, neu))
            continue
        o = suche.finden(alt, pos, eof)
        if o is None and alt[-1] == "":
            alt = alt[:-1]
            neu = neu[:-1] if neu and neu[-1] == "" else neu
            o = suche.finden(alt, pos, eof)
        if o is None:
            return UNKLAR
        ersetzungen.append((o, len(alt), neu))
        pos = o + len(alt)
    for o, n, neu in sorted(ersetzungen, key=lambda r: r[0], reverse=True):
        z[o:o + n] = neu
    if not z or z[-1] != "":
        z.append("")
    return "\n".join(z)


def abschnitt(st, art, pfad, ziel, daten):
    key = st.datei(pfad)
    if art == "add":
        st.neu[key] = daten
        st.ganz.add(key)
    elif art == "delete":
        st.neu[key] = None
    else:
        neu = anwenden(st.neu[key], daten)
        if ziel is not None:
            st.neu[key] = None
            zk = st.datei(ziel)
            st.neu[zk] = neu
            st.ganz.add(zk)
        else:
            st.neu[key] = neu


def grenzen(st, text, teile):
    """False, wenn der Patch keine geschützte Datei berührt (dann ist nichts zu prüfen).
    Sperrt, wenn er für eine geschützte Datei zu groß ist."""
    geschuetzt = set()
    for art, pfad, ziel, _ in teile:
        for p in (pfad, ziel):
            if p is not None:
                key = st.datei(p)
                if st.klassen(key):
                    geschuetzt.add(key)
    if not geschuetzt:
        return False
    if len(text) > MAX_PATCH:
        sperren("Der Patch ist größer als %d KB und berührt eine geschützte Datei. Bitte in "
                "kleineren Schritten ändern." % (MAX_PATCH // 1024))
    for art, pfad, ziel, daten in teile:
        key = st.datei(pfad)
        if art != "update" or key not in geschuetzt:
            continue
        rel = next(iter(st.klassen(key).values()))
        inhalt = st.orig[key]
        if isinstance(inhalt, str) and inhalt.count("\n") > MAX_DATEI:
            sperren("%s hat mehr als %d Zeilen, ein Patch darauf lässt sich nicht rechtzeitig "
                    "prüfen. Mit Edit in Claude Code oder von Hand ergänzen." % (rel, MAX_DATEI))
        for _, alt, neu, _ in daten:
            if max(len(alt), len(neu)) > MAX_STUECK:
                sperren("Ein Abschnitt im Patch auf %s hat mehr als %d Zeilen. Bitte in kleineren "
                        "Schritten ändern." % (rel, MAX_STUECK))
    return True


def codex(ti, st):
    text = text_feld(ti, "command")
    teile = patch_lesen(text)
    if not grenzen(st, text, teile):
        return
    # Codex wendet die Abschnitte nacheinander an und bricht beim ersten Fehler ab; frühere
    # Abschnitte bleiben dann geschrieben. Deshalb wird nach jedem Abschnitt geprüft und
    # zusätzlich jeder Abschnitt für sich auf den Stand der Platte.
    for t in teile:
        abschnitt(st, *t)
        st.pruefen()
        zeit_pruefen()
    for t in teile:
        st.zuruecksetzen()
        abschnitt(st, *t)
        st.pruefen()


# --- Zeitbudget ---

FRIST = [None]


def zeit_pruefen():
    if FRIST[0] is not None and time.monotonic() > FRIST[0]:
        sperren("Die Prüfung dauert länger als das Zeitbudget, deshalb ist die Dateiänderung "
                "gesperrt. Bitte in kleineren Schritten ändern.")


def zeitbudget():
    """Sekunden für die Prüfung; OM_LOG_SCHUTZ_ZEITBUDGET kann das Budget nur verkürzen."""
    try:
        wunsch = float(os.environ.get("OM_LOG_SCHUTZ_ZEITBUDGET", ""))
    except ValueError:
        wunsch = ZEITBUDGET
    return min(ZEITBUDGET, wunsch) if wunsch > 0 else ZEITBUDGET


def wecker(_signum, _frame):
    FRIST[0] = 0.0
    zeit_pruefen()


def frist_setzen(sekunden):
    FRIST[0] = time.monotonic() + sekunden
    if hasattr(signal, "setitimer"):  # nicht unter Windows; dort zählen nur die Zeitprüfungen
        signal.signal(signal.SIGALRM, wecker)
        signal.setitimer(signal.ITIMER_REAL, sekunden)


def frist_aus():
    if hasattr(signal, "setitimer"):
        signal.setitimer(signal.ITIMER_REAL, 0)
    FRIST[0] = None


# --- Ablauf ---

def melden(text):
    print(text, file=sys.stderr)
    if os.environ.get("HOOK_AUSGABE") == "json":
        print(json.dumps({"hookSpecificOutput": {
            "hookEventName": "PreToolUse", "permissionDecision": "deny",
            "permissionDecisionReason": text}}, ensure_ascii=False))
        return 0
    return 2


def nur_klasse(pfad):
    """--klasse <pfad>: Schutzklassen der Datei, eine je Zeile (leer: ungeschützt). Für
    format-after-edit.sh, damit beide Hooks Pfade gleich einordnen."""
    if not pfad or "\x00" in pfad:
        return 0
    pfad = os.path.abspath(pfad)
    lex, real = os.path.normpath(pfad), os.path.realpath(pfad)
    for k in sorted(klassen(lex, real, projektwurzeln(os.getcwd()))):
        print(k)
    return 0


def main():
    if sys.argv[1:2] == ["--klasse"]:
        return nur_klasse(sys.argv[2] if len(sys.argv) > 2 else "")
    roh = sys.stdin.buffer.read().decode("utf-8", "surrogateescape")
    try:
        daten = json.loads(roh)
        if not isinstance(daten, dict):
            raise ValueError("kein Objekt")
    except ValueError:
        daten = None
    cwd = daten.get("cwd") if daten else None
    cwd = cwd if isinstance(cwd, str) and cwd else None
    wurzeln = projektwurzeln(cwd)
    if schutz_aus(wurzeln):
        return 0
    if daten is None:
        werkzeug = werkzeug_aus_text(roh)
        if werkzeug is not None and werkzeug not in WERKZEUGE:
            return 0
        return melden(PREFIX + "Die Eingabe ist kein gültiges JSON, deshalb ist die Dateiänderung gesperrt.")
    werkzeug = daten.get("tool_name")
    if isinstance(werkzeug, str) and werkzeug not in WERKZEUGE:
        return 0
    try:
        ti = daten.get("tool_input")
        if not isinstance(werkzeug, str) or not isinstance(ti, dict):
            sperren("tool_name oder tool_input fehlt, deshalb ist die Dateiänderung gesperrt.")
        st = Stand(cwd, wurzeln)
        frist_setzen(zeitbudget())
        try:
            if werkzeug == "apply_patch":
                codex(ti, st)
            else:
                claude(werkzeug, ti, st)
            zeit_pruefen()
        finally:
            frist_aus()
    except Gesperrt as g:
        return melden(str(g))
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Exception as e:  # unerwarteter Fehler: lieber sperren als ungeprüft durchlassen
        sys.exit(melden(PREFIX + "Die Prüfung ist fehlgeschlagen (%s), deshalb ist die "
                        "Dateiänderung gesperrt." % type(e).__name__))
