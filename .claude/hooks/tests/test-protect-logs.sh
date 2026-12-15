#!/usr/bin/env bash
# Tests für protect-logs.sh: JSON rein wie von Claude Code (Edit, Write, MultiEdit) oder
# Codex (apply_patch), Exitcode raus. 2 heißt gesperrt, 0 heißt erlaubt.
# Die Claude-Eingaben bauen auf echten Payloads auf, die mit einem Wegwerf-Hook aus
# `claude -p` mitgeschnitten wurden (fixtures/protect-logs/, Pfade ersetzt).
# Die Codex-Eingaben folgen der Form aus der Codex-Doku (tool_name apply_patch,
# Patch-Text in tool_input.command).
# Lauf: bash .claude/hooks/tests/test-protect-logs.sh
set -uo pipefail
unset HOOK_AUSGABE

TESTS="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$TESTS/../../.." && pwd)"
HOOK="$ROOT/.claude/hooks/protect-logs.sh"
FIX="$TESTS/fixtures/protect-logs"

. "$ROOT/.claude/hooks/find-python.sh"
find_python || { echo "Python 3 fehlt, Test übersprungen (gesucht: python3, python, py -3)"; exit 0; }
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
WORK="$(cd "$WORK" && pwd -P)"
PROJ="$WORK/projekt"

pass=0; fail=0
ok()  { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); echo "FAIL: $1"; [ -n "${2:-}" ] && echo "      $2"; }

# Testprojekt mit Beispieldateien, vor jedem Fall frisch.
reset_proj() {
  rm -rf "$PROJ"
  mkdir -p "$PROJ/wiki" "$PROJ/decisions" "$PROJ/brainstorms/tageslog" "$PROJ/raw" "$PROJ/src/unter" "$PROJ/.om"
  printf '# Log\n\n## [2026-12-01] ingest | Erste Quelle\n- erster Eintrag\n\n## [2026-12-02] update | Zweite\n- zweiter Eintrag\n' > "$PROJ/wiki/log.md"
  printf '# Entscheidungen\n\n- 2026-12-01: A gilt.\n- 2026-12-02: B gilt.\n' > "$PROJ/decisions/log.md"
  printf -- '---\ntype: concept\n---\n# Thema\n\n## Aktueller Stand\n- **Punkt** (2026-12-01): alt\n\n## Verlauf\n- (2026-12-01) Seite angelegt\n- (2026-12-02) Punkt ergänzt\n\n## Quellen\n- raw/quelle.md\n' > "$PROJ/wiki/thema.md"
  printf '# Quelle\n\nOriginaltext.\n' > "$PROJ/raw/quelle.md"
  printf '# Rohquellen\n\n- quelle.md\n' > "$PROJ/raw/index.md"
  printf 'export const a = 1;\n' > "$PROJ/src/app.ts"
  printf 'Notiz\n' > "$PROJ/src/notiz.md"
  printf '{\n  "runGate": "aus"\n}\n' > "$PROJ/.om/config.json"
  git -C "$PROJ" init -q 2>/dev/null
}

# claude <werkzeug> <python-ausdruck für tool_input> [cwd]: baut die Eingabe nach J aus der
# echten Edit-Payload. Im Ausdruck ist P der Projektordner.
claude() {
  J="$(P="$PROJ" C="${3:-$PROJ}" T="$1" $PY_CMD -c "
import json,os
P=os.environ['P']
d=json.load(open('$FIX/claude-edit.json', encoding='utf-8'))
d['cwd']=os.environ['C']
d['tool_name']=os.environ['T']
d['tool_input']=$2
print(json.dumps(d))")"
}
# codex <patch> [cwd]: Codex-Eingabe für apply_patch nach J; __P__ im Patch wird zum Projektordner.
codex() {
  J="$(P="$PROJ" C="${2:-$PROJ}" PATCH="$1" $PY_CMD -c "
import json,os
P=os.environ['P']
print(json.dumps({'session_id':'c1','transcript_path':None,'cwd':os.environ['C'],'hook_event_name':'PreToolUse',
 'model':'gpt-5.5','permission_mode':'default','turn_id':'t1','tool_name':'apply_patch','tool_use_id':'u1',
 'tool_input':{'command':os.environ['PATCH'].replace('__P__',P)}}))")"
}
run() { # run [json]: setzt RC, OUT, ERR
  OUT="$(printf '%s' "${1:-$J}" | CLAUDE_PROJECT_DIR="${PD-$PROJ}" bash "$HOOK" 2>"$WORK/err")"; RC=$?
  ERR="$(cat "$WORK/err")"
}
allow() { run; [ "$RC" = 0 ] && [ -z "$ERR" ] && ok || bad "muss erlaubt sein (rc=$RC): $1" "$ERR"; }
deny() {
  run
  if [ "$RC" = 2 ]; then
    case "$ERR" in "Log-Schutz: "*) ok ;; *) bad "Meldung muss mit 'Log-Schutz: ' beginnen: $1" "$ERR" ;; esac
  else
    bad "muss gesperrt sein (rc=$RC): $1" "$ERR"
  fi
}

# --- Echte Payloads aus claude -p ---
reset_proj
J="$(sed "s|__PROJEKT__|$PROJ|g" "$FIX/claude-edit.json")"; allow "echte Edit-Payload: neue Zeile vor bestehender in wiki/log.md"
J="$(sed "s|__PROJEKT__|$PROJ|g" "$FIX/claude-write.json")"; allow "echte Write-Payload: neue Datei notiz.md"
J="$(sed -e "s|__PROJEKT__|$PROJ|g" -e 's|"new_string": ".*"|"new_string": "- geänderter Eintrag"|' "$FIX/claude-edit.json")"
deny "echte Edit-Payload mit geänderter Zeile in wiki/log.md"

# --- 1. Edit fügt in wiki/log.md eine Zeile vor einer bestehenden ein ---
claude Edit "{'file_path':P+'/wiki/log.md','old_string':'- zweiter Eintrag','new_string':'- dazwischen\n- zweiter Eintrag','replace_all':False}"
allow "Edit wiki/log.md fügt Zeile vor bestehender ein"
claude Edit "{'file_path':P+'/wiki/log.md','old_string':'# Log\n','new_string':'# Log\n\n## [2026-12-12] neu | oben\n- ganz neu\n','replace_all':False}"
allow "Edit wiki/log.md neuer Eintrag oben"
claude Edit "{'file_path':P+'/wiki/log.md','old_string':'- erster Eintrag\n','new_string':'','replace_all':False}"
deny "Edit wiki/log.md löscht Zeile"

# --- 2. Edit formuliert eine Zeile in decisions/log.md um ---
claude Edit "{'file_path':P+'/decisions/log.md','old_string':'- 2026-12-01: A gilt.','new_string':'- 2026-12-01: A gilt nicht.','replace_all':False}"
deny "Edit decisions/log.md formuliert um"
case "$ERR" in *"decisions/log.md"*) ok ;; *) bad "Meldung nennt die Datei" "$ERR" ;; esac
claude Edit "{'file_path':P+'/decisions/log.md','old_string':'- 2026-12-02: B gilt.\n','new_string':'- 2026-12-02: B gilt.\n- 2026-12-12: C gilt.\n','replace_all':False}"
allow "Edit decisions/log.md hängt am Ende an"
claude Edit "{'file_path':P+'/decisions/log.md','old_string':'- 2026-12-02: B gilt.\n','new_string':'- 2026-12-11: dazwischen.\n- 2026-12-02: B gilt.\n','replace_all':False}"
deny "Edit decisions/log.md fügt in der Mitte ein (nur anhängen erlaubt)"
claude Edit "{'file_path':P+'/decisions/log.md','old_string':'','new_string':'neu\n'}"
deny "Edit decisions/log.md mit leerem old_string"
claude Edit "{'file_path':P+'/decisions/log.md','old_string':'gibt es nicht','new_string':'x'}"
deny "Edit decisions/log.md mit old_string, der nicht vorkommt (nicht prüfbar)"
claude Edit "{'file_path':P+'/decisions/log.md','old_string':'gilt.','new_string':'gilt!','replace_all':True}"
deny "Edit decisions/log.md mit replace_all"

# --- 3. Write auf Logs ---
claude Write "{'file_path':P+'/decisions/log.md','content':'# Entscheidungen\n\n- 2026-12-01: A gilt.\n'}"
deny "Write decisions/log.md gekürzt"
claude Write "{'file_path':P+'/decisions/log.md','content':'# Entscheidungen\n\n- 2026-12-01: A gilt.\n- 2026-12-02: B gilt.\n- 2026-12-12: C gilt.\n'}"
allow "Write decisions/log.md voll plus neue Zeile"
claude Write "{'file_path':P+'/brainstorms/tageslog/2026-12-12.md','content':'# Tageslog\n'}"
allow "Write neues Tageslog"
printf '# Tag\n- eins\n' > "$PROJ/brainstorms/tageslog/2026-12-11.md"
claude Write "{'file_path':P+'/brainstorms/tageslog/2026-12-11.md','content':'# Tag\n- eins geändert\n'}"
deny "Write bestehendes Tageslog geändert"
claude Write "{'file_path':P+'/brainstorms/tageslog/2026-12-11.md','content':'# Tag\n- eins\n- zwei\n'}"
deny "Write bestehendes Tageslog, auch angehängt (Rennen mit dem Flush)"
case "$ERR" in *"Edit"*) ok ;; *) bad "Meldung empfiehlt Edit zum Anhängen" "$ERR" ;; esac
claude Edit "{'file_path':P+'/brainstorms/tageslog/2026-12-11.md','old_string':'','new_string':'# Tag\n- eins\n- zwei\n'}"
deny "Edit mit leerem old_string auf bestehendes Tageslog (ganze Datei neu)"
claude Edit "{'file_path':P+'/brainstorms/tageslog/2026-12-11.md','old_string':'- eins\n','new_string':'- eins\n- zwei\n'}"
allow "Edit hängt an bestehendes Tageslog an"
codex '*** Begin Patch
*** Add File: brainstorms/tageslog/2026-12-11.md
+# Tag
+- eins
+- zwei
*** End Patch'
deny "Codex Add File auf bestehendes Tageslog"
codex '*** Begin Patch
*** Update File: src/notiz.md
*** Move to: brainstorms/tageslog/2026-12-11.md
@@
-Notiz
+# Tag
+- eins
+- zwei
*** End Patch'
deny "Codex Move to auf bestehendes Tageslog"
codex '*** Begin Patch
*** Update File: brainstorms/tageslog/2026-12-11.md
@@
 - eins
+- zwei
*** End Patch'
allow "Codex Update File hängt an bestehendes Tageslog an"
codex '*** Begin Patch
*** Add File: brainstorms/tageslog/2026-12-13.md
+# Tag
*** End Patch'
allow "Codex Add File neues Tageslog"

# Runde 2: Ohne Zeilenumbruch am Ende lässt sich die letzte Zeile nicht verlängern.
printf '# Entscheidungen\n- 2026-12-01: A gilt.' > "$PROJ/decisions/log.md"
claude Edit "{'file_path':P+'/decisions/log.md','old_string':'A gilt.','new_string':'A gilt. Nachtrag.'}"
deny "letzte Zeile ohne Zeilenumbruch verlängern"
claude Write "{'file_path':P+'/decisions/log.md','content':'# Entscheidungen\n- 2026-12-01: A gilt. Nachtrag.\n'}"
deny "letzte Zeile per Write verlängern"
claude Write "{'file_path':P+'/decisions/log.md','content':'# Entscheidungen\n- 2026-12-01: A gilt.\n- 2026-12-12: B.\n'}"
allow "Zeile nach letzter Zeile ohne Zeilenumbruch anhängen"
claude Write "{'file_path':P+'/decisions/log.md','content':'# Entscheidungen\n- 2026-12-01: A gilt.'}"
allow "Write mit unverändertem Inhalt"

# CRLF: Ein Log mit Windows-Zeilenenden bleibt anhängbar.
printf '# Entscheidungen\r\n- 2026-12-01: A gilt.\r\n' > "$PROJ/decisions/log.md"
claude Edit "{'file_path':P+'/decisions/log.md','old_string':'- 2026-12-01: A gilt.\n','new_string':'- 2026-12-01: A gilt.\n- 2026-12-12: B.\n'}"
allow "CRLF-Log: anhängen mit LF-Text"
claude Edit "{'file_path':P+'/decisions/log.md','old_string':'A gilt.','new_string':'A gilt nicht.'}"
deny "CRLF-Log: Zeile ändern"
reset_proj

# --- 4. MultiEdit auf eine Wiki-Seite ---
claude MultiEdit "{'file_path':P+'/wiki/thema.md','edits':[{'old_string':'- **Punkt** (2026-12-01): alt','new_string':'- **Punkt** (2026-12-12): neu'}]}"
allow "MultiEdit ändert Aktueller Stand"
claude MultiEdit "{'file_path':P+'/wiki/thema.md','edits':[{'old_string':'alt','new_string':'neu'},{'old_string':'- (2026-12-02) Punkt ergänzt\n','new_string':'- (2026-12-02) Punkt ergänzt\n- (2026-12-12) Punkt neu\n'}]}"
allow "MultiEdit hängt Verlaufszeile an"
claude MultiEdit "{'file_path':P+'/wiki/thema.md','edits':[{'old_string':'alt','new_string':'neu'},{'old_string':'- (2026-12-01) Seite angelegt\n','new_string':''}]}"
deny "MultiEdit löscht Verlaufszeile"
claude MultiEdit "{'file_path':P+'/wiki/thema.md','edits':[{'old_string':'## Verlauf\n- (2026-12-01) Seite angelegt\n- (2026-12-02) Punkt ergänzt\n\n','new_string':''}]}"
deny "MultiEdit löscht ganzen Abschnitt Verlauf"
claude Edit "{'file_path':P+'/wiki/thema.md','old_string':'## Verlauf','new_string':'## Historie'}"
deny "Edit benennt Abschnitt Verlauf um"
claude Edit "{'file_path':P+'/wiki/thema.md','old_string':'- (2026-12-02) Punkt ergänzt\n','new_string':'## Neu\n- (2026-12-02) Punkt ergänzt\n'}"
deny "Edit schiebt Verlaufszeile in einen anderen Abschnitt"
claude Edit "{'file_path':P+'/wiki/thema.md','old_string':'- (2026-12-01) Seite angelegt\n- (2026-12-02) Punkt ergänzt\n','new_string':'- (2026-12-01) Seite angelegt\n- (2026-12-01) Seite angelegt\n'}"
deny "Edit doppelt eine Verlaufszeile und löscht eine andere"
claude Edit "{'file_path':P+'/wiki/thema.md','old_string':'(2026-12-0','new_string':'(2025-12-0','replace_all':True}"
deny "Edit mit replace_all trifft Verlaufszeilen"
claude MultiEdit "{'file_path':P+'/wiki/thema.md','edits':[{'old_string':'kommt nicht vor','new_string':'x'}]}"
deny "MultiEdit auf Seite mit Verlauf, old_string fehlt"
claude MultiEdit "{'file_path':P+'/wiki/thema.md'}"
deny "MultiEdit ohne edits"
# PiEdit (Pi 1.10.0): jede Ersetzung gegen den Ausgangsstand, nicht nacheinander. Der Tausch zweier
# Zeilen ist für MultiEdit (nacheinander) keine Änderung, für Pi schon.
claude MultiEdit "{'file_path':P+'/decisions/log.md','edits':[{'old_string':'A gilt','new_string':'B gilt'},{'old_string':'B gilt','new_string':'A gilt'}]}"
allow "MultiEdit nacheinander: Tausch hebt sich auf"
claude PiEdit "{'file_path':P+'/decisions/log.md','edits':[{'old_string':'A gilt','new_string':'B gilt'},{'old_string':'B gilt','new_string':'A gilt'}]}"
deny "PiEdit gegen den Ausgangsstand: Tausch ändert das Log"
claude PiEdit "{'file_path':P+'/decisions/log.md','edits':[{'old_string':'B gilt.\\n','new_string':'B gilt.\\n- 2026-12-03: C gilt.\\n'}]}"
allow "PiEdit hängt an"
claude PiEdit "{'file_path':P+'/decisions/log.md','edits':[{'old_string':'B gilt. \\n','new_string':'x'}]}"
deny "PiEdit braucht Pis unscharfe Suche: nicht nachrechenbar"
claude PiEdit "{'file_path':P+'/decisions/log.md','edits':[{'old_string':'gilt','new_string':'galt'}]}"
deny "PiEdit mit mehreren Treffern"
claude PiEdit "{'file_path':P+'/src/app.ts','edits':[{'old_string':'kommt nicht vor','new_string':'x'}]}"
allow "PiEdit außerhalb der Logs wird nicht geprüft"

# --- 5. raw/ ---
claude Edit "{'file_path':P+'/raw/quelle.md','old_string':'Originaltext.','new_string':'Neuer Text.'}"
deny "Edit raw/quelle.md"
case "$ERR" in *"raw/quelle.md"*) ok ;; *) bad "raw-Meldung nennt die Datei" "$ERR" ;; esac
claude Write "{'file_path':P+'/raw/quelle.md','content':'# Quelle\n\nOriginaltext.\nmehr\n'}"
deny "Write raw/quelle.md (auch Anhängen)"
claude Write "{'file_path':P+'/raw/neu.md','content':'# Neu\n'}"
allow "Write neue raw/neu.md"
claude Edit "{'file_path':P+'/raw/index.md','old_string':'- quelle.md','new_string':'- quelle.md\n- neu.md'}"
allow "Edit raw/index.md"
mkdir -p "$PROJ/raw/unter"; printf 'x\n' > "$PROJ/raw/unter/tief.pdf"
claude Write "{'file_path':P+'/raw/unter/tief.pdf','content':'y'}"
deny "Write raw/unter/tief.pdf"

# --- Pfade: Unterordner, Symlinks, Schreibweise, außerhalb ---
claude Edit "{'file_path':'../wiki/log.md','old_string':'- erster Eintrag','new_string':'- anders'}" "$PROJ/src"
deny "Edit mit ../wiki/log.md aus Unterordner"
ln -s decisions/log.md "$PROJ/notizen.md"
claude Write "{'file_path':P+'/notizen.md','content':'leer\n'}"
deny "Write auf Symlink notizen.md -> decisions/log.md"
ln -s decisions "$PROJ/ablage"
claude Edit "{'file_path':P+'/ablage/log.md','old_string':'A gilt.','new_string':'A nicht.'}"
deny "Edit über Ordner-Symlink ablage -> decisions"
claude Edit "{'file_path':P+'/Wiki/Log.md','old_string':'- erster Eintrag','new_string':'- anders'}"
deny "Edit auf Wiki/Log.md (Schreibweise)"
claude Edit "{'file_path':P+'/DECISIONS/LOG.MD','old_string':'A gilt.','new_string':'A nicht.'}"
deny "Edit auf DECISIONS/LOG.MD"
claude Edit "{'file_path':P+'/src/../decisions/log.md','old_string':'A gilt.','new_string':'A nicht.'}"
deny "Edit auf src/../decisions/log.md"
mkdir -p "$WORK/anderes/decisions"; printf 'a\n' > "$WORK/anderes/decisions/log.md"
claude Edit "{'file_path':'$WORK/anderes/decisions/log.md','old_string':'a','new_string':'b'}"
allow "Edit auf Log außerhalb der Projektwurzel"
# wiki/ als Symlink auf einen Ordner außerhalb: Pfad im Projekt zählt trotzdem.
mkdir -p "$WORK/extern"; mv "$PROJ/wiki" "$WORK/extern/wiki"; ln -s "$WORK/extern/wiki" "$PROJ/wiki"
claude Edit "{'file_path':P+'/wiki/log.md','old_string':'- erster Eintrag','new_string':'- anders'}"
deny "Edit auf wiki/log.md, wenn wiki/ ein Symlink nach außen ist"
rm -rf "$WORK/extern"
reset_proj
# Ohne CLAUDE_PROJECT_DIR gilt die Git-Wurzel von cwd.
claude Edit "{'file_path':'../decisions/log.md','old_string':'A gilt.','new_string':'A nicht.'}" "$PROJ/src/unter/.."
PD="" deny "ohne CLAUDE_PROJECT_DIR: Git-Wurzel von cwd"
claude Edit "{'file_path':P+'/src/app.ts','old_string':'1','new_string':'2'}"
allow "Edit src/app.ts"
claude Edit "{'file_path':P+'/src/app.ts','old_string':'kommt nicht vor','new_string':'2'}"
allow "Edit src/app.ts mit fehlendem old_string (kein Schutz nötig)"

# --- 6. Codex apply_patch ---
codex '*** Begin Patch
*** Update File: wiki/log.md
@@
 # Log
+
+## [2026-12-12] neu | oben
+- ganz neu

 ## [2026-12-01] ingest | Erste Quelle
*** End Patch'
allow "Codex Update wiki/log.md nur Plus-Zeilen"
codex '*** Begin Patch
*** Update File: wiki/log.md
@@
 ## [2026-12-01] ingest | Erste Quelle
-- erster Eintrag
+- erster Eintrag (korrigiert)
*** End Patch'
deny "Codex Update wiki/log.md ändert Zeile"
codex '*** Begin Patch
*** Update File: wiki/log.md
@@ ## [2026-12-01] ingest | Erste Quelle
-- erster Eintrag
+- erster Eintrag
+- neu darunter
*** End Patch'
allow "Codex Update wiki/log.md: Minus-Zeile kommt unverändert wieder"
codex '*** Begin Patch
*** Delete File: decisions/log.md
*** End Patch'
deny "Codex Delete decisions/log.md"
codex '*** Begin Patch
*** Update File: raw/quelle.md
@@
 Originaltext.
+Zusatz
*** End Patch'
deny "Codex Update raw/quelle.md"
codex '*** Begin Patch
*** Delete File: raw/quelle.md
*** End Patch'
deny "Codex Delete raw/quelle.md"
codex '*** Begin Patch
*** Add File: raw/neu.md
+# Neu
*** End Patch'
allow "Codex Add neue raw/neu.md"
codex '*** Begin Patch
*** Add File: raw/quelle.md
+# Quelle
*** End Patch'
deny "Codex Add auf bestehende raw/quelle.md"
codex '*** Begin Patch
*** Update File: __P__/decisions/log.md
@@
-- 2026-12-01: A gilt.
+- 2026-12-01: A gilt nicht.
 - 2026-12-02: B gilt.
*** End Patch'
deny "Codex absoluter Pfad wird erkannt"
codex '*** Begin Patch
*** Update File: __P__/decisions/log.md
@@
 - 2026-12-02: B gilt.
+- 2026-12-12: C gilt.
*** End of File
*** End Patch'
allow "Codex absoluter Pfad, Anhängen am Ende"
codex '*** Begin Patch
*** Add File: decisions/log.md
+# Entscheidungen
+
+- 2026-12-01: A gilt.
+- 2026-12-02: B gilt.
+- 2026-12-12: C gilt.
*** End Patch'
allow "Codex Add auf bestehendes Log mit vollem Inhalt plus Zeile"
codex '*** Begin Patch
*** Add File: decisions/log.md
+# Entscheidungen
*** End Patch'
deny "Codex Add auf bestehendes Log, gekürzt"
codex '*** Begin Patch
*** Update File: src/notiz.md
*** Move to: decisions/log.md
@@
-Notiz
+Notiz neu
*** End Patch'
deny "Codex Move to von normaler Datei auf decisions/log.md"
codex '*** Begin Patch
*** Update File: decisions/log.md
*** Move to: decisions/alt.md
@@
 - 2026-12-02: B gilt.
*** End Patch'
deny "Codex Move to von decisions/log.md weg"
codex '*** Begin Patch
*** Update File: raw/quelle.md
*** Move to: raw/umbenannt.md
@@
 Originaltext.
*** End Patch'
deny "Codex Move to von raw/quelle.md"
codex '*** Begin Patch
*** Update File: src/notiz.md
*** Move to: src/notiz2.md
@@
-Notiz
+Notiz neu
*** End Patch'
allow "Codex Move to zwischen normalen Dateien"
codex '*** Begin Patch
*** Update File: wiki/thema.md
@@
-- **Punkt** (2026-12-01): alt
+- **Punkt** (2026-12-12): neu
@@ ## Verlauf
 - (2026-12-01) Seite angelegt
-- (2026-12-02) Punkt ergänzt
*** End Patch'
deny "Codex zwei Hunks, der zweite löscht eine Verlaufszeile"
codex '*** Begin Patch
*** Update File: wiki/thema.md
@@
-- **Punkt** (2026-12-01): alt
+- **Punkt** (2026-12-12): neu
@@ ## Verlauf
 - (2026-12-02) Punkt ergänzt
+- (2026-12-12) Punkt neu
*** End Patch'
allow "Codex zwei Hunks, Stand geändert, Verlauf ergänzt"
codex '*** Begin Patch
*** Update File: wiki/thema.md
@@
 - (2026-12-01) Seite angelegt
+- (2026-12-01) Seite angelegt
-- (2026-12-02) Punkt ergänzt
*** End Patch'
deny "Codex doppelt eine Verlaufszeile und löscht eine andere"
codex '*** Begin Patch
*** Update File: wiki/thema.md
@@
 ## Quellen
+- raw/neu.md
*** Update File: wiki/thema.md
@@
-- (2026-12-01) Seite angelegt
*** End Patch'
deny "Codex zwei Update-Abschnitte auf dieselbe Datei, der zweite löscht"
codex '*** Begin Patch
*** Update File: wiki/thema.md
@@
-## Verlauf
-- (2026-12-01) Seite angelegt
-- (2026-12-02) Punkt ergänzt
*** End Patch'
deny "Codex löscht Abschnitt Verlauf"
codex '*** Begin Patch
*** Delete File: wiki/thema.md
*** End Patch'
deny "Codex Delete einer Wiki-Seite mit Verlaufszeilen"
printf '# Ohne\n\n## Aktueller Stand\n- x\n' > "$PROJ/wiki/ohne.md"
codex '*** Begin Patch
*** Delete File: wiki/ohne.md
*** End Patch'
allow "Codex Delete einer Wiki-Seite ohne Verlauf"
codex '*** Begin Patch
*** Update File: decisions/log.md
@@
 - diese Zeile gibt es nicht
+- neu
*** End Patch'
deny "Codex Hunk passt nicht auf ein Log"
codex '*** Begin Patch
*** Update File: src/app.ts
@@
 gibt es nicht
+neu
*** End Patch'
allow "Codex Hunk passt nicht auf normale Datei"
printf '# Log\n- x\n- x\n' > "$PROJ/wiki/log.md"
codex '*** Begin Patch
*** Update File: wiki/log.md
@@
 - x
+- y
*** End Patch'
deny "Codex Hunk nicht eindeutig auf ein Log"
reset_proj
codex '*** Begin Patch
*** Update File: ../wiki/log.md
@@
-- erster Eintrag
*** End Patch' "$PROJ/src"
deny "Codex relativer Pfad ../wiki/log.md aus Unterordner"
codex '*** Begin Patch
*** Update File: Wiki/Log.md
@@
-- erster Eintrag
*** End Patch'
deny "Codex Schreibweise Wiki/Log.md"
codex '*** Begin Patch
*** Update File: decisions/log.md
@@
-- 2026-12-01: A gilt.
+- 2026-12-01: A gilt nicht.
*** Update File: src/gibtsnicht.ts
@@
-x
*** Update File: decisions/log.md
@@
-- 2026-12-01: A gilt nicht.
+- 2026-12-01: A gilt.
*** End Patch'
deny "Codex ändert ein Log und stellt es in einem späteren Hunk wieder her"
codex '*** Begin Patch
*** Update File: src/app.ts
@@
-export const a = 1;
+export const a = 2;
*** End Patch'
allow "Codex Update src/app.ts"
codex 'kein Patch'
deny "Codex Text ohne Begin Patch"
codex '*** Begin Patch
*** Frobnicate File: decisions/log.md
*** End Patch'
deny "Codex unbekannter Abschnitt"
codex "$(printf '*** Begin Patch\r\n*** Update File: decisions/log.md\r\n@@\r\n-- 2026-12-01: A gilt.\r\n*** End Patch\r\n')"
deny "Codex Patch mit CRLF"

# --- 7. Kaputte Eingaben ---
claude Edit "{'file_path':P+'/src/app.ts','old_string':'1','new_string':'2'}"
run "${J%??????????????????????????????}"; [ "$RC" = 2 ] && ok || bad "abgeschnittenes JSON mit Edit muss gesperrt sein (rc=$RC)"
run '{"tool_name":"Read","tool_input":{"file_path":'; [ "$RC" = 0 ] && ok || bad "kaputtes JSON mit Read muss durch (rc=$RC)" "$ERR"
run 'kein json'; [ "$RC" = 2 ] && ok || bad "Text ohne JSON muss gesperrt sein (rc=$RC)"
claude Read "{'file_path':P+'/decisions/log.md'}"; allow "Read wird durchgelassen"
claude Edit "{'file_path':P+'/decisions/log.md','new_string':'x'}"; deny "Edit ohne old_string"
claude Edit "{'old_string':'a','new_string':'x'}"; deny "Edit ohne file_path"
claude Write "{'file_path':P+'/decisions/log.md'}"; deny "Write ohne content"
claude Write "{'file_path':P+'/src/neu.ts','content':5}"; deny "Write mit content als Zahl"
J='{"tool_name":"apply_patch","cwd":"'"$PROJ"'","tool_input":{}}'; deny "apply_patch ohne command"
J='{"tool_name":"Edit","cwd":"'"$PROJ"'","tool_input":"x"}'; deny "tool_input kein Objekt"

# --- 8. Schalter und JSON-Ausgabe ---
claude Edit "{'file_path':P+'/decisions/log.md','old_string':'- 2026-12-01: A gilt.','new_string':'- 2026-12-01: A gilt nicht.'}"
FALL2="$J"
HOOK_AUSGABE=json run
[ "$RC" = 0 ] && ok || bad "HOOK_AUSGABE=json endet mit 0 (rc=$RC)"
got="$(printf '%s' "$OUT" | $PY_CMD -c 'import json,sys; d=json.load(sys.stdin)["hookSpecificOutput"]; print(d["hookEventName"], d["permissionDecision"], d["permissionDecisionReason"][:12])' 2>&1)"
[ "$got" = "PreToolUse deny Log-Schutz: " ] && ok || bad "HOOK_AUSGABE=json liefert deny" "$OUT / $got"
claude Edit "{'file_path':P+'/src/app.ts','old_string':'1','new_string':'2'}"
HOOK_AUSGABE=json run; [ "$RC" = 0 ] && [ -z "$OUT" ] && ok || bad "HOOK_AUSGABE=json: erlaubt heißt keine Ausgabe" "$OUT"
printf '{\n  "runGate": "aus",\n  "logSchutz": "aus"\n}\n' > "$PROJ/.om/config.json"
J="$FALL2"; allow "logSchutz aus lässt Fall 2 durch"
J='kaputt'; allow "logSchutz aus lässt auch kaputte Eingaben durch"
printf '{\n  "logSchutz": "an"\n}\n' > "$PROJ/.om/config.json"
J="$FALL2"; deny "logSchutz an sperrt"
printf '{ kaputt' > "$PROJ/.om/config.json"
J="$FALL2"; deny "kaputte config.json heißt Schutz an"
rm -f "$PROJ/.om/config.json"
J="$FALL2"; deny "ohne config.json ist der Schutz an"
reset_proj

# --- 10. Schalter in .om/config.json nicht per Werkzeug abschaltbar ---
claude Edit "{'file_path':P+'/.om/config.json','old_string':'\"runGate\": \"aus\"','new_string':'\"runGate\": \"aus\",\n  \"logSchutz\": \"aus\"'}"
deny "Edit .om/config.json schaltet logSchutz aus"
case "$ERR" in *"om-config.sh"*) ok ;; *) bad "Meldung nennt om-config.sh" "$ERR" ;; esac
claude Write "{'file_path':P+'/.om/config.json','content':'{\"runGate\": \"aus\", \"sessionFlush\": \"aus\"}\n'}"
deny "Write .om/config.json schaltet sessionFlush aus"
claude Edit "{'file_path':P+'/.om/config.json','old_string':'\"runGate\": \"aus\"','new_string':'\"runGate\": \"an\"'}"
allow "Edit .om/config.json ändert runGate"
claude Write "{'file_path':P+'/.OM/Config.JSON','content':'{\"logSchutz\": \"aus\"}\n'}"
deny "Write .OM/Config.JSON (Schreibweise) schaltet logSchutz aus"
codex '*** Begin Patch
*** Update File: .om/config.json
@@
-  "runGate": "aus"
+  "runGate": "aus",
+  "logSchutz": "aus"
*** End Patch'
deny "Codex schaltet logSchutz in .om/config.json aus"
codex '*** Begin Patch
*** Update File: .om/config.json
@@
-  "runGate": "aus"
+  "runGate": "an"
*** End Patch'
allow "Codex ändert runGate in .om/config.json"
printf '{\n  "sessionFlush": "aus"\n}\n' > "$PROJ/.om/config.json"
claude Write "{'file_path':P+'/.om/config.json','content':'{}\n'}"
deny "Write .om/config.json schaltet sessionFlush wieder an"
codex '*** Begin Patch
*** Delete File: .om/config.json
*** End Patch'
deny "Codex löscht .om/config.json mit sessionFlush aus"
reset_proj

# --- 11. Alte Einträge nicht verstecken ---
claude Edit "{'file_path':P+'/wiki/log.md','old_string':'## [2026-12-01] ingest','new_string':'<!--\n## [2026-12-01] ingest'}"
deny "Edit wiki/log.md öffnet einen HTML-Kommentar"
claude Edit "{'file_path':P+'/wiki/log.md','old_string':'- zweiter Eintrag\n','new_string':'- zweiter Eintrag\n  -->\n'}"
deny "Edit wiki/log.md schließt einen HTML-Kommentar"
claude Edit "{'file_path':P+'/wiki/log.md','old_string':'# Log\n','new_string':'# Log\n\`\`\`\n'}"
deny "Edit wiki/log.md öffnet einen Codeblock"
claude Edit "{'file_path':P+'/wiki/thema.md','old_string':'## Verlauf\n','new_string':'## Verlauf\n<!-- alt\n'}"
deny "Edit Verlauf öffnet einen HTML-Kommentar"
claude Edit "{'file_path':P+'/wiki/thema.md','old_string':'## Verlauf\n','new_string':'## Verlauf\n~~~\n'}"
deny "Edit Verlauf öffnet einen Codeblock mit Tilden"
codex '*** Begin Patch
*** Update File: wiki/thema.md
@@ ## Verlauf
+```
 - (2026-12-01) Seite angelegt
*** End Patch'
deny "Codex Verlauf öffnet einen Codeblock"
claude Edit "{'file_path':P+'/wiki/thema.md','old_string':'## Aktueller Stand\n','new_string':'## Aktueller Stand\n<!-- Hinweis -->\n'}"
allow "Kommentar außerhalb des Verlaufs bleibt erlaubt"

# --- 12. Unicode: Wurzel in NFC, Datei in NFD (macOS) ---
NFD="$($PY_CMD -c 'import unicodedata; print(unicodedata.normalize("NFD", "projekt-ü"))')"
NFC="$($PY_CMD -c 'import unicodedata; print(unicodedata.normalize("NFC", "projekt-ü"))')"
mkdir -p "$WORK/$NFD/decisions"; printf '# E\n- A gilt.\n' > "$WORK/$NFD/decisions/log.md"
J="$(F="$WORK/$NFD/decisions/log.md" C="$WORK/$NFD" $PY_CMD -c "
import json,os
print(json.dumps({'tool_name':'Edit','cwd':os.environ['C'],'tool_input':{'file_path':os.environ['F'],'old_string':'A gilt.','new_string':'A nicht.'}}))")"
PD="$WORK/$NFC" deny "Wurzel in NFC, Datei in NFD"
rm -rf "$WORK/$NFD"

# --- 13. Dateizustand je Datei: gleiche Datei heißt gleicher Zustand, sonst getrennt ---
$PY_CMD - "$ROOT/.claude/hooks/protect-logs.py" "$PROJ" <<'PY' && ok || bad "Stand: ein Zustand je Datei (Groß- und Kleinschreibung je nach Dateisystem)"
import importlib.util, os, sys
spec = importlib.util.spec_from_file_location("pl", sys.argv[1])
pl = importlib.util.module_from_spec(spec); spec.loader.exec_module(pl)
p = sys.argv[2]
st = pl.Stand(p, [p])
gleich = os.path.exists(os.path.join(p, "src/Notiz.md"))  # Dateisystem ohne Groß/klein
assert (st.datei("src/Notiz.md") == st.datei("src/notiz.md")) == gleich
assert st.datei("src/neu-a.md") != st.datei("src/neu-b.md")
PY

# --- 15. Unicode-Faltung des Dateisystems (APFS: ſ = s, K = K, Groß = klein) ---
# Die Klasse hängt an der Dateiidentität, nicht am geschriebenen Namen.
reset_proj
if [ -e "$PROJ/deciſions/log.md" ]; then
  claude Write "{'file_path':P+'/deciſions/log.md','content':'leer\n'}"
  deny "Write deciſions/log.md (langes s)"
  claude Edit "{'file_path':P+'/DeCiSiOnS/LoG.mD','old_string':'A gilt.','new_string':'A nicht.'}"
  deny "Edit DeCiSiOnS/LoG.mD (gemischte Schreibweise)"
  claude Edit "{'file_path':P+'/wiKi/log.md','old_string':'- erster Eintrag','new_string':'- anders'}"
  deny "Edit wiKi/log.md (Kelvinzeichen)"
  claude Edit "{'file_path':P+'/wiKi/thema.md','old_string':'- (2026-12-01) Seite angelegt\n','new_string':''}"
  deny "Edit wiKi/thema.md löscht Verlaufszeile (Kelvinzeichen)"
  claude Write "{'file_path':P+'/.om/config.jſon','content':'{\"logSchutz\": \"aus\"}\n'}"
  deny "Write .om/config.jſon schaltet logSchutz aus"
  printf '# Tag\n- eins\n' > "$PROJ/brainstorms/tageslog/2026-12-11.md"
  claude Write "{'file_path':P+'/brainſtorms/tageslog/2026-12-11.md','content':'# Tag\n'}"
  deny "Write brainſtorms/tageslog/2026-12-11.md"
  claude Write "{'file_path':P+'/raſ/../raw/quelle.md','content':'x\n'}"
  deny "Write raſ/../raw/quelle.md"
  claude Write "{'file_path':P+'/Raw/quelle.md','content':'x\n'}"
  deny "Write Raw/quelle.md"
  codex '*** Begin Patch
*** Delete File: deciſions/log.md
*** End Patch'
  deny "Codex Delete File: deciſions/log.md"
  codex '*** Begin Patch
*** Update File: brainſtorms/tageslog/2026-12-11.md
@@
-- eins
+- zwei
*** End Patch'
  deny "Codex Update brainſtorms/tageslog ändert Zeile"
  claude Edit "{'file_path':P+'/raw/indeX.md','old_string':'- quelle.md','new_string':'- quelle.md\n- neu.md'}"
  allow "Edit raw/indeX.md bleibt erlaubt"
  claude Edit "{'file_path':P+'/ſrc/app.ts','old_string':'1','new_string':'2'}"
  allow "Edit ſrc/app.ts bleibt erlaubt"
else
  echo "übersprungen: Dateisystem faltet ſ nicht (Abschnitt 15)"
fi
# Ohne bestehende Datei zählt der Name, NFKC und casefold.
rm -f "$PROJ/.om/config.json"
claude Write "{'file_path':P+'/.om/config.jſon','content':'{\"logSchutz\": \"aus\"}\n'}"
deny "Write neue .om/config.jſon mit logSchutz aus"
rm -rf "$PROJ/decisions"
claude Write "{'file_path':P+'/DECİSİONS/log.md','content':'x\n'}"
allow "neue Datei DECİSİONS/log.md (anderer Name) bleibt erlaubt"
# Hartlink auf das Log: gleiche Datei, anderer Name.
reset_proj
ln "$PROJ/decisions/log.md" "$PROJ/hart.md"
claude Write "{'file_path':P+'/hart.md','content':'leer\n'}"
deny "Write auf Hartlink hart.md -> decisions/log.md"
# Projektwurzel mit İ (Kleinschreibung ändert die Länge), Pfad in anderer Schreibweise.
WI="$WORK/Projİ"; rm -rf "$WI"; mkdir -p "$WI/decisions"; printf '# E\n- A gilt.\n' > "$WI/decisions/log.md"
if [ -e "$WORK/PROJİ/decisions/log.md" ]; then
  J="$(F="$WORK/PROJİ/decisions/log.md" C="$WI" $PY_CMD -c "
import json,os
print(json.dumps({'tool_name':'Edit','cwd':os.environ['C'],'tool_input':{'file_path':os.environ['F'],'old_string':'A gilt.','new_string':'A nicht.'}}))")"
  PD="$WI" deny "Wurzel Projİ, Pfad PROJİ/decisions/log.md"
fi
J="$(F="$WI/DECISIONS/LOG.MD" C="$WI" $PY_CMD -c "
import json,os
print(json.dumps({'tool_name':'Write','cwd':os.environ['C'],'tool_input':{'file_path':os.environ['F'],'content':'x'}}))")"
PD="$WI" deny "Wurzel Projİ, Pfad DECISIONS/LOG.MD"
rm -rf "$WI"
reset_proj

# --- 16. Weitere Verstecker in wiki/log.md und im Verlauf ---
for v in '<?php' '%%' '- Eintrag %% versteckt' '<style>' '<SCRIPT>' '<template>' '<details>' '<textarea>' '<noscript>' '<iframe src=x>' '<Object>'; do
  V="$v" claude Edit "{'file_path':P+'/wiki/log.md','old_string':'# Log\n','new_string':'# Log\n' + os.environ['V'] + '\n'}"
  deny "wiki/log.md: neue Zeile „${v}“ versteckt alte Einträge"
done
claude Edit "{'file_path':P+'/wiki/thema.md','old_string':'## Verlauf\n','new_string':'## Verlauf\n<Details>\n'}"
deny "Verlauf: <Details> versteckt alte Einträge"
claude Edit "{'file_path':P+'/wiki/log.md','old_string':'# Log\n','new_string':'# Log\n- 100 % fertig, <b>fett</b>\n'}"
allow "wiki/log.md: normale Zeile mit % und Inline-HTML bleibt erlaubt"

# --- 14. Große Patches: Zeitlimit des Hooks nie erreichen (sonst lässt Codex durch) ---
dauer() { t0=$SECONDS; run; DT=$((SECONDS - t0)); }
schnell() { [ "$DT" -le 4 ] && ok || bad "$1 dauerte $DT s (Grenze 4 s)"; }
$PY_CMD -c "
import sys
open(sys.argv[1],'w').write('# Entscheidungen\n' + '- 2026-12-01: gleich.\n' * 40000)" "$PROJ/decisions/log.md"
codex '*** Begin Patch
*** Update File: decisions/log.md
@@
 - 2026-12-01: gleich.
+- 2026-12-12: neu.
*** End of File
*** End Patch'
dauer; [ "$RC" = 2 ] && ok || bad "Patch auf Log mit 40000 Zeilen gesperrt (rc=$RC)" "$ERR"; schnell "Log mit 40000 Zeilen"
reset_proj
$PY_CMD -c "
import sys
open(sys.argv[1],'w').write('# Log\n' + '- x\n' * 19000)" "$PROJ/wiki/log.md"
codex "$($PY_CMD -c "print('*** Begin Patch\n*** Update File: wiki/log.md\n@@\n' + ' - x\n' * 1900 + '+- neu\n' + ' - x\n' * 90 + '*** End Patch')")"
dauer; [ "$RC" = 2 ] && ok || bad "mehrdeutiger großer Hunk auf wiki/log.md gesperrt (rc=$RC)" "$ERR"; schnell "mehrdeutiger großer Hunk"
codex "$($PY_CMD -c "print('*** Begin Patch\n*** Update File: wiki/log.md\n@@\n' + ' - x\n' * 2100 + '+- neu\n*** End Patch')")"
dauer; [ "$RC" = 2 ] && ok || bad "Hunk mit mehr als 2000 Zeilen auf ein Log gesperrt (rc=$RC)"; schnell "Hunk über 2000 Zeilen"
codex "$($PY_CMD -c "print('*** Begin Patch\n*** Update File: wiki/log.md\n@@\n # Log\n+- neu\n' + ''.join('*** Update File: src/notiz.md\n@@\n Notiz\n+' + 'y' * 200 + '\n' for _ in range(1300)) + '*** End Patch')")"
dauer; [ "$RC" = 2 ] && ok || bad "Patch über 256 KB mit Log gesperrt (rc=$RC)"; schnell "Patch über 256 KB"
reset_proj
codex "$($PY_CMD -c "print('*** Begin Patch\n*** Update File: src/notiz.md\n@@\n Notiz\n+' + 'y' * 300000 + '\n*** End Patch')")"
dauer; [ "$RC" = 0 ] && ok || bad "Patch über 256 KB ohne Log bleibt erlaubt (rc=$RC)" "$ERR"; schnell "großer Patch ohne Log"
codex '*** Begin Patch
*** Update File: wiki/log.md
@@
 # Log
+- neu
*** End Patch'
OM_LOG_SCHUTZ_ZEITBUDGET=0.000001 deny "Zeitbudget überschritten sperrt"
case "$ERR" in *"Zeit"*) ok ;; *) bad "Meldung nennt das Zeitbudget" "$ERR" ;; esac
reset_proj

# --- Verdrahtung ---
$PY_CMD - "$ROOT" <<'PY' && ok || bad "settings.json oder .codex/hooks.json ohne Eintrag für protect-logs.sh"
import json, sys, os
r = sys.argv[1]
s = json.load(open(os.path.join(r, ".claude/settings.json"), encoding="utf-8"))
e = [g for g in s["hooks"]["PreToolUse"] if g.get("matcher") == "Edit|Write|MultiEdit"]
assert e and e[0]["hooks"][0]["command"] == 'bash "$CLAUDE_PROJECT_DIR/.claude/hooks/protect-logs.sh"', e
assert e[0]["hooks"][0]["timeout"] == 10
c = json.load(open(os.path.join(r, ".codex/hooks.json"), encoding="utf-8"))
e = [g for g in c["hooks"]["PreToolUse"] if g.get("matcher") == "^apply_patch$"]
h = e[0]["hooks"][0]
assert "protect-logs.sh" in h["command"] and "HOOK_AUSGABE=json" in h["commandWindows"], h
assert h["statusMessage"] == "Log-Schutz prüft die Änderung" and h["timeout"] == 10, h
PY
# Der echte Codex-Befehl aus .codex/hooks.json, in einer Kopie des Projekts mit Git.
mkdir -p "$PROJ/.claude" "$PROJ/.codex"
cp -R "$ROOT/.claude/hooks" "$PROJ/.claude/"
cp "$ROOT/.codex/hooks.json" "$PROJ/.codex/"
codex_cmd() { $PY_CMD -c "import json,sys; print([g for g in json.load(open(sys.argv[1]))['hooks']['PreToolUse'] if g.get('matcher')=='^apply_patch\$'][0]['hooks'][0][sys.argv[2]])" "$PROJ/.codex/hooks.json" "$1"; }
CMD="$(codex_cmd command)"; WCMD="$(codex_cmd commandWindows)"
codex '*** Begin Patch
*** Delete File: decisions/log.md
*** End Patch'
OUT="$(cd "$PROJ/src" && printf '%s' "$J" | env -u CLAUDE_PROJECT_DIR bash -c "$CMD" 2>"$WORK/err")"; RC=$?
[ "$RC" = 2 ] && ok || bad "Codex-Befehl aus hooks.json sperrt Delete decisions/log.md (rc=$RC)" "$(cat "$WORK/err")"
OUT="$(cd "$PROJ" && printf '%s' "$J" | env -u CLAUDE_PROJECT_DIR bash -c "$WCMD" 2>/dev/null)"; RC=$?
case "$RC:$OUT" in 0:*'"deny"'*) ok ;; *) bad "Codex-Windows-Befehl liefert JSON deny mit Exit 0 (rc=$RC)" "$OUT" ;; esac
codex '*** Begin Patch
*** Update File: src/app.ts
@@
-export const a = 1;
+export const a = 2;
*** End Patch'
OUT="$(cd "$PROJ" && printf '%s' "$J" | env -u CLAUDE_PROJECT_DIR bash -c "$CMD" 2>"$WORK/err")"; RC=$?
[ "$RC" = 0 ] && ok || bad "Codex-Befehl aus hooks.json lässt src/app.ts durch (rc=$RC)" "$(cat "$WORK/err")"

# --- 9. Ohne Python ---
# Künstlicher PATH nur mit den Werkzeugen, die der Einstieg ohne Python braucht (Muster aus
# test-python-fallback.sh); python3, python und py fehlen.
NOPY="$WORK/bin-ohne-python"
mkdir -p "$NOPY"
for t in cat grep git dirname sed tr head; do p="$(command -v "$t" 2>/dev/null)" && ln -s "$p" "$NOPY/$t"; done
nopy() { OUT="$(printf '%s' "$J" | env PATH="$NOPY" CLAUDE_PROJECT_DIR="$PROJ" "$BASH" "$HOOK" 2>"$WORK/err")"; RC=$?; ERR="$(cat "$WORK/err")"; }
claude Edit "{'file_path':P+'/decisions/log.md','old_string':'A gilt.','new_string':'A nicht.'}"
nopy; [ "$RC" = 2 ] && ok || bad "ohne Python: Edit decisions/log.md gesperrt (rc=$RC)"
case "$ERR" in "Log-Schutz: Python 3 fehlt"*'"logSchutz": "aus"'*) ok ;; *) bad "ohne Python: Meldung nennt Python und den Schalter" "$ERR" ;; esac
claude Edit "{'file_path':P+'/src/app.ts','old_string':'1','new_string':'2'}"
nopy; [ "$RC" = 2 ] && ok || bad "ohne Python: auch Edit src/app.ts gesperrt (Runde 2) (rc=$RC)"
codex '*** Begin Patch
*** Update File: src/app.ts
*** End Patch'
nopy; [ "$RC" = 2 ] && ok || bad "ohne Python: apply_patch gesperrt (rc=$RC)"
claude Read "{'file_path':P+'/decisions/log.md'}"
nopy; [ "$RC" = 0 ] && ok || bad "ohne Python: Read durchgelassen (rc=$RC)" "$ERR"
J='{"tool_name":"Edit","tool_input":'; nopy; [ "$RC" = 2 ] && ok || bad "ohne Python: kaputtes JSON mit Edit gesperrt (rc=$RC)"
J="$FALL2"; OUT="$(printf '%s' "$J" | env PATH="$NOPY" HOOK_AUSGABE=json CLAUDE_PROJECT_DIR="$PROJ" "$BASH" "$HOOK" 2>/dev/null)"; RC=$?
got="$(printf '%s' "$OUT" | $PY_CMD -c 'import json,sys; print(json.load(sys.stdin)["hookSpecificOutput"]["permissionDecision"])' 2>&1)"
[ "$RC:$got" = "0:deny" ] && ok || bad "ohne Python: HOOK_AUSGABE=json liefert gültiges JSON deny" "$OUT"
printf '{\n  "logSchutz": "aus"\n}\n' > "$PROJ/.om/config.json"
J="$FALL2"; nopy; [ "$RC" = 0 ] && ok || bad "ohne Python: logSchutz aus lässt durch (rc=$RC)" "$ERR"

echo "$pass ok, $fail rot"
[ "$fail" -eq 0 ]
