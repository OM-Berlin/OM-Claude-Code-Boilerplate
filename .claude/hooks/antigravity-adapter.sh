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
# Antigravity -> Claude Code:
#   run_command  { CommandLine }  -> Bash { command }
#   read_file    { Path }         -> Read { file_path }
#   view_file    { AbsolutePath } -> Read { file_path }      (alter Name, als Rückfall)
#   grep_search  { SearchPath }   -> Grep { path }           (alter Name, als Rückfall)
#   edit_file    { Path, Target, Replacement } -> Edit { file_path, old_string, new_string }
#   write_file   { Path, Content }             -> Write { file_path, content }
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
# Tests: bash .claude/hooks/tests/test-harness-hooks.sh
# bash, sed, tr und awk, für den Log-Schutz Python 3; bash 3.2 kompatibel (macOS).
set -uo pipefail
# Byteweise arbeiten: In einer UTF-8-Umgebung brechen tr und sed bei ungültigen Bytes ab.
export LC_ALL=C

HOOKS="$(cd "$(dirname "$0")" && pwd)"
payload="$(tr '\r\n' '  ')"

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
BS='\'
DECODED=""
UNREADABLE=0
json_decode() {
  local s="$1" out="" pre hex c
  UNREADABLE=0
  while [ -n "$s" ]; do
    pre="${s%%"$BS"*}"
    out="$out$pre"
    s="${s#"$pre"}"
    [ -n "$s" ] || break
    case "$s" in
      "$BS"u[0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F]*)
        hex="${s:2:4}"
        case "$hex" in
          00[0-7][0-9a-fA-F])
            if [ "$hex" = "0000" ]; then
              UNREADABLE=1
            else
              printf -v c "${BS}x${hex:2:2}"
              out="$out$c"
            fi ;;
          *) UNREADABLE=1 ;;
        esac
        s="${s:6}" ;;
      "$BS"u*) UNREADABLE=1; s="${s:2}" ;;
      "$BS$BS"*) out="$out$BS"; s="${s:2}" ;;
      "$BS\""*) out="$out\""; s="${s:2}" ;;
      "$BS"/*) out="$out/"; s="${s:2}" ;;
      "$BS"n*) out="$out"$'\n'; s="${s:2}" ;;
      "$BS"[trbf]*) out="$out "; s="${s:2}" ;;
      *) out="$out$BS"; s="${s:1}" ;;
    esac
  done
  DECODED="$out"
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

# Übersetzt write_file und edit_file in einen Aufruf wie bei Claude Code (JSON auf stdout).
# Erstes Argument: Projektordner. Jeder Fehler endet mit Exitcode 1, der Adapter sperrt dann.
UEBERSETZER='
import json, os, sys
root = sys.argv[1]
d = json.loads(sys.stdin.buffer.read().decode("utf-8", "surrogateescape"))
call = d["toolCall"]
name, a = call["name"], call["args"]
path = a["Path"]
if name == "edit_file":
    tool, ti = "Edit", {"file_path": path, "old_string": a["Target"], "new_string": a["Replacement"]}
elif name == "write_file":
    tool, ti = "Write", {"file_path": path, "content": a["Content"]}
    if a.get("Append") is True:
        voll = path if os.path.isabs(path) else os.path.join(root, path)
        if os.path.exists(voll):
            with open(voll, "rb") as f:
                alt = f.read().decode("utf-8", "surrogateescape")
            if alt:
                tool, ti = "Edit", {"file_path": path, "old_string": alt, "new_string": alt + a["Content"]}
else:
    sys.exit(1)
if not path or not all(isinstance(v, str) for v in ti.values()):
    sys.exit(1)
sys.stdout.write(json.dumps({"tool_name": tool, "cwd": root, "tool_input": ti}))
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
    tool="" field="" key=""
    if [ -n "$(raw_json CommandLine)" ]; then
      tool="Bash"; field="command"; key="CommandLine"
    elif [ -n "$(raw_json AbsolutePath)" ]; then
      tool="Read"; field="file_path"; key="AbsolutePath"
    elif [ -n "$(raw_json Path)" ]; then
      tool="Read"; field="file_path"; key="Path"
    elif [ -n "$(raw_json SearchPath)" ]; then
      tool="Grep"; field="path"; key="SearchPath"
    fi
    if [ -n "$key" ]; then
      json_decode "$(raw_json "$key")"
      if [ "$UNREADABLE" = 1 ]; then
        printf '{"decision":"deny","reason":"%s"}\n' "$(json_escape "Gesperrt vom Adapter antigravity-adapter.sh: Der Aufruf enthält eine Unicode-Schreibweise (Backslash, u und vier Ziffern), die sich nicht sicher prüfen lässt. Schreib den Befehl oder den Pfad mit normalen Zeichen.")"
        exit 0
      fi
      claude="{\"tool_name\":\"$tool\",\"tool_input\":{\"$field\":\"$(json_escape "$DECODED")\"}}"
      reason="$(printf '%s' "$claude" | HOOK_AUSGABE= CLAUDE_PROJECT_DIR="$root" bash "$HOOKS/block-dangerous-commands.sh" 2>&1 >/dev/null)"
      rc=$?
      if [ "$rc" -eq 2 ]; then
        printf '{"decision":"deny","reason":"%s"}\n' "$(json_escape "$reason")"
        exit 0
      elif [ "$rc" -ne 0 ]; then
        printf '{"decision":"deny","reason":"%s"}\n' "$(json_escape "Gesperrt vom Adapter antigravity-adapter.sh: Der Hook block-dangerous-commands.sh konnte den Aufruf nicht prüfen (Exitcode $rc).")"
        exit 0
      fi
    fi
    echo '{"decision":"allow"}'
    ;;
  pre-edit)
    # Ohne lesbaren Aufruf bekommt protect-logs.sh einen Aufruf ohne tool_input: Es sperrt
    # dann, außer der Schalter logSchutz steht auf "aus".
    claude='{"tool_name":"Write"}'
    lesbar=0
    PY_CMD=""
    if . "$HOOKS/find-python.sh" 2>/dev/null && find_python; then
      out="$(printf '%s' "$payload" | $PY_CMD -c "$UEBERSETZER" "$root" 2>/dev/null)"
      if [ $? -eq 0 ] && [ -n "$out" ]; then
        claude="$out"
        lesbar=1
      fi
    fi
    reason="$(printf '%s' "$claude" | HOOK_AUSGABE= CLAUDE_PROJECT_DIR="$root" bash "$HOOKS/protect-logs.sh" 2>&1 >/dev/null)"
    rc=$?
    if [ "$rc" -eq 2 ]; then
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
    if [ -n "$(raw_json Path)" ]; then
      json_decode "$(raw_json Path)"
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
