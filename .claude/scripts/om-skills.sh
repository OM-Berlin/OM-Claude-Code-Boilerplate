#!/usr/bin/env bash
# Prüft und installiert die Basis-Skills der OM-Vorlage für alle fünf Programme.
#
#   om-skills.sh <check|install|update> [--profil team|kunde] [--programm claude|agenten|alle]
#
# update frischt die Matt-Skills in ~/.agents/skills auf (cmd_update unten, Hook skills-auffrischen.sh);
# check warnt mit "veraltet" nach 14 Tagen ohne erfolgreiches update (kein Fehler).
#
# WHY: Die Vorlage verspricht Basis-Skills in jedem Programm, prüfte aber nie, ob sie
# ankommen. Dieses Skript meldet je Programm und Skill "da" oder "fehlt" und installiert
# auf Wunsch, was fehlt. Es gibt genau zwei Wege, damit kein Skill doppelt erscheint:
#   claude  : Claude Code bekommt die Skills als Plugins (mattpocock-skills@mattpocock, gepinnt,
#             und om-core@om-skills), deklariert in .claude/settings.json.
#   agenten : Codex, Antigravity, Pi und OpenCode lesen alle den gemeinsamen Ort ~/.agents/skills/.
#             Dort liegt genau eine Kopie je Skill, installiert über die skills-CLI
#             (npx skills@<SKILLS_CLI_VERSION> add ... -g), Update mit npx skills@... update -g.
#             Die CLI ist gepinnt (SKILLS_CLI), die Skills nicht: Ein Pin (ref in der Lock-Datei)
#             ließe update gepinnte Skills für immer stehen. MATT_PIN gilt nur für das Claude-Plugin.
#             Der alte Wert "codex" ist ein Alias für agenten.
#
# Profil (die erste Ausgabezeile nennt es und die Quelle):
#   1. --profil, 2. Feld skillProfil in .om/config.json (team|kunde; auto oder leer = automatisch),
#   3. automatisch: team, wenn git ls-remote auf OM-Berlin/OM-Skill-Library in 15 Sekunden
#      klappt, sonst kunde.
#   team : claude: Plugins mattpocock-skills und om-core. agenten: die 27 Matt-Skills und die
#          om-core-Skills aus OM_CORE_SKILLS in ~/.agents/skills/ (ein om-core-Skill gilt auch als
#          da, wenn das Projekt ihn unter .agents/skills/ mitbringt; das lesen alle vier Programme),
#          dazu die Projektkopien session-handoff und reflect unter .agents/skills/.
#   kunde: claude: Plugin mattpocock-skills und die Projektkopien session-handoff und reflect unter
#          .claude/skills/. agenten: die 27 Matt-Skills und dieselben Kopien unter .agents/skills/.
#          Fehlt eine Kopie, meldet check "fehlt"; install legt sie nicht an, sie gehört ins Repo.
#   Regel für session-handoff und reflect (beide Profile): Für Codex, Antigravity, Pi und OpenCode
#          zählt die Projektkopie unter .agents/skills/. Eine gleichnamige zweite echte Kopie (etwa
#          in ~/.agents/skills) meldet check als "doppelt", weil Pi und Codex dann zwei Skills mit
#          demselben Namen sehen; install legt die beiden nie global an.
#
# Ausgabe je Zeile: "<Programm>  <Skill>  <Zustand>" (zwei Leerzeichen). Zustand: da,
# da (Projektkopie), fehlt, fehlt (Quelle weicht ab: ...), fehlt (Quelle unbekannt: Plugin aktiv,
# Marketplace fehlt), fehlt (Pin nicht prüfbar), übersprungen (Programm fehlt), doppelt (...);
# bei install zusätzlich installiert oder fehlgeschlagen: <Grund>.
# "doppelt" heißt: dieselben Skills kommen für die Agenten noch über einen zweiten Weg
# (Codex-Plugin, Antigravity-Plugin oder eine zweite echte Kopie in ~/.agents/skills, .agents/skills,
# ~/.gemini/config/skills, ~/.pi/agent/skills, ~/.config/opencode/skills, .opencode/skills und, wenn
# OpenCode installiert ist, .claude/skills und ~/.claude/skills). Verglichen werden echte SKILL.md
# über ihren aufgelösten Pfad (realpath): Ein Symlink auf dieselbe Datei ist keine zweite Kopie.
# Die Zeile nennt den Befehl zum Entfernen der zweiten Kopie; das Skript löscht nie etwas.
# "Konflikt" (nur install und update) heißt: Das Ziel in ~/.agents/skills ist belegt (Ordner ohne
# SKILL.md, Symlink, Datei oder Skill fremder Herkunft laut Lock-Datei der skills-CLI). Die CLI
# würde es vor dem Kopieren löschen; deshalb wird es übersprungen und gemeldet.
# Exit: 0 nichts fehlt, nichts doppelt; 1 etwas fehlt, ist doppelt, im Konflikt oder scheiterte, kein Programm
# da, ein ausdrücklich verlangtes Programm fehlt, oder Python 3 fehlt; 2 falscher Aufruf. Mit
# --programm alle ist ein fehlendes Programm nur "übersprungen", solange das andere da ist.
# Netz nur bei install, update und bei der Profil-Automatik.
#
# Umgebung: OM_AGENTS_SKILLS_DIR ersetzt den Prüfort ~/.agents/skills (nur für Tests und check).
# Die skills-CLI schreibt immer nach <os.homedir() von Node>/.agents/skills. Vor jedem schreibenden
# Aufruf (install, update) ermittelt das Skript diesen Ort mit node und bricht ab, wenn er nicht
# der geprüfte Ort ist (Windows: USERPROFILE statt HOME; gesetztes OM_AGENTS_SKILLS_DIR).
# XDG_STATE_HOME: Ist es gesetzt, führt die CLI ihre Lock-Datei unter $XDG_STATE_HOME/skills/.
#
# CLI-Fakten Claude Code (am 12.12.2026 gegen claude 2.1.341 in Wegwerf-HOME belegt):
# - claude plugin list --json: Liste von Objekten mit id ("om-core@om-skills"), scope, enabled.
#   "da" heißt: ein Eintrag mit dieser id und enabled=true; scope user zählt immer, scope
#   project und local nur, wenn projectPath (realpath) dieses Projekt ist.
# - claude plugin marketplace list --json: Liste mit name, source, repo, und ref NUR wenn gepinnt.
# - claude plugin marketplace add "<owner/repo>#<ref>" --scope local setzt die Ref (list: Feld ref;
#   ohne Ref weicht er vom Soll ab). --scope local schreibt nach .claude/settings.local.json, nie
#   nach settings.json. Bekannte, aber abweichende Marketplaces fasst install nicht an.
# CLI-Fakten Agenten (am 15.12.2026 belegt: skills 1.11.0, codex-CLI 0.177.4, agy 1.5.31):
# - npx skills@<version> add <owner/repo> -g -a codex -a pi -y --skill a --skill b kopiert die genannten
#   Skills nach ~/.agents/skills/ und trägt commit in ~/.agents/.skill-lock.json ein. --skill geht
#   mehrfach. "<owner/repo>#<ref>" würde pinnen (ref im Lock); ein späteres add ohne #ref löst den Pin.
# - npx skills@<version> update -g -y --source mattpocock/skills prüft nur Skills dieser Quelle.
# Skill-Namen (aus Matts plugin.json, dem Stempel und der Lock-Datei) müssen zu ^[a-z0-9][a-z0-9-]*$
# passen; sonst bricht das Skript mit Fehler ab und gibt den Namen nicht aus.
# - OM-Berlin/OM-Skill-Library: die om-core-Skills liegen unter ops/<name>/SKILL.md; die skills-CLI
#   findet sie über den Namen (braucht Lesezugriff auf das private Repo).
# - codex plugin list --json: Objekt mit installed (Liste), pluginId "<plugin>@<marketplace>";
#   entfernen mit codex plugin remove <pluginId>.
# - agy plugin list --json: Liste mit name, enabled, skills; entfernen mit agy plugin uninstall <name>.
#
# Tests: bash .claude/hooks/tests/test-om-skills.sh
# bash 3.2 kompatibel (macOS).
set -uo pipefail
# Kein Globbing: Listen wie $MATT_SOLL werden an Leerzeichen geteilt, nie zu Dateinamen erweitert.
set -f

HERE="${BASH_SOURCE[0]%/*}"
[ "$HERE" = "${BASH_SOURCE[0]}" ] && HERE="."
REPO_ROOT="$(cd "$HERE/../.." && pwd)"

# Marketplaces (Konstanten). Pin für mattpocock gleich wie in .claude/settings.json.
MATT_NAME="mattpocock"; MATT_REPO="mattpocock/skills"; MATT_PIN="4ae2317ddb22b046e26455e4f9c9b3aaaf62212d"
OM_NAME="om-skills";    OM_REPO="OM-Berlin/OM-Skill-Library"
OM_URL="https://github.com/OM-Berlin/OM-Skill-Library.git"
KOPIEN="session-handoff reflect"
# Version der skills-CLI (npm-Paket skills), gepinnt am 15.12.2026 nach "npm view skills version".
# Anheben: neue Version prüfen, hier eintragen, Tests anpassen (test-om-skills.sh, SKILLS_CLI).
SKILLS_CLI="skills@1.11.0"

# Soll-Liste Matt: die "skills" aus .claude-plugin/plugin.json von mattpocock/skills, Stand
# mattpocock-skills 1.3.2 (Commit MATT_PIN). Nur Rückfall: update holt die aktuelle plugin.json und
# merkt sich die Liste im Stempel; check und install nehmen dann diese. Nie alle Ordner des Repos:
# Es enthält weitere (persönliche, veraltete) Skills, die nicht ins Plugin gehören.
MATT_SKILLS="ask-matt diagnosing-bugs grill-with-docs triage improve-codebase-architecture
setup-matt-pocock-skills tdd to-spec to-tickets wayfinder implement implement-spec prototype
research domain-modeling codebase-design code-review pr retro wizard grill-me grilling handoff
teach to-questionnaire wait-what writing-for-agents"

# om-core-Skills für die Agenten (Profil team), Auswahl aus om-core 1.7.0: om-okf, os-audit
# (CLAUDE.md verlangt wiki-Pflege und Quartals-Audit), om-judge, om-grill, fable-mode (Prozess-Skills).
# session-handoff und reflect kommen als Projektkopie (KOPIEN, Regel oben, decisions/log.md).
# Nicht dabei: daily-brief, hetzner-ssh, nocodb, opnform, uptime-kuma-api (persönliche Zugänge)
# und om-storm-research. Claude Code bekommt ohnehin das ganze Plugin om-core.
OM_CORE_SKILLS="om-okf os-audit om-judge om-grill fable-mode"

AGENTS_DIR="${OM_AGENTS_SKILLS_DIR:-$HOME/.agents/skills}"
AGENTS_BASIS="${AGENTS_DIR%/*}"
STEMPEL="$AGENTS_BASIS/.om-skills-update.json"   # Ergebnis und Zeitpunkt des letzten update
SPERRE="$AGENTS_BASIS/.om-skills-update.lock"     # Ordner: nur ein update zugleich (mkdir ist atomar)
SPERRE_MINUTEN=30                                 # ältere Sperre gilt als verwaist
LOCK="$AGENTS_BASIS/.skill-lock.json"             # Buchführung der skills-CLI (global.mjs in 1.11.0)
[ -n "${XDG_STATE_HOME:-}" ] && LOCK="$XDG_STATE_HOME/skills/.skill-lock.json"
TAB="$(printf '\t')"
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

# Python-Teil: .claude/scripts/om-skills.py (JSON lesen und schreiben, Namen prüfen).
PYFILE="$REPO_ROOT/.claude/scripts/om-skills.py"
[ -f "$PYFILE" ] || { echo "om-skills.py fehlt neben om-skills.sh, Prüfung nicht möglich"; exit 1; }

# Python unter nativem Windows schreibt CRLF; das \r fällt hier an der Grenze weg (pipefail
# reicht den Exitcode von Python durch).
# -I: nur die Standardbibliothek, nichts aus dem Arbeitsordner oder PYTHON*-Variablen. -I
# verwirft auch PYTHONUTF8 aus find_python; -X utf8 setzt UTF-8 deshalb ausdrücklich (Windows).
pyq() { $PY_CMD -I -X utf8 "$PYFILE" "$@" | tr -d '\r'; }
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
# name_ok <name>: 0, wenn der Name zu ^[a-z0-9][a-z0-9-]*$ passt (Zeichen ausgeschrieben, damit
# die Sprache des Systems die Bereiche nicht verschiebt).
name_ok() {
  case "$1" in
    "" | -* | *[!abcdefghijklmnopqrstuvwxyz0123456789-]*) return 1 ;;
  esac
  return 0
}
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
  txt="npx --yes $SKILLS_CLI add $q -g -a codex -a pi -y"
  for s in "$@"; do txt="$txt --skill $s"; done
  printf '%s' "$txt"
}

# physisch <pfad>: Pfad mit aufgelösten Symlinks; gibt es ihn noch nicht, der des nächsten
# vorhandenen Elternordners plus der Rest.
physisch() {
  local p="$1" rest="" basis
  while [ -n "$p" ] && [ "$p" != "/" ] && [ ! -d "$p" ]; do
    rest="/${p##*/}$rest"; p="${p%/*}"
  done
  [ -n "$p" ] || p="/"
  basis="$(cd "$p" 2>/dev/null && pwd -P)" || basis="$p"
  printf '%s%s' "${basis%/}" "$rest"
}

# cli_ort_pruefen: 0, wenn die skills-CLI dorthin schreibt, wo dieses Skript prüft. Die CLI nimmt
# os.homedir() von Node (unter Windows USERPROFILE, nicht das HOME von Git Bash); deshalb fragt das
# Skript node selbst. Setzt sonst FEHLER.
cli_ort_pruefen() {
  local nh soll ist
  command -v node >/dev/null 2>&1 || { FEHLER="node fehlt (Node.js installieren)"; return 1; }
  nh="$(node -e 'process.stdout.write(require("os").homedir())' 2>/dev/null | tr -d '\r')"
  [ -n "$nh" ] || { FEHLER="Speicherort der skills-CLI nicht ermittelbar (node, os.homedir), nichts installiert"; return 1; }
  if command -v cygpath >/dev/null 2>&1; then nh="$(cygpath -u "$nh" 2>/dev/null || printf '%s' "$nh")"; fi
  soll="$(physisch "$nh/.agents/skills")"; ist="$(physisch "$AGENTS_DIR")"
  case "$(uname -s 2>/dev/null)" in
    MINGW* | MSYS* | CYGWIN*) # Windows-Pfade ohne Groß- und Kleinschreibung
      soll="$(printf '%s' "$soll" | tr '[:upper:]' '[:lower:]')"; ist="$(printf '%s' "$ist" | tr '[:upper:]' '[:lower:]')" ;;
  esac
  [ "$soll" = "$ist" ] && return 0
  FEHLER="die skills-CLI schreibt nach $(kurz "$nh/.agents/skills"), geprüft wird $(kurz "$AGENTS_DIR"); nichts installiert (Windows: HOME und USERPROFILE angleichen)"
  return 1
}

# ziele_pruefen <quelle> <skills...>: setzt FREI (Namen, deren Ziel in ~/.agents/skills frei ist
# oder laut Lock-Datei aus <quelle> stammt) und KONFLIKTE (Zeilen name|grund). Siehe om-skills.py ziele.
ziele_pruefen() {
  local q="$1" out name art grund
  shift
  FREI=""; KONFLIKTE=""
  out="$(pyq ziele "$AGENTS_DIR" "$LOCK" "$q" "$@")" || return 1
  while IFS="$TAB" read -r name art grund; do
    [ -n "$name" ] || continue
    case "$art" in
      frei | eigen) FREI="$FREI $name" ;;
      *) KONFLIKTE="$KONFLIKTE$name|$grund
" ;;
    esac
  done <<EOF
$out
EOF
  return 0
}

# konflikt_grund <name>: Grund aus KONFLIKTE oder leer.
konflikt_grund() {
  local z
  while IFS= read -r z; do
    case "$z" in "$1|"*) printf '%s' "${z#*|}"; return 0 ;; esac
  done <<EOF
${KONFLIKTE:-}
EOF
}

# npx_install <quelle> <skills...>: ruft die skills-CLI nur für freie Ziele. Setzt FEHLER (leer
# bei Erfolg) und KONFLIKTE (übersprungene, belegte Ziele).
npx_install() {
  local q="$1" s out rc
  local -a befehl
  shift
  FEHLER=""; KONFLIKTE=""
  befehl=(npx --yes "$SKILLS_CLI" add "$q" -g -a codex -a pi -y)
  for s in "$@"; do
    name_ok "$s" || { FEHLER="unzulässiger Skill-Name, nichts installiert"; return; }
  done
  if ! command -v npx >/dev/null 2>&1; then FEHLER="npx fehlt (Node.js installieren)"; return; fi
  cli_ort_pruefen || return
  ziele_pruefen "$q" "$@" || { FEHLER="Installationsziele nicht prüfbar, nichts installiert"; return; }
  for s in $FREI; do befehl+=(--skill "$s"); done
  [ -n "${FREI// /}" ] || return 0
  out="$(im_repo "${befehl[@]}" </dev/null 2>&1)"; rc=$?
  [ "$rc" -eq 0 ] || FEHLER="skills-CLI scheiterte (Exit $rc)"
}

# konflikt_zeile <name> <grund>: meldet ein belegtes Ziel (zählt als Fehler).
konflikt_zeile() {
  zeile "Agenten" "$1" "Konflikt: $(kurz "$AGENTS_DIR/$1") ist belegt ($2), nicht überschrieben; bitte selbst prüfen"
  FEHLT=$((FEHLT + 1))
}

# agenten_installieren <om|matt> <fehlende...>: installiert und meldet je Skill.
agenten_installieren() {
  local art="$1" quelle befehl n k
  shift
  [ $# -gt 0 ] || return 0
  quelle="$OM_REPO"; [ "$art" = "matt" ] && quelle="$MATT_REPO"
  befehl="$(npx_befehl "$quelle" "$@")"
  npx_install "$quelle" "$@"
  for n in "$@"; do
    skill_ort "$n" "$art"
    k="$(konflikt_grund "$n")"
    if [ -n "$k" ]; then konflikt_zeile "$n" "$k"
    elif [ -n "$ORT" ]; then zeile "Agenten" "$n" "installiert"
    else
      [ -n "$FEHLER" ] || FEHLER="nach der Installation nicht in $(kurz "$AGENTS_DIR")"
      zeile "Agenten" "$n" "fehlgeschlagen: $FEHLER"; FEHLT=$((FEHLT + 1))
    fi
  done
  # Gab es Fehler, den Befehl zum Nachmachen nennen (om-core braucht Zugriff auf das private Repo).
  for n in "$@"; do
    skill_ort "$n" "$art"
    [ -n "$ORT" ] && continue
    [ -n "$(konflikt_grund "$n")" ] && continue
    if [ "$art" = "om" ]; then echo "Hinweis: om-core braucht Lesezugriff auf $OM_REPO. Von Hand: $befehl"
    else echo "Hinweis: von Hand: $befehl"; fi
    break
  done
}

# doppelt_pruefen <k:name|s:name...>: meldet zweite Wege zu denselben Skills. Zählt jeden Fund als
# Fehler. k: die Projektkopie zählt (session-handoff, reflect), s: die Kopie in ~/.agents/skills.
doppelt_pruefen() {
  local id ort n out weg hinweis oc=0
  if command -v codex >/dev/null 2>&1; then
    if out="$(codex plugin list --json 2>/dev/null)" && out="$(printf '%s' "$out" | pyq doppelt-codex mattpocock-skills@mattpocock om-core@om-skills)"; then      while IFS= read -r id; do
        [ -n "$id" ] || continue
        zeile "Agenten" "$id (Codex-Plugin)" "doppelt (zusätzlich zu $(kurz "$AGENTS_DIR"), entfernen: codex plugin remove $id)"
        FEHLT=$((FEHLT + 1))
      done <<EOF
$out
EOF
    else
      echo "Hinweis: codex plugin list --json nicht lesbar, Codex-Plugins nicht auf Doppelungen geprüft"
    fi
  fi
  if command -v agy >/dev/null 2>&1; then
    if out="$(agy plugin list --json 2>/dev/null)" && out="$(printf '%s' "$out" | pyq doppelt-agy mattpocock-skills om-core)"; then
      while IFS= read -r id; do
        [ -n "$id" ] || continue
        zeile "Agenten" "$id (Antigravity-Plugin)" "doppelt (zusätzlich zu $(kurz "$AGENTS_DIR"), entfernen: agy plugin uninstall $id)"
        FEHLT=$((FEHLT + 1))
      done <<EOF
$out
EOF
    else
      echo "Hinweis: agy plugin list --json nicht lesbar, Antigravity-Plugins nicht auf Doppelungen geprüft"
    fi
  fi
  # Zweite echte Kopien an allen Orten, die eines der vier Programme liest (om-skills.py kopien).
  command -v opencode >/dev/null 2>&1 && oc=1
  if ! out="$(pyq kopien "$AGENTS_DIR" "$REPO_ROOT" "$HOME" "$LOCK" "$oc" "$SKILLS_CLI" "$@")"; then
    echo "Hinweis: Skill-Ordner nicht auf Doppelungen prüfbar"; return
  fi
  while IFS="$TAB" read -r n ort weg hinweis; do
    [ -n "$n" ] || continue
    zeile "Agenten" "$n" "doppelt (Kopie in $ort, ${hinweis:+$hinweis, }entfernen: $weg)"
    FEHLT=$((FEHLT + 1))
  done <<EOF
$out
EOF
}

# Stempel einmal lesen: STEMPEL_ALTER (Tage seit dem letzten erfolgreichen update oder "nie") und
# MATT_SOLL (die Liste aus Matts plugin.json, die das letzte update gemerkt hat; sonst die Konstante).
# Ein unzulässiger Name im Stempel bricht ab (Exit 1), ohne ihn auszugeben.
stempel_lesen() {
  local out n
  if ! out="$(pyq stempel-lesen "$STEMPEL" 2>/dev/null)"; then
    echo "Fehler: $(kurz "$STEMPEL") enthält einen unzulässigen Skill-Namen (erlaubt: a-z, 0-9, Bindestrich). Datei löschen und neu auffrischen: bash .claude/scripts/om-skills.sh update"
    exit 1
  fi
  STEMPEL_ALTER="$(printf '%s\n' "$out" | sed -n 1p)"
  MATT_SOLL="$(printf '%s\n' "$out" | sed 1d | tr '\n' ' ')"
  for n in $MATT_SOLL; do
    name_ok "$n" || { echo "Fehler: $(kurz "$STEMPEL") enthält einen unzulässigen Skill-Namen."; exit 1; }
  done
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
  soll=""
  for n in $MATT_SOLL; do soll="$soll s:$n"; done
  if [ "$PROFIL" = "team" ]; then for n in $OM_CORE_SKILLS; do soll="$soll s:$n"; done; fi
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
  # Projektkopien session-handoff und reflect: in beiden Profilen (Regel im Kopf).
  for k in $KOPIEN; do
    soll="$soll k:$k"
    if [ -f "$REPO_ROOT/.agents/skills/$k/SKILL.md" ]; then zeile "Agenten" "$k (Projektkopie)" "da"
    else zeile "Agenten" "$k (Projektkopie)" "fehlt"; FEHLT=$((FEHLT + 1)); fi
  done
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
# 2. npx skills@<version> update -g --source mattpocock/skills (nur Matts Skills).
# 3. Matts aktuelle plugin.json holen: neue Namen nachinstallieren, entfallene nur melden. Passt ein
#    Name nicht zu ^[a-z0-9][a-z0-9-]*$, wird nichts nachinstalliert, und das update zählt als Fehler.
#    Ohne Netz gilt die Konstante MATT_SKILLS als Rückfall, das update zählt dann als Fehler.
# Sperre: Ordner ~/.agents/.om-skills-update.lock (mkdir ist atomar) mit der Prozessnummer des
# Besitzers in pid. Läuft schon ein update (Prozess lebt), endet dieses mit Exit 0 ohne Wirkung.
# Ersetzt wird eine Sperre nur, wenn ihr Prozess nicht mehr lebt, wenn sie ohne pid älter als 30
# Minuten ist oder (Prozessnummer neu vergeben) älter als 24 Stunden. Am Ende entfernt jeder Lauf
# nur seine eigene Sperre. Lässt sich die Sperre nicht anlegen (keine Schreibrechte): Exit 1.
# 4. Jeden Skill der Liste nachprüfen: Fehlt danach eine SKILL.md, zählt das update als Fehler
#    (die CLI überspringt nicht gefundene Skills, ohne immer mit Fehler zu enden).
# Vor jedem Aufruf der CLI: Speicherort wie bei install prüfen (cli_ort_pruefen) und belegte Ziele
#    nicht anfassen (Konflikt, zählt als Fehler).
# 5. Ergebnis und Zeitpunkt in den Stempel schreiben; scheitert das Schreiben, Exit 1.
#    Exit 0 Erfolg, 1 Fehler.
# sperre_holen: Rückgabe 0: Sperre geholt, 1: ein anderes update läuft, 2: Sperre nicht anlegbar.
sperre_holen() {
  local pid
  mkdir -p "$AGENTS_BASIS" 2>/dev/null
  if mkdir "$SPERRE" 2>/dev/null; then printf '%s\n' "$$" >"$SPERRE/pid" 2>/dev/null; return 0; fi
  [ -d "$SPERRE" ] || return 2
  pid="$(cat "$SPERRE/pid" 2>/dev/null)"
  case "$pid" in *[!0-9]*) pid="" ;; esac
  if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
    [ -n "$(find "$SPERRE" -maxdepth 0 -mmin +1440 2>/dev/null)" ] || return 1
    echo "Hinweis: Sperre älter als 24 Stunden entfernt"
  elif [ -n "$pid" ]; then
    echo "Hinweis: Sperre eines beendeten update (Prozess $pid) entfernt"
  elif [ -n "$(find "$SPERRE" -maxdepth 0 -mmin +"$SPERRE_MINUTEN" 2>/dev/null)" ]; then
    echo "Hinweis: verwaiste Sperre (älter als $SPERRE_MINUTEN Minuten) entfernt"
  else
    return 1
  fi
  rm -rf "$SPERRE" 2>/dev/null
  mkdir "$SPERRE" 2>/dev/null || return 1
  printf '%s\n' "$$" >"$SPERRE/pid" 2>/dev/null
  return 0
}

# stempel <ergebnis> <meldung> <neu> <entfallen> <liste>: schreibt den Stempel; 1, wenn das scheitert.
stempel() {
  pyq stempel-schreiben "$STEMPEL" "$@" >/dev/null 2>&1 && return 0
  echo "Fehler: Stempel $(kurz "$STEMPEL") ließ sich nicht schreiben"
  return 1
}

cmd_update() {
  local fehler="" n name ref gepinnt="" liste="" neu="" entfallen="" merke="" out rc json prc
  local konflikt="" fehlen="" neu_da="" k
  sperre_holen; rc=$?
  if [ "$rc" -eq 1 ]; then
    echo "update läuft schon (Sperre $(kurz "$SPERRE")), nichts zu tun"
    return 0
  elif [ "$rc" -ne 0 ]; then
    echo "Fehler: Sperre $(kurz "$SPERRE") lässt sich nicht anlegen (Schreibrechte?), nichts aufgefrischt"
    return 1
  fi
  trap '[ "$(cat "$SPERRE/pid" 2>/dev/null)" = "$$" ] && rm -rf "$SPERRE"' EXIT
  trap 'exit 1' HUP INT TERM
  echo "update der Matt-Skills in $(kurz "$AGENTS_DIR"), $(date '+%Y-%m-%d %H:%M')"
  if ! command -v npx >/dev/null 2>&1; then
    stempel fehler "npx fehlt" "" "" ""
    echo "npx fehlt (Node.js installieren), nichts aufgefrischt"; return 1
  fi
  FEHLER=""
  if ! cli_ort_pruefen; then
    stempel fehler "$FEHLER" "" "" ""
    echo "Abbruch: $FEHLER"; return 1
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
    konflikt="$konflikt$KONFLIKTE"
  fi
  out="$(im_repo npx --yes "$SKILLS_CLI" update -g -y --source "$MATT_REPO" </dev/null 2>&1)"; rc=$?
  printf '%s\n' "$out"
  [ "$rc" -eq 0 ] || fehler="${fehler:+$fehler; }skills update scheiterte (Exit $rc)"
  prc=1
  if command -v curl >/dev/null 2>&1 && json="$(curl -fsSL --max-time 20 "$PLUGIN_URL" 2>/dev/null)"; then
    liste="$(printf '%s' "$json" | pyq plugin-skills 2>/dev/null | tr '\n' ' ')"; prc=$?
  fi
  if [ "$prc" -eq 0 ] && [ -n "${liste// /}" ]; then
    merke="$liste"
  elif [ "$prc" -eq 4 ]; then
    liste="$MATT_SKILLS"
    fehler="${fehler:+$fehler; }plugin.json enthält einen unzulässigen Skill-Namen, nichts nachinstalliert"
  else
    liste="$MATT_SKILLS"
    fehler="${fehler:+$fehler; }plugin.json nicht erreichbar, Rückfall auf die feste Liste"
  fi
  if [ "$prc" -ne 4 ]; then
    for n in $liste; do
      name_ok "$n" || continue
      [ -f "$AGENTS_DIR/$n/SKILL.md" ] || neu="$neu $n"
    done
  fi
  if [ -n "$neu" ]; then
    echo "neu in Matts plugin.json:$neu"
    # shellcheck disable=SC2086
    npx_install "$MATT_REPO" $neu
    [ -z "$FEHLER" ] || fehler="${fehler:+$fehler; }neue Skills: $FEHLER"
    konflikt="$konflikt$KONFLIKTE"
    for n in $neu; do [ -f "$AGENTS_DIR/$n/SKILL.md" ] && neu_da="$neu_da $n"; done
  fi
  # Belegte Ziele: gemeldet, nicht angefasst, zählen als Fehler.
  while IFS= read -r k; do
    [ -n "$k" ] || continue
    echo "Konflikt: $(kurz "$AGENTS_DIR/${k%%|*}") ist belegt (${k#*|}), nicht überschrieben; bitte selbst prüfen"
    fehler="${fehler:+$fehler; }Konflikt bei ${k%%|*}"
  done <<EOF
$konflikt
EOF
  # Nachprüfung: Jeder Skill der Liste muss danach mit SKILL.md da sein.
  if [ "$prc" -ne 4 ]; then
    for n in $liste; do
      name_ok "$n" || continue
      [ -f "$AGENTS_DIR/$n/SKILL.md" ] || fehlen="$fehlen $n"
    done
  fi
  [ -z "$fehlen" ] || fehler="${fehler:+$fehler; }nach dem update fehlen:$fehlen"
  while IFS="$(printf '\t')" read -r name ref; do
    [ -n "$name" ] || continue
    case " $liste " in *" $name "*) ;; *) entfallen="$entfallen $name" ;; esac
  done <<EOF
$(pyq lock-matt "$LOCK")
EOF
  for n in $entfallen; do
    echo "Hinweis: $n steht nicht mehr in Matts plugin.json; nicht gelöscht (entfernen: npx $SKILLS_CLI remove -g $n)"
  done
  if [ -z "$fehler" ]; then
    stempel ok "" "$neu_da" "$entfallen" "$merke" || return 1
    echo "update fertig"; return 0
  fi
  stempel fehler "$fehler" "$neu_da" "$entfallen" "$merke"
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
