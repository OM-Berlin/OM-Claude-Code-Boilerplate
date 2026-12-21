#!/usr/bin/env bash
# Tests für den Stop-Hook run-gate.sh: Er sperrt das Antwort-Ende nur, wenn der Schalter
# an ist und im aktuellen Zug eine Code-Datei geschrieben, danach aber nichts ausgeführt
# wurde. Jeder Fall bekommt ein kleines künstliches Transkript (JSONL wie bei Claude Code).
# Lauf: bash .claude/hooks/tests/test-run-gate.sh
# bash 3.2 kompatibel (macOS).
set -uo pipefail

HOOKS="$(cd "$(dirname "$0")/.." && pwd)"
. "$HOOKS/find-python.sh"
find_python || { echo "Python 3 fehlt, Test übersprungen (gesucht: python3, python, py -3)"; exit 0; }
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
export CLAUDE_PROJECT_DIR="$WORK/projekt"
mkdir -p "$CLAUDE_PROJECT_DIR/.om"
T="$WORK/transcript.jsonl"

pass=0; fail=0
ok()  { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); echo "FAIL: $1"; [ -n "${2:-}" ] && echo "      $2"; }

schalter() { printf '{"runGate": "%s"}\n' "$1" > "$CLAUDE_PROJECT_DIR/.om/config.json"; }

# Bausteine für Transkript-Zeilen.
prompt()  { printf '{"type":"user","message":{"role":"user","content":"%s"}}\n' "$1"; }
result()  { printf '{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"u1","content":"ok"}]}}\n'; }
schreib() { printf '{"type":"assistant","message":{"content":[{"type":"tool_use","name":"%s","input":{"file_path":"%s"}}]}}\n' "$1" "$2"; }
lauf()    { printf '{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Bash","input":{"command":"%s"}}]}}\n' "$1"; }

# hook [<stop_hook_active>]: ruft den Hook mit dem Transkript T auf, setzt OUT und RC.
hook() {
  OUT="$(printf '{"transcript_path":"%s","stop_hook_active":%s}' "$T" "${1:-false}" | bash "$HOOKS/run-gate.sh" 2>&1)"
  RC=$?
}
expect_block() { hook "${3:-false}"; case "$OUT" in *'"decision": "block"'*"$2"*) ok ;; *) bad "$1: soll sperren" "$OUT" ;; esac; }
expect_free()  { hook "${2:-false}"; [ "$RC" = 0 ] && [ -z "$OUT" ] && ok || bad "$1: soll still durchlassen (rc=$RC)" "$OUT"; }

{ prompt "bau das"; schreib Write "$CLAUDE_PROJECT_DIR/app.py"; } > "$T"

# Schalter
rm -f "$CLAUDE_PROJECT_DIR/.om/config.json"; expect_free "ohne .om/config.json (Default aus)"
schalter aus; expect_free "Schalter aus"
schalter an;  expect_block "Code geschrieben, nichts ausgeführt" "app.py"

# Reihenfolge im Zug
{ prompt "bau das"; schreib Write "$CLAUDE_PROJECT_DIR/app.py"; lauf "python3 app.py"; } > "$T"
expect_free "Code geschrieben, danach ausgeführt"
{ prompt "bau das"; lauf "ls"; schreib Edit "$CLAUDE_PROJECT_DIR/lib.ts"; } > "$T"
expect_block "erst ausgeführt, dann Code geändert" "lib.ts"
{ prompt "bau das"; schreib Write "$CLAUDE_PROJECT_DIR/a.sh"; result; schreib MultiEdit "$CLAUDE_PROJECT_DIR/b.sql"; } > "$T"
expect_block "Tool-Ergebnis beendet den Zug nicht" "a.sh, b.sql"

# Was nicht zählt
{ prompt "doku"; schreib Write "$CLAUDE_PROJECT_DIR/README.md"; schreib Edit "$CLAUDE_PROJECT_DIR/x.json"; } > "$T"
expect_free "nur Doku und JSON"
{ prompt "bau das"; schreib Write "$CLAUDE_PROJECT_DIR/app.py"; prompt "danke"; } > "$T"
expect_free "Code im vorigen Zug, neuer Prompt ohne Änderung"
{ prompt "bau das"; schreib Write "$CLAUDE_PROJECT_DIR/app.py"; prompt "<system-reminder>x</system-reminder>"; } > "$T"
expect_block "Systemtext ist kein neuer Prompt" "app.py"

# Schutz gegen Schleifen und kaputte Eingaben
{ prompt "bau das"; schreib Write "$CLAUDE_PROJECT_DIR/app.py"; } > "$T"
expect_free "stop_hook_active: zweiter Versuch darf enden" true
OUT="$(printf 'kein json' | bash "$HOOKS/run-gate.sh" 2>&1)"; RC=$?
[ "$RC" = 0 ] && [ -z "$OUT" ] && ok || bad "kaputtes JSON: still" "$OUT"
OUT="$(printf '{"stop_hook_active":false}' | bash "$HOOKS/run-gate.sh" 2>&1)"; RC=$?
[ "$RC" = 0 ] && [ -z "$OUT" ] && ok || bad "ohne transcript_path: still" "$OUT"
T="$WORK/fehlt.jsonl"; expect_free "Transkript fehlt"

echo "$pass ok, $fail fehlgeschlagen"
[ "$fail" -eq 0 ]
