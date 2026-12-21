#!/usr/bin/env bash
# Git startet den Alias im Projektstamm, auch unter Windows.
cd "$(dirname "$0")/../.." || exit 0
. .claude/hooks/find-python.sh
find_python || { cat >/dev/null; exit 0; }
exec $PY_CMD -I -B .claude/hooks/lifecycle.py "$1"
