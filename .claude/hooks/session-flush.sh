#!/usr/bin/env bash
# SessionEnd- und PreCompact-Hook "Tageslog-Flush": Endet eine Claude-Code-Session oder wird
# sie verdichtet, fasst ein kurzer Modellaufruf den neuen Gesprächsteil zusammen und hängt
# ihn an brainstorms/tageslog/JJJJ-MM-TT.md an. Warum: Entscheidungen, Erkenntnisse und
# offene Punkte gehen sonst mit dem Kontext verloren. Der Skill reflect (T-06) wertet das
# Tageslog später aus und überträgt Dauerhaftes ins Wiki.
#
# So funktioniert er: Dieser Einstieg reicht die Eingabe (JSON auf stdin mit session_id,
# transcript_path, cwd, hook_event_name) an session-flush.py weiter. Das Skript prüft die
# Abbruchgründe, startet sich selbst abgetrennt im Hintergrund und kehrt sofort zurück. Das
# Beenden der Session wartet also nicht auf das Modell. Mit OM_FLUSH_SYNC=1 (nur für Tests)
# läuft alles im Vordergrund. Ablauf, Sperren, Budget und Secret-Filter: session-flush.py.
# Den Auftrag an das Modell enthält session-flush-prompt.md.
#
# Sofort und still beendet (Exit 0, keine Ausgabe), wenn OM_FLUSH_AKTIV=1 (der Hook läuft
# im Modellaufruf des Flushes selbst), CLAUDE_CODE_REMOTE gesetzt ist, Python 3 fehlt, die
# Eingabe kaputt ist, "sessionFlush": "aus" in .om/config.json steht, claude nicht im PATH
# liegt oder das Transkript fehlt. Fehler landen nur in .claude/flush.local.log.
#
# Abschalten: in .om/config.json "sessionFlush": "aus" eintragen (in der OM-Vorlage auch
# per ./.claude/scripts/om-config.sh session-flush aus).
#
# Selbst testen (ohne Hintergrund, echtes Modell):
#   echo '{"session_id":"test","transcript_path":"<pfad.jsonl>","cwd":"'"$PWD"'","hook_event_name":"SessionEnd"}' \
#     | OM_FLUSH_SYNC=1 bash .claude/hooks/session-flush.sh
# Tests: bash .claude/hooks/tests/test-session-flush.sh
# bash 3.2 kompatibel (macOS); Python 3 über find-python.sh. Unter Windows ohne fcntl kein Flush.
set -uo pipefail

[ "${OM_FLUSH_AKTIV:-}" = 1 ] && exit 0
[ -n "${CLAUDE_CODE_REMOTE:-}" ] && exit 0

case "$0" in */*) HOOKS="${0%/*}" ;; *) HOOKS="." ;; esac
. "$HOOKS/find-python.sh"
find_python || exit 0
$PY_CMD "$HOOKS/session-flush.py" --start >/dev/null 2>&1
exit 0
