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
# Still und ohne Wirkung bei: Schalter skillsAuffrischen = aus in .om/config.json
# (./.claude/scripts/om-config.sh skills-auffrischen aus), fehlendem npx, fehlendem ~/.agents,
# fehlendem om-skills.sh. Fehlt das Netz, scheitert nur das update im Hintergrund.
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

wert="$(sed -n 's/.*"skillsAuffrischen"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$ROOT/.om/config.json" 2>/dev/null | head -n 1)"
[ "$wert" = "aus" ] && ende
command -v npx >/dev/null 2>&1 || ende

AGENTS_DIR="${OM_AGENTS_SKILLS_DIR:-$HOME/.agents/skills}"
BASIS="${AGENTS_DIR%/*}"
[ -d "$BASIS" ] || ende
MARKE="$BASIS/.om-skills-update.versuch"
LOG="$BASIS/.om-skills-update.log"

# find -mtime -7: Marke jünger als 7 mal 24 Stunden, dann nichts tun.
if [ -f "$MARKE" ] && [ -n "$(find "$MARKE" -mtime -7 2>/dev/null)" ]; then ende; fi
: > "$MARKE" 2>/dev/null || ende

# Hintergrund, alle Kanäle umgelenkt: Das Programm wartet sonst, bis stdout geschlossen ist.
nohup bash "$SKRIPT" update > "$LOG" 2>&1 < /dev/null &
ende
