#!/usr/bin/env bash
# Tests für die Schutz-Hooks in Codex, Antigravity, Pi und OpenCode. Jedes Programm schickt
# sein eigenes JSON, in der Form aus seiner offiziellen Doku. Geprüft wird der echte
# Aufruf aus .codex/hooks.json und .agents/hooks.json, die Pi-Erweiterung
# .pi/extensions/schutz-hooks.ts (nur wenn Node TypeScript direkt laden kann) und das
# OpenCode-Plugin .opencode/plugins/schutz-hooks.js (mit Node).
# Lauf: bash .claude/hooks/tests/test-harness-hooks.sh
set -uo pipefail
# Der Schalter aus der eigenen Shell darf die Tests nicht abschalten.
unset OM_SCHUTZ_HOOK

ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
. "$ROOT/.claude/hooks/find-python.sh"
find_python || { echo "Python 3 fehlt, Test übersprungen (gesucht: python3, python, py -3)"; exit 0; }
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

pass=0; fail=0
ok()  { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); echo "FAIL: $1"; [ -n "${2:-}" ] && echo "      $2"; }

# Testprojekt mit eigenem Git, Kopie der Hooks und einem offenen Handoff.
PROJ="$WORK/projekt"
mkdir -p "$PROJ/.claude" "$PROJ/.codex" "$PROJ/.agents" "$PROJ/brainstorms/sessions"
cp -R "$ROOT/.claude/hooks" "$PROJ/.claude/"
cp "$ROOT/.codex/hooks.json" "$PROJ/.codex/"
cp "$ROOT/.agents/hooks.json" "$PROJ/.agents/"
printf -- '---\ntype: session-handoff\ntopic: Testthema\nstatus: aktiv\nupdated: 2026-11-20 10:00\n---\n' \
  > "$PROJ/brainstorms/sessions/2026-11-20-1000-testthema.md"
mkdir -p "$PROJ/brainstorms/tageslog"
printf 'erste Zeile\n' > "$PROJ/brainstorms/tageslog/2026-12-01.md"
printf 'hallo\n' > "$PROJ/README.md"
git -C "$PROJ" init -q -b feature 2>/dev/null || { git -C "$PROJ" init -q && git -C "$PROJ" checkout -q -b feature; }

# hook_cmds <hooks.json> <Ereignis> [<Werkzeug>]: die Befehle, die bei diesem Ereignis
# (und zu diesem Werkzeugnamen passenden matcher) laufen. Versteht beide Formate:
# Codex {"hooks": {Ereignis: [...]}} und Antigravity {name: {Ereignis: [...]}}.
# Mit HOOK_FIELD=commandWindows kommt der Befehl, den Codex unter Windows nimmt.
hook_cmds() {
  HOOK_FIELD="${HOOK_FIELD:-command}" $PY_CMD - "$1" "$2" "${3:-}" <<'PY'
import json, os, re, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
event, tool = sys.argv[2], sys.argv[3]
key = os.environ["HOOK_FIELD"]
blocks = [data["hooks"]] if "hooks" in data else [v for v in data.values() if isinstance(v, dict)]
for block in blocks:
    if block.get("enabled", True) is False:
        continue
    for group in block.get(event, []):
        matcher = group.get("matcher", "")
        if tool and matcher not in ("", "*") and not re.fullmatch(matcher.strip("^$"), tool):
            continue
        for handler in group.get("hooks", [group]):
            # Beide Hooks haben eigene Integrationstests. Jeder braucht stdin separat.
            if any(name in handler.get("command", "") for name in ("skills-auffrischen.sh", "mail-draft-only.sh", "lifecycle.sh")):
                continue
            print(handler.get(key, ""))
PY
}

# json <python-ausdruck>: baut das Eingabe-JSON nach J; P ist der Projektordner.
# Absichtlich nie als "$(json "{a,b}")": bash 3.2 löst {a,b} in dieser Schachtelung auf.
json() { J="$(P="$PROJ" $PY_CMD -c "import json,os; P=os.environ['P']; print(json.dumps($1))")"; }

# run <hooks.json> <Ereignis> <Werkzeug> <json>: setzt OUT, ERR und RC.
run() {
  local cmd
  cmd="$(hook_cmds "$1" "$2" "$3")"
  if [ -z "$cmd" ]; then OUT=""; ERR="kein Hook für $2/$3"; RC=99; return; fi
  # RUNNER: die Shell, in der das Programm den Befehl startet (Standard bash -c).
  OUT="$(cd "$PROJ" && printf '%s' "$4" | ${RUNNER:-bash -c} "$cmd" 2>"$WORK/err")"; RC=$?
  ERR="$(cat "$WORK/err")"
}

# field <json> <python-ausdruck auf d>: liest einen Wert aus der JSON-Antwort.
field() { printf '%s' "$1" | $PY_CMD -c "import json,sys; d=json.load(sys.stdin); print($2)" 2>/dev/null; }

# --- Codex (.codex/hooks.json) ---
CODEX="$PROJ/.codex/hooks.json"
codex_common="'session_id':'c1','transcript_path':None,'cwd':P,'model':'gpt-5.5','permission_mode':'default'"

json "{$codex_common,'hook_event_name':'SessionStart','source':'startup'}"; run "$CODEX" SessionStart "" "$J"
case "$OUT" in *"testthema.md"*"Biete"*) ok ;; *) bad "Codex SessionStart zeigt offenen Handoff" "$OUT $ERR" ;; esac
json "{$codex_common,'hook_event_name':'SessionStart','source':'resume'}"; run "$CODEX" SessionStart "" "$J"
[ -z "$OUT" ] && ok || bad "Codex SessionStart bei resume still" "$OUT"

codex_bash() { # codex_bash <befehl> <erwarteter Exitcode>
  CMD="$1" json "{$codex_common,'hook_event_name':'PreToolUse','turn_id':'t1','tool_name':'Bash','tool_use_id':'u1','tool_input':{'command':os.environ['CMD']}}"; run "$CODEX" PreToolUse Bash "$J"
  [ "$RC" = "$2" ] && ok || bad "Codex PreToolUse '$1': Exitcode $RC statt $2" "$ERR"
}
codex_bash 'git reset --hard' 2
codex_bash 'rm -rf ~' 2
codex_bash 'cat .env.local' 2
codex_bash 'git status' 0
codex_bash 'ls -la' 0
case "$ERR" in "") ok ;; *) bad "Codex: erlaubter Befehl ohne Meldung" "$ERR" ;; esac
codex_bash 'git reset --hard' 2
case "$ERR" in *"Gesperrt vom Hook"*) ok ;; *) bad "Codex: Sperrgrund auf stderr" "$ERR" ;; esac

# --- Codex unter Windows (Feld commandWindows) ---
# Codex startet Hooks unter Windows mit cmd.exe oder PowerShell, nicht mit bash. Der Befehl
# in commandWindows darf deshalb nur Zeichen enthalten, die dort nichts bedeuten, und ruft
# bash über einen Git-Alias auf (git liegt unter Windows im PATH, bash oft nicht).
# PowerShell macht aus Exitcode 2 eine 1 (Codex-Issue 54072). Deshalb sperrt der Hook dort
# mit JSON auf stdout (permissionDecision deny) und Exitcode 0, unabhängig von der Shell.
# Geprüft wird er hier mit bash, mit sh und, falls installiert, mit PowerShell (pwsh).
win_cmds="$(HOOK_FIELD=commandWindows hook_cmds "$CODEX" SessionStart; HOOK_FIELD=commandWindows hook_cmds "$CODEX" PreToolUse Bash)"
[ "$(printf '%s\n' "$win_cmds" | grep -c .)" = 2 ] && ok || bad "Codex: commandWindows fehlt bei SessionStart oder PreToolUse" "$win_cmds"
case "$win_cmds" in *'$'* | *"'"* | *'%'* | *'&'* | *'|'* | *';'* | *'`'*) bad "Codex: commandWindows enthält Zeichen, die cmd.exe oder PowerShell auswerten" "$win_cmds" ;; *) ok ;; esac
win_runners="bash -c|sh -c"
command -v pwsh >/dev/null 2>&1 && win_runners="$win_runners|pwsh -NoProfile -NonInteractive -Command"
IFS='|' read -r -a win_list <<<"$win_runners"
for RUNNER in "${win_list[@]}"; do
  json "{$codex_common,'hook_event_name':'SessionStart','source':'startup'}"; HOOK_FIELD=commandWindows run "$CODEX" SessionStart "" "$J"
  case "$OUT" in *"testthema.md"*"Biete"*) ok ;; *) bad "Codex Windows ($RUNNER) SessionStart zeigt offenen Handoff" "$OUT $ERR" ;; esac
  for c in 'git reset --hard:deny' 'cat .env.local:deny' 'git status:allow'; do
    CMD="${c%:*}" json "{$codex_common,'hook_event_name':'PreToolUse','turn_id':'t1','tool_name':'Bash','tool_use_id':'u1','tool_input':{'command':os.environ['CMD']}}"
    HOOK_FIELD=commandWindows run "$CODEX" PreToolUse Bash "$J"
    [ "$RC" = 0 ] && ok || bad "Codex Windows ($RUNNER) '${c%:*}': Exitcode $RC statt 0" "$ERR"
    if [ "${c##*:}" = deny ]; then
      case "$(field "$OUT" "d['hookSpecificOutput']['permissionDecision'] + ' ' + d['hookSpecificOutput']['permissionDecisionReason']")" in
        "deny Gesperrt vom Hook"*) ok ;; *) bad "Codex Windows ($RUNNER) '${c%:*}': JSON mit deny erwartet" "$OUT $ERR" ;; esac
    else
      [ -z "$OUT" ] && ok || bad "Codex Windows ($RUNNER) '${c%:*}': erlaubt heißt keine Ausgabe" "$OUT"
    fi
  done
done
unset RUNNER

# Echte Hook-Befehle mit einem lokalen Prettier, der nur Dateinamen protokolliert.
mkdir -p "$PROJ/node_modules/.bin" "$PROJ/src" "$PROJ/wiki"
printf '%s\n' '#!/usr/bin/env bash' 'echo "${!#}" | sed "s#^.*/src/#src/#" >> formatiert' > "$PROJ/node_modules/.bin/prettier"
chmod +x "$PROJ/node_modules/.bin/prettier"
touch "$PROJ/src/a.ts" "$PROJ/src/ä b.ts" "$PROJ/wiki/log.md" "$WORK/fremd.ts"
ln -s "$WORK/fremd.ts" "$PROJ/src/link.ts"
patch='*** Begin Patch\n*** Add File: a.ts\n+neu\n*** Update File: alt.ts\n*** Move to: ä b.ts\n@@\n-alt\n+neu\n*** Delete File: weg.ts\n*** Add File: link.ts\n+x\n*** Add File: '
json "{$codex_common,'cwd':P+'/src','hook_event_name':'PostToolUse','tool_name':'apply_patch','tool_input':{'command':'$patch'+P+'/wiki/log.md\n+x\n*** End Patch'}}"
for feld in command commandWindows; do
  : > "$PROJ/formatiert"
  HOOK_FIELD="$feld" run "$CODEX" PostToolUse apply_patch "$J"
  [ "$RC" = 0 ] && [ "$(cat "$PROJ/formatiert")" = "$(printf '%s\n' "src/a.ts" "src/ä b.ts")" ] && ok || bad "Codex $feld formatiert nur neue und verschobene Ziele" "$ERR"
done

# --- Antigravity (.agents/hooks.json) ---
AGY="$PROJ/.agents/hooks.json"
agy_common="'conversationId':'ec33ebf9-0cba-4100-8142-c61503f6c587','workspacePaths':[P],'transcriptPath':'/x/transcript.jsonl','artifactDirectoryPath':'/x','modelName':'gemini-3.6-flash-medium'"

json "{$agy_common}"; run "$AGY" SessionStart "" "$J"
msg="$(field "$OUT" "d['injectSteps'][0]['systemMessage']['systemMessage']")"
case "$msg" in *"testthema.md"*"Biete"*) ok ;; *) bad "Antigravity SessionStart: injectSteps mit offenem Handoff" "$OUT $ERR" ;; esac
json "{$agy_common}"; cmd="$(hook_cmds "$AGY" SessionStart)"
OUT="$(cd "$PROJ" && printf '%s' "$J" | HANDOFF_HINWEIS=aus bash -c "$cmd")"
[ "$(field "$OUT" "d")" = "{}" ] && ok || bad "Antigravity SessionStart ohne Liste: {}" "$OUT"

agy_tool() { # agy_tool <werkzeug> <args als python-dict> <allow|deny> <name>
  json "{$agy_common,'toolCall':{'name':'$1','args':$2},'stepIdx':3}"; run "$AGY" PreToolUse "$1" "$J"
  local decision
  decision="$(field "$OUT" "d['decision']")"
  [ "$decision" = "$3" ] && ok || bad "Antigravity $4: '$decision' statt '$3'" "$OUT $ERR"
}
agy_tool run_command "{'CommandLine':'git reset --hard','Cwd':P,'WaitMsBeforeAsync':5000}" deny "git reset --hard"
agy_tool run_command "{'CommandLine':'rm -rf \"\$HOME\"','Cwd':P,'WaitMsBeforeAsync':5000}" deny "rm -rf mit Anführungszeichen"
agy_tool run_command "{'CommandLine':'git push --force origin main','Cwd':P,'WaitMsBeforeAsync':5000}" deny "force push"
agy_tool run_command "{'CommandLine':'ls -la','Cwd':P,'WaitMsBeforeAsync':5000}" allow "ls -la"
agy_tool view_file "{'AbsolutePath':P+'/.env.local'}" deny "view_file .env.local"
agy_tool view_file "{'AbsolutePath':P+'/README.md','StartLine':1}" allow "view_file README.md"
agy_tool grep_search "{'SearchPath':P+'/.env','Query':'KEY'}" deny "grep_search in .env"
agy_tool grep_search "{'SearchPath':P,'Query':'KEY'}" allow "grep_search im Projekt"
agy_tool read_file "{'Path':P+'/.env'}" deny "read_file .env"
agy_tool read_file "{'Path':P+'/.env.local','StartLine':1,'EndLine':5}" deny "read_file .env.local"
agy_tool read_file "{'Path':P+'/README.md','StartLine':1}" allow "read_file README.md"

# Log-Schutz für write_file und edit_file (pre-edit), dieselben Regeln wie bei Claude Code.
TL="P+'/brainstorms/tageslog/2026-12-01.md'"
agy_tool edit_file "{'Path':$TL,'Target':'erste Zeile','Replacement':'geändert'}" deny "edit_file ändert eine Zeile im Tageslog"
case "$(field "$OUT" "d['reason']")" in "Log-Schutz: "*) ok ;; *) bad "Antigravity: Grund kommt aus protect-logs.sh" "$OUT" ;; esac
agy_tool edit_file "{'Path':$TL,'Target':'erste Zeile\n','Replacement':'erste Zeile\nzweite Zeile\n'}" allow "edit_file hängt ans Tageslog an"
agy_tool write_file "{'Path':$TL,'Content':'zweite Zeile\n','Append':True}" allow "write_file mit Append ans Tageslog"
agy_tool write_file "{'Path':$TL,'Content':'neu\n','Overwrite':True}" deny "write_file überschreibt das Tageslog"
agy_tool write_file "{'Path':P+'/brainstorms/tageslog/2026-12-02.md','Content':'neu\n','Append':True}" allow "write_file mit Append legt ein neues Tageslog an"
agy_tool write_file "{'Path':P+'/src/neu.ts','Content':'x'}" allow "write_file neue Datei"
agy_tool edit_file "{'Path':P+'/README.md','Target':'hallo','Replacement':'servus'}" allow "edit_file README.md"
# Jeder Fehler im Prüfpfad wird zu deny: kaputtes JSON, kaputtes Python, kein Python.
cmd="$(hook_cmds "$AGY" PreToolUse edit_file)"
OUT="$(cd "$PROJ" && printf '{"toolCall":{"name":"edit_file","args":' | bash -c "$cmd" 2>&1)"
[ "$(field "$OUT" "d['decision']")" = deny ] && ok || bad "Antigravity: kaputtes JSON bei edit_file wird abgelehnt" "$OUT"
mkdir -p "$WORK/py-kaputt"
printf '#!/bin/sh\ncase "$*" in *version_info*) exit 0 ;; esac\nexit 1\n' > "$WORK/py-kaputt/python3"
chmod +x "$WORK/py-kaputt/python3"
json "{$agy_common,'toolCall':{'name':'edit_file','args':{'Path':P+'/README.md','Target':'hallo','Replacement':'x'}}}"
OUT="$(cd "$PROJ" && printf '%s' "$J" | PATH="$WORK/py-kaputt:$PATH" bash -c "$cmd" 2>&1)"
[ "$(field "$OUT" "d['decision']")" = deny ] && ok || bad "Antigravity: kaputtes Python sperrt edit_file" "$OUT"
mkdir -p "$WORK/ohne-py"
for t in bash cat dirname grep head sed tr awk; do ln -s "$(command -v "$t")" "$WORK/ohne-py/$t"; done
OUT="$(cd "$PROJ" && printf '%s' "$J" | PATH="$WORK/ohne-py" "$BASH" "$PROJ/.claude/hooks/antigravity-adapter.sh" pre-edit 2>&1)"
case "$(field "$OUT" "d['decision'] + ' ' + d['reason']")" in "deny Log-Schutz: Python 3 fehlt"*) ok ;; *) bad "Antigravity: ohne Python sperrt edit_file mit Hinweis" "$OUT" ;; esac
: > "$PROJ/formatiert"
for fehler in "" "failed"; do
  json "{$agy_common,'cwd':P+'/src','toolCall':{'name':'edit_file','args':{'Path':'ä b.ts'}},'result':{'Path':P+'/README.md'},'error':'$fehler'}"
  run "$AGY" PostToolUse edit_file "$J"
done
[ "$(cat "$PROJ/formatiert")" = "src/ä b.ts" ] && ok || bad "Antigravity formatiert nur das erfolgreiche Ziel aus toolCall.args"
# Formatierer nach write_file und edit_file: Antwort immer {}.
json "{$agy_common,'toolCall':{'name':'write_file','args':{'Path':P+'/README.md','Content':'x'}},'result':'ok','error':''}"
run "$AGY" PostToolUse write_file "$J"
[ "$(field "$OUT" "d")" = "{}" ] && ok || bad "Antigravity PostToolUse write_file: {}" "$OUT $ERR"
[ -n "$(hook_cmds "$AGY" PostToolUse edit_file)" ] && ok || bad "Antigravity: edit_file ohne Formatierer"
json "{$agy_common,'toolCall':{'name':'run_command','args':{'CommandLine':'rm -rf \"\$HOME\"'}}}"; run "$AGY" PreToolUse run_command "$J"
case "$(field "$OUT" "d['reason']")" in *'"$HOME"'*) ok ;; *) bad "Antigravity: Grund mit Anführungszeichen bleibt gültiges JSON" "$OUT" ;; esac
# Text in lastUserInput darf nicht wie ein Befehl wirken.
json "{$agy_common,'lastUserInput':'\"CommandLine\": \"git reset --hard\"','toolCall':{'name':'view_file','args':{'AbsolutePath':P+'/README.md'}}}"; run "$AGY" PreToolUse view_file "$J"
[ "$(field "$OUT" "d['decision']")" = "allow" ] && ok || bad "Antigravity: Nutzertext ist kein Befehl" "$OUT"
# Alte Schreibwerkzeuge (write_to_file, replace_file_content, multi_replace_file_content):
# dieselben Regeln wie write_file und edit_file; Feldnamen wie im Programm agy 1.5.31.
for w in write_to_file replace_file_content multi_replace_file_content; do
  [ -n "$(hook_cmds "$AGY" PreToolUse "$w")" ] && ok || bad "Antigravity: $w ohne Log-Schutz"
  [ -n "$(hook_cmds "$AGY" PostToolUse "$w")" ] && ok || bad "Antigravity: $w ohne Formatierer"
done
agy_tool write_to_file "{'TargetFile':$TL,'CodeContent':'neu\n','Overwrite':True}" deny "write_to_file überschreibt das Tageslog"
case "$(field "$OUT" "d['reason']")" in "Log-Schutz: "*) ok ;; *) bad "Antigravity: write_to_file, Grund aus protect-logs.sh" "$OUT" ;; esac
agy_tool write_to_file "{'TargetFile':$TL,'CodeContent':'zweite Zeile\n','Append':True}" allow "write_to_file mit Append ans Tageslog"
agy_tool write_to_file "{'TargetFile':P+'/src/alt.ts','CodeContent':'x','Overwrite':False}" allow "write_to_file neue Datei"
agy_tool replace_file_content "{'TargetFile':$TL,'ReplacementChunks':[{'TargetContent':'erste Zeile','ReplacementContent':'geändert','AllowMultiple':False,'StartLine':1,'EndLine':1}]}" deny "replace_file_content ändert eine Zeile im Tageslog"
agy_tool replace_file_content "{'TargetFile':$TL,'ReplacementChunks':[{'TargetContent':'erste Zeile\n','ReplacementContent':'erste Zeile\nzweite Zeile\n'}]}" allow "replace_file_content hängt ans Tageslog an"
agy_tool replace_file_content "{'TargetFile':$TL,'TargetContent':'erste Zeile','ReplacementContent':'geändert'}" deny "replace_file_content, ältere flache Form"
agy_tool replace_file_content "{'TargetFile':P+'/README.md','ReplacementChunks':[{'TargetContent':'hallo','ReplacementContent':'servus'}]}" allow "replace_file_content README.md"
agy_tool multi_replace_file_content "{'TargetFile':$TL,'ReplacementChunks':[{'TargetContent':'erste','ReplacementContent':'erste'},{'TargetContent':'Zeile','ReplacementContent':'Satz'}]}" deny "multi_replace_file_content ändert das Tageslog"
agy_tool multi_replace_file_content "{'TargetFile':P+'/README.md','ReplacementChunks':[{'TargetContent':'hallo','ReplacementContent':'servus'},{'TargetContent':'\n','ReplacementContent':'!\n'}]}" allow "multi_replace_file_content README.md"
# Unlesbar heißt gesperrt, auch außerhalb der Logs.
agy_tool multi_replace_file_content "{'TargetFile':P+'/README.md','ReplacementChunks':'kaputt'}" deny "multi_replace_file_content mit unlesbaren Ersetzungen"
agy_tool replace_file_content "{'TargetFile':P+'/README.md','ReplacementChunks':[{'TargetContent':1,'ReplacementContent':'x'}]}" deny "replace_file_content mit Zahl statt Text"
agy_tool replace_file_content "{'ReplacementChunks':[{'TargetContent':'a','ReplacementContent':'b'}]}" deny "replace_file_content ohne TargetFile"
agy_tool write_to_file "{'TargetFile':P+'/README.md'}" deny "write_to_file ohne CodeContent"
# send_command_input (und manage_task mit Input): Eingabe in ein laufendes Terminal ist ein Befehl.
agy_tool send_command_input "{'CommandId':'c1','Input':'git reset --hard\n','WaitMs':1000}" deny "send_command_input mit git reset --hard"
agy_tool send_command_input "{'CommandId':'c1','Input':'cat .env.local\n'}" deny "send_command_input liest .env.local"
agy_tool send_command_input "{'CommandId':'c1','Input':'ls\n'}" allow "send_command_input mit ls"
agy_tool send_command_input "{'CommandId':'c1','Terminate':True}" allow "send_command_input ohne Eingabe"
agy_tool manage_task "{'Action':'send_input','TaskId':'t1','Input':'rm -rf ~'}" deny "manage_task send_input mit rm -rf ~"
# grep_search: Dateimuster aus Includes gehen als glob an den Hook.
agy_tool grep_search "{'SearchPath':P,'Query':'KEY','Includes':['.env*']}" deny "grep_search mit Includes .env*"
agy_tool grep_search "{'SearchPath':P,'Query':'KEY','Includes':['*.md','**/.env.local']}" deny "grep_search, zweites Muster trifft .env.local"
agy_tool grep_search "{'SearchPath':P,'Query':'KEY','Includes':['*.md','*.ts']}" allow "grep_search mit harmlosen Includes"
agy_tool grep_search "{'SearchPath':P,'Query':'KEY','Includes':'.env'}" deny "grep_search mit Includes als Text"
agy_tool grep_search "{'SearchPath':P,'Query':'KEY','Includes':['*.md']*21}" deny "grep_search mit mehr als 20 Includes"
agy_tool grep_search "{'SearchPath':P,'Query':'KEY','Includes':['a]b']}" deny "grep_search mit unlesbarem Includes"
# Größengrenze: über 32 KB wird ohne Prüfung gesperrt.
CMD="echo $(printf '%040000d' 0)" agy_tool run_command "{'CommandLine':os.environ['CMD'],'Cwd':P}" deny "Befehl über 32 KB"
case "$(field "$OUT" "d['reason']")" in *"32 KB"*) ok ;; *) bad "Antigravity: Grund nennt 32 KB" "$OUT" ;; esac
# Lineares Dekodieren: knapp 32 KB voller Backslashes bleiben schnell (früher quadratisch).
t0="$(date +%s)"
CMD="echo $(printf '%07000d' 0 | sed 's/0/\\/g')" agy_tool run_command "{'CommandLine':os.environ['CMD'],'Cwd':P}" allow "7000 Backslashes"
[ $(( $(date +%s) - t0 )) -le 4 ] && ok || bad "Antigravity: 7000 Backslashes in höchstens 4 Sekunden" "$(( $(date +%s) - t0 )) s"
# Eigenes Zeitlimit: hängt der innere Hook, sperrt der Adapter, bevor Antigravity aufgibt.
grep -q '^ZEITLIMIT=8$' "$PROJ/.claude/hooks/antigravity-adapter.sh" && ok || bad "Antigravity: Zeitlimit 8 Sekunden"
min_to="$($PY_CMD -c "import json,sys; d=json.load(open(sys.argv[1])); print(min(h.get('timeout',0) for v in d.values() for g in v.get('PreToolUse',[]) for h in g['hooks']))" "$AGY")"
[ "$min_to" -gt 8 ] && ok || bad "Antigravity: timeout in hooks.json über dem Zeitlimit des Adapters" "$min_to"
mkdir -p "$WORK/haengt/hooks"
cp "$ROOT/.claude/hooks/antigravity-adapter.sh" "$ROOT/.claude/hooks/find-python.sh" "$WORK/haengt/hooks/"
printf '%s\n' '#!/usr/bin/env bash' 'sleep 30' >"$WORK/haengt/hooks/block-dangerous-commands.sh"
printf '%s\n' '#!/usr/bin/env bash' 'sleep 30' >"$WORK/haengt/hooks/protect-logs.sh"
t0="$(date +%s)"
OUT="$(printf '{"toolCall":{"name":"run_command","args":{"CommandLine":"ls"}}}' | OM_HOOK_ZEITLIMIT=1 bash "$WORK/haengt/hooks/antigravity-adapter.sh" pre-tool 2>&1)"
dauer=$(( $(date +%s) - t0 ))
case "$(field "$OUT" "d['decision'] + ' ' + d['reason']")" in "deny "*"länger als 1 Sekunden"*) ok ;; *) bad "Antigravity: hängender Hook wird zu deny" "$OUT" ;; esac
[ "$dauer" -le 4 ] && ok || bad "Antigravity: Wächter beendet den Hook nach dem Zeitlimit" "$dauer s"
t0="$(date +%s)"
OUT="$(printf '{"toolCall":{"name":"edit_file","args":{"Path":"/x/README.md","Target":"a","Replacement":"b"}}}' | OM_HOOK_ZEITLIMIT=1 bash "$WORK/haengt/hooks/antigravity-adapter.sh" pre-edit 2>&1)"
case "$(field "$OUT" "d['decision'] + ' ' + d['reason']")" in "deny Log-Schutz: "*"länger als 1 Sekunden"*) ok ;; *) bad "Antigravity: hängender Log-Schutz wird zu deny" "$OUT" ;; esac
[ $(( $(date +%s) - t0 )) -le 4 ] && ok || bad "Antigravity: Wächter auch bei pre-edit"

# Welche Shell Antigravity unter Windows nimmt, ist nicht dokumentiert. Die Befehle sind
# deshalb shell-neutral (Git-Alias, keine Zeichen, die cmd.exe oder PowerShell auswerten)
# und müssen mit sh und, falls installiert, mit PowerShell (pwsh) dasselbe tun.
agy_cmds="$(hook_cmds "$AGY" SessionStart; hook_cmds "$AGY" PreToolUse run_command; hook_cmds "$AGY" PreToolUse write_file; hook_cmds "$AGY" PostToolUse write_file)"
case "$agy_cmds" in *'$'* | *"'"* | *'%'* | *'&'* | *'|'* | *';'* | *'`'*) bad "Antigravity: Befehl enthält Zeichen, die cmd.exe oder PowerShell auswerten" "$agy_cmds" ;; *) ok ;; esac
agy_runners="sh -c"
command -v pwsh >/dev/null 2>&1 && agy_runners="$agy_runners|pwsh -NoProfile -NonInteractive -Command"
IFS='|' read -r -a agy_list <<<"$agy_runners"
for RUNNER in "${agy_list[@]}"; do
  json "{$agy_common}"; run "$AGY" SessionStart "" "$J"
  msg="$(field "$OUT" "d['injectSteps'][0]['systemMessage']['systemMessage']")"
  case "$msg" in *"testthema.md"*) ok ;; *) bad "Antigravity ($RUNNER) SessionStart" "$OUT $ERR" ;; esac
  agy_tool run_command "{'CommandLine':'git reset --hard','Cwd':P}" deny "($RUNNER) git reset --hard"
  agy_tool run_command "{'CommandLine':'ls -la','Cwd':P}" allow "($RUNNER) ls -la"
done
unset RUNNER

# JSON-Escapes der Form uXXXX (mit Backslash davor) und \/ dürfen die Sperre nicht
# umgehen. Das JSON wird hier als Rohtext gebaut, weil Pythons json.dumps ASCII nie
# so schreibt. Im Quelltext steht @u für Backslash plus u.
agy_raw() { # agy_raw <roher Wert von CommandLine> <allow|deny> <name>
  local val="${1//@u/\\u}"
  run "$AGY" PreToolUse run_command '{"conversationId":"x","toolCall":{"name":"run_command","args":{"CommandLine":"'"$val"'","Cwd":"/x"}}}'
  local decision
  decision="$(field "$OUT" "d['decision']")"
  [ "$decision" = "$2" ] && ok || bad "Antigravity $3: '$decision' statt '$2'" "$OUT $ERR"
}
agy_raw 'git status @u0026@u0026 git reset --hard' deny "U+0026 statt &&, dann git reset --hard"
agy_raw 'npm test @u0026@u0026 rm -rf ~' deny "U+0026 statt &&, dann rm -rf ~"
agy_raw '@u0063at .env.local' deny "U+0063 statt c, dann at .env.local"
agy_raw 'cat .env@u002elocal' deny "U+002e im Dateinamen"
agy_raw 'rm -rf \/' deny "rm -rf mit escapetem Schrägstrich"
agy_raw 'git status @u003b git reset --hard' deny "U+003b statt ;"
agy_raw 'git push --force origin main' deny "force push im Klartext"
agy_raw 'ls @u002dla' allow "harmloses U+002d wird zu -"
agy_raw 'git status' allow "git status im Klartext"
agy_raw 'echo \\@u0026' allow "doppelter Backslash vor u0026 ist kein &"
agy_raw 'echo caf@u00e9' deny "nicht lesbares U+00e9"
case "$(field "$OUT" "d['reason']")" in *"Unicode"*) ok ;; *) bad "Antigravity: Grund nennt die Unicode-Schreibweise" "$OUT" ;; esac
agy_raw 'echo @u0000' deny "U+0000"

# Windows-Pfade: Backslash plus n oder t bleibt Backslash plus Buchstabe. Die Rückwärts-
# striche entstehen erst zur Laufzeit, damit keine Werkzeugschicht sie vorher auflöst.
B="$(printf '\134')"
agy_env() { # agy_env <befehl mit # für Backslash> <allow|deny>
  CMD="${1//#/$B}" agy_tool run_command "{'CommandLine':os.environ['CMD'],'Cwd':P}" "$2" "${1//#/$B}"
}
agy_env 'git -C C:#new#app reset --hard' deny
agy_env 'git -C C:#new#app status' allow
agy_env 'rm -r -fo C:#temp#build' allow
agy_env 'cmd /c "git reset --hard"' deny
# Ungültiges UTF-8 darf die Prüfung nicht aushebeln, auch nicht in einer UTF-8-Umgebung.
cmd="$(hook_cmds "$AGY" PreToolUse run_command)"
OUT="$(cd "$PROJ" && printf '{"toolCall":{"name":"run_command","args":{"CommandLine":"git reset --hard \377"}}}' | LC_ALL=en_US.UTF-8 bash -c "$cmd" 2>&1)"
[ "$(field "$OUT" "d['decision']")" = deny ] && ok || bad "Antigravity: ungültiges UTF-8 mit git reset --hard wird abgelehnt" "$OUT"
# Endet der Hook unerwartet (weder 0 noch 2), lehnt der Adapter ab, statt durchzulassen.
mkdir -p "$WORK/kaputt/hooks"
cp "$ROOT/.claude/hooks/antigravity-adapter.sh" "$WORK/kaputt/hooks/"
printf '%s\n' '#!/usr/bin/env bash' 'exit 3' >"$WORK/kaputt/hooks/block-dangerous-commands.sh"
OUT="$(printf '{"toolCall":{"name":"run_command","args":{"CommandLine":"ls"}}}' | bash "$WORK/kaputt/hooks/antigravity-adapter.sh" pre-tool 2>&1)"
[ "$(field "$OUT" "d['decision']")" = deny ] && ok || bad "Antigravity: Hook endet mit 3, Adapter lehnt ab" "$OUT"

# M1: Fehlt das Feld, das das Werkzeug braucht, oder ist es unlesbar, sperrt der Adapter.
agy_tool run_command "{'Cwd':P}" deny "run_command ohne CommandLine"
agy_tool run_command "{'CommandLine':['git','reset'],'Cwd':P}" deny "run_command mit CommandLine als Liste"
agy_tool read_file "{'StartLine':1}" deny "read_file ohne Path"
agy_tool view_file "{'AbsolutePath':7}" deny "view_file mit Zahl statt Pfad"
agy_tool grep_search "{'Query':'KEY'}" deny "grep_search ohne SearchPath und Includes"
case "$(field "$OUT" "d['reason']")" in *"fehlt das Feld"*) ok ;; *) bad "Antigravity: Grund nennt das fehlende Feld" "$OUT" ;; esac

# H4: Mehrere Arbeitsordner: Die Wurzel richtet sich nach dem Dateiziel, nicht nach der Reihenfolge.
P2="$WORK/projekt2"
mkdir -p "$P2/brainstorms/tageslog"; printf 'erste Zeile\n' > "$P2/brainstorms/tageslog/2026-12-01.md"
git -C "$P2" init -q 2>/dev/null
for ws in "[P, os.environ['P2']]" "[os.environ['P2'], P]"; do
  P2="$P2" json "{'workspacePaths':$ws,'toolCall':{'name':'edit_file','args':{'Path':os.environ['P2']+'/brainstorms/tageslog/2026-12-01.md','Target':'erste Zeile','Replacement':'x'}}}"
  P2="$P2" run "$AGY" PreToolUse edit_file "$J"
  [ "$(field "$OUT" "d['decision']")" = deny ] && ok || bad "Antigravity: Tageslog im zweiten Arbeitsordner geschützt ($ws)" "$OUT"
done
P2="$P2" json "{'workspacePaths':[P, os.environ['P2']],'cwd':os.environ['P2'],'toolCall':{'name':'edit_file','args':{'Path':'brainstorms/tageslog/2026-12-01.md','Target':'erste Zeile','Replacement':'x'}}}"
P2="$P2" run "$AGY" PreToolUse edit_file "$J"
[ "$(field "$OUT" "d['decision']")" = deny ] && ok || bad "Antigravity: relativer Pfad gilt ab cwd" "$OUT"
mkdir -p "$WORK/ohne-ws/brainstorms/tageslog"; printf 'a\n' > "$WORK/ohne-ws/brainstorms/tageslog/2026-12-01.md"; git -C "$WORK/ohne-ws" init -q 2>/dev/null
W="$WORK/ohne-ws" json "{'workspacePaths':[P],'toolCall':{'name':'write_file','args':{'Path':os.environ['W']+'/brainstorms/tageslog/2026-12-01.md','Content':'neu','Overwrite':True}}}"
W="$WORK/ohne-ws" run "$AGY" PreToolUse write_file "$J"
[ "$(field "$OUT" "d['decision']")" = deny ] && ok || bad "Antigravity: Ziel außerhalb der Arbeitsordner, Git-Wurzel des Ziels zählt" "$OUT"

# H5: Zwischendateien in einem privaten Ordner (nur für den eigenen Benutzer), danach weg.
mkdir -p "$WORK/priv/hooks" "$WORK/tmpd"
cp "$ROOT/.claude/hooks/antigravity-adapter.sh" "$ROOT/.claude/hooks/find-python.sh" "$WORK/priv/hooks/"
printf '%s\n' '#!/usr/bin/env bash' 'ls -ld "$TMPDIR"/om-agy.* >&2; exit 2' > "$WORK/priv/hooks/block-dangerous-commands.sh"
OUT="$(printf '{"toolCall":{"name":"run_command","args":{"CommandLine":"ls"}}}' | TMPDIR="$WORK/tmpd" bash "$WORK/priv/hooks/antigravity-adapter.sh" pre-tool 2>&1)"
case "$(field "$OUT" "d['reason']")" in "drwx------"*"om-agy."*) ok ;; *) bad "Antigravity: Zwischenordner nur für den Benutzer" "$OUT" ;; esac
[ -z "$(ls -A "$WORK/tmpd")" ] && ok || bad "Antigravity: Zwischenordner nach dem Lauf entfernt" "$(ls -la "$WORK/tmpd")"
printf '%s\n' '#!/usr/bin/env bash' 'sleep 5' > "$WORK/priv/hooks/block-dangerous-commands.sh"
printf '{"toolCall":{"name":"run_command","args":{"CommandLine":"ls"}}}' | TMPDIR="$WORK/tmpd" bash "$WORK/priv/hooks/antigravity-adapter.sh" pre-tool >/dev/null 2>&1 &
apid=$!; sleep 1; kill -TERM "$apid" 2>/dev/null; wait "$apid" 2>/dev/null; sleep 0.3
[ -z "$(ls -A "$WORK/tmpd")" ] && ok || bad "Antigravity: Zwischenordner auch nach Abbruch entfernt" "$(ls -la "$WORK/tmpd")"

# M2: Ein Zeitbudget für alle inneren Prüfungen eines Aufrufs.
mkdir -p "$WORK/budget/hooks"
cp "$ROOT/.claude/hooks/antigravity-adapter.sh" "$ROOT/.claude/hooks/find-python.sh" "$WORK/budget/hooks/"
printf '%s\n' '#!/usr/bin/env bash' 'sleep 1' 'exit 0' > "$WORK/budget/hooks/block-dangerous-commands.sh"
t0="$(date +%s)"
OUT="$(printf '{"toolCall":{"name":"grep_search","args":{"SearchPath":"/x","Includes":["a","b","c","d","e"]}}}' | OM_HOOK_ZEITLIMIT=2 bash "$WORK/budget/hooks/antigravity-adapter.sh" pre-tool 2>&1)"
dauer=$(( $(date +%s) - t0 ))
case "$(field "$OUT" "d['decision'] + ' ' + d['reason']")" in "deny "*"länger als 2 Sekunden"*) ok ;; *) bad "Antigravity: Budget gilt für alle Muster zusammen" "$OUT" ;; esac
[ "$dauer" -le 4 ] && ok || bad "Antigravity: Budget hält die Gesamtdauer klein" "$dauer s"

# --- Pi (.pi/extensions/schutz-hooks.ts) ---
if ! command -v node >/dev/null 2>&1; then
  echo "Node fehlt, Pi-Teil übersprungen"
else
  cat > "$WORK/pi-test.mjs" <<'JS'
import { pathToFileURL } from "node:url";
const [file, cwd] = process.argv.slice(2);
const same = (got, want, label) => console.log(got === want ? "ok" : `FAIL ${label}: ${got} statt ${want}`);
const ext = await import(pathToFileURL(file).href);
const handlers = {};
ext.default({ on: (name, fn) => { handlers[name] = fn; } });
const handler = handlers.tool_call;
const cases = [
  ["bash", { command: "git reset --hard" }, true],
  ["bash", { command: "rm -rf ~" }, true],
  ["bash", { command: "git status" }, false],
  ["powershell", { command: "Get-Content .env.local" }, true],
  ["read", { path: ".env.local" }, true],
  ["read", { path: "README.md" }, false],
  ["grep", { pattern: "KEY", path: ".env" }, true],
  ["grep", { pattern: "KEY" }, false],
  ["grep", { pattern: "KEY", glob: ".env*" }, true],
  ["grep", { pattern: "KEY", path: ".", glob: "**/.env.local" }, true],
  ["grep", { pattern: "KEY", glob: "*.md" }, false],
  ["bash", { command: "echo " + "a".repeat(40000) }, true],
  ["edit", { path: ".env.local", edits: [{ oldText: "a", newText: "b" }] }, false],
  // Log-Schutz für write und edit; cwd ist brainstorms/, Pfade wie bei Pi relativ dazu.
  ["write", { path: "tageslog/2026-12-01.md", content: "neu\n" }, true],
  ["write", { path: "neu.md", content: "x" }, false],
  ["edit", { path: "tageslog/2026-12-01.md", edits: [{ oldText: "erste Zeile", newText: "geändert" }] }, true],
  ["edit", { path: "tageslog/2026-12-01.md", edits: [{ oldText: "erste Zeile\n", newText: "erste Zeile\nzweite Zeile\n" }] }, false],
  ["edit", { path: "tageslog/2026-12-01.md", edits: JSON.stringify([{ oldText: "erste Zeile", newText: "geändert" }]) }, true],
  ["edit", { path: "tageslog/2026-12-01.md", oldText: "erste Zeile", newText: "geändert" }, true],
  // H1: Schreibweisen, die Pi vor dem Zugriff normalisiert (führendes @, file://, @ vor absolutem Pfad).
  ["write", { path: "@tageslog/2026-12-01.md", content: "neu\n" }, true],
  ["write", { path: "@" + cwd + "/tageslog/2026-12-01.md", content: "neu\n" }, true],
  ["write", { path: pathToFileURL(cwd + "/tageslog/2026-12-01.md").href, content: "neu\n" }, true],
  ["edit", { path: "@tageslog/2026-12-01.md", edits: [{ oldText: "erste Zeile", newText: "geändert" }] }, true],
  ["read", { path: "@../.env.local" }, true],
  ["grep", { pattern: "KEY", path: "@../.env" }, true],
  // H2: Pi rechnet jede Ersetzung gegen den Ausgangsstand; Tausch zweier Zeilen ist eine Änderung.
  ["edit", { path: "tageslog/2026-12-03.md", edits: [{ oldText: "eins", newText: "zwei" }, { oldText: "zwei", newText: "eins" }] }, true],
  ["edit", { path: "tageslog/2026-12-03.md", edits: [{ oldText: "zwei\n", newText: "zwei\ndrei\n" }] }, false],
  // Braucht Pi seine unscharfe Suche, lässt sich das nicht nachrechnen: gesperrt.
  ["edit", { path: "tageslog/2026-12-03.md", edits: [{ oldText: "zwei  \n", newText: "zwei\ndrei\n" }] }, true],
];
// H1: Normalisierung wie Pi 1.10.0, auch die Windows- und Home-Fälle.
{
  const same0 = (got, want, label) => console.log(got === want ? "ok" : `FAIL ${label}: ${got} statt ${want}`);
  same0(ext.piNormalize("~/a/b", { home: "/h" }), "/h/a/b", "~ wird zum Home");
  same0(ext.piNormalize("@x", { stripAtPrefix: true }), "x", "@ fällt weg");
  same0(ext.piNormalize("a\u00A0b", { normalizeUnicodeSpaces: true }), "a b", "Unicode-Leerzeichen");
  same0(ext.piNormalize("/c/Users/a", { platform: "win32" }), "C:\\Users\\a", "Git-Bash-Pfad unter Windows");
  same0(ext.normalizeWindowsShellPath("/mnt/d/x/y"), "D:\\x\\y", "WSL-Pfad");
  same0(ext.piReadPath("Bild 1.30 PM.png", "/r", (p) => p === "/r/Bild 1.30\u202FPM.png"), "/r/Bild 1.30\u202FPM.png", "read: Schreibweise von macOS-Screenshots");
  // Gegen das installierte Pi selbst, wenn es da ist (gleiches Ergebnis wie resolveToCwd).
  if (process.env.PI_DIST) {
    const pu = await import(pathToFileURL(process.env.PI_DIST + "/core/tools/path-utils.js").href);
    for (const p of ["@a/b.md", "~/x/y", "file:///tmp/z.md", "../q", "/abs/@k", "a\u2003b", "@~/t"]) {
      same0(ext.piResolve(p, "/w/d"), pu.resolveToCwd(p, "/w/d"), `wie Pi: ${p}`);
      same0(ext.piReadPath(p, cwd), pu.resolveReadPath(p, cwd), `read wie Pi: ${p}`);
    }
  }
}
// bash unter Windows: Git Bash an den üblichen Orten, nie das bash von WSL.
const { findBash, makeBashResolver } = ext;
const fs = (...files) => (p) => files.includes(p);
const winEnv = (extra = {}) => ({ ProgramFiles: "C:\\Program Files", LOCALAPPDATA: "C:\\Users\\a\\AppData\\Local", ...extra });
same(findBash("darwin", {}, () => false), "bash", "macOS: bash aus dem PATH");
same(findBash("linux", {}, () => false), "bash", "Linux: bash aus dem PATH");
same(findBash("win32", winEnv({ PATH: "C:\\Windows\\System32" }), fs("C:\\Program Files\\Git\\bin\\bash.exe")),
  "C:\\Program Files\\Git\\bin\\bash.exe", "Windows: Git Bash unter Program Files");
same(findBash("win32", winEnv({ PATH: "" }), fs("C:\\Users\\a\\AppData\\Local\\Programs\\Git\\bin\\bash.exe")),
  "C:\\Users\\a\\AppData\\Local\\Programs\\Git\\bin\\bash.exe", "Windows: Git Bash im Benutzerordner");
same(findBash("win32", winEnv({ PATH: "C:\\Tools\\Git\\cmd;C:\\Windows" }), fs("C:\\Tools\\Git\\cmd\\git.exe", "C:\\Tools\\Git\\bin\\bash.exe")),
  "C:\\Tools\\Git\\bin\\bash.exe", "Windows: bash neben git auf dem PATH");
same(findBash("win32", winEnv({ Path: "C:\\Windows\\System32" }), fs("C:\\Windows\\System32\\bash.exe")),
  undefined, "Windows: bash.exe aus System32 ist WSL und zählt nicht");
same(findBash("win32", winEnv({ PATH: "C:\\Users\\a\\AppData\\Local\\Microsoft\\WindowsApps" }), fs("C:\\Users\\a\\AppData\\Local\\Microsoft\\WindowsApps\\bash.exe")),
  undefined, "Windows: bash.exe aus WindowsApps zählt nicht");
same(findBash("win32", winEnv({ PATH: "C:\\Windows\\System32;C:\\msys64\\usr\\bin" }), fs("C:\\Windows\\System32\\bash.exe", "C:\\msys64\\usr\\bin\\bash.exe")),
  "C:\\msys64\\usr\\bin\\bash.exe", "Windows: anderes bash im PATH wird genommen, WSL übersprungen");
same(findBash("win32", winEnv({ PATH: "C:\\Windows" }), () => false), undefined, "Windows: ohne bash undefined");
{
  const lines = [];
  const resolve = makeBashResolver(() => undefined, (m) => lines.push(m));
  const a = resolve(), b = resolve();
  same(`${a}|${b}|${lines.length}`, "undefined|undefined|1", "ohne bash: genau eine Meldung, Aufruf bleibt offen");
  same(/Git Bash/.test(lines[0] || ""), true, "Meldung nennt Git Bash");
}
// Windows-Zweig von check(): bash.exe aus Git, Pfad mit Schrägstrichen, Projektordner in
// CLAUDE_PROJECT_DIR, JSON auf stdin; scheitert der Start, bleibt der Aufruf offen.
same(ext.hookPath("C:\\Users\\Jürgen Müller\\Lehrgang KI"),
  "C:/Users/Jürgen Müller/Lehrgang KI/.claude/hooks/block-dangerous-commands.sh", "Windows: Hook-Pfad mit / statt \\");
{
  const calls = [];
  const gitBash = "C:\\Program Files\\Git\\bin\\bash.exe";
  const spawn = (status, extra = {}) => (cmd, args, opts) => { calls.push({ cmd, args, opts }); return { status, stderr: "Gesperrt vom Hook x\n", ...extra }; };
  const why = ext.check(cwd, "powershell", { command: "git reset --hard" }, { bash: () => gitBash, spawn: spawn(2) });
  same(why, "Gesperrt vom Hook x", "Windows: Sperrgrund aus stderr");
  same(calls[0].cmd, gitBash, "Windows: startet bash.exe aus Git");
  same(/\\/.test(calls[0].args[0]), false, "Windows: Hook-Pfad ohne Rückwärtsstriche");
  same(calls[0].opts.env.CLAUDE_PROJECT_DIR, ext.findRoot(cwd), "Windows: Projektordner in CLAUDE_PROJECT_DIR");
  same(JSON.parse(calls[0].opts.input).tool_name, "Bash", "Windows: PowerShell-Befehl geht als Bash an den Hook");
  same(calls[0].opts.env.HOOK_AUSGABE, "", "HOOK_AUSGABE aus der Shell wird für den Hook geleert");
  same(ext.check(cwd, "bash", { command: "git status" }, { bash: () => gitBash, spawn: spawn(0) }), undefined, "Windows: Exitcode 0 lässt durch");
  // H3: Nur 0 gibt frei; jeder andere Exitcode heißt "nicht geprüft" und sperrt.
  for (const code of [1, 3, 127]) {
    same((ext.check(cwd, "bash", { command: "git status" }, { bash: () => gitBash, spawn: spawn(code) }) || "").includes(`konnte den Aufruf nicht prüfen (Exitcode ${code})`),
      true, `Exitcode ${code} sperrt`);
  }
  same(/lief nicht zu Ende/.test(ext.check(cwd, "bash", { command: "git status" }, { bash: () => gitBash, spawn: spawn(null, { error: new Error("ENOENT") }) }) || ""),
    true, "bash startet nicht: Aufruf wird gesperrt");
  same(/lief nicht zu Ende/.test(ext.check(cwd, "bash", { command: "git status" }, { bash: () => gitBash, spawn: spawn(null, { signal: "SIGTERM", error: Object.assign(new Error("spawnSync bash ETIMEDOUT"), { code: "ETIMEDOUT" }) }) }) || ""),
    true, "Zeitlimit überschritten: Aufruf wird gesperrt");
  same(/lief nicht zu Ende/.test(ext.check(cwd, "bash", { command: "git status" }, { bash: () => gitBash, spawn: spawn(null, { signal: "SIGKILL" }) }) || ""),
    true, "Hook durch Signal beendet: Aufruf wird gesperrt");
  same(calls[0].opts.timeout > 0 && calls[0].opts.timeout <= 10000, true, "spawnSync mit Zeitlimit");
  same(/32 KB/.test(ext.check(cwd, "bash", { command: "x".repeat(33000) }, { bash: () => gitBash, spawn: spawn(0) }) || ""), true, "über 32 KB gesperrt, ohne Start");
  same(ext.check(cwd, "bash", { command: "git reset --hard" }, { bash: () => undefined, spawn: spawn(2) }), undefined, "ohne bash kein Start");
}
for (const [toolName, input, blocked] of cases) {
  const result = await handler({ type: "tool_call", toolName, toolCallId: "t1", input }, { cwd });
  const got = Boolean(result && result.block);
  const why = result && result.reason ? result.reason : "";
  console.log(got === blocked && (!got || /Gesperrt|Log-Schutz/.test(why)) ? "ok" : `FAIL ${toolName} ${JSON.stringify(input)}: block=${got}`);
}
// Offene Übergaben beim ersten Auftrag nach dem Start, nicht nach resume.
{
  await handlers.session_start({ type: "session_start", reason: "startup" }, { cwd });
  const first = await handlers.before_agent_start({ messageType: "user", prompt: "x" }, { cwd });
  const text = first && first.message ? String(first.message.content) : "";
  same(/testthema\.md/.test(text) && /Biete/.test(text), true, "Übergaben beim ersten Auftrag");
  same(await handlers.before_agent_start({ messageType: "user", prompt: "y" }, { cwd }), undefined, "Übergaben nur beim ersten Auftrag");
  await handlers.session_start({ type: "session_start", reason: "resume" }, { cwd });
  same(await handlers.before_agent_start({ messageType: "user", prompt: "z" }, { cwd }), undefined, "nach resume keine Übergaben");
}
// HOOK_AUSGABE=json aus der Shell des Nutzers ließe den Hook mit 0 enden; Pi darf das nicht.
process.env.HOOK_AUSGABE = "json";
{
  const result = await handler({ type: "tool_call", toolName: "bash", toolCallId: "t2", input: { command: "git reset --hard" } }, { cwd });
  console.log(result && result.block ? "ok" : "FAIL HOOK_AUSGABE=json aus der Shell lässt git reset --hard durch");
}
delete process.env.HOOK_AUSGABE;
JS
  mkdir -p "$PROJ/.pi/extensions" && cp "$ROOT/.pi/extensions/schutz-hooks.ts" "$PROJ/.pi/extensions/"
  # Liegt Pi selbst vor, vergleicht der Test die Pfade mit Pis eigenen Funktionen.
  PI_DIST=""
  pibin="$(command -v pi 2>/dev/null)" && pireal="$($PY_CMD -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$pibin")" &&
    [ -f "$(dirname "$pireal")/../dist/core/tools/path-utils.js" ] && PI_DIST="$(cd "$(dirname "$pireal")/../dist" && pwd)"
  [ -n "$PI_DIST" ] || for d in "$HOME/.local/lib/node_modules/@earendil-works/pi-coding-agent/dist"; do [ -f "$d/core/tools/path-utils.js" ] && PI_DIST="$d"; done
  printf 'eins\nzwei\n' > "$PROJ/brainstorms/tageslog/2026-12-03.md"
  out="$(PI_DIST="$PI_DIST" node --experimental-strip-types --no-warnings "$WORK/pi-test.mjs" \
    "$PROJ/.pi/extensions/schutz-hooks.ts" "$PROJ/brainstorms" 2>&1)"
  case "$out" in
    *ERR_UNKNOWN_FILE_EXTENSION* | *"bad option"*) echo "Node kann TypeScript nicht direkt laden, Pi-Teil übersprungen" ;;
    *)
      while IFS= read -r line; do
        case "$line" in ok) ok ;; *) bad "Pi: $line" ;; esac
      done <<EOF
$out
EOF
      ;;
  esac
fi

# --- OpenCode (.opencode/plugins/schutz-hooks.js) ---
if ! command -v node >/dev/null 2>&1; then
  echo "Node fehlt, OpenCode-Teil übersprungen"
else
  # Als .mjs kopiert, damit jede Node-Version die Datei als ES-Modul lädt.
  cp "$ROOT/.opencode/plugins/schutz-hooks.js" "$WORK/oc-plugin.mjs"
  cat > "$WORK/oc-test.mjs" <<'JS'
import { pathToFileURL } from "node:url";
const [file, dir, kaputt] = process.argv.slice(2);
const mod = await import(pathToFileURL(file).href);
const plugin = mod.default;
const same = (got, want, label) => console.log(got === want ? "ok" : `FAIL ${label}: ${got} statt ${want}`);
// Nur ein Default-Export: Ältere OpenCode-Versionen rufen jede exportierte Funktion als Plugin auf.
same(Object.keys(mod).join(","), "default", "nur default exportiert");
same(plugin.id, "om-schutz-hooks", "Plugin hat eine id");
const hooks = await plugin.server({ directory: dir, worktree: dir });
const before = hooks["tool.execute.before"];
const tl = dir + "/brainstorms/tageslog/2026-12-01.md";
const patch = (body) => `*** Begin Patch\n${body}\n*** End Patch`;
const cases = [
  ["bash", { command: "git reset --hard", description: "x" }, "Gesperrt"],
  ["bash", { command: "rm -rf ~" }, "Gesperrt"],
  ["bash", { command: "git status" }, ""],
  ["read", { filePath: dir + "/.env" }, "Gesperrt"],
  ["read", { filePath: dir + "/README.md", offset: 1 }, ""],
  ["grep", { pattern: "KEY", path: dir + "/.env.local" }, "Gesperrt"],
  ["grep", { pattern: "KEY", include: ".env*" }, "Gesperrt"],
  ["grep", { pattern: "KEY" }, ""],
  ["glob", { pattern: "**/*.md", path: dir }, ""],
  ["list", { path: dir }, ""],
  ["edit", { filePath: tl, oldString: "erste Zeile", newString: "geändert" }, "Log-Schutz"],
  ["edit", { filePath: tl, oldString: "erste Zeile\n", newString: "erste Zeile\nzweite Zeile\n" }, ""],
  ["edit", { filePath: tl, oldString: "Zeile", newString: "Zeile!", replaceAll: true }, "Log-Schutz"],
  ["write", { filePath: tl, content: "neu\n" }, "Log-Schutz"],
  ["write", { filePath: dir + "/src/neu.ts", content: "x" }, ""],
  ["multiedit", { filePath: tl, edits: [{ oldString: "erste Zeile", newString: "geändert" }] }, "Log-Schutz"],
  ["apply_patch", { patchText: patch("*** Update File: brainstorms/tageslog/2026-12-01.md\n@@\n-erste Zeile\n+geändert") }, "Log-Schutz"],
  ["apply_patch", { patchText: patch("*** Add File: src/b.ts\n+x") }, ""],
  ["webfetch", { url: "https://example.com" }, ""],
  ["bash", { command: "echo " + "a".repeat(40000) }, "32 KB"],
];
const tryTool = async (tool, args) => {
  try {
    await before({ tool, sessionID: "s1", callID: "c1" }, { args });
    return "";
  } catch (e) {
    return String((e && e.message) || e) || "Fehler ohne Text";
  }
};
for (const [tool, args, want] of cases) {
  const why = await tryTool(tool, args);
  const good = want ? why.includes(want) : why === "";
  console.log(good ? "ok" : `FAIL ${tool} ${JSON.stringify(args)}: ${why || "nicht gesperrt"}`);
}
// HOOK_AUSGABE=json aus der Shell ließe den Hook mit 0 enden; das Plugin darf das nicht.
process.env.HOOK_AUSGABE = "json";
same((await tryTool("bash", { command: "git reset --hard" })).includes("Gesperrt"), true, "HOOK_AUSGABE=json lässt git reset --hard durch");
delete process.env.HOOK_AUSGABE;
// Offene Übergaben im System-Prompt jeder Sitzung, nicht bei Hilfsaufrufen ohne sessionID.
const sys = hooks["experimental.chat.system.transform"];
const out1 = { system: ["Basis"] };
await sys({ sessionID: "s1", model: {} }, out1);
same(out1.system.length === 2 && /testthema\.md/.test(out1.system[1]) && /Biete/.test(out1.system[1]), true, "Übergaben im System-Prompt");
const out2 = { system: ["Basis"] };
await sys({ model: {} }, out2);
same(out2.system.length, 1, "ohne sessionID keine Übergaben");
// bash unter Windows: Git Bash, nie das bash von WSL.
const { findBash } = plugin.server.intern;
const fs = (...files) => (p) => files.includes(p);
same(findBash("darwin", {}, () => false), "bash", "macOS: bash aus dem PATH");
same(findBash("win32", { ProgramFiles: "C:\\Program Files", PATH: "" }, fs("C:\\Program Files\\Git\\bin\\bash.exe")),
  "C:\\Program Files\\Git\\bin\\bash.exe", "Windows: Git Bash unter Program Files");
same(findBash("win32", { PATH: "C:\\Windows\\System32" }, fs("C:\\Windows\\System32\\bash.exe")), undefined, "Windows: bash.exe von WSL zählt nicht");
// Hook endet ohne Exitcode (durch Signal beendet, wie nach dem Zeitlimit): sperren.
{
  const tot = await plugin.server({ directory: kaputt, worktree: kaputt });
  let why = "";
  try { await tot["tool.execute.before"]({ tool: "bash", sessionID: "s1", callID: "c1" }, { args: { command: "git status" } }); }
  catch (e) { why = String(e && e.message); }
  same(/lief nicht zu Ende/.test(why), true, "Hook ohne Exitcode sperrt");
}
{
  const ex = await plugin.server({ directory: dir.replace(/projekt$/, "oc-exit"), worktree: dir });
  const versuch = async (tool, args) => { try { await ex["tool.execute.before"]({ tool, sessionID: "s1", callID: "c1" }, { args }); return ""; } catch (e) { return String(e && e.message); } };
  same(/konnte den Aufruf nicht prüfen \(Exitcode 3\)/.test(await versuch("bash", { command: "git status" })), true, "Exitcode 3 sperrt");
  same(/konnte den Aufruf nicht prüfen \(Exitcode 127\)/.test(await versuch("write", { filePath: "/x/a.md", content: "x" })), true, "fehlender Log-Schutz (127) sperrt");
}
JS
  # Projekt, dessen Hook sich selbst mit einem Signal beendet (Exitcode null in spawnSync).
  mkdir -p "$WORK/oc-kaputt/.claude/hooks"
  printf '%s\n' '#!/usr/bin/env bash' 'kill -KILL $$' >"$WORK/oc-kaputt/.claude/hooks/block-dangerous-commands.sh"
  # H3: Hook endet mit 3, Log-Schutz fehlt (bash endet mit 127): beides sperrt.
  mkdir -p "$WORK/oc-exit/.claude/hooks"
  printf '%s\n' '#!/usr/bin/env bash' 'exit 3' >"$WORK/oc-exit/.claude/hooks/block-dangerous-commands.sh"
  out="$(node "$WORK/oc-test.mjs" "$WORK/oc-plugin.mjs" "$PROJ" "$WORK/oc-kaputt" 2>&1)"
  while IFS= read -r line; do
    case "$line" in ok) ok ;; *) bad "OpenCode: $line" ;; esac
  done <<EOF
$out
EOF
fi

echo "$pass ok, $fail fehlgeschlagen"
[ "$fail" -eq 0 ]
