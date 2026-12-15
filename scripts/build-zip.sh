#!/usr/bin/env bash
# Baut aus dem letzten Commit ein sauberes Startpaket für Teilnehmende:
#
#   bash scripts/build-zip.sh [zielordner]
#   bash scripts/build-zip.sh --pruefen <zip>    prüft nur ein fertiges ZIP (für Tests)
#
# Ergebnis: <zielordner>/startpaket-claude-code.zip (Standard: dist/), darin ein
# Ordner startpaket-claude-code/. Grundlage ist `git archive`, deshalb fehlen
# automatisch .git, alles Ungetrackte (.env.local, Test-Reste, .DS_Store) und alles,
# was in .gitattributes mit export-ignore markiert ist (der Ordner /scripts/ samt diesem Skript).
# Das Skript bricht ab, wenn es ungesicherte Änderungen gibt, damit das ZIP genau
# einem Commit entspricht.
# Danach prüft es das fertige ZIP gegen scripts/core-files.txt (die Liste der Kern-Dateien,
# übertragen mit sync-core.sh aus der Vorlage): Fehlt eine Kern-Datei im ZIP oder steckt
# scripts/ darin, wird das ZIP gelöscht und der Bau scheitert.
# Tests: bash .claude/hooks/tests/test-build-zip.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
NAME="startpaket-claude-code"
LISTE="$ROOT/scripts/core-files.txt"

# zip_pruefen <zip>: 0, wenn jede Kern-Datei drin ist und nichts aus scripts/.
zip_pruefen() {
  local zip="$1" inhalt line f fehlen=0
  [ -f "$LISTE" ] || { echo "scripts/core-files.txt fehlt (aus der Vorlage mit sync-core.sh übertragen)" >&2; return 1; }
  inhalt="$(unzip -Z1 "$zip")" || { echo "ZIP nicht lesbar: $zip" >&2; return 1; }
  while IFS= read -r line || [ -n "$line" ]; do
    f="$(printf '%s' "$line" | sed -e 's/#.*//' -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')"
    [ -n "$f" ] || continue
    if ! printf '%s\n' "$inhalt" | grep -qxF "$NAME/$f"; then
      echo "FEHLT IM ZIP: $f" >&2
      fehlen=$((fehlen + 1))
    fi
  done < "$LISTE"
  if printf '%s\n' "$inhalt" | grep -q "^$NAME/scripts/"; then
    echo "IM ZIP, OBWOHL AUSGESCHLOSSEN: scripts/" >&2
    fehlen=$((fehlen + 1))
  fi
  [ "$fehlen" -eq 0 ]
}

if [ "${1:-}" = "--pruefen" ]; then
  [ -n "${2:-}" ] || { echo "Aufruf: bash scripts/build-zip.sh --pruefen <zip>" >&2; exit 2; }
  zip_pruefen "$2" && echo "ZIP vollständig: alle Kern-Dateien drin."
  exit
fi

OUT_DIR="${1:-$ROOT/dist}"
cd "$ROOT"
if [ -n "$(git status --porcelain)" ]; then
  echo "Abbruch: Es gibt ungesicherte Änderungen. Erst committen, dann bauen." >&2
  git status --short >&2
  exit 1
fi

echo "Hook-Tests laufen ..."
bash .claude/hooks/tests/run-all.sh >/dev/null || {
  echo "Abbruch: Hook-Tests sind rot. Details: bash .claude/hooks/tests/run-all.sh" >&2
  exit 1
}

mkdir -p "$OUT_DIR"
OUT="$(cd "$OUT_DIR" && pwd)/$NAME.zip"
rm -f "$OUT"
git archive --format=zip --prefix="$NAME/" -o "$OUT" HEAD

if ! zip_pruefen "$OUT"; then
  rm -f "$OUT"
  echo "Abbruch: Das ZIP ist unvollständig (siehe oben), gelöscht. .gitattributes (export-ignore) prüfen." >&2
  exit 1
fi

commit="$(git rev-parse --short HEAD)"
count="$(unzip -Z1 "$OUT" | grep -vc '/$')"
echo "Fertig: $OUT"
echo "Stand: Commit $commit, $count Dateien, alle Kern-Dateien geprüft."
