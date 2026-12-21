#!/usr/bin/env bash
# Tests für .claude/hooks/skills-auffrischen.sh (SessionStart in Claude Code, Codex, Antigravity).
# Jeder Fall läuft in einer Projektkopie mit eigenem HOME und Attrappen für npx und curl im PATH;
# das echte ~/.agents und das Netz bleiben unberührt. Geprüft wird: startet update im Hintergrund
# und kehrt sofort zurück, höchstens alle 7 Tage, still bei Schalter aus, fehlendem npx oder
# fehlendem ~/.agents, gültige Antwort für Antigravity, Einträge in allen drei Hook-Dateien.
# Schalter: nur ein eindeutiges "an" (JSON, mit Python gelesen) startet; fehlende Datei, fehlendes
# Feld, kaputtes JSON und mehrzeiliges "aus" bleiben still. Marke und Log folgen keinem Symlink.
# Der PATH enthält den Ordner des gefundenen Python (unter Windows liegt es nicht in /usr/bin).
# Lauf: bash .claude/hooks/tests/test-skills-auffrischen.sh
# bash 3.2 kompatibel (macOS).
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
. "$ROOT/.claude/hooks/find-python.sh"
find_python || { echo "Python 3 fehlt, Test übersprungen (gesucht: python3, python, py -3)"; exit 0; }
WORK="$(mktemp -d)"
# Hintergrund-Läufe enden kurz nach dem Test; notfalls ein zweiter Versuch beim Aufräumen.
trap 'rm -rf "$WORK" 2>/dev/null || { sleep 2; rm -rf "$WORK"; }' EXIT

pass=0; fail=0
ok()  { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); echo "FAIL: $1"; [ -n "${2:-}" ] && echo "      $2"; }

# Attrappen: npx schläft kurz (zeigt, dass der Hook nicht wartet) und protokolliert; curl liefert
# eine kleine plugin.json.
BIN="$WORK/bin"; mkdir -p "$BIN"
printf '#!/bin/sh\necho "npx $*" >> "$LOGFILE"\nsleep "${NPX_SLEEP:-0}"\nexit 0\n' > "$BIN/npx"
# node: Speicherort der skills-CLI (os.homedir()), hier das Wegwerf-HOME.
printf '#!/bin/sh\nprintf %%s "$HOME"\n' > "$BIN/node"
printf '#!/bin/sh\necho "curl $*" >> "$LOGFILE"\nprintf %s %s\n' "'%s'" "'{\"skills\":[\"./skills/engineering/tdd\"]}'" > "$BIN/curl"
chmod +x "$BIN"/*
PYDIR="$WORK/py-bin"; mkdir -p "$PYDIR"   # nur Python, nicht sein ganzer Ordner (Homebrew: npx, codex)
ln -sf "$(command -v "${PY_CMD%% *}")" "$PYDIR/${PY_CMD%% *}"

n=0
neu() {
  n=$((n + 1)); C="$WORK/fall$n"; P="$C/projekt"; H="$C/home"
  mkdir -p "$P/.claude/hooks" "$P/.claude/scripts" "$P/.om" "$H/.agents/skills/tdd"
  echo x > "$H/.agents/skills/tdd/SKILL.md"
  cp "$ROOT/.claude/hooks/skills-auffrischen.sh" "$ROOT/.claude/hooks/find-python.sh" "$P/.claude/hooks/"
  cp "$ROOT/.claude/scripts/om-skills.sh" "$ROOT/.claude/scripts/om-skills.py" "$P/.claude/scripts/"
  printf '{"skillsAuffrischen": "an"}\n' > "$P/.om/config.json"
  : > "$C/log"; PFAD="$BIN:$PYDIR:/usr/bin:/bin"
}
# nur_werkzeuge <ordner>: PATH nur mit dem, was Hook und update brauchen, ohne npx (ein echtes
# npx unter /usr/bin auf Linux darf den Fall "ohne npx" nicht unterlaufen).
nur_werkzeuge() {
  local d="$1" t
  mkdir -p "$d"
  for t in bash sh cat dirname find rm nohup head sed tr date mkdir; do
    command -v "$t" >/dev/null 2>&1 && ln -sf "$(command -v "$t")" "$d/$t"
  done
  ln -sf "$(command -v "${PY_CMD%% *}")" "$d/${PY_CMD%% *}"
}
hook() { # $@ an den Hook; setzt OUT, RC, DAUER (Sekunden)
  local t0; t0="$(date +%s)"
  OUT="$(printf '{"hookEventName":"SessionStart"}' | env HOME="$H" LOGFILE="$C/log" NPX_SLEEP="${NPX_SLEEP:-0}" PATH="$PFAD" \
    bash "$P/.claude/hooks/skills-auffrischen.sh" "$@" 2>&1)"; RC=$?
  DAUER=$(( $(date +%s) - t0 ))
}
warte_log() { # bis npx im Log steht, höchstens 10 Sekunden
  local i=0
  while [ $i -lt 50 ]; do grep -q "^npx .*update" "$C/log" 2>/dev/null && return 0; sleep 0.2; i=$((i + 1)); done
  return 1
}
warte_fertig() { # bis das update im Hintergrund fertig ist, höchstens 10 Sekunden
  local i=0
  while [ $i -lt 50 ]; do grep -qE "update (fertig|mit Fehlern)" "$H/.agents/.om-skills-update.log" 2>/dev/null && return 0; sleep 0.2; i=$((i + 1)); done
  return 1
}
MARKE() { echo "$H/.agents/.om-skills-update.versuch"; }

# 1. Erster Start: update läuft im Hintergrund, der Hook kehrt sofort zurück, ohne Ausgabe.
neu; NPX_SLEEP=3 hook
[ "$RC" = 0 ] && ok || bad "1: Exit 0" "$RC $OUT"
[ -z "$OUT" ] && ok || bad "1: keine Ausgabe in die Sitzung" "$OUT"
[ "$DAUER" -le 1 ] && ok || bad "1: kehrt sofort zurück (nicht nach npx)" "Dauer $DAUER s"
warte_log && ok || bad "1: update wurde gestartet" "$(cat "$C/log")"
[ -f "$(MARKE)" ] && ok || bad "1: Marke gesetzt"
i=0; while [ $i -lt 50 ] && [ ! -f "$H/.agents/.om-skills-update.json" ]; do sleep 0.2; i=$((i + 1)); done
grep -q '"ergebnis": "ok"' "$H/.agents/.om-skills-update.json" 2>/dev/null && ok || bad "1: Stempel ok geschrieben" "$(cat "$H/.agents/.om-skills-update.log" 2>/dev/null)"
warte_fertig && grep -q "update der Matt-Skills" "$H/.agents/.om-skills-update.log" && ok || bad "1: Ausgabe landet in der Logdatei"

# 2. Zweiter Start innerhalb von 7 Tagen: nichts.
: > "$C/log"; hook; sleep 1
[ -z "$(cat "$C/log")" ] && ok || bad "2: innerhalb von 7 Tagen kein zweites update" "$(cat "$C/log")"

# 3. Marke älter als 7 Tage: wieder update.
touch -t "$(date -v-8d +%Y%m%d%H%M 2>/dev/null || date -d '8 days ago' +%Y%m%d%H%M)" "$(MARKE)"
: > "$C/log"; hook
warte_log && ok || bad "3: nach 8 Tagen wieder update" "$(cat "$C/log")"
warte_fertig
touch -t "$(date -v-6d +%Y%m%d%H%M 2>/dev/null || date -d '6 days ago' +%Y%m%d%H%M)" "$(MARKE)"
sleep 1; : > "$C/log"; hook; sleep 1
[ -z "$(cat "$C/log")" ] && ok || bad "3: nach 6 Tagen noch kein update" "$(cat "$C/log")"

# 4. Schalter aus in .om/config.json: still.
neu; printf '{"skillsAuffrischen": "aus"}\n' > "$P/.om/config.json"
hook; sleep 1
[ -z "$(cat "$C/log")" ] && [ ! -f "$(MARKE)" ] && [ -z "$OUT" ] && ok || bad "4: Schalter aus, kein update" "$(cat "$C/log") $OUT"
neu; printf '{"skillsAuffrischen": "an"}\n' > "$P/.om/config.json"
hook
warte_log && ok || bad "4: Schalter an, update" "$(cat "$C/log")"
warte_fertig

# 5. npx fehlt: still, keine Marke (beim nächsten Start mit npx klappt es).
neu; nur_werkzeuge "$C/leer"; PFAD="$C/leer"; hook
[ "$RC" = 0 ] && [ -z "$OUT" ] && [ ! -f "$(MARKE)" ] && ok || bad "5: ohne npx still" "$RC $OUT"

# 6. Kein ~/.agents: still.
neu; rm -rf "$H/.agents"; hook; sleep 1
[ -z "$OUT" ] && [ -z "$(cat "$C/log")" ] && ok || bad "6: ohne ~/.agents still" "$OUT"

# 7. Antigravity: gültige JSON-Antwort, auch wenn nichts zu tun ist.
neu; hook --json
[ "$OUT" = "{}" ] && ok || bad "7: --json gibt {} aus" "$OUT"
hook --json
[ "$OUT" = "{}" ] && ok || bad "7: --json auch beim gesperrten zweiten Start" "$OUT"
warte_fertig

# 4b. Nur ein eindeutiges "an" startet (H8).
for cfg in '{\n  "skillsAuffrischen":\n    "aus"\n}' '{"runGate": "aus"}' '{"skillsAuffrischen": "an",' '{"skillsAuffrischen": "AN"}' '["skillsAuffrischen", "an"]' 'fehlt'; do
  neu
  if [ "$cfg" = fehlt ]; then rm -f "$P/.om/config.json"; else printf "$cfg\n" > "$P/.om/config.json"; fi
  hook; sleep 1
  [ -z "$(cat "$C/log")" ] && [ ! -f "$(MARKE)" ] && ok || bad "4b: kein update bei $cfg" "$(cat "$C/log")"
done
neu; printf '{\n  "skillsAuffrischen":\n    "an"\n}\n' > "$P/.om/config.json"; hook
warte_log && ok || bad "4b: mehrzeiliges an startet" "$(cat "$C/log")"
warte_fertig
# 4c. Ohne Python bleibt der Hook still (Schalter nicht lesbar heißt aus).
neu; mkdir -p "$C/ohnepy"; for t in bash cat dirname find rm nohup; do ln -sf "$(command -v "$t")" "$C/ohnepy/$t"; done
cp "$BIN/npx" "$C/ohnepy/"; PFAD="$C/ohnepy"; hook; sleep 1
[ -z "$(cat "$C/log")" ] && [ "$RC" = 0 ] && ok || bad "4c: ohne Python kein update" "$(cat "$C/log") $OUT"

# 4d. Marke und Log folgen keinem Symlink (M7).
neu; echo wichtig > "$C/fremd.txt"; ln -s "$C/fremd.txt" "$H/.agents/.om-skills-update.log"; hook; sleep 1
[ "$(cat "$C/fremd.txt")" = wichtig ] && ok || bad "4d: Log-Symlink kürzt das Ziel nicht"
[ -z "$(cat "$C/log")" ] && ok || bad "4d: mit Log-Symlink kein update" "$(cat "$C/log")"
neu; echo wichtig > "$C/fremd.txt"; ln -s "$C/fremd.txt" "$(MARKE)"; hook; sleep 1
[ "$(cat "$C/fremd.txt")" = wichtig ] && [ -L "$(MARKE)" ] && ok || bad "4d: Marken-Symlink bleibt, Ziel unverändert"
neu; mkdir -p "$(MARKE)"; hook; sleep 1
[ -d "$(MARKE)" ] && [ -z "$(cat "$C/log")" ] && ok || bad "4d: Marke als Ordner, kein update"

# 8. Verdrahtung: SessionStart in Claude Code, Codex und Antigravity.
s() { $PY_CMD -c "import json,sys; d=json.load(open(sys.argv[1])); print($2)" "$1" 2>&1; }
case "$(s "$ROOT/.claude/settings.json" "[h['command'] for e in d['hooks']['SessionStart'] for h in e['hooks']]")" in
  *skills-auffrischen.sh*) ok ;; *) bad "8: .claude/settings.json SessionStart" ;; esac
case "$(s "$ROOT/.codex/hooks.json" "[h['command'] for e in d['hooks']['SessionStart'] for h in e['hooks']]")" in
  *skills-auffrischen.sh*) ok ;; *) bad "8: .codex/hooks.json SessionStart" ;; esac
case "$(s "$ROOT/.agents/hooks.json" "[h['command'] for g in d.values() for h in g.get('SessionStart', [])]")" in
  *"skills-auffrischen.sh --json"*) ok ;; *) bad "8: .agents/hooks.json SessionStart mit --json" ;; esac

w="$(s "$ROOT/.codex/hooks.json" "[h.get('commandWindows','') for e in d['hooks']['SessionStart'] for h in e['hooks'] if 'skills-auffrischen' in h['command']]")"
case "$w" in *"skills-auffrischen.sh"*) ok ;; *) bad "8: Codex-Eintrag hat commandWindows" "$w" ;; esac
a="$(s "$ROOT/.agents/hooks.json" "[h['command'] for g in d.values() for h in g.get('SessionStart', []) if 'skills-auffrischen' in h['command']]")"
# Shell-neutral wie die übrigen Einträge: keine Zeichen, die cmd.exe oder PowerShell auswerten.
case "$w$a" in *'$'* | *'%'* | *'&'* | *'|'* | *';'* | *'`'*) bad "8: Windows-Befehle shell-neutral" "$w $a" ;; *) ok ;; esac

# Der lokale OM-Spiegel läuft unabhängig von der Wochenmarke und von npx.
neu
mkdir -p "$H/.local/share/om-mirror"
printf '#!/bin/sh\necho "$1" >> "$LOGFILE"\n' > "$H/.local/share/om-mirror/refresh"
chmod +x "$H/.local/share/om-mirror/refresh"
touch "$(MARKE)"
hook --json
for tick in {1..30}; do grep -q '^--due$' "$C/log" && break; sleep 0.1; done
grep -qx -- '--due' "$C/log" && [ "$OUT" = '{}' ] && ok || bad "OM-Spiegel trotz Wochenmarke"
printf '{"skillsAuffrischen":"aus"}\n' > "$P/.om/config.json"
: > "$C/log"
hook
sleep 0.3
[ ! -s "$C/log" ] && ok || bad "OM-Spiegel trotz ausgeschaltetem Schalter"

echo "skills-auffrischen: $pass grün, $fail rot"
[ "$fail" -eq 0 ]
