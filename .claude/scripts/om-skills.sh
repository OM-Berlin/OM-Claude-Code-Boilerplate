#!/usr/bin/env bash
# Prüft und installiert die Basis-Skills der OM-Vorlage für Claude Code und Codex.
#
#   om-skills.sh <check|install> [--profil team|kunde] [--programm claude|codex|alle]
#
# WHY: Die Vorlage verspricht Basis-Skills in beiden Programmen, prüfte aber nie, ob sie
# ankommen. Dieses Skript meldet je Programm und Skill "da" oder "fehlt" und installiert
# auf Wunsch, was fehlt. Beide Programme lesen dieselben Marketplaces (Codex versteht
# Claude-Marketplaces direkt), deshalb gibt es keine Kopien, sondern Plugins.
#
# Profil (die erste Ausgabezeile nennt es und die Quelle):
#   1. --profil, 2. Feld skillProfil in .om/config.json (team|kunde; auto oder leer = automatisch),
#   3. automatisch: team, wenn `git ls-remote` auf OM-Berlin/OM-Skill-Library in 15 Sekunden
#      klappt, sonst kunde.
#   team : Plugins mattpocock-skills@mattpocock und om-core@om-skills, in Claude Code und Codex.
#   kunde: Plugin mattpocock-skills@mattpocock, dazu die Projektkopien session-handoff und
#          reflect (.claude/skills/<name>/SKILL.md bzw. .agents/skills/<name>/SKILL.md).
#          Fehlt eine Kopie, meldet check "fehlt"; install legt sie nicht an, sie gehört ins Repo.
#
# Ausgabe je Zeile: "<Programm>  <Skill>  <Zustand>" (zwei Leerzeichen). Zustand: da, fehlt,
# fehlt (Quelle weicht ab: ...), fehlt (Quelle unbekannt: Plugin aktiv, Marketplace fehlt),
# fehlt (Pin nicht prüfbar), übersprungen (Programm fehlt);
# bei install zusätzlich installiert oder fehlgeschlagen: <erste Fehlerzeile>.
# Exit: 0 nichts fehlt; 1 etwas fehlt oder scheiterte, kein Programm da, ein ausdrücklich
# verlangtes Programm fehlt, oder Python 3 fehlt; 2 falscher Aufruf. Mit --programm alle ist
# ein fehlendes Programm nur "übersprungen", solange das andere da ist.
# Netz nur bei install und bei der Profil-Automatik.
#
# CLI-Fakten (am 12.12.2026 gegen claude 2.1.341 und codex-CLI in Wegwerf-HOME/CODEX_HOME belegt):
# - claude plugin list --json: Liste von Objekten mit id ("om-core@om-skills"), scope, enabled.
#   "da" heißt: ein Eintrag mit dieser id und enabled=true; scope user zählt immer, scope
#   project und local nur, wenn projectPath (realpath) dieses Projekt ist.
# - claude plugin marketplace list --json: Liste mit name, source, repo, und ref NUR wenn gepinnt.
# - claude plugin marketplace add "<owner/repo>#<ref>" --scope local setzt die Ref (kein --ref-Schalter);
#   list zeigt sie danach als Feld ref. Damit ist der Pin prüfbar. Ohne Ref im Eintrag gilt er
#   als ungepinnt und weicht vom Soll ab. .claude/settings.json wird nie angefasst
#   (--scope local schreibt nach .claude/settings.local.json).
# - codex plugin list --json: Objekt mit installed (Liste). pluginId hat die Form
#   "<plugin>@<marketplace>", also "mattpocock-skills@mattpocock"; dazu installed und enabled.
# - codex plugin marketplace add <owner/repo> [--ref <ref>]; codex plugin add <plugin>@<marketplace>.
# - codex plugin marketplace list --json liefert Name und Quelle (marketplaceSource.source), aber
#   KEINE Ref. Die Ref steht in $CODEX_HOME/config.toml (Standard ~/.codex) im Abschnitt
#   [marketplaces.<name>] als ref = "...". Check liest sie von dort; fehlt Datei oder Abschnitt,
#   lautet der Zustand "fehlt (Pin nicht prüfbar)" und der Exit ist 1.
# Bekannte, aber abweichende Marketplaces fasst install nicht an (kein Entfernen fremder Einträge).
#
# Tests: bash .claude/hooks/tests/test-om-skills.sh
# bash 3.2 kompatibel (macOS).
set -uo pipefail

HERE="${BASH_SOURCE[0]%/*}"
[ "$HERE" = "${BASH_SOURCE[0]}" ] && HERE="."
REPO_ROOT="$(cd "$HERE/../.." && pwd)"

# Marketplaces (Konstanten). Pin für mattpocock gleich wie in .claude/settings.json.
MATT_NAME="mattpocock"; MATT_REPO="mattpocock/skills"; MATT_PIN="4ae2317ddb22b046e26455e4f9c9b3aaaf62212d"
OM_NAME="om-skills";    OM_REPO="OM-Berlin/OM-Skill-Library"; OM_PIN=""
OM_URL="https://github.com/OM-Berlin/OM-Skill-Library.git"
KOPIEN="session-handoff reflect"

usage() {
  echo "Aufruf: om-skills.sh <check|install> [--profil team|kunde] [--programm claude|codex|alle]" >&2
}

# ---- Aufruf lesen ------------------------------------------------------------------------
CMD=""; PROFIL_ARG=""; PROGRAMM="alle"
[ $# -ge 1 ] || { usage; exit 2; }
case "$1" in
  check|install) CMD="$1"; shift ;;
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
case "$PROGRAMM" in claude|codex|alle) ;; *) echo "Unbekanntes Programm: $PROGRAMM (erlaubt: claude, codex, alle)" >&2; exit 2 ;; esac

# ---- Python (nur für JSON) ---------------------------------------------------------------
# shellcheck source=../hooks/find-python.sh
. "$REPO_ROOT/.claude/hooks/find-python.sh"
find_python || { echo "Python 3 fehlt, Prüfung nicht möglich"; exit 1; }

PYSRC=""
read -r -d '' PYSRC <<'PY'
import json, os, re, subprocess, sys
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
elif mode == "plugin-codex":
    d = laden()
    items = d.get("installed") if isinstance(d, dict) else None
    if not isinstance(items, list):
        sys.exit(3)
    for e in items:
        if (isinstance(e, dict) and e.get("pluginId") == sys.argv[2]
                and e.get("installed") and e.get("enabled")):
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
elif mode == "mkt-codex":
    d = laden()
    items = d.get("marketplaces") if isinstance(d, dict) else None
    if not isinstance(items, list):
        sys.exit(3)
    for e in items:
        if isinstance(e, dict) and e.get("name") == sys.argv[2]:
            quelle = (e.get("marketplaceSource") or {}).get("source") or ""
            print("bekannt\t%s\t" % norm(quelle))
            sys.exit(0)
    print("unbekannt")
elif mode == "toml-ref":
    try:
        with open(sys.argv[2], encoding="utf-8") as f:
            zeilen = f.read().splitlines()
    except Exception:
        sys.exit(3)
    kopf = re.compile(r'^\[marketplaces\.("?)%s\1\]\s*$' % re.escape(sys.argv[3]))
    drin = False
    gefunden = False
    for z in zeilen:
        if kopf.match(z.strip()):
            drin = True
            gefunden = True
            continue
        if drin and z.strip().startswith("["):
            break
        if drin:
            m = re.match(r'^\s*ref\s*=\s*"([^"]*)"', z)
            if m:
                print(m.group(1))
                sys.exit(0)
    sys.exit(0 if gefunden else 4)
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
vergessen() { CL_PL_OK=""; CL_MK_OK=""; CX_PL_OK=""; CX_MK_OK=""; }
vergessen

# plugin_da <claude|codex> <id>: 0 da, 1 nicht aktiv, 3 Abfrage kaputt
plugin_da() {
  case "$1" in
    claude) lade CL_PL im_repo claude plugin list --json || return 3
            printf '%s' "$CL_PL" | pyq plugin-claude "$2" "$REPO_ROOT" ;;
    codex)  lade CX_PL im_repo codex plugin list --json || return 3
            printf '%s' "$CX_PL" | pyq plugin-codex "$2" ;;
  esac
}

# mk_pruefen <claude|codex> <name>: setzt MK_STATE (ok|unbekannt|fehlt|abweichend|pin) und MK_TEXT.
# unbekannt: Liste nicht lesbar, keine Aussage. fehlt: Liste gelesen, Marketplace nicht drin;
# dann zählt auch ein aktives Plugin nicht als "da" (Quelle unbekannt), install legt ihn an.
mk_pruefen() {
  local prog="$1" name="$2" repo pin out rc ist ref cfg
  MK_STATE="ok"; MK_TEXT=""
  repo="$(mk_repo "$name")"; pin="$(mk_pin "$name")"
  case "$prog" in
    claude) lade CL_MK im_repo claude plugin marketplace list --json && out="$(printf '%s' "$CL_MK" | pyq mkt-claude "$name")"; rc=$? ;;
    codex)  lade CX_MK im_repo codex plugin marketplace list --json && out="$(printf '%s' "$CX_MK" | pyq mkt-codex "$name")"; rc=$? ;;
  esac
  if [ -z "${out:-}" ] || [ "$rc" -ne 0 ]; then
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
  if [ "$prog" = "codex" ]; then
    cfg="${CODEX_HOME:-$HOME/.codex}/config.toml"
    ref="$(pyq toml-ref "$cfg" "$name")"; rc=$?
    if [ "$rc" -ne 0 ]; then MK_STATE="pin"; MK_TEXT="Pin nicht prüfbar"; return 0; fi
  fi
  if [ -z "$ref" ]; then
    MK_STATE="abweichend"; MK_TEXT="Quelle weicht ab: $ist, ohne Ref"
  elif [ "$ref" != "$pin" ]; then
    MK_STATE="abweichend"; MK_TEXT="Quelle weicht ab: $ist, Ref $ref"
  fi
  return 0
}

# zustand <prog> <id>: setzt ZUSTAND ("da" oder "fehlt ...") und ZUSTAND_DA (1/0)
zustand() {
  local prog="$1" id="$2" rc
  mk_pruefen "$prog" "${id#*@}"
  plugin_da "$prog" "$id"; rc=$?
  ZUSTAND_DA=0
  if [ "$rc" -eq 3 ]; then ZUSTAND="fehlt (Abfrage fehlgeschlagen)"
  elif [ "$MK_STATE" = "abweichend" ] || [ "$MK_STATE" = "pin" ]; then ZUSTAND="fehlt ($MK_TEXT)"
  elif [ "$MK_STATE" = "fehlt" ] && [ "$rc" -eq 0 ]; then ZUSTAND="fehlt ($MK_TEXT)"
  elif [ "$rc" -eq 0 ]; then ZUSTAND="da"; ZUSTAND_DA=1
  else ZUSTAND="fehlt"
  fi
}

# vorbereiten <prog> <id>: legt den Marketplace an, wenn er fehlt. Setzt FEHLER (leer bei Erfolg).
# Ein bekannter, aber abweichender Marketplace wird nicht angefasst (kein Entfernen fremder Einträge).
vorbereiten() {
  local prog="$1" id="$2" name repo pin out
  name="${id#*@}"; repo="$(mk_repo "$name")"; pin="$(mk_pin "$name")"
  FEHLER=""
  case "$MK_STATE" in
    abweichend) FEHLER="Marketplace $name weicht ab (${MK_TEXT#Quelle weicht ab: }), bitte von Hand bereinigen" ;;
    pin)        FEHLER="Pin von Marketplace $name nicht prüfbar" ;;
    unbekannt|fehlt)
      if [ "$prog" = "claude" ]; then
        if [ -n "$pin" ]; then out="$(im_repo claude plugin marketplace add "$repo#$pin" --scope local 2>&1)"
        else out="$(im_repo claude plugin marketplace add "$repo" --scope local 2>&1)"; fi
      else
        if [ -n "$pin" ]; then out="$(im_repo codex plugin marketplace add "$repo" --ref "$pin" 2>&1)"
        else out="$(im_repo codex plugin marketplace add "$repo" 2>&1)"; fi
      fi
      if [ $? -ne 0 ]; then
        FEHLER="$(erste_zeile "$out")"
        [ -n "$FEHLER" ] || FEHLER="Marketplace $name konnte nicht angelegt werden"
      fi
      vergessen ;;
  esac
}

# installiere <prog> <id>: installiert das Plugin und prüft danach. Setzt FEHLER (leer bei Erfolg).
installiere() {
  local prog="$1" id="$2" out
  FEHLER=""
  if [ "$prog" = "claude" ]; then out="$(im_repo claude plugin install "$id" --scope local 2>&1)"
  else out="$(im_repo codex plugin add "$id" 2>&1)"; fi
  [ $? -eq 0 ] || { FEHLER="$(erste_zeile "$out")"; [ -n "$FEHLER" ] || FEHLER="Installation von $id scheiterte"; return; }
  vergessen
  zustand "$prog" "$id"
  [ "$ZUSTAND_DA" -eq 1 ] || FEHLER="nach der Installation nicht aktiv"
}

# ---- Lauf --------------------------------------------------------------------------------
FEHLT=0; VORHANDEN=0; VERLANGT_FEHLT=0

bearbeite() { # <claude|codex> <Anzeigename>
  local prog="$1" anzeige="$2" id k pfad
  if ! command -v "$prog" >/dev/null 2>&1; then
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
      zustand "$prog" "$id"
      [ "$ZUSTAND_DA" -eq 1 ] && continue
      NEU="$NEU$id "
      vorbereiten "$prog" "$id"
      [ -z "$FEHLER" ] || VORFEHLER="$VORFEHLER$id|$FEHLER
"
    done
  fi
  for id in $PLUGINS; do
    zustand "$prog" "$id"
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
      [ -n "$FEHLER" ] || installiere "$prog" "$id"
      if [ -z "$FEHLER" ]; then zeile "$anzeige" "$id" "installiert"
      else zeile "$anzeige" "$id" "fehlgeschlagen: $FEHLER"; FEHLT=$((FEHLT + 1)); fi
    else
      zeile "$anzeige" "$id" "$ZUSTAND"; FEHLT=$((FEHLT + 1))
    fi
  done
  if [ "$PROFIL" = "kunde" ]; then
    for k in $KOPIEN; do
      if [ "$prog" = "claude" ]; then pfad="$REPO_ROOT/.claude/skills/$k/SKILL.md"
      else pfad="$REPO_ROOT/.agents/skills/$k/SKILL.md"; fi
      if [ -f "$pfad" ]; then zeile "$anzeige" "$k (Projektkopie)" "da"
      else zeile "$anzeige" "$k (Projektkopie)" "fehlt"; FEHLT=$((FEHLT + 1)); fi
    done
  fi
}

case "$PROGRAMM" in claude|alle) bearbeite claude "Claude Code" ;; esac
case "$PROGRAMM" in codex|alle)  bearbeite codex "Codex" ;; esac

if [ "$VORHANDEN" -eq 0 ]; then
  case "$PROGRAMM" in
    claude) echo "Claude Code ist nicht installiert, nichts geprüft." ;;
    codex)  echo "Codex ist nicht installiert, nichts geprüft." ;;
    *)      echo "Weder Claude Code noch Codex ist installiert, nichts geprüft." ;;
  esac
  exit 1
fi
[ "$VERLANGT_FEHLT" -eq 0 ] || exit 1
[ "$FEHLT" -eq 0 ]
