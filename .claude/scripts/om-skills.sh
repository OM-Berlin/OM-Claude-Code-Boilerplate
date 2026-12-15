#!/usr/bin/env bash
# Prüft und installiert die Basis-Skills der OM-Vorlage für alle fünf Programme.
#
#   om-skills.sh <check|install|update> [--profil team|kunde] [--programm claude|agenten|alle]
#
# update frischt die Matt-Skills in ~/.agents/skills auf (Abschnitt cmd_update unten); der Hook
# .claude/hooks/skills-auffrischen.sh startet es beim Sitzungsstart höchstens alle 7 Tage.
# check warnt mit "veraltet", wenn das letzte erfolgreiche update älter als 14 Tage ist
# (Stempel ~/.agents/.om-skills-update.json); das ist kein Fehler.
#
# WHY: Die Vorlage verspricht Basis-Skills in jedem Programm, prüfte aber nie, ob sie
# ankommen. Dieses Skript meldet je Programm und Skill "da" oder "fehlt" und installiert
# auf Wunsch, was fehlt. Es gibt genau zwei Wege, damit kein Skill doppelt erscheint:
#   claude  : Claude Code bekommt die Skills als Plugins (mattpocock-skills@mattpocock, gepinnt,
#             und om-core@om-skills), deklariert in .claude/settings.json.
#   agenten : Codex, Antigravity, Pi und OpenCode lesen alle den gemeinsamen Ort ~/.agents/skills/.
#             Dort liegt genau eine Kopie je Skill, installiert über die skills-CLI
#             (npx skills@latest add ... -g), Update mit npx skills@latest update -g.
#             Ohne Pin: Ein Pin steht als ref in ~/.agents/.skill-lock.json, und update lässt
#             gepinnte Skills dann für immer stehen (belegt 15.12.2026). Der Pin MATT_PIN gilt nur
#             für das Claude-Plugin.
#             Der alte Wert "codex" ist ein Alias für agenten.
#
# Profil (die erste Ausgabezeile nennt es und die Quelle):
#   1. --profil, 2. Feld skillProfil in .om/config.json (team|kunde; auto oder leer = automatisch),
#   3. automatisch: team, wenn git ls-remote auf OM-Berlin/OM-Skill-Library in 15 Sekunden
#      klappt, sonst kunde.
#   team : claude: Plugins mattpocock-skills und om-core. agenten: die 27 Matt-Skills und die
#          om-core-Skills aus OM_CORE_SKILLS in ~/.agents/skills/ (ein om-core-Skill gilt auch als
#          da, wenn das Projekt ihn unter .agents/skills/ mitbringt; das lesen alle vier Programme).
#   kunde: claude: Plugin mattpocock-skills und die Projektkopien session-handoff und reflect unter
#          .claude/skills/. agenten: die 27 Matt-Skills und dieselben Kopien unter .agents/skills/.
#          Fehlt eine Kopie, meldet check "fehlt"; install legt sie nicht an, sie gehört ins Repo.
#
# Ausgabe je Zeile: "<Programm>  <Skill>  <Zustand>" (zwei Leerzeichen). Zustand: da,
# da (Projektkopie), fehlt, fehlt (Quelle weicht ab: ...), fehlt (Quelle unbekannt: Plugin aktiv,
# Marketplace fehlt), fehlt (Pin nicht prüfbar), übersprungen (Programm fehlt), doppelt (...);
# bei install zusätzlich installiert oder fehlgeschlagen: <Grund>.
# "doppelt" heißt: dieselben Skills kommen für die Agenten noch über einen zweiten Weg
# (Codex-Plugin, Antigravity-Plugin, Kopie in ~/.gemini/config/skills, ~/.pi/agent/skills oder
# ~/.config/opencode/skills). Die Zeile nennt den Befehl zum Entfernen; das Skript löscht nie etwas.
# Exit: 0 nichts fehlt, nichts doppelt; 1 etwas fehlt, ist doppelt oder scheiterte, kein Programm
# da, ein ausdrücklich verlangtes Programm fehlt, oder Python 3 fehlt; 2 falscher Aufruf. Mit
# --programm alle ist ein fehlendes Programm nur "übersprungen", solange das andere da ist.
# Netz nur bei install, update und bei der Profil-Automatik.
#
# Umgebung: OM_AGENTS_SKILLS_DIR ersetzt den Prüfort ~/.agents/skills (für Tests). install
# schreibt immer über die skills-CLI nach ~/.agents/skills.
#
# CLI-Fakten Claude Code (am 12.12.2026 gegen claude 2.1.341 in Wegwerf-HOME belegt):
# - claude plugin list --json: Liste von Objekten mit id ("om-core@om-skills"), scope, enabled.
#   "da" heißt: ein Eintrag mit dieser id und enabled=true; scope user zählt immer, scope
#   project und local nur, wenn projectPath (realpath) dieses Projekt ist.
# - claude plugin marketplace list --json: Liste mit name, source, repo, und ref NUR wenn gepinnt.
# - claude plugin marketplace add "<owner/repo>#<ref>" --scope local setzt die Ref (kein --ref-Schalter);
#   list zeigt sie danach als Feld ref. Ohne Ref im Eintrag gilt er als ungepinnt und weicht vom
#   Soll ab. .claude/settings.json wird nie angefasst (--scope local schreibt nach
#   .claude/settings.local.json). Bekannte, aber abweichende Marketplaces fasst install nicht an.
# CLI-Fakten Agenten (am 15.12.2026 belegt: skills 1.11.0, codex-CLI 0.177.4, agy 1.5.31):
# - npx skills@latest add <owner/repo> -g -a codex -a pi -y --skill a --skill b kopiert die genannten
#   Skills nach ~/.agents/skills/ und trägt commit in ~/.agents/.skill-lock.json ein. --skill geht
#   mehrfach. "<owner/repo>#<ref>" würde pinnen (ref im Lock); ein späteres add ohne #ref löst den Pin.
# - npx skills@latest update -g -y --source mattpocock/skills prüft nur Skills dieser Quelle.
# - OM-Berlin/OM-Skill-Library: die om-core-Skills liegen unter ops/<name>/SKILL.md; die skills-CLI
#   findet sie über den Namen (braucht Lesezugriff auf das private Repo).
# - codex plugin list --json: Objekt mit installed (Liste), pluginId "<plugin>@<marketplace>";
#   entfernen mit codex plugin remove <pluginId>.
# - agy plugin list --json: Liste mit name, enabled, skills; entfernen mit agy plugin uninstall <name>.
#
# Tests: bash .claude/hooks/tests/test-om-skills.sh
# bash 3.2 kompatibel (macOS).
set -uo pipefail

HERE="${BASH_SOURCE[0]%/*}"
[ "$HERE" = "${BASH_SOURCE[0]}" ] && HERE="."
REPO_ROOT="$(cd "$HERE/../.." && pwd)"

# Marketplaces (Konstanten). Pin für mattpocock gleich wie in .claude/settings.json.
MATT_NAME="mattpocock"; MATT_REPO="mattpocock/skills"; MATT_PIN="4ae2317ddb22b046e26455e4f9c9b3aaaf62212d"
OM_NAME="om-skills";    OM_REPO="OM-Berlin/OM-Skill-Library"
OM_URL="https://github.com/OM-Berlin/OM-Skill-Library.git"
KOPIEN="session-handoff reflect"

# Soll-Liste Matt: die "skills" aus .claude-plugin/plugin.json von mattpocock/skills, Stand
# mattpocock-skills 1.3.2 (Commit MATT_PIN). Nur Rückfall: update holt die aktuelle plugin.json und
# merkt sich die Liste im Stempel; check und install nehmen dann diese. Nie alle Ordner des Repos:
# Es enthält weitere (persönliche, veraltete) Skills, die nicht ins Plugin gehören.
MATT_SKILLS="ask-matt diagnosing-bugs grill-with-docs triage improve-codebase-architecture
setup-matt-pocock-skills tdd to-spec to-tickets wayfinder implement implement-spec prototype
research domain-modeling codebase-design code-review pr retro wizard grill-me grilling handoff
teach to-questionnaire wait-what writing-for-agents"

# om-core-Skills für die Agenten (Profil team), Auswahl aus om-core 1.7.0:
#   session-handoff, reflect, om-okf, os-audit: CLAUDE.md der Vorlage verlangt sie (Session-Ende,
#   Tageslog, wiki-Pflege, Quartals-Audit);
#   om-judge, om-grill, fable-mode: Prozess-Skills, die README und globale Regeln nennen.
# Nicht dabei: daily-brief, hetzner-ssh, nocodb, opnform, uptime-kuma-api (Zugänge zu Davids
# Servern und Diensten, brauchen persönliche Schlüssel) und om-storm-research (Recherche, kein
# Teil des Vorlagen-Ablaufs). Claude Code bekommt ohnehin das ganze Plugin om-core.
OM_CORE_SKILLS="session-handoff reflect om-okf os-audit om-judge om-grill fable-mode"

AGENTS_DIR="${OM_AGENTS_SKILLS_DIR:-$HOME/.agents/skills}"
AGENTS_BASIS="${AGENTS_DIR%/*}"
STEMPEL="$AGENTS_BASIS/.om-skills-update.json"   # Ergebnis und Zeitpunkt des letzten update
LOCK="$AGENTS_BASIS/.skill-lock.json"             # Buchführung der skills-CLI
PLUGIN_URL="https://raw.githubusercontent.com/mattpocock/skills/main/.claude-plugin/plugin.json"
VERALTET_TAGE=14

usage() {
  echo "Aufruf: om-skills.sh <check|install|update> [--profil team|kunde] [--programm claude|agenten|alle]" >&2
}

# ---- Aufruf lesen ------------------------------------------------------------------------
CMD=""; PROFIL_ARG=""; PROGRAMM="alle"
[ $# -ge 1 ] || { usage; exit 2; }
case "$1" in
  check|install|update) CMD="$1"; shift ;;
  *) usage; exit 2 ;;
esac
while [ $# -gt 0 ]; do
  case "$1" in
    --profil)    [ $# -ge 2 ] || { usage; exit 2; }; PROFIL_ARG="$2"; shift 2 ;;
    --programm)  [ $# -ge 2 ] || { usage; exit 2; }; PROGRAMM="$2"; shift 2 ;;
    *) usage; exit 2 ;;
  esac
done
case "$PROFIL_ARG" in ""|team|kunde) ;; *) echo "Unbekanntes Profil: $PROFIL_ARG (erlaubt: team, kunde)" >&2; exit 2 ;; esac
case "$PROGRAMM" in
  claude|agenten|alle) ;;
  codex) PROGRAMM="agenten" ;;   # alter Name, gleicher Ort
  *) echo "Unbekanntes Programm: $PROGRAMM (erlaubt: claude, agenten, alle; codex = agenten)" >&2; exit 2 ;;
esac

# ---- Python (nur für JSON) ---------------------------------------------------------------
# shellcheck source=../hooks/find-python.sh
. "$REPO_ROOT/.claude/hooks/find-python.sh"
find_python || { echo "Python 3 fehlt, Prüfung nicht möglich"; exit 1; }

PYSRC=""
read -r -d '' PYSRC <<'PY'
import json, os, subprocess, sys
mode = sys.argv[1]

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
    print("\n".join(namen))
elif mode == "lock-matt":
    # ~/.agents/.skill-lock.json: je Skill source, ref (nur wenn gepinnt). Ausgabe: name<TAB>ref
    try:
        with open(sys.argv[2], encoding="utf-8") as f:
            skills = json.load(f).get("skills") or {}
    except Exception:
        sys.exit(0)
    for name, e in sorted(skills.items()):
        if isinstance(e, dict) and str(e.get("source") or "").lower() == "mattpocock/skills":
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
        for n in liste:
            if isinstance(n, str) and n:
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
    jetzt = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    d = {
        "letzterVersuch": jetzt,
        "letzterErfolg": jetzt if ergebnis == "ok" else alt.get("letzterErfolg"),
        "ergebnis": ergebnis,
        "meldung": meldung,
        "neu": neu.split(),
        "entfallen": entfallen.split(),
        "mattSkills": liste.split() if liste.strip() else alt.get("mattSkills"),
    }
    os.makedirs(os.path.dirname(pfad) or ".", exist_ok=True)
    tmp = pfad + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(d, f, indent=2, ensure_ascii=False)
        f.write("\n")
    os.replace(tmp, pfad)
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
PY

# Python unter nativem Windows schreibt CRLF; das \r fällt hier an der Grenze weg (pipefail
# reicht den Exitcode von Python durch).
pyq() { $PY_CMD -c "$PYSRC" "$@" | tr -d '\r'; }
# Projektbezogene CLI-Aufrufe laufen im Projektordner, auch wenn das Skript von woanders
# gestartet wird (install.sh --project B aus Projekt A): --scope local und projectPath
# beziehen sich auf den Arbeitsordner.
im_repo() { ( cd "$REPO_ROOT" && "$@" ); }

# ---- Hilfen ------------------------------------------------------------------------------
mk_repo() { case "$1" in "$MATT_NAME") echo "$MATT_REPO" ;; "$OM_NAME") echo "$OM_REPO" ;; *) echo "" ;; esac; }
mk_pin()  { case "$1" in "$MATT_NAME") echo "$MATT_PIN" ;; *) echo "" ;; esac; }

erste_zeile() { # liest Text aus $1, gibt die erste nicht leere Zeile aus
  local l
  while IFS= read -r l; do
    [ -n "$l" ] && { printf '%s\n' "$l"; return 0; }
  done <<EOF
$(printf '%s' "$1" | tr -d '\r')
EOF
  return 0
}

zeile() { printf '%s  %s  %s\n' "$1" "$2" "$3"; }
# Pfad unter dem Home mit ~ anzeigen (kürzer, und gleich für jeden Nutzer).
kurz() { case "$1" in "$HOME"/*) printf '~/%s' "${1#"$HOME"/}" ;; *) printf '%s' "$1" ;; esac; }

# Abfragen einmal laden: lade <NAME> <befehl...>; Ergebnis in $NAME, Erfolg in ${NAME}_OK (1/0).
lade() {
  local name="$1" out rc
  shift
  eval "[ -n \"\${${name}_OK:-}\" ]" && { eval "[ \"\$${name}_OK\" = 1 ]"; return; }
  out="$("$@" 2>/dev/null)"; rc=$?
  eval "$name=\$out"
  if [ "$rc" -eq 0 ]; then eval "${name}_OK=1"; else eval "${name}_OK=0"; fi
  [ "$rc" -eq 0 ]
}
vergessen() { CL_PL_OK=""; CL_MK_OK=""; }
vergessen

FEHLT=0; VORHANDEN=0; VERLANGT_FEHLT=0

# =========================================================================================
# Claude Code: Plugins
# =========================================================================================

# plugin_da <id>: 0 da, 1 nicht aktiv, 3 Abfrage kaputt
plugin_da() {
  lade CL_PL im_repo claude plugin list --json || return 3
  printf '%s' "$CL_PL" | pyq plugin-claude "$1" "$REPO_ROOT"
}

# mk_pruefen <name>: setzt MK_STATE (ok|unbekannt|fehlt|abweichend|pin) und MK_TEXT.
# unbekannt: Liste nicht lesbar, keine Aussage. fehlt: Liste gelesen, Marketplace nicht drin;
# dann zählt auch ein aktives Plugin nicht als "da" (Quelle unbekannt), install legt ihn an.
mk_pruefen() {
  local name="$1" repo pin out rc ist ref
  MK_STATE="ok"; MK_TEXT=""
  repo="$(mk_repo "$name")"; pin="$(mk_pin "$name")"
  out=""; rc=1
  lade CL_MK im_repo claude plugin marketplace list --json && { out="$(printf '%s' "$CL_MK" | pyq mkt-claude "$name")"; rc=$?; }
  if [ -z "$out" ] || [ "$rc" -ne 0 ]; then
    # Liste nicht lesbar: Ohne Pin ist das egal, mit Pin nicht prüfbar.
    if [ -n "$pin" ]; then MK_STATE="pin"; MK_TEXT="Pin nicht prüfbar"; else MK_STATE="unbekannt"; fi
    return 0
  fi
  [ "$out" = "unbekannt" ] && { MK_STATE="fehlt"; MK_TEXT="Quelle unbekannt"; return 0; }
  ist="$(printf '%s' "$out" | cut -f2)"; ref="$(printf '%s' "$out" | cut -f3)"
  # Repo-Namen vergleichen ohne Groß-/Kleinschreibung (bash 3.2: tr statt ${var,,}).
  if [ "$(printf '%s' "$ist" | tr '[:upper:]' '[:lower:]')" != "$(printf '%s' "$repo" | tr '[:upper:]' '[:lower:]')" ]; then
    MK_STATE="abweichend"; MK_TEXT="Quelle weicht ab: ${ist:-unbekannt}"; return 0
  fi
  [ -n "$pin" ] || return 0
  if [ -z "$ref" ]; then
    MK_STATE="abweichend"; MK_TEXT="Quelle weicht ab: $ist, ohne Ref"
  elif [ "$ref" != "$pin" ]; then
    MK_STATE="abweichend"; MK_TEXT="Quelle weicht ab: $ist, Ref $ref"
  fi
  return 0
}

# zustand <id>: setzt ZUSTAND ("da" oder "fehlt ...") und ZUSTAND_DA (1/0)
zustand() {
  local id="$1" rc
  mk_pruefen "${id#*@}"
  plugin_da "$id"; rc=$?
  ZUSTAND_DA=0
  if [ "$rc" -eq 3 ]; then ZUSTAND="fehlt (Abfrage fehlgeschlagen)"
  elif [ "$MK_STATE" = "abweichend" ] || [ "$MK_STATE" = "pin" ]; then ZUSTAND="fehlt ($MK_TEXT)"
  elif [ "$MK_STATE" = "fehlt" ] && [ "$rc" -eq 0 ]; then ZUSTAND="fehlt ($MK_TEXT)"
  elif [ "$rc" -eq 0 ]; then ZUSTAND="da"; ZUSTAND_DA=1
  else ZUSTAND="fehlt"
  fi
}

# vorbereiten <id>: legt den Marketplace an, wenn er fehlt. Setzt FEHLER (leer bei Erfolg).
# Ein bekannter, aber abweichender Marketplace wird nicht angefasst (kein Entfernen fremder Einträge).
vorbereiten() {
  local id="$1" name repo pin out rc
  name="${id#*@}"; repo="$(mk_repo "$name")"; pin="$(mk_pin "$name")"
  FEHLER=""
  case "$MK_STATE" in
    abweichend) FEHLER="Marketplace $name weicht ab (${MK_TEXT#Quelle weicht ab: }), bitte von Hand bereinigen" ;;
    pin)        FEHLER="Pin von Marketplace $name nicht prüfbar" ;;
    unbekannt|fehlt)
      if [ -n "$pin" ]; then out="$(im_repo claude plugin marketplace add "$repo#$pin" --scope local 2>&1)"; rc=$?
      else out="$(im_repo claude plugin marketplace add "$repo" --scope local 2>&1)"; rc=$?; fi
      if [ "$rc" -ne 0 ]; then
        FEHLER="$(erste_zeile "$out")"
        [ -n "$FEHLER" ] || FEHLER="Marketplace $name konnte nicht angelegt werden"
      fi
      vergessen ;;
  esac
}

# installiere <id>: installiert das Plugin und prüft danach. Setzt FEHLER (leer bei Erfolg).
installiere() {
  local id="$1" out rc
  FEHLER=""
  out="$(im_repo claude plugin install "$id" --scope local 2>&1)"; rc=$?
  [ "$rc" -eq 0 ] || { FEHLER="$(erste_zeile "$out")"; [ -n "$FEHLER" ] || FEHLER="Installation von $id scheiterte"; return; }
  vergessen
  zustand "$id"
  [ "$ZUSTAND_DA" -eq 1 ] || FEHLER="nach der Installation nicht aktiv"
}

bearbeite_claude() {
  local anzeige="Claude Code" id k
  if ! command -v claude >/dev/null 2>&1; then
    for id in $PLUGINS; do zeile "$anzeige" "$id" "übersprungen (Programm fehlt)"; done
    if [ "$PROFIL" = "kunde" ]; then
      for k in $KOPIEN; do zeile "$anzeige" "$k (Projektkopie)" "übersprungen (Programm fehlt)"; done
    fi
    [ "$PROGRAMM" = "alle" ] || VERLANGT_FEHLT=1
    return
  fi
  VORHANDEN=$((VORHANDEN + 1))
  # Bei install zuerst alle fehlenden Marketplaces anlegen, danach die Plugins (Marketplace vor Plugin).
  VORFEHLER=""; NEU=" "
  if [ "$CMD" = "install" ]; then
    for id in $PLUGINS; do
      zustand "$id"
      [ "$ZUSTAND_DA" -eq 1 ] && continue
      NEU="$NEU$id "
      vorbereiten "$id"
      [ -z "$FEHLER" ] || VORFEHLER="$VORFEHLER$id|$FEHLER
"
    done
  fi
  for id in $PLUGINS; do
    zustand "$id"
    if [ "$ZUSTAND_DA" -eq 1 ]; then
      # Erst durch das Anlegen des Marketplaces vollständig: als installiert melden.
      case "$NEU" in *" $id "*) zeile "$anzeige" "$id" "installiert" ;; *) zeile "$anzeige" "$id" "da" ;; esac
    elif [ "$CMD" = "install" ]; then
      FEHLER=""
      while IFS= read -r k; do
        case "$k" in "$id|"*) FEHLER="${k#*|}" ;; esac
      done <<EOF
$VORFEHLER
EOF
      [ -n "$FEHLER" ] || installiere "$id"
      if [ -z "$FEHLER" ]; then zeile "$anzeige" "$id" "installiert"
      else zeile "$anzeige" "$id" "fehlgeschlagen: $FEHLER"; FEHLT=$((FEHLT + 1)); fi
    else
      zeile "$anzeige" "$id" "$ZUSTAND"; FEHLT=$((FEHLT + 1))
    fi
  done
  if [ "$PROFIL" = "kunde" ]; then
    for k in $KOPIEN; do
      if [ -f "$REPO_ROOT/.claude/skills/$k/SKILL.md" ]; then zeile "$anzeige" "$k (Projektkopie)" "da"
      else zeile "$anzeige" "$k (Projektkopie)" "fehlt"; FEHLT=$((FEHLT + 1)); fi
    done
  fi
}

# =========================================================================================
# Agenten: Codex, Antigravity, Pi, OpenCode über ~/.agents/skills/
# =========================================================================================

# agenten_programme: gibt die Namen der installierten Agenten-Programme aus (leer: keines).
agenten_programme() {
  local p liste=""
  for p in codex agy pi opencode; do
    command -v "$p" >/dev/null 2>&1 && liste="$liste $p"
  done
  printf '%s' "${liste# }"
}

# skill_ort <name> <om|matt>: setzt ORT auf global, projekt oder leer.
skill_ort() {
  ORT=""
  if [ -f "$AGENTS_DIR/$1/SKILL.md" ]; then ORT="global"
  elif [ "$2" = "om" ] && [ -f "$REPO_ROOT/.agents/skills/$1/SKILL.md" ]; then ORT="projekt"
  fi
}

# npx_befehl <quelle> <skills...>: der Installationsbefehl als Text (für Hinweise).
npx_befehl() {
  local q="$1" s txt
  shift
  txt="npx --yes skills@latest add $q -g -a codex -a pi -y"
  for s in "$@"; do txt="$txt --skill $s"; done
  printf '%s' "$txt"
}

# npx_install <quelle> <skills...>: ruft die skills-CLI. Setzt FEHLER (leer bei Erfolg).
npx_install() {
  local q="$1" s out rc
  shift
  set -- npx --yes skills@latest add "$q" -g -a codex -a pi -y $(for s in "$@"; do printf -- '--skill %s ' "$s"; done)
  FEHLER=""
  if ! command -v npx >/dev/null 2>&1; then FEHLER="npx fehlt (Node.js installieren)"; return; fi
  out="$(im_repo "$@" </dev/null 2>&1)"; rc=$?
  [ "$rc" -eq 0 ] || FEHLER="skills-CLI scheiterte (Exit $rc)"
}

# agenten_installieren <om|matt> <fehlende...>: installiert und meldet je Skill.
agenten_installieren() {
  local art="$1" quelle befehl n
  shift
  [ $# -gt 0 ] || return 0
  quelle="$OM_REPO"; [ "$art" = "matt" ] && quelle="$MATT_REPO"
  befehl="$(npx_befehl "$quelle" "$@")"
  npx_install "$quelle" "$@"
  for n in "$@"; do
    skill_ort "$n" "$art"
    if [ -n "$ORT" ]; then zeile "Agenten" "$n" "installiert"
    else
      [ -n "$FEHLER" ] || FEHLER="nach der Installation nicht in $(kurz "$AGENTS_DIR")"
      zeile "Agenten" "$n" "fehlgeschlagen: $FEHLER"; FEHLT=$((FEHLT + 1))
    fi
  done
  # Gab es Fehler, den Befehl zum Nachmachen nennen (om-core braucht Zugriff auf das private Repo).
  for n in "$@"; do
    skill_ort "$n" "$art"
    [ -n "$ORT" ] && continue
    if [ "$art" = "om" ]; then echo "Hinweis: om-core braucht Lesezugriff auf $OM_REPO. Von Hand: $befehl"
    else echo "Hinweis: von Hand: $befehl"; fi
    break
  done
}

# doppelt_pruefen <skills...>: meldet zweite Wege zu denselben Skills. Zählt jeden Fund als Fehler.
doppelt_pruefen() {
  local p id ort n out
  if command -v codex >/dev/null 2>&1; then
    if out="$(codex plugin list --json 2>/dev/null)" && out="$(printf '%s' "$out" | pyq doppelt-codex mattpocock-skills@mattpocock om-core@om-skills)"; then
      for id in $out; do
        zeile "Agenten" "$id (Codex-Plugin)" "doppelt (zusätzlich zu $(kurz "$AGENTS_DIR"), entfernen: codex plugin remove $id)"
        FEHLT=$((FEHLT + 1))
      done
    else
      echo "Hinweis: codex plugin list --json nicht lesbar, Codex-Plugins nicht auf Doppelungen geprüft"
    fi
  fi
  if command -v agy >/dev/null 2>&1; then
    if out="$(agy plugin list --json 2>/dev/null)" && out="$(printf '%s' "$out" | pyq doppelt-agy mattpocock-skills om-core)"; then
      for id in $out; do
        zeile "Agenten" "$id (Antigravity-Plugin)" "doppelt (zusätzlich zu $(kurz "$AGENTS_DIR"), entfernen: agy plugin uninstall $id)"
        FEHLT=$((FEHLT + 1))
      done
    else
      echo "Hinweis: agy plugin list --json nicht lesbar, Antigravity-Plugins nicht auf Doppelungen geprüft"
    fi
  fi
  # Sonderorte einzelner Programme: Antigravity (hat Vorrang vor ~/.agents/skills), Pi, OpenCode.
  for ort in "$HOME/.gemini/config/skills" "$HOME/.pi/agent/skills" "$HOME/.config/opencode/skills"; do
    [ -d "$ort" ] || continue
    for n in "$@"; do
      [ -e "$ort/$n" ] || continue
      zeile "Agenten" "$n" "doppelt (Kopie in $(kurz "$ort/$n"), entfernen: rm -rf $(kurz "$ort/$n"))"
      FEHLT=$((FEHLT + 1))
    done
  done
}

# Stempel einmal lesen: STEMPEL_ALTER (Tage seit dem letzten erfolgreichen update oder "nie") und
# MATT_SOLL (die Liste aus Matts plugin.json, die das letzte update gemerkt hat; sonst die Konstante).
stempel_lesen() {
  local out
  out="$(pyq stempel-lesen "$STEMPEL")"
  STEMPEL_ALTER="$(printf '%s\n' "$out" | sed -n 1p)"
  MATT_SOLL="$(printf '%s\n' "$out" | sed 1d | tr '\n' ' ')"
  [ -n "${MATT_SOLL// /}" ] || MATT_SOLL="$MATT_SKILLS"
}

bearbeite_agenten() {
  local progs n k fehlt_matt="" fehlt_om="" soll
  progs="$(agenten_programme)"
  if [ -z "$progs" ]; then
    zeile "Agenten" "Basis-Skills" "übersprungen (Programm fehlt: weder codex, agy, pi noch opencode im PATH)"
    [ "$PROGRAMM" = "alle" ] || VERLANGT_FEHLT=1
    return
  fi
  VORHANDEN=$((VORHANDEN + 1))
  echo "Agenten ($progs) lesen $(kurz "$AGENTS_DIR")"
  stempel_lesen
  soll="$MATT_SOLL"
  [ "$PROFIL" = "team" ] && soll="$soll $OM_CORE_SKILLS"
  for n in $MATT_SOLL; do
    skill_ort "$n" matt
    if [ -n "$ORT" ]; then zeile "Agenten" "$n" "da"
    elif [ "$CMD" = "install" ]; then fehlt_matt="$fehlt_matt $n"
    else zeile "Agenten" "$n" "fehlt"; FEHLT=$((FEHLT + 1)); fi
  done
  if [ "$PROFIL" = "team" ]; then
    for n in $OM_CORE_SKILLS; do
      skill_ort "$n" om
      if [ "$ORT" = "global" ]; then zeile "Agenten" "$n" "da"
      elif [ "$ORT" = "projekt" ]; then zeile "Agenten" "$n" "da (Projektkopie)"
      elif [ "$CMD" = "install" ]; then fehlt_om="$fehlt_om $n"
      else zeile "Agenten" "$n" "fehlt"; FEHLT=$((FEHLT + 1)); fi
    done
  fi
  if [ "$CMD" = "install" ]; then
    # shellcheck disable=SC2086
    agenten_installieren matt $fehlt_matt
    # shellcheck disable=SC2086
    agenten_installieren om $fehlt_om
  fi
  if [ "$PROFIL" = "kunde" ]; then
    soll="$soll $KOPIEN"
    for k in $KOPIEN; do
      if [ -f "$REPO_ROOT/.agents/skills/$k/SKILL.md" ]; then zeile "Agenten" "$k (Projektkopie)" "da"
      else zeile "Agenten" "$k (Projektkopie)" "fehlt"; FEHLT=$((FEHLT + 1)); fi
    done
  fi
  # shellcheck disable=SC2086
  doppelt_pruefen $soll
  # Aktualität: nur Warnung, kein Fehler (die Skills sind ja da, nur vielleicht alt).
  case "$STEMPEL_ALTER" in
    nie) echo "Hinweis: Matt-Skills wurden hier noch nie mit om-skills.sh update aufgefrischt." ;;
    *) if [ "$STEMPEL_ALTER" -gt "$VERALTET_TAGE" ] 2>/dev/null; then
         zeile "Agenten" "Matt-Skills" "veraltet (Warnung: letztes erfolgreiches update vor $STEMPEL_ALTER Tagen; auffrischen: bash .claude/scripts/om-skills.sh update)"
       fi ;;
  esac
}

# =========================================================================================
# update: Matt-Skills in ~/.agents/skills auffrischen (von Hand oder per Hook skills-auffrischen.sh)
# =========================================================================================
# 1. Gepinnte Matt-Einträge (ref in der Lock-Datei) ohne Pin neu holen, sonst bleibt update wirkungslos.
# 2. npx skills@latest update -g --source mattpocock/skills (nur Matts Skills).
# 3. Matts aktuelle plugin.json holen: neue Namen nachinstallieren, entfallene nur melden.
#    Ohne Netz gilt die Konstante MATT_SKILLS als Rückfall, das update zählt dann als Fehler.
# 4. Ergebnis und Zeitpunkt in den Stempel schreiben. Exit 0 Erfolg, 1 Fehler.
cmd_update() {
  local fehler="" n name ref gepinnt="" liste="" neu="" entfallen="" merke="" out rc json
  echo "update der Matt-Skills in $(kurz "$AGENTS_DIR"), $(date '+%Y-%m-%d %H:%M')"
  if ! command -v npx >/dev/null 2>&1; then
    pyq stempel-schreiben "$STEMPEL" fehler "npx fehlt" "" "" ""
    echo "npx fehlt (Node.js installieren), nichts aufgefrischt"; return 1
  fi
  while IFS="$(printf '\t')" read -r name ref; do
    [ -n "$name" ] && [ -n "$ref" ] && gepinnt="$gepinnt $name"
  done <<EOF
$(pyq lock-matt "$LOCK")
EOF
  if [ -n "$gepinnt" ]; then
    echo "Pin lösen:$gepinnt"
    # shellcheck disable=SC2086
    npx_install "$MATT_REPO" $gepinnt
    [ -z "$FEHLER" ] || fehler="Pin lösen: $FEHLER"
  fi
  out="$(im_repo npx --yes skills@latest update -g -y --source "$MATT_REPO" </dev/null 2>&1)"; rc=$?
  printf '%s\n' "$out"
  [ "$rc" -eq 0 ] || fehler="${fehler:+$fehler; }skills update scheiterte (Exit $rc)"
  if command -v curl >/dev/null 2>&1 && json="$(curl -fsSL --max-time 20 "$PLUGIN_URL" 2>/dev/null)" \
     && liste="$(printf '%s' "$json" | pyq plugin-skills | tr '\n' ' ')" && [ -n "${liste// /}" ]; then
    merke="$liste"
  else
    liste="$MATT_SKILLS"
    fehler="${fehler:+$fehler; }plugin.json nicht erreichbar, Rückfall auf die feste Liste"
  fi
  for n in $liste; do [ -f "$AGENTS_DIR/$n/SKILL.md" ] || neu="$neu $n"; done
  if [ -n "$neu" ]; then
    echo "neu in Matts plugin.json:$neu"
    # shellcheck disable=SC2086
    npx_install "$MATT_REPO" $neu
    [ -z "$FEHLER" ] || fehler="${fehler:+$fehler; }neue Skills: $FEHLER"
  fi
  while IFS="$(printf '\t')" read -r name ref; do
    [ -n "$name" ] || continue
    case " $liste " in *" $name "*) ;; *) entfallen="$entfallen $name" ;; esac
  done <<EOF
$(pyq lock-matt "$LOCK")
EOF
  for n in $entfallen; do
    echo "Hinweis: $n steht nicht mehr in Matts plugin.json; nicht gelöscht (entfernen: npx skills@latest remove -g $n)"
  done
  if [ -z "$fehler" ]; then
    pyq stempel-schreiben "$STEMPEL" ok "" "$neu" "$entfallen" "$merke"
    echo "update fertig"; return 0
  fi
  pyq stempel-schreiben "$STEMPEL" fehler "$fehler" "$neu" "$entfallen" "$merke"
  echo "update mit Fehlern: $fehler"; return 1
}

if [ "$CMD" = "update" ]; then
  cmd_update
  exit $?
fi

# ---- Profil bestimmen --------------------------------------------------------------------
PROFIL=""; PROFIL_QUELLE=""
if [ -n "$PROFIL_ARG" ]; then
  PROFIL="$PROFIL_ARG"; PROFIL_QUELLE="--profil"
else
  cfg=""
  [ -f "$REPO_ROOT/.om/config.json" ] && cfg="$(pyq cfg-profil "$REPO_ROOT/.om/config.json")"
  case "$cfg" in
    team|kunde) PROFIL="$cfg"; PROFIL_QUELLE=".om/config.json" ;;
    ""|auto) ;;
    *) echo "Unbekanntes skillProfil in .om/config.json: $cfg (erlaubt: team, kunde, auto)" >&2; exit 2 ;;
  esac
  if [ -z "$PROFIL" ]; then
    if pyq lsremote "$OM_URL"; then
      PROFIL="team"; PROFIL_QUELLE="automatisch, Zugriff auf OM-Skill-Library"
    else
      PROFIL="kunde"; PROFIL_QUELLE="automatisch, kein Zugriff auf OM-Skill-Library"
    fi
  fi
fi
echo "Profil: $PROFIL ($PROFIL_QUELLE)"

PLUGINS="mattpocock-skills@mattpocock"
[ "$PROFIL" = "team" ] && PLUGINS="$PLUGINS om-core@om-skills"

# ---- Lauf --------------------------------------------------------------------------------
case "$PROGRAMM" in claude|alle)  bearbeite_claude ;; esac
case "$PROGRAMM" in agenten|alle) bearbeite_agenten ;; esac

if [ "$VORHANDEN" -eq 0 ]; then
  case "$PROGRAMM" in
    claude)  echo "Claude Code ist nicht installiert, nichts geprüft." ;;
    agenten) echo "Keines der Programme Codex, Antigravity, Pi, OpenCode ist installiert, nichts geprüft." ;;
    *)       echo "Weder Claude Code noch Codex, Antigravity, Pi oder OpenCode ist installiert, nichts geprüft." ;;
  esac
  exit 1
fi
[ "$VERLANGT_FEHLT" -eq 0 ] || exit 1
[ "$FEHLT" -eq 0 ]
