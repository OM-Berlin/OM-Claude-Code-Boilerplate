#!/usr/bin/env bash
# Übersetzer für Google Antigravity (.agents/hooks.json): Antigravity schickt seinen
# Hooks ein anderes JSON als Claude Code und erwartet eine JSON-Antwort statt eines
# Exitcodes. Dieses Skript übersetzt in beide Richtungen, damit dieselben Hooks wie
# bei Claude Code laufen. Eigene Regeln stehen hier keine.
#
#   bash antigravity-adapter.sh session-start   zeigt offene Handoffs (list-recent-handoffs.sh)
#   bash antigravity-adapter.sh pre-tool        sperrt gefährliche Befehle (block-dangerous-commands.sh)
#   bash antigravity-adapter.sh pre-edit        Log-Schutz für write_file und edit_file (protect-logs.sh)
#   bash antigravity-adapter.sh post-edit       Formatierer nach write_file und edit_file (format-after-edit.sh)
#
# Antigravity -> Claude Code (alte Namen bleiben als Rückfall; Feldnamen am 15.12.2026 im
# Programm agy 1.5.31 mit strings nachgesehen):
#   run_command        { CommandLine }          -> Bash { command }
#   send_command_input { Input }, manage_task { Input } -> Bash { command } (Eingabe in ein
#                      laufendes Terminal wirkt wie ein Befehl)
#   read_file          { Path }                 -> Read { file_path }
#   view_file          { AbsolutePath }         -> Read { file_path }      (alter Name)
#   grep_search        { SearchPath, Includes } -> Grep { path }, je Eintrag aus Includes
#                      Grep { glob } (alter Name; höchstens 20 Einträge, sonst Sperre)
#   edit_file    { Path, Target, Replacement } -> Edit { file_path, old_string, new_string }
#   write_file   { Path, Content }             -> Write { file_path, content }
#   write_to_file { TargetFile, CodeContent }  -> Write (alter Name; Append wie bei write_file)
#   replace_file_content, multi_replace_file_content
#                { TargetFile, ReplacementChunks: [{ TargetContent, ReplacementContent,
#                  AllowMultiple }] } -> MultiEdit { file_path, edits } (alte Namen)
#   write_file   mit Append=true auf eine Datei mit Inhalt -> Edit { old_string: alter Inhalt,
#                new_string: alter Inhalt + Content }. So gilt Anhängen an ein Tageslog als
#                Ergänzung, Überschreiben (Overwrite) als Write wie bei Claude Code.
# Exitcode 2 des Hooks wird zu {"decision":"deny","reason":"..."}, Exitcode 0 zu
# {"decision":"allow"} ("allow" heißt bei Antigravity: weiter zur normalen Rückfrage, keine
# Freigabe). Jeder andere Exitcode heißt, der Hook konnte nicht prüfen: dann ebenfalls deny.
# Antigravity lässt bei jedem Fehler eines Hooks durch (fail open). Deshalb endet dieses
# Skript bei pre-tool und pre-edit immer mit Exitcode 0 und einer Entscheidung.
#
# Log-Schutz: Der Inhalt (Content, Target) wird nur mit Python gelesen, nie mit sed. Fehlt
# Python, entscheidet protect-logs.sh ohne Python (sperrt, solange der Schalter logSchutz
# nicht "aus" ist). Lässt sich der Aufruf nicht lesen, sperrt der Adapter.
# Formatierer: Antwort immer {}; ein Fehler beim Formatieren hält Antigravity nie auf.
#
# Grenzen gegen Umgehung über die Zeit (Antigravity lässt bei Zeitüberschreitung durch):
# - pre-tool sperrt Aufrufe über 32 KB ohne Prüfung (Befehle, Pfade). Dateiinhalte bei
#   pre-edit sind davon ausgenommen; die liest Python in linearer Zeit.
# - Alle inneren Hooks eines Aufrufs teilen sich ein Zeitbudget (8 Sekunden ab Start des
#   Adapters, unter dem timeout aus .agents/hooks.json); grep_search mit vielen Includes
#   bekommt also nicht je Muster neue 8 Sekunden. Wird das Budget überschritten, beendet ein
#   Wächter den Hook, und der Adapter sperrt. OM_HOOK_ZEITLIMIT (1 bis 8 Sekunden) ersetzt
#   den Wert, nur für Tests.
# - Zwischendateien (Eingabe des inneren Hooks, bei Append samt altem Dateiinhalt) liegen in
#   einem privaten Ordner aus mktemp -d (nur für den eigenen Benutzer lesbar, umask 077) und
#   werden beim Ende des Adapters entfernt, auch nach einem Abbruch (trap).
# - pre-tool: Lässt sich bei run_command, read_file, view_file oder grep_search das nötige Feld
#   (CommandLine, Path, AbsolutePath, SearchPath oder Includes) nicht lesen, sperrt der Adapter.
#
# Projektwurzel bei pre-edit: je Dateiziel. Relative Pfade gelten ab cwd aus der Eingabe (sonst
# ab dem ersten Arbeitsordner); Wurzel ist der passende Eintrag aus workspacePaths (der
# längste, der das Ziel enthält), sonst die Git-Wurzel des Ziels, sonst cwd. So entscheidet
# die Reihenfolge der Arbeitsordner nie über die Sperre.
#
# Tests: bash .claude/hooks/tests/test-harness-hooks.sh
# bash, sed, tr und awk, für den Log-Schutz Python 3; bash 3.2 kompatibel (macOS).
set -uo pipefail
# Byteweise arbeiten: In einer UTF-8-Umgebung brechen tr und sed bei ungültigen Bytes ab.
export LC_ALL=C

START=$SECONDS
HOOKS="$(cd "$(dirname "$0")" && pwd)"
# Privater Ordner für Zwischendateien, erst beim ersten Bedarf angelegt; weg beim Ende.
TMPD=""
trap '[ -n "$TMPD" ] && rm -rf "$TMPD"' EXIT
trap 'exit 1' HUP INT TERM
payload="$(tr '\r\n' '  ')"
GRENZE=32768
ZEITLIMIT=8
case "${OM_HOOK_ZEITLIMIT:-}" in [1-8]) ZEITLIMIT="$OM_HOOK_ZEITLIMIT" ;; esac

# Roher String-Wert zu einem JSON-Schlüssel. Escapes bleiben stehen, damit der Wert
# unverändert in neues JSON passt.
raw_json() {
  printf '%s' "$payload" |
    sed -E -n 's/.*"'"$1"'"[[:space:]]*:[[:space:]]*"((\\.|[^"\\])*)".*/\1/p' | head -n 1
}

# JSON-Text zu Klartext, Ergebnis in DECODED. Aufgelöst werden die einfachen Escapes
# (Anführungszeichen, Backslash, Schrägstrich, n, t, r, b, f) und die Schreibweise
# mit Backslash, u und vier Hexziffern für ASCII-Zeichen (0001 bis 007F). Jede andere
# Schreibweise dieser Art lässt sich hier nicht sicher prüfen: Dann ist UNREADABLE=1,
# und der Aufruf wird abgelehnt. Sonst käme "git reset --hard" als U+0026-Kette
# unerkannt durch. Im Quelltext steht kein Backslash-u, damit nichts davon selbst
# als Escape gelesen wird: BS ist ein einzelner Backslash.
# Linear wie im Basis-Hook: Der Text wird einmal an jedem Backslash in Stücke geteilt (read
# mit IFS). Abschneiden je Backslash wäre in bash 3.2 quadratisch, und Tausende Backslashes
# trieben den Adapter über das Zeitlimit von Antigravity (dann lässt es durch). Jedes Stück
# hinter einem einleitenden Backslash beginnt mit dem Escape-Zeichen; ein leeres Stück heißt
# Backslash-Backslash, und das Stück danach ist gewöhnlicher Text.
BS='\'
DECODED=""
UNREADABLE=0
json_decode() {
  local p hex c first=1 esc=1 IFS
  local -a parts buf
  UNREADABLE=0
  buf=()
  IFS="$BS" read -r -a parts <<<"${1}x" # x: damit ein Backslash am Ende sein Stück behält
  for p in "${parts[@]}"; do
    if [ "$first" = 1 ]; then first=0; buf+=("$p"); continue; fi
    if [ "$esc" = 0 ]; then buf+=("$p"); esc=1; continue; fi
    case "$p" in
      "") buf+=("$BS"); esc=0 ;; # Backslash-Backslash
      n*) buf+=($'\n'"${p:1}") ;;
      [trbf]*) buf+=(" ${p:1}") ;;
      \"* | /*) buf+=("$p") ;;
      u[0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F]*)
        hex="${p:1:4}"
        case "$hex" in
          0000) UNREADABLE=1; c="" ;;
          00[0-7][0-9a-fA-F]) printf -v c "${BS}x${hex:2:2}" ;;
          *) UNREADABLE=1; c="" ;;
        esac
        buf+=("$c${p:5}") ;;
      u*) UNREADABLE=1; buf+=("${p:1}") ;;
      *) buf+=("$BS$p") ;; # unbekanntes Escape bleibt, wie es ist
    esac
  done
  IFS=""
  DECODED="${buf[*]}"
  DECODED="${DECODED%x}"
}

# Text als JSON-String (ohne die äußeren Anführungszeichen).
json_escape() {
  printf '%s' "$1" | tr '\t\r' '  ' | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' |
    awk 'NR > 1 { printf "\\n" } { printf "%s", $0 }'
}

# Projektordner: erster Eintrag aus workspacePaths, sonst Git-Wurzel, sonst aktueller Ordner.
root="$(printf '%s' "$payload" |
  sed -E -n 's/.*"workspacePaths"[[:space:]]*:[[:space:]]*\[[[:space:]]*"((\\.|[^"\\])*)".*/\1/p' |
  head -n 1 | sed -e 's/\\\\/\//g')"
if [ -z "$root" ] || [ ! -d "$root" ]; then
  root="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
fi

deny() {
  printf '{"decision":"deny","reason":"%s"}\n' "$(json_escape "$1")"
  exit 0
}

# hook_mit_zeitlimit <hook> <json> [<wurzel>]: startet .claude/hooks/<hook> mit dem JSON auf
# stdin und höchstens so lange, wie vom Budget (ZEITLIMIT Sekunden ab Start) übrig ist. Setzt RC (Exitcode), REASON (stderr) und ZEIT_UM (1, wenn der
# Wächter den Hook beenden musste). macOS hat kein GNU timeout: Der Wächter ist ein eigener
# Hintergrundprozess, der alle 0,2 Sekunden nachsieht und am Ende den Hook samt Kindern beendet.
# Alle Kanäle des Hooks und des Wächters gehen in Dateien, damit Antigravity nicht auf sie wartet.
hook_mit_zeitlimit() {
  local hook="$1" eingabe="$2" wurzel="${3:-$root}" tmp pid waechter rest um
  RC=1; REASON=""; ZEIT_UM=0
  rest=$((ZEITLIMIT - (SECONDS - START)))
  if [ "$rest" -lt 1 ]; then ZEIT_UM=1; return 0; fi
  # Ohne sleep, rm oder mktemp (sehr knapper PATH) kein Wächter: dann wie früher direkt, das
  # Zeitlimit aus .agents/hooks.json bleibt die Grenze.
  if ! command -v sleep >/dev/null 2>&1 || ! command -v rm >/dev/null 2>&1 || ! command -v mktemp >/dev/null 2>&1; then
    REASON="$(printf '%s' "$eingabe" | HOOK_AUSGABE= CLAUDE_PROJECT_DIR="$wurzel" bash "$HOOKS/$hook" 2>&1 >/dev/null)"
    RC=$?
    return 0
  fi
  um="$(umask)"; umask 077
  [ -n "$TMPD" ] || TMPD="$(mktemp -d "${TMPDIR:-/tmp}/om-agy.XXXXXX" 2>/dev/null)" || TMPD=""
  if [ -z "$TMPD" ] || [ ! -d "$TMPD" ]; then umask "$um"; TMPD=""; return 0; fi
  tmp="$TMPD/hook.$RANDOM$RANDOM"
  if ! { printf '%s' "$eingabe" >"$tmp.in" && : >"$tmp"; }; then umask "$um"; return 0; fi
  umask "$um"
  HOOK_AUSGABE= CLAUDE_PROJECT_DIR="$wurzel" bash "$HOOKS/$hook" <"$tmp.in" >/dev/null 2>>"$tmp" &
  pid=$!
  (
    i=0
    while [ "$i" -lt $((rest * 5)) ]; do
      kill -0 "$pid" 2>/dev/null || exit 0
      sleep 0.2
      i=$((i + 1))
    done
    : >"$tmp.zeit"
    pkill -KILL -P "$pid" 2>/dev/null
    kill -KILL "$pid" 2>/dev/null
  ) </dev/null >/dev/null 2>&1 &
  waechter=$!
  wait "$pid" 2>/dev/null
  RC=$?
  kill "$waechter" 2>/dev/null
  wait "$waechter" 2>/dev/null
  [ -f "$tmp.zeit" ] && ZEIT_UM=1
  REASON="$(<"$tmp")"
  rm -f "$tmp" "$tmp.in" "$tmp.zeit"
}

# pruefe <json>: block-dangerous-commands.sh mit Zeitlimit; sperrt, wenn der Hook sperrt oder
# nicht sauber endet. Kehrt nur zurück, wenn der Aufruf erlaubt ist.
pruefe() {
  hook_mit_zeitlimit block-dangerous-commands.sh "$1"
  if [ "$ZEIT_UM" = 1 ]; then
    deny "Gesperrt vom Adapter antigravity-adapter.sh: Der Hook block-dangerous-commands.sh brauchte länger als $ZEITLIMIT Sekunden, deshalb ist der Aufruf gesperrt."
  elif [ "$RC" -eq 2 ]; then
    deny "$REASON"
  elif [ "$RC" -ne 0 ]; then
    deny "Gesperrt vom Adapter antigravity-adapter.sh: Der Hook block-dangerous-commands.sh konnte den Aufruf nicht prüfen (Exitcode $RC)."
  fi
}

UNICODE_GRUND="Gesperrt vom Adapter antigravity-adapter.sh: Der Aufruf enthält eine Unicode-Schreibweise (Backslash, u und vier Ziffern), die sich nicht sicher prüfen lässt. Schreib den Befehl oder den Pfad mit normalen Zeichen."

# Übersetzt die Schreibwerkzeuge (write_file, edit_file und die alten Namen) in einen Aufruf
# wie bei Claude Code (JSON auf stdout).
# Erstes Argument: Projektordner. Jeder Fehler endet mit Exitcode 1, der Adapter sperrt dann.
UEBERSETZER='
import json, os, subprocess, sys
root = sys.argv[1]
d = json.loads(sys.stdin.buffer.read().decode("utf-8", "surrogateescape"))
call = d["toolCall"]
name, a = call["name"], call["args"]
if name in ("edit_file", "write_file"):
    path = a["Path"]
elif name in ("write_to_file", "replace_file_content", "multi_replace_file_content"):
    path = a["TargetFile"]
else:
    sys.exit(1)
if not isinstance(path, str) or not path or "\x00" in path:
    sys.exit(1)
# Projektwurzel je Dateiziel: passender Arbeitsordner (der längste), sonst Git-Wurzel, sonst cwd.
cwd = d.get("cwd")
basis = cwd if isinstance(cwd, str) and os.path.isdir(cwd) else root
voll = os.path.normpath(path if os.path.isabs(path) else os.path.join(basis, path))
def drin(w, p):
    w = w.rstrip("/\\") or w
    return os.path.normcase(p) == os.path.normcase(w) or os.path.normcase(p).startswith(os.path.normcase(w) + os.sep)
ws = [w for w in (d.get("workspacePaths") or []) if isinstance(w, str) and w and os.path.isdir(w)]
treffer = [w for w in ws if drin(os.path.normpath(os.path.abspath(w)), voll) or drin(os.path.realpath(w), os.path.realpath(voll))]
if treffer:
    wurzel = max(treffer, key=lambda w: len(os.path.realpath(w)))
else:
    wurzel, ordner = "", os.path.dirname(voll)
    while ordner and not os.path.isdir(ordner) and os.path.dirname(ordner) != ordner:
        ordner = os.path.dirname(ordner)
    try:
        wurzel = subprocess.run(["git", "rev-parse", "--show-toplevel"], cwd=ordner, stdout=subprocess.PIPE,
                                stderr=subprocess.DEVNULL, universal_newlines=True, timeout=5).stdout.strip()
    except (OSError, subprocess.SubprocessError):
        wurzel = ""
    wurzel = wurzel or basis
if "\n" in wurzel or "\r" in wurzel:
    sys.exit(1)
path = voll
if name == "edit_file":
    tool, ti = "Edit", {"file_path": path, "old_string": a["Target"], "new_string": a["Replacement"]}
elif name in ("write_file", "write_to_file"):
    inhalt = a["Content"] if name == "write_file" else a["CodeContent"]
    tool, ti = "Write", {"file_path": path, "content": inhalt}
    if a.get("Append") is True:
        if os.path.exists(voll):
            with open(voll, "rb") as f:
                alt = f.read().decode("utf-8", "surrogateescape")
            if alt:
                tool, ti = "Edit", {"file_path": path, "old_string": alt, "new_string": alt + inhalt}
else:
    # replace_file_content und multi_replace_file_content: Liste von Ersetzungen. Ältere
    # Fassungen schicken TargetContent und ReplacementContent direkt in args.
    chunks = a.get("ReplacementChunks")
    if chunks is None and "TargetContent" in a:
        chunks = [{"TargetContent": a["TargetContent"], "ReplacementContent": a.get("ReplacementContent")}]
    if isinstance(chunks, str):
        chunks = json.loads(chunks)
    if not isinstance(chunks, list) or not chunks:
        sys.exit(1)
    edits = []
    for c in chunks:
        if not isinstance(c, dict):
            sys.exit(1)
        alt, neu = c.get("TargetContent"), c.get("ReplacementContent")
        if not isinstance(alt, str) or not isinstance(neu, str):
            sys.exit(1)
        edits.append({"old_string": alt, "new_string": neu, "replace_all": c.get("AllowMultiple") is True})
    tool, ti = "MultiEdit", {"file_path": path, "edits": edits}
if not all(isinstance(v, (str, list)) for v in ti.values()):
    sys.exit(1)
sys.stdout.write(wurzel + "\n" + json.dumps({"tool_name": tool, "cwd": wurzel, "tool_input": ti}))
'

case "${1:-}" in
  session-start)
    text="$(HANDOFF_AGENT=antigravity CLAUDE_PROJECT_DIR="$root" bash "$HOOKS/list-recent-handoffs.sh" </dev/null 2>/dev/null)"
    if [ -z "$text" ]; then
      echo '{}'
    else
      printf '{"injectSteps":[{"systemMessage":{"systemMessage":"%s"}}]}\n' "$(json_escape "$text")"
    fi
    ;;
  pre-tool)
    if [ "${#payload}" -gt "$GRENZE" ]; then
      deny "Gesperrt vom Adapter antigravity-adapter.sh: Der Aufruf ist größer als 32 KB (${#payload} Bytes) und wird nicht geprüft. Teil den Befehl auf oder leg lange Inhalte in eine Datei."
    fi
    tool="" field="" key=""
    if [ -n "$(raw_json CommandLine)" ]; then
      tool="Bash"; field="command"; key="CommandLine"
    elif [ -n "$(raw_json Input)" ]; then
      tool="Bash"; field="command"; key="Input"
    elif [ -n "$(raw_json AbsolutePath)" ]; then
      tool="Read"; field="file_path"; key="AbsolutePath"
    elif [ -n "$(raw_json Path)" ]; then
      tool="Read"; field="file_path"; key="Path"
    elif [ -n "$(raw_json SearchPath)" ]; then
      tool="Grep"; field="path"; key="SearchPath"
    fi
    # Das Feld, das das Werkzeug braucht, muss lesbar da sein; sonst ist nichts geprüft.
    werkzeug="$(printf '%s' "$payload" |
      sed -E -n 's/.*"toolCall"[[:space:]]*:[[:space:]]*\{[^{}]*"name"[[:space:]]*:[[:space:]]*"([^"\\]*)".*/\1/p' | head -n 1)"
    pflicht=""
    case "$werkzeug" in
      run_command) [ "$key" = CommandLine ] || pflicht="CommandLine" ;;
      read_file) [ "$key" = Path ] || pflicht="Path" ;;
      view_file) [ "$key" = AbsolutePath ] || pflicht="AbsolutePath" ;;
      grep_search) [ "$key" = SearchPath ] || [ -n "$(raw_json Includes)" ] ||
        case "$payload" in *'"Includes"'*'['*) ;; *) pflicht="SearchPath oder Includes" ;; esac ;;
    esac
    [ -z "$pflicht" ] ||
      deny "Gesperrt vom Adapter antigravity-adapter.sh: Bei $werkzeug fehlt das Feld $pflicht oder es lässt sich nicht lesen, deshalb ist der Aufruf gesperrt."
    if [ -n "$key" ]; then
      json_decode "$(raw_json "$key")"
      [ "$UNREADABLE" = 0 ] || deny "$UNICODE_GRUND"
      pruefe "{\"tool_name\":\"$tool\",\"tool_input\":{\"$field\":\"$(json_escape "$DECODED")\"}}"
    fi
    # grep_search: Dateimuster aus Includes (Liste oder einzelner Text) als glob prüfen, je
    # Eintrag ein Aufruf, weil der Hook ein Muster je Aufruf liest.
    case "$payload" in
      *'"Includes"'*)
        liste="$(printf '%s' "$payload" | sed -E -n 's/.*"Includes"[[:space:]]*:[[:space:]]*\[([^]]*)\].*/\1/p' | head -n 1)"
        einzeln="$(raw_json Includes)"
        muster=()
        if [ -n "$einzeln" ]; then
          muster=("$einzeln")
        else
          rest="$liste"
          eintrag_re='^[[:space:]]*"(([^"\\]|\\.)*)"[[:space:]]*,?(.*)$'
          while [ -n "${rest//[[:space:]]/}" ]; do
            [[ "$rest" =~ $eintrag_re ]] ||
              deny "Gesperrt vom Adapter antigravity-adapter.sh: Die Dateimuster (Includes) lassen sich nicht lesen."
            muster+=("${BASH_REMATCH[1]}")
            rest="${BASH_REMATCH[3]}"
            [ "${#muster[@]}" -le 20 ] ||
              deny "Gesperrt vom Adapter antigravity-adapter.sh: Mehr als 20 Dateimuster (Includes) in einem Aufruf. Teil die Suche auf."
          done
        fi
        for m in ${muster[@]+"${muster[@]}"}; do
          json_decode "$m"
          [ "$UNREADABLE" = 0 ] || deny "$UNICODE_GRUND"
          pruefe "{\"tool_name\":\"Grep\",\"tool_input\":{\"glob\":\"$(json_escape "$DECODED")\"}}"
        done
        ;;
    esac
    echo '{"decision":"allow"}'
    ;;
  pre-edit)
    # Ohne lesbaren Aufruf bekommt protect-logs.sh einen Aufruf ohne tool_input: Es sperrt
    # dann, außer der Schalter logSchutz steht auf "aus".
    claude='{"tool_name":"Write"}'
    lesbar=0
    ziel_root=""
    PY_CMD=""
    if . "$HOOKS/find-python.sh" 2>/dev/null && find_python; then
      out="$(printf '%s' "$payload" | $PY_CMD -c "$UEBERSETZER" "$root" 2>/dev/null)"
      if [ $? -eq 0 ] && [ -n "$out" ]; then
        # Zeile 1: Projektwurzel für dieses Dateiziel, Zeile 2: Aufruf wie bei Claude Code.
        ziel_root="$(printf '%s\n' "$out" | head -n 1)"
        claude="$(printf '%s\n' "$out" | sed 1d)"
        [ -n "$ziel_root" ] && [ -n "$claude" ] && lesbar=1
      fi
      [ "$lesbar" = 1 ] || claude='{"tool_name":"Write"}'
    fi
    hook_mit_zeitlimit protect-logs.sh "$claude" "${ziel_root:-$root}"
    reason="$REASON"; rc=$RC
    if [ "$ZEIT_UM" = 1 ]; then
      deny "Log-Schutz: Der Hook protect-logs.sh brauchte länger als $ZEITLIMIT Sekunden, deshalb ist die Dateiänderung gesperrt."
    elif [ "$rc" -eq 2 ]; then
      if [ "$lesbar" = 0 ] && [ -n "$PY_CMD" ]; then
        deny "Log-Schutz: Der Adapter antigravity-adapter.sh konnte den Aufruf nicht lesen, deshalb ist die Dateiänderung gesperrt."
      fi
      deny "$reason"
    elif [ "$rc" -ne 0 ]; then
      deny "Log-Schutz: Der Hook protect-logs.sh konnte den Aufruf nicht prüfen (Exitcode $rc), deshalb ist die Dateiänderung gesperrt."
    fi
    echo '{"decision":"allow"}'
    ;;
  post-edit)
    ziel="$(raw_json Path)"
    [ -n "$ziel" ] || ziel="$(raw_json TargetFile)"
    if [ -n "$ziel" ]; then
      json_decode "$ziel"
      if [ "$UNREADABLE" = 0 ]; then
        printf '{"tool_name":"Write","tool_input":{"file_path":"%s"}}' "$(json_escape "$DECODED")" |
          CLAUDE_PROJECT_DIR="$root" bash "$HOOKS/format-after-edit.sh" >/dev/null 2>&1
      fi
    fi
    echo '{}'
    ;;
  *)
    echo "Aufruf: bash antigravity-adapter.sh session-start|pre-tool|pre-edit|post-edit" >&2
    ;;
esac
exit 0
