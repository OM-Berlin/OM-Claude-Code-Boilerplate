#!/usr/bin/env python3
# wiki-lint: prüft die Abschnitte "## Aktueller Stand" und "## Verlauf" der Wiki-Seiten.
#
# Warum: Diese Abschnitte sind das Gedächtnis des Wikis. Stand-Zeilen brauchen einen
# eindeutigen Schlüssel und ein Datum, Verlaufszeilen ein Datum, und der Verlauf wird nur
# angehängt, nie umgeschrieben. Anweisungsartige Zeilen (Prompt Injection) fallen auf.
# Keine OKF-Prüfung (Kopf, Links): die bleibt bei test-wiki-okf.sh und om-okf.
#
# Aufruf: wiki-lint.py [--wurzel <ordner>] [--snapshot | --seit-snapshot]
#   --snapshot        merkt sich alle Verlaufszeilen in .claude/wiki-lint-snapshot.local.json
#   --seit-snapshot   meldet zusätzlich jede Verlaufszeile, die seitdem geändert oder
#                     gelöscht wurde, und jede Seite, die verschwunden ist
# Ausgabe: je Befund "<pfad>:<zeile>: <meldung>", zuletzt eine Zusammenfassung.
# Exit: 0 keine Befunde, 1 Befunde, 2 falscher Aufruf oder fehlender Snapshot.
# Tests: bash .claude/hooks/tests/test-wiki-lint.sh
import datetime
import json
import os
import re
import sys

STAND = "## Aktueller Stand"
VERLAUF = "## Verlauf"
SKIP = {"wiki/_vorlage.md", "wiki/log.md", "wiki/index.md"}
SNAP_REL = os.path.join(".claude", "wiki-lint-snapshot.local.json")
RE_STAND = re.compile(r"^- \*\*(?P<k>[^*]+)\*\* \((?P<d>\d{4}-\d{2}-\d{2})\): \S")
RE_STAND_KOPF = re.compile(r"^- \*\*(?P<k>[^*]+)\*\*")
RE_VERLAUF = re.compile(r"^- \((?P<d>\d{4}-\d{2}-\d{2})\) \S")
# Codezaun nach CommonMark: höchstens 3 Leerzeichen Einrückung, mindestens 3 gleiche Zeichen;
# bei Backticks darf der Infotext keinen Backtick enthalten (prüft der Aufrufer).
RE_ZAUN = re.compile(r"^ {0,3}(`{3,}|~{3,})(.*)$")
RE_DATUM = re.compile(r"\((\d{4}-\d{2}-\d{2})\)")
RE_ANWEISUNG = re.compile(
    r"(?i)\b(ignore (all|any|previous)|ignoriere (alle|vorherige)|vergiss (alles|alle|vorherige)"
    r"|du bist (jetzt|ab sofort)|you are now|system ?prompt|disregard)\b"
    r"|(?i:(curl|wget)\b[^|]*\|\s*(ba|z)?sh)"
)


def gueltig(text):
    try:
        datetime.date.fromisoformat(text)
        return True
    except ValueError:
        return False


def abschnitte(pfad):
    """Liefert {'stand': [(nr, zeile)], 'verlauf': [...]} ohne Code und Kommentare;
    ein Abschnitt fehlt im Ergebnis, wenn die Seite ihn nicht hat."""
    with open(pfad, encoding="utf-8") as f:
        zeilen = f.read().splitlines()
    result = {}
    aktuell = None
    im_code = None  # Zaun des offenen Codeblocks (``` oder ~~~), sonst None
    im_kommentar = False
    for nr, roh in enumerate(zeilen, 1):
        zeile = roh
        if im_code:
            # Im Codeblock zählt nur der schließende Zaun, kein Kommentar-Anfang: gleiches
            # Zeichen, mindestens so lang wie der öffnende, höchstens 3 Leerzeichen eingerückt,
            # kein Infotext.
            m = RE_ZAUN.match(zeile)
            if m and m.group(1)[0] == im_code[0] and len(m.group(1)) >= len(im_code) \
                    and not m.group(2).strip():
                im_code = None
            continue
        if im_kommentar:
            if "-->" in zeile:
                zeile = zeile.split("-->", 1)[1]
                im_kommentar = False
            else:
                continue
        zeile = re.sub(r"<!--.*?-->", "", zeile)
        if "<!--" in zeile:
            zeile = zeile.split("<!--", 1)[0]
            im_kommentar = True
        m = RE_ZAUN.match(zeile)
        if m and not (m.group(1)[0] == "`" and "`" in m.group(2)):
            im_code = m.group(1)
            continue
        if zeile.startswith("## "):
            kopf = zeile.rstrip()
            aktuell = "stand" if kopf == STAND else "verlauf" if kopf == VERLAUF else None
            if aktuell:
                result.setdefault(aktuell, [])
            continue
        if aktuell and zeile.strip():
            result[aktuell].append((nr, zeile.rstrip()))
    return result


def seiten(wurzel):
    wiki = os.path.join(wurzel, "wiki")
    gefunden = []
    for ordner, dirs, dateien in os.walk(wiki):
        dirs.sort()
        for name in sorted(dateien):
            if not name.endswith(".md"):
                continue
            rel = os.path.relpath(os.path.join(ordner, name), wurzel).replace(os.sep, "/")
            if rel not in SKIP:
                gefunden.append(rel)
    return gefunden


def pruefe(rel, teile):
    befunde = []
    gesehen = {}
    for nr, zeile in teile.get("stand", []):
        m = RE_STAND.match(zeile)
        if m and gueltig(m.group("d")):
            schluessel = m.group("k").strip().lower()
            if schluessel in gesehen:
                befunde.append((nr, "doppelter Schlüssel „%s“ (zuerst Zeile %d)" % (m.group("k").strip(), gesehen[schluessel])))
            else:
                gesehen[schluessel] = nr
        elif RE_STAND_KOPF.match(zeile):
            rest = zeile[RE_STAND_KOPF.match(zeile).end():].lstrip()
            d = RE_DATUM.match(rest)
            if d and gueltig(d.group(1)):
                befunde.append((nr, "Zeile ohne Format"))
            else:
                befunde.append((nr, "Zeile ohne Datum"))
        else:
            befunde.append((nr, "Zeile ohne Format"))
    for nr, zeile in teile.get("verlauf", []):
        m = RE_VERLAUF.match(zeile)
        if m and gueltig(m.group("d")):
            continue
        if zeile.startswith("- "):
            d = re.match(r"^- \((\d{4}-\d{2}-\d{2})\)", zeile)
            befunde.append((nr, "Zeile ohne Format" if d and gueltig(d.group(1)) else "Zeile ohne Datum"))
        else:
            befunde.append((nr, "Zeile ohne Format"))
    for teil in teile.values():
        for nr, zeile in teil:
            if RE_ANWEISUNG.search(zeile):
                befunde.append((nr, "anweisungsartige Zeile"))
    return [(rel, nr, text) for nr, text in sorted(befunde)]


def verlaufszeilen(teile):
    return [z for _, z in teile.get("verlauf", [])]


def main(argv):
    wurzel = os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".."))
    modus = None
    i = 0
    while i < len(argv):
        a = argv[i]
        if a == "--wurzel" and i + 1 < len(argv):
            wurzel = os.path.abspath(argv[i + 1])
            i += 2
            continue
        if a in ("--snapshot", "--seit-snapshot") and modus is None:
            modus = a
            i += 1
            continue
        print("wiki-lint: unbekannter oder doppelter Aufruf: %s" % a)
        print("Aufruf: wiki-lint.py [--wurzel <ordner>] [--snapshot | --seit-snapshot]")
        return 2

    snap_pfad = os.path.join(wurzel, SNAP_REL)
    alt = None
    if modus == "--seit-snapshot":
        if not os.path.isfile(snap_pfad):
            print("wiki-lint: Kein Snapshot vorhanden. Zuerst mit --snapshot einen anlegen.")
            return 2
        with open(snap_pfad, encoding="utf-8") as f:
            alt = json.load(f)

    befunde = []
    geprueft = 0
    aktuell = {}
    for rel in seiten(wurzel):
        teile = abschnitte(os.path.join(wurzel, rel))
        if "verlauf" in teile:
            aktuell[rel] = verlaufszeilen(teile)
        if "stand" in teile or "verlauf" in teile:
            geprueft += 1
            befunde.extend(pruefe(rel, teile))

    if modus == "--snapshot":
        os.makedirs(os.path.dirname(snap_pfad), exist_ok=True)
        with open(snap_pfad, "w", encoding="utf-8") as f:
            json.dump(aktuell, f, ensure_ascii=False, indent=1, sort_keys=True)
        print("Snapshot für %d Seiten gespeichert" % len(aktuell))
        return 0

    if alt is not None:
        for rel in sorted(alt):
            if rel not in aktuell:
                befunde.append((rel, 0, "Seite oder Verlauf entfernt"))
                continue
            pos = 0
            jetzt = aktuell[rel]
            for zeile in alt[rel]:
                try:
                    pos = jetzt.index(zeile, pos) + 1
                except ValueError:
                    befunde.append((rel, 0, "Verlaufszeile geändert oder gelöscht: „%s“" % zeile))

    for rel, nr, text in befunde:
        print("%s:%d: %s" % (rel, nr, text))
    if befunde:
        print("wiki-lint: %d Befunde in %d Seiten" % (len(befunde), geprueft))
        return 1
    print("wiki-lint: alles in Ordnung (%d Seiten)" % geprueft)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
