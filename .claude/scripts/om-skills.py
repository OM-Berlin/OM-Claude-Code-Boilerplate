# Python-Teil von om-skills.sh (nur JSON lesen und schreiben, Netz nur bei lsremote).
# Aufruf: python3 om-skills.py <modus> [argumente]; die Modi stehen unten der Reihe nach.
# Ausgelagert, damit om-skills.sh unter 800 Zeilen bleibt. Nur Standardbibliothek.
# Exitcodes: 0 gut, 1 nein (plugin-claude, lsremote), 3 Eingabe nicht lesbar,
# 4 unzulässiger Skill-Name (Name passt nicht zu ^[a-z0-9][a-z0-9-]*$).
# Tests: bash .claude/hooks/tests/test-om-skills.sh
import json, os, re, subprocess, sys, tempfile
mode = sys.argv[1]

# Erlaubte Skill-Namen: Kleinbuchstaben, Ziffern, Bindestrich, nicht mit Bindestrich am Anfang.
# Namen kommen aus fremden Quellen (Matts plugin.json, Stempel, Lock-Datei) und landen in
# Befehlszeilen, Pfaden und der Ausgabe von check.
NAME = re.compile(r"[a-z0-9][a-z0-9-]*")

def name_ok(n):
    return isinstance(n, str) and NAME.fullmatch(n) is not None

def unzulaessig(quelle):
    # Der Name selbst wird nie ausgegeben (er könnte Steuerzeichen oder Shell-Text enthalten).
    sys.stderr.write("Fehler: unzulässiger Skill-Name in %s (erlaubt: a-z, 0-9, Bindestrich)\n" % quelle)
    sys.exit(4)

def laden():
    try:
        return json.load(sys.stdin)
    except Exception:
        sys.exit(3)

def norm(quelle):
    q = quelle or ""
    for p in ("https://github.com/", "http://github.com/", "git@github.com:", "ssh://git@github.com/"):
        if q.startswith(p):
            q = q[len(p):]
    return q[:-4] if q.endswith(".git") else q

if mode == "plugin-claude":
    d = laden()
    if not isinstance(d, list):
        sys.exit(3)
    for e in d:
        if not (isinstance(e, dict) and e.get("id") == sys.argv[2] and e.get("enabled") is True):
            continue
        # scope project/local zählt nur für dieses Projekt (realpath-Vergleich), user immer.
        if e.get("scope") in ("project", "local"):
            pp = e.get("projectPath")
            if not (isinstance(pp, str) and pp and os.path.realpath(pp) == os.path.realpath(sys.argv[3])):
                continue
        sys.exit(0)
    sys.exit(1)
elif mode == "mkt-claude":
    d = laden()
    if not isinstance(d, list):
        sys.exit(3)
    for e in d:
        if isinstance(e, dict) and e.get("name") == sys.argv[2]:
            ist = e.get("repo") or e.get("url") or e.get("path") or e.get("source") or ""
            print("bekannt\t%s\t%s" % (norm(ist), e.get("ref") or ""))
            sys.exit(0)
    print("unbekannt")
elif mode == "doppelt-codex":
    # Codex-Plugins, die dieselben Skills noch einmal liefern: gibt die gesuchten pluginIds aus,
    # die installiert sind (aktiv oder nicht; auch ein deaktiviertes kommt per Klick zurück).
    d = laden()
    items = d.get("installed") if isinstance(d, dict) else None
    if not isinstance(items, list):
        sys.exit(3)
    gesucht = sys.argv[2:]
    for e in items:
        if isinstance(e, dict) and e.get("pluginId") in gesucht and e.get("installed"):
            print(e["pluginId"])
elif mode == "doppelt-agy":
    # agy plugin list --json: Liste von Objekten mit name (Doku plugins.md, Stand 15.12.2026).
    d = laden()
    if not isinstance(d, list):
        sys.exit(3)
    gesucht = sys.argv[2:]
    for e in d:
        if isinstance(e, dict) and e.get("name") in gesucht:
            print(e["name"])
elif mode == "plugin-skills":
    # Matts plugin.json: "skills" ist eine Liste von Pfaden wie ./skills/engineering/tdd.
    d = laden()
    items = d.get("skills") if isinstance(d, dict) else None
    if not isinstance(items, list):
        sys.exit(3)
    namen = [os.path.basename(str(p).rstrip("/")) for p in items if isinstance(p, str) and p.strip()]
    if not namen:
        sys.exit(3)
    if not all(name_ok(n) for n in namen):
        unzulaessig("Matts plugin.json")
    print("\n".join(namen))
elif mode == "ziele":
    # argv: skill-ordner lock-datei quelle namen... Vor jedem schreibenden Aufruf der skills-CLI:
    # Die CLI löscht ein vorhandenes Ziel vor dem Kopieren (skills 1.11.0, installer.mjs). Ein
    # Ziel darf sie nur bekommen, wenn es frei ist oder nachweislich aus derselben Quelle stammt
    # (Eintrag in ihrer Lock-Datei, source gleich). Ausgabe je Name: name<TAB>frei|eigen|konflikt<TAB>grund
    ordner, lockpfad, quelle = sys.argv[2:5]
    try:
        with open(lockpfad, encoding="utf-8") as f:
            eintraege = json.load(f).get("skills") or {}
        if not isinstance(eintraege, dict):
            eintraege = {}
    except Exception:
        eintraege = {}
    for n in sys.argv[5:]:
        if not name_ok(n):
            unzulaessig("der Installationsliste")
        ziel = os.path.join(ordner, n)
        e = eintraege.get(n)
        aus_quelle = isinstance(e, dict) and str(e.get("source") or "").lower() == quelle.lower()
        if not os.path.lexists(ziel):
            print("%s\tfrei\t" % n)
        elif os.path.islink(ziel):
            print("%s\tkonflikt\tSymlink" % n)
        elif not os.path.isdir(ziel):
            print("%s\tkonflikt\tbelegt, kein Ordner" % n)
        elif aus_quelle and os.path.isfile(os.path.join(ziel, "SKILL.md")):
            # Lock-Eintrag allein genügt nicht: ohne SKILL.md liegen dort vielleicht eigene Dateien.
            print("%s\teigen\t" % n)
        elif os.path.isfile(os.path.join(ziel, "SKILL.md")):
            print("%s\tkonflikt\tfremde Herkunft, nicht aus %s laut Lock-Datei" % (n, quelle))
        else:
            print("%s\tkonflikt\tbelegt ohne SKILL.md, eigene Dateien" % n)
elif mode == "kopien":
    # argv: skill-ordner projekt home lock-datei opencode(0/1) cli eintraege...; Eintrag k:name
    # (Projektkopie zählt) oder s:name (Kopie im gemeinsamen Ordner zählt). Doppelt ist nur eine
    # zweite echte SKILL.md mit anderem aufgelösten Pfad (realpath); ein Symlink auf dieselbe
    # Datei ist keine Kopie. Ausgabe je Fund: name<TAB>anzeigepfad<TAB>entfernen-befehl<TAB>hinweis
    ordner, projekt, home, lockpfad, opencode, cli = sys.argv[2:8]
    try:
        with open(lockpfad, encoding="utf-8") as f:
            eintraege = json.load(f).get("skills") or {}
        if not isinstance(eintraege, dict):
            eintraege = {}
    except Exception:
        eintraege = {}
    def anzeige(p):
        for basis, kurz in ((projekt, ""), (home, "~/")):
            if p.startswith(basis.rstrip(os.sep) + os.sep):
                return kurz + os.path.relpath(p, basis).replace(os.sep, "/")
        return p
    orte = [("global", ordner), ("projekt", os.path.join(projekt, ".agents", "skills")),
            ("x", os.path.join(home, ".gemini", "config", "skills")),
            ("x", os.path.join(home, ".pi", "agent", "skills")),
            ("x", os.path.join(home, ".config", "opencode", "skills")),
            ("x", os.path.join(projekt, ".opencode", "skills"))]
    if opencode == "1":
        # .claude/skills liest außer Claude Code nur OpenCode.
        orte += [("claude-projekt", os.path.join(projekt, ".claude", "skills")),
                 ("x", os.path.join(home, ".claude", "skills"))]
    for eintrag in sys.argv[8:]:
        art, _, n = eintrag.partition(":")
        if not name_ok(n):
            unzulaessig("der Soll-Liste")
        funde = []
        for ort, basis in orte:
            p = os.path.join(basis, n)
            if os.path.isfile(os.path.join(p, "SKILL.md")):
                funde.append((ort, p, os.path.realpath(os.path.join(p, "SKILL.md"))))
        if len(funde) < 2:
            continue
        vorrang = ("projekt", "global") if art == "k" else ("global", "projekt")
        haupt = next((f for o in vorrang for f in funde if f[0] == o), funde[0])
        gesehen = {haupt[2]}
        for ort, p, real in funde:
            if real in gesehen:
                continue
            gesehen.add(real)
            if art == "k" and ort == "claude-projekt" and haupt[0] == "projekt":
                # Gewollter Spiegel für Claude Code; run-all.sh prüft, dass er gleich ist.
                try:
                    with open(real, "rb") as a, open(haupt[2], "rb") as b:
                        if a.read() == b.read():
                            continue
                except OSError:
                    pass
            if os.path.islink(p):
                weg = "rm " + anzeige(p)
            elif ort == "global" and isinstance(eintraege.get(n), dict):
                weg = "npx %s remove -g %s" % (cli, n)
            else:
                weg = "rm -rf " + anzeige(p)
            hinweis = "die Projektkopie zählt" if haupt[0] == "projekt" and art == "k" else ""
            print("%s\t%s\t%s\t%s" % (n, anzeige(p), weg, hinweis))
elif mode == "lock-matt":
    # ~/.agents/.skill-lock.json: je Skill source, ref (nur wenn gepinnt). Ausgabe: name<TAB>ref
    try:
        with open(sys.argv[2], encoding="utf-8") as f:
            skills = json.load(f).get("skills") or {}
    except Exception:
        sys.exit(0)
    for name, e in sorted(skills.items()):
        if isinstance(e, dict) and str(e.get("source") or "").lower() == "mattpocock/skills":
            if not name_ok(name):
                sys.stderr.write("Hinweis: Eintrag mit unzulässigem Namen in der Lock-Datei übersprungen\n")
                continue
            print("%s\t%s" % (name, e.get("ref") or ""))
elif mode == "stempel-lesen":
    # Ausgabe Zeile 1: Tage seit dem letzten erfolgreichen update (oder "nie"), danach die
    # gemerkte Matt-Liste, ein Name je Zeile.
    import datetime
    try:
        with open(sys.argv[2], encoding="utf-8") as f:
            d = json.load(f)
    except Exception:
        d = {}
    erfolg = d.get("letzterErfolg") if isinstance(d, dict) else None
    try:
        utc = datetime.timezone.utc
        t = datetime.datetime.strptime(erfolg, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=utc)
        print(max(0, (datetime.datetime.now(utc) - t).days))
    except Exception:
        print("nie")
    liste = d.get("mattSkills") if isinstance(d, dict) else None
    if isinstance(liste, list):
        if not all(name_ok(n) for n in liste):
            unzulaessig("~/.agents/.om-skills-update.json")
        for n in liste:
            print(n)
elif mode == "stempel-schreiben":
    # argv: datei ergebnis meldung neu entfallen liste (Listen mit Leerzeichen getrennt; liste leer =
    # alte Liste behalten). letzterErfolg bleibt bei einem Fehler stehen.
    import datetime
    pfad, ergebnis, meldung, neu, entfallen, liste = sys.argv[2:8]
    try:
        with open(pfad, encoding="utf-8") as f:
            alt = json.load(f)
        if not isinstance(alt, dict):
            alt = {}
    except Exception:
        alt = {}
    neue_liste = liste.split()
    if not all(name_ok(n) for n in neue_liste + neu.split() + entfallen.split()):
        unzulaessig("der neuen Liste für den Stempel")
    alte_liste = alt.get("mattSkills")
    if not (isinstance(alte_liste, list) and all(name_ok(n) for n in alte_liste)):
        alte_liste = None
    jetzt = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    d = {
        "letzterVersuch": jetzt,
        "letzterErfolg": jetzt if ergebnis == "ok" else alt.get("letzterErfolg"),
        "ergebnis": ergebnis,
        "meldung": meldung,
        "neu": neu.split(),
        "entfallen": entfallen.split(),
        "mattSkills": neue_liste if neue_liste else alte_liste,
    }
    ordner = os.path.dirname(pfad) or "."
    os.makedirs(ordner, exist_ok=True)
    # Eigene Temp-Datei je Prozess (mkstemp), dann atomar ersetzen: zwei Läufe zugleich
    # schreiben nie in dieselbe Zwischendatei.
    fd, tmp = tempfile.mkstemp(dir=ordner, prefix=".om-skills-update.", suffix=".tmp")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump(d, f, indent=2, ensure_ascii=False)
            f.write("\n")
        os.replace(tmp, pfad)
    except Exception:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise
elif mode == "cfg-profil":
    try:
        with open(sys.argv[2], encoding="utf-8") as f:
            wert = json.load(f).get("skillProfil")
    except Exception:
        wert = None
    print(wert if isinstance(wert, str) else "")
elif mode == "lsremote":
    env = dict(os.environ, GIT_TERMINAL_PROMPT="0")
    try:
        r = subprocess.run(["git", "ls-remote", sys.argv[2], "HEAD"], env=env, timeout=15,
                           stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        sys.exit(0 if r.returncode == 0 else 1)
    except Exception:
        sys.exit(1)
sys.exit(0)
