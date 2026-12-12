#!/usr/bin/env bash
# PostToolUse-Hook: Formatiert eine Datei, nachdem Claude sie geschrieben oder
# geändert hat, aber nur, wenn das Projekt einen Formatierer mitbringt:
#
#   - Prettier, lokal installiert unter node_modules/.bin/prettier
#     (für .js .jsx .ts .tsx .css .scss .json .md .html .yaml .yml .vue .astro)
#   - Ruff, wenn ruff installiert ist und das Projekt eine pyproject.toml oder
#     ruff.toml hat (für .py)
#
# Nie formatiert werden die Logs, die protect-logs schützt: wiki/log.md, decisions/log.md,
# brainstorms/tageslog/*.md, alles unter raw/ und jede Seite wiki/**/*.md mit "## Verlauf".
#
# Ohne Formatierer tut der Hook nichts. Er lädt nie etwas aus dem Internet
# (kein npx), fasst nur Dateien im Projektordner an und endet immer mit Exitcode 0,
# damit eine Formatierung nie Claudes Arbeit stoppt.
#
# Warum ein Hook statt einer Regel: "Formatier jede Datei" als Satz in CLAUDE.md
# vergisst Claude manchmal, der Hook läuft nach jeder Änderung.
#
# Tests: bash .claude/hooks/tests/test-format-after-edit.sh
set -uo pipefail

payload="$(tr '\r\n' '  ')"
case "$0" in */*) HOOKS="${0%/*}" ;; *) HOOKS="." ;; esac
. "$HOOKS/find-python.sh" 2>/dev/null && find_python >/dev/null 2>&1 || PY_CMD=""

# Windows-Pfade (C:\proj\a.ts oder C:/proj/a.ts) werden zu /c/proj/a.ts, wie Git Bash
# sie sieht. FORMAT_HOOK_DRIVE_ROOT gibt es nur für die Tests (Standard: /).
drive_root="${FORMAT_HOOK_DRIVE_ROOT:-/}"
norm_path() {
  local p="${1//\\//}" d
  case "$p" in
    [A-Za-z]:/*)
      d="$(printf '%s' "${p%%:*}" | tr 'A-Z' 'a-z')"
      p="${drive_root}${d}/${p#?:/}"
      ;;
  esac
  printf '%s' "$p"
}
project="$(norm_path "${CLAUDE_PROJECT_DIR:-$PWD}")"

# Mit Python wird das JSON richtig gelesen (auch \u-Escapes), sonst per sed.
file=""
if [ -n "$PY_CMD" ]; then
  file="$(printf '%s' "$payload" | $PY_CMD -c '
import json, sys
try:
    p = json.load(sys.stdin)["tool_input"]["file_path"]
except Exception:
    p = ""
sys.stdout.write(p if isinstance(p, str) and "\n" not in p else "")' 2>/dev/null)"
else
  file="$(printf '%s' "$payload" |
    sed -E -n 's/.*"file_path"[[:space:]]*:[[:space:]]*"((\\.|[^"\\])*)".*/\1/p' |
    head -n 1 | sed -e 's/\\"/"/g' -e 's/\\\\/\\/g')"
fi
[ -n "$file" ] || exit 0
file="$(norm_path "$file")"
case "$file" in /*) ;; *) file="$project/$file" ;; esac
[ -f "$file" ] || exit 0

# Nur Dateien im Projekt; Wege mit .. werden nicht formatiert.
case "$file" in
  *..*) exit 0 ;;
  "$project"/*) ;;
  *) exit 0 ;;
esac
case "$file" in */node_modules/* | */.git/*) exit 0 ;; esac

# Geschützte Logs (Hook protect-logs) nie formatieren: Der Formatierer würde die ganze Datei
# umschreiben und damit auch alte Zeilen ändern, die nur ergänzt werden dürfen. Mit Python
# ordnet protect-logs.py --klasse den Pfad ein wie der Log-Schutz (Dateiidentität, also auch
# /./, //, deciſions/ oder ein Hartlink); scheitert das, wird nicht formatiert. Ohne Python
# gilt der Name in Kleinbuchstaben, nach dem Zusammenziehen von /./ und //.
verlauf_pruefen() { grep -Eq '^## Verlauf[[:space:]]*$' "$file" 2>/dev/null && exit 0; }
if [ -n "$PY_CMD" ]; then
  klassen="$(cd "$project" 2>/dev/null && CLAUDE_PROJECT_DIR="$project" $PY_CMD "$HOOKS/protect-logs.py" --klasse "$file" 2>/dev/null)" || exit 0
  case " $(printf '%s' "$klassen" | tr '\n' ' ') " in
    *" anhaengen "* | *" tageslog "* | *" teilfolge "* | *" raw "*) exit 0 ;;
    *" verlauf "*) verlauf_pruefen ;;
  esac
else
  rel="$(printf '%s' "${file#"$project"/}" | sed -e 's#/\./#/#g' -e 's#^\./##' -e 's#//*#/#g' -e 's#^/##' | tr 'A-Z' 'a-z')"
  case "$rel" in
    wiki/log.md | decisions/log.md | brainstorms/tageslog/*.md | raw/*) exit 0 ;;
    wiki/*.md) verlauf_pruefen ;;
  esac
fi

prettier="$project/node_modules/.bin/prettier"
case "$file" in
  *.js | *.jsx | *.ts | *.tsx | *.css | *.scss | *.json | *.md | *.html | *.yaml | *.yml | *.vue | *.astro)
    [ -x "$prettier" ] && (cd "$project" && "$prettier" --write --log-level warn "$file") >/dev/null 2>&1
    ;;
  *.py)
    if command -v ruff >/dev/null 2>&1 && { [ -f "$project/pyproject.toml" ] || [ -f "$project/ruff.toml" ]; }; then
      (cd "$project" && ruff format --quiet "$file") >/dev/null 2>&1
    fi
    ;;
esac
exit 0
