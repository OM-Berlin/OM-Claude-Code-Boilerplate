#!/usr/bin/env bash
# Bei fehlendem Python eine ausdrückliche Sperre zurückgeben.
dir="$(cd "$(dirname "$0")" && pwd)"
if . "$dir/find-python.sh" && find_python && $PY_CMD -I -B "$dir/mail-draft-only.py" "$@"; then
  exit 0
fi
if [ "${1:-}" = "--antigravity" ]; then
  echo '{"decision":"deny","reason":"Entwurfsschutz nicht verfügbar. Python 3 und Hook prüfen."}'
else
  echo '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"Entwurfsschutz nicht verfügbar. Python 3 und Hook prüfen."}}'
fi
