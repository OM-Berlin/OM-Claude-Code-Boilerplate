#!/usr/bin/env bash
# PreToolUse-Hook "Log-Schutz": Logs lassen sich nur ergänzen, Quellen unter raw/ bleiben,
# wie sie sind. Gilt für Claude Code (Write, Edit, MultiEdit), Codex (apply_patch) und Pi (PiEdit).
#
#   - decisions/log.md und brainstorms/tageslog/*.md: nur anhängen. Der alte Inhalt bleibt
#     Zeile für Zeile samt Zeilenende vorn stehen; die letzte Zeile lässt sich nicht verlängern.
#   - wiki/log.md: Neue Zeilen dürfen überall dazukommen, die alten nicht leeren Zeilen
#     bleiben unverändert und in ihrer Reihenfolge ("neu oben" wird nicht erzwungen).
#   - jede Seite wiki/**/*.md: dasselbe für die Zeilen im Abschnitt "## Verlauf" (bis zur
#     nächsten Zeile mit "## "). Umbenennen oder Löschen des Abschnitts zählt als Löschen.
#   - raw/: Bestehende Dateien lassen sich weder ändern noch löschen noch verschieben, neue
#     Dateien sind erlaubt. Ausnahme raw/index.md: ein Inhaltsverzeichnis, keine Quelle,
#     deshalb bewusst änderbar.
#   - Ein Log lässt sich nicht löschen oder wegverschieben (Codex Delete File, Move to).
#   - Ein bestehendes Tageslog wird nur per Edit (Codex: Update File) ergänzt, nie per Write
#     oder Add File ganz neu geschrieben: Der Flush im Hintergrund kann gerade anhängen.
#   - Neue Zeilen in wiki/log.md und im Verlauf dürfen nicht mit <!--, -->, ``` oder ~~~
#     beginnen, sonst verschwinden alte Einträge aus der Anzeige.
#   - .om/config.json: logSchutz und sessionFlush ändert kein Werkzeug, nur ein Mensch von
#     Hand oder mit ./.claude/scripts/om-config.sh. Andere Felder bleiben änderbar.
#   - Zeit: Ein Patch über 256 KB, ein Hunk über 2000 Zeilen oder eine Datei über 20000
#     Zeilen sperrt, wenn eine geschützte Datei betroffen ist, ebenso eine Prüfung über 7 s.
#     So erreicht der Hook nie sein Zeitlimit von 10 s, bei dem Codex ungeprüft durchließe.
#
# So funktioniert er: Die Logik steht in protect-logs.py. Sie berechnet für jede betroffene
# Datei den neuen Inhalt (Write: content; Edit: old_string durch new_string, mit replace_all
# alle Vorkommen; MultiEdit: tool_input.file_path plus edits, eine Liste aus old_string,
# new_string und optional replace_all, der Reihe nach, gilt als Kompatibilität für ältere
# Claude-Code-Versionen; PiEdit: wie MultiEdit, aber jede Ersetzung im ursprünglichen Inhalt
# wie edit in Pi, nur eindeutige wörtliche Treffer, sonst bei geschützten Dateien gesperrt; apply_patch: der ganze Patch mit allen Abschnitten und Move to,
# Fundstellen wie bei Codex) und vergleicht ihn mit dem Inhalt auf der Platte. Pfade werden
# relativ zum cwd der Eingabe aufgelöst, Symlinks und .. per realpath; geprüft wird der Pfad
# wie angegeben und aufgelöst. Die Schutzklasse hängt an der Dateiidentität (Gerät, Inode):
# Jeder bestehende Teil des Pfads wird mit wiki/, raw/, decisions/, brainstorms/tageslog/,
# .om/ und den drei geschützten Dateien verglichen. So zählen deciſions/, DECISIONS/ oder ein
# Hartlink auf decisions/log.md als das Log, wie das Dateisystem sie auch auflöst. Für Teile,
# die es noch nicht gibt, zählt der Name nach NFKC und casefold. Pfade außerhalb der
# Projektwurzel (CLAUDE_PROJECT_DIR, sonst Git-Wurzel von cwd) bleiben ungeprüft.
# Mit --klasse <pfad> gibt protect-logs.py nur die Schutzklasse aus (für format-after-edit.sh).
#
# Fail closed: Lässt sich bei einer geschützten Datei der neue Inhalt nicht sicher berechnen
# (old_string kommt nicht wörtlich vor, Patch-Abschnitt nicht oder nicht eindeutig gefunden,
# Datei unlesbar), sperrt der Hook. Ebenso bei kaputtem JSON, fehlenden Pflichtfeldern oder
# unlesbarem Patch. Andere Werkzeuge lässt er durch. Ohne Python sperrt er jede
# Dateiänderung, weil sich Pfade dann nicht sicher auflösen lassen.
#
# Sperre: Exitcode 2, Meldung auf stderr, beginnt mit "Log-Schutz: ". Mit HOOK_AUSGABE=json
# stattdessen JSON auf stdout (permissionDecision deny) und Exitcode 0, für Codex unter
# Windows (wie block-dangerous-commands.sh).
#
# Abschalten: In .om/config.json "logSchutz": "aus" eintragen (Schalter log-schutz,
# ./.claude/scripts/om-config.sh, nur in der OM-Vorlage). Fehlt die Datei oder das Feld, ist der Schutz an.
#
# Bewusste Lücken: Shell-Befehle (sed -i, >, mv, rm auf ein Log) prüft der Hook nicht, ebenso
# Hartlinks auf einzelne Dateien unter raw/ und auf Wiki-Seiten (nur die drei geschützten
# Dateien werden per Identität verglichen). Er ist eine Bremse gegen Versehen, keine
# Sicherheitsgrenze. Das Format der Logzeilen prüft wiki-lint.py.
#
# Selbst testen:
#   echo '{"tool_name":"Write","cwd":"'"$PWD"'","tool_input":{"file_path":"decisions/log.md","content":""}}' \
#     | bash .claude/hooks/protect-logs.sh; echo "Exitcode: $?"
# Tests: bash .claude/hooks/tests/test-protect-logs.sh
# bash 3.2 kompatibel (macOS) und Git Bash unter Windows; Python 3 über find-python.sh.
set -uo pipefail

case "$0" in */*) HOOKS="${0%/*}" ;; *) HOOKS="." ;; esac

sperren() {
  local text="$1"
  echo "$text" >&2
  if [ "${HOOK_AUSGABE:-}" = json ]; then
    text="${text//\\/\\\\}"
    text="${text//\"/\\\"}"
    printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"%s"}}\n' "$text"
    exit 0
  fi
  exit 2
}

. "$HOOKS/find-python.sh"
if find_python; then
  $PY_CMD "$HOOKS/protect-logs.py"
  rc=$?
  case "$rc" in 0 | 2) exit "$rc" ;; esac
  sperren "Log-Schutz: Die Prüfung ist fehlgeschlagen (Python endete mit $rc), deshalb ist die Dateiänderung gesperrt."
fi

# Ohne Python: nur Schalter und Werkzeugname, mit bash und grep.
payload="$(cat)"
root="${CLAUDE_PROJECT_DIR:-}"
[ -n "$root" ] || root="$(git rev-parse --show-toplevel 2>/dev/null)" || root=""
[ -n "$root" ] || root="$PWD"
if [ -f "$root/.om/config.json" ] && grep -Eq '"logSchutz"[[:space:]]*:[[:space:]]*"aus"' "$root/.om/config.json"; then
  exit 0
fi
re='"tool_name"[[:space:]]*:[[:space:]]*"([^"\\]*)"'
tool=""
[[ $payload =~ $re ]] && tool="${BASH_REMATCH[1]}"
case "$tool" in
  "" | Write | Edit | MultiEdit | PiEdit | apply_patch)
    sperren 'Log-Schutz: Python 3 fehlt, deshalb sind Dateiänderungen gesperrt. Python 3 installieren oder in .om/config.json "logSchutz": "aus" eintragen.' ;;
esac
exit 0
