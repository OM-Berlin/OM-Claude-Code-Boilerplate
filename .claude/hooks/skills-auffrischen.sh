#!/usr/bin/env bash
# SessionStart-Hook (Claude Code, Codex, Antigravity): hält die Matt-Pocock-Skills in
# ~/.agents/skills aktuell, ohne dass jemand daran denken muss. Er startet
# ".claude/scripts/om-skills.sh update" im Hintergrund und kehrt sofort zurück.
#
#   bash skills-auffrischen.sh          Claude Code und Codex (keine Ausgabe)
#   bash skills-auffrischen.sh --json   Antigravity (Ausgabe {} als gültige Hook-Antwort)
#
# Höchstens einmal alle 7 Tage: Die Marke ~/.agents/.om-skills-update.versuch merkt den letzten
# Start (Dateidatum), auch wenn das update scheiterte; so hämmert ein Rechner ohne Netz nicht bei
# jeder Sitzung. Ausgabe des update nur in ~/.agents/.om-skills-update.log (wird überschrieben),
# Ergebnis im Stempel ~/.agents/.om-skills-update.json.
# Läuft nur bei eindeutigem "skillsAuffrischen": "an" in .om/config.json (gelesen mit Python als
# JSON). Fehlt die Datei, das Feld oder Python, ist das JSON kaputt oder steht dort etwas anderes,
# bleibt der Hook still und ohne Wirkung (sicherer Standard, weil das update fremden Code holt).
# Ebenso still bei fehlendem npx, fehlendem ~/.agents oder fehlendem om-skills.sh. Fehlt das
# Netz, scheitert nur das update im Hintergrund. Marke und Log werden nie über einen Symlink
# oder in etwas anderes als eine normale Datei geschrieben.
# OM_AGENTS_SKILLS_DIR ersetzt ~/.agents/skills (für Tests).
#
# Tests: bash .claude/hooks/tests/test-skills-auffrischen.sh
# bash 3.2 kompatibel (macOS).
set -uo pipefail

JSON=0
[ "${1:-}" = "--json" ] && JSON=1
ende() { [ "$JSON" -eq 1 ] && printf '{}\n'; exit 0; }

# Payload des Programms lesen und verwerfen (nur, wenn eine kommt; von Hand gestartet nicht warten).
[ -t 0 ] || cat >/dev/null 2>&1 || true

HOOKS="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HOOKS/../.." && pwd)"
SKRIPT="$ROOT/.claude/scripts/om-skills.sh"
[ -f "$SKRIPT" ] || ende

# Schalter: nur "an" schaltet ein. Python liest die Datei als JSON (sed sähe Zeilenumbrüche nicht).
[ -f "$ROOT/.om/config.json" ] || ende
. "$HOOKS/find-python.sh" 2>/dev/null && find_python 2>/dev/null || ende
$PY_CMD -I -c 'import json, sys
try:
    with open(sys.argv[1], encoding="utf-8") as f:
        d = json.load(f)
except Exception:
    sys.exit(1)
sys.exit(0 if isinstance(d, dict) and d.get("skillsAuffrischen") == "an" else 1)' "$ROOT/.om/config.json" >/dev/null 2>&1 || ende
# Optionaler lokaler Team-Abgleich. Er verwaltet seine eigene Sperre und Frist.
# Die Vorlage installiert ihn nie in Kundenprojekten.
spiegel="$HOME/.local/share/om-mirror/refresh"
if [ -f "$spiegel" ] && [ -x "$spiegel" ] && [ ! -L "$spiegel" ]; then
  (cd "$HOME" && nohup "$spiegel" --due </dev/null >/dev/null 2>&1) &
fi
command -v npx >/dev/null 2>&1 || ende

AGENTS_DIR="${OM_AGENTS_SKILLS_DIR:-$HOME/.agents/skills}"
BASIS="${AGENTS_DIR%/*}"
[ -d "$BASIS" ] || ende
MARKE="$BASIS/.om-skills-update.versuch"
LOG="$BASIS/.om-skills-update.log"

# find -mtime -7: Marke jünger als 7 mal 24 Stunden, dann nichts tun.
# Marke und Log: nur normale Dateien, nie über einen Symlink (sonst würde > dessen Ziel kürzen).
for f in "$MARKE" "$LOG"; do
  if [ -L "$f" ] || { [ -e "$f" ] && [ ! -f "$f" ]; }; then ende; fi
done
if [ -f "$MARKE" ] && [ -n "$(find "$MARKE" -mtime -7 2>/dev/null)" ]; then ende; fi
# Alte Marke und altes Log weg, dann neu anlegen mit noclobber: Taucht dazwischen ein Symlink
# auf, scheitert das Anlegen, statt ihm zu folgen.
rm -f "$MARKE" "$LOG" 2>/dev/null
set -C
: > "$MARKE" 2>/dev/null || ende
: > "$LOG" 2>/dev/null || ende
set +C

# Hintergrund, alle Kanäle umgelenkt: Das Programm wartet sonst, bis stdout geschlossen ist.
# >> auf die eben angelegte Datei (normale Datei, von diesem Lauf erzeugt).
nohup bash "$SKRIPT" update >> "$LOG" 2>&1 < /dev/null &
ende
