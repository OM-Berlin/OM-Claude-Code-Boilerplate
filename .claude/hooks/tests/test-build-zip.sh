#!/usr/bin/env bash
# Tests für scripts/build-zip.sh: Das fertige ZIP wird gegen scripts/core-files.txt geprüft.
#   1. Ein Archiv dieses Startpakets (Attribute aus dem Arbeitsordner) enthält jede Kern-Datei,
#      auch .claude/scripts/, und nichts aus /scripts/.
#   2. In einem Wegwerf-Repo: Das alte Muster "scripts/ export-ignore" verschluckt
#      .claude/scripts/; die Prüfung meldet das und endet mit Fehler. "/scripts/" nicht.
# Lauf: bash .claude/hooks/tests/test-build-zip.sh
# bash 3.2 kompatibel (macOS).
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

pass=0; fail=0
ok()  { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); echo "FAIL: $1"; [ -n "${2:-}" ] && echo "      $2"; }
G() { git -c user.name=Test -c user.email=test@example.invalid -c commit.gpgsign=false "$@"; }

# --- 1. Dieses Startpaket ---
if git -C "$ROOT" rev-parse HEAD >/dev/null 2>&1; then
  git -C "$ROOT" archive --worktree-attributes --format=zip --prefix=startpaket-claude-code/ -o "$WORK/echt.zip" HEAD
  out="$(bash "$ROOT/scripts/build-zip.sh" --pruefen "$WORK/echt.zip" 2>&1)"; rc=$?
  [ "$rc" = 0 ] && ok || bad "1: ZIP dieses Startpakets enthält alle Kern-Dateien" "$out"
  unzip -Z1 "$WORK/echt.zip" | grep -qx 'startpaket-claude-code/.claude/scripts/om-skills.sh' && ok ||
    bad "1: .claude/scripts/om-skills.sh steckt im ZIP"
  unzip -Z1 "$WORK/echt.zip" | grep -q '^startpaket-claude-code/scripts/' && bad "1: /scripts/ bleibt draußen" || ok
fi

# --- 2. Wegwerf-Repo mit beiden Mustern ---
R="$WORK/repo"
mkdir -p "$R/scripts" "$R/.claude/scripts"
cp "$ROOT/scripts/build-zip.sh" "$R/scripts/"
printf '# Liste\na.txt\n.claude/scripts/x.sh\n' > "$R/scripts/core-files.txt"
echo a > "$R/a.txt"; echo x > "$R/.claude/scripts/x.sh"
printf 'scripts/ export-ignore\n' > "$R/.gitattributes"
G -C "$R" init -q && G -C "$R" add -A && G -C "$R" commit -qm alt
G -C "$R" archive --format=zip --prefix=startpaket-claude-code/ -o "$WORK/alt.zip" HEAD
out="$(bash "$R/scripts/build-zip.sh" --pruefen "$WORK/alt.zip" 2>&1)"; rc=$?
[ "$rc" != 0 ] && ok || bad "2: altes Muster, Prüfung scheitert" "$out"
case "$out" in *"FEHLT IM ZIP: .claude/scripts/x.sh"*) ok ;; *) bad "2: fehlende Kern-Datei wird genannt" "$out" ;; esac
printf '/scripts/ export-ignore\n' > "$R/.gitattributes"
G -C "$R" commit -qam neu
G -C "$R" archive --format=zip --prefix=startpaket-claude-code/ -o "$WORK/neu.zip" HEAD
out="$(bash "$R/scripts/build-zip.sh" --pruefen "$WORK/neu.zip" 2>&1)"; rc=$?
[ "$rc" = 0 ] && ok || bad "2: Muster /scripts/, Prüfung grün" "$out"
unzip -Z1 "$WORK/neu.zip" | grep -q '^startpaket-claude-code/scripts/' && bad "2: /scripts/ bleibt draußen" || ok
# scripts/ im ZIP wird erkannt
printf '' > "$R/.gitattributes"
G -C "$R" commit -qam ohne
G -C "$R" archive --format=zip --prefix=startpaket-claude-code/ -o "$WORK/ohne.zip" HEAD
out="$(bash "$R/scripts/build-zip.sh" --pruefen "$WORK/ohne.zip" 2>&1)"; rc=$?
[ "$rc" != 0 ] && case "$out" in *"scripts/"*) true ;; *) false ;; esac && ok || bad "2: scripts/ im ZIP wird gemeldet" "$out"

echo "build-zip: $pass grün, $fail rot"
[ "$fail" -eq 0 ]
