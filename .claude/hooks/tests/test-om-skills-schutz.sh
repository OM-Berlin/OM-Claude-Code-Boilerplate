#!/usr/bin/env bash
# Tests für die Schutzregeln in .claude/scripts/om-skills.sh (Codex-Schlussreview 15.12.2026):
#   C1   belegte Ziele in ~/.agents/skills (Ordner ohne SKILL.md, Symlink, fremde Herkunft laut
#        Lock-Datei) werden nie an die skills-CLI gegeben, sondern als Konflikt gemeldet
#   H7   doppelt nur bei einer zweiten echten SKILL.md (realpath); Projektkopie zählt für
#        session-handoff und reflect; OpenCode-Orte
#   H9   update prüft jedes Ziel nach und wertet das Schreiben des Stempels aus
#   H10  schreibende Aufrufe nur, wenn Node (os.homedir) denselben Ort meint wie die Prüfung
#   M3   Sperre mit Prozessnummer, M4 Lock-Datei unter XDG_STATE_HOME, M6 python -X utf8
# Eigenes HOME, Attrappen für codex, pi, opencode, npx, node, curl und git; das echte Home, das
# echte ~/.agents und das Netz bleiben unberührt.
# Lauf: bash .claude/hooks/tests/test-om-skills-schutz.sh
# bash 3.2 kompatibel (macOS).
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
. "$ROOT/.claude/hooks/find-python.sh"
find_python || { echo "Python 3 fehlt, Test übersprungen (gesucht: python3, python, py -3)"; exit 0; }
WORK="$(mktemp -d)"
trap 'chmod -R u+w "$WORK" 2>/dev/null; rm -rf "$WORK"' EXIT

pass=0; fail=0
ok()  { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); echo "FAIL: $1"; [ -n "${2:-}" ] && echo "      $2"; }

MATT="ask-matt diagnosing-bugs grill-with-docs triage improve-codebase-architecture setup-matt-pocock-skills tdd to-spec to-tickets wayfinder implement implement-spec prototype research domain-modeling codebase-design code-review pr retro wizard grill-me grilling handoff teach to-questionnaire wait-what writing-for-agents"
OMCORE="om-okf os-audit om-judge om-grill fable-mode"

BIN="$WORK/bin"; mkdir -p "$BIN"
for p in codex pi opencode; do printf '#!/bin/sh\n[ "$1 $2" = "plugin list" ] && echo "{\\"installed\\":[]}"\nexit 0\n' > "$BIN/$p"; done
printf '#!/bin/sh\nprintf %%s "${FAKE_NODE_HOME:-$HOME}"\n' > "$BIN/node"
cat > "$BIN/npx" <<'FAKE'
#!/bin/sh
echo "npx $*" >> "$LOGFILE"
prev=""
for a; do
  [ "$prev" = "--skill" ] && [ "$a" != "${FAKE_NPX_SKIP:-}" ] && rm -rf "$HOME/.agents/skills/$a" &&
    mkdir -p "$HOME/.agents/skills/$a" && echo x > "$HOME/.agents/skills/$a/SKILL.md"
  prev="$a"
done
exit 0
FAKE
printf '#!/bin/sh\ncat "$FAKE_STATE/plugin.json"\n' > "$BIN/curl"
printf '#!/bin/sh\nexit 0\n' > "$BIN/git"
chmod +x "$BIN"/*
PYDIR="$WORK/py-bin"; mkdir -p "$PYDIR"   # nur Python, nicht sein ganzer Ordner (Homebrew: npx, codex)
ln -sf "$(command -v "${PY_CMD%% *}")" "$PYDIR/${PY_CMD%% *}"

n=0
neu() {
  n=$((n + 1)); C="$WORK/fall$n"; P="$C/projekt"; H="$C/home"; S="$C/state"
  mkdir -p "$P/.claude/scripts" "$P/.claude/hooks" "$P/.agents/skills" "$H/.agents/skills" "$S"
  cp "$ROOT/.claude/hooks/find-python.sh" "$P/.claude/hooks/"
  cp "$ROOT/.claude/scripts/om-skills.sh" "$ROOT/.claude/scripts/om-skills.py" "$P/.claude/scripts/"
  : > "$C/log"; AGDIR="$H/.agents/skills"; FAKE_ENV=""; PFAD="$BIN:$PYDIR:/usr/bin:/bin"
}
skill_an() { local d="$1" s; shift; for s in "$@"; do mkdir -p "$d/$s"; echo x > "$d/$s/SKILL.md"; done; }
# shellcheck disable=SC2086
voll() { skill_an "$H/.agents/skills" $MATT $OMCORE; skill_an "$P/.agents/skills" session-handoff reflect; }
laufen() {
  OUT="$(cd "$P" && env -u XDG_STATE_HOME HOME="$H" OM_AGENTS_SKILLS_DIR="$AGDIR" FAKE_STATE="$S" LOGFILE="$C/log" \
    PATH="$PFAD" $FAKE_ENV bash .claude/scripts/om-skills.sh "$@" 2>&1)"; RC=$?
}
hat() { printf '%s\n' "$OUT" | grep -qF -- "$1"; }
erwarte() { if hat "$2"; then ok; else bad "$1" "gesucht: $2 | Ausgabe: $(printf '%s' "$OUT" | tr '\n' '|')"; fi; }
nicht() { if hat "$2"; then bad "$1" "gefunden: $2 | Ausgabe: $(printf '%s' "$OUT" | tr '\n' '|')"; else ok; fi; }
rc_ist() { if [ "$RC" -eq "$2" ]; then ok; else bad "$1" "Exit $RC statt $2 | $(printf '%s' "$OUT" | tr '\n' '|')"; fi; }
log_nicht() { if grep -qE -- "$2" "$C/log"; then bad "$1" "Log: $(tr '\n' '|' < "$C/log")"; else ok; fi; }
log_hat() { if grep -qF -- "$2" "$C/log"; then ok; else bad "$1" "Log: $(tr '\n' '|' < "$C/log")"; fi; }
lock() { # Zeilen "name source" -> Lock-Datei $1
  mkdir -p "$(dirname "$1")"
  $PY_CMD -c '
import json, sys
d = {"version": 3, "skills": {}}
for z in sys.stdin.read().splitlines():
    t = z.split()
    if len(t) >= 2:
        e = {"source": t[1], "sourceType": "github"}
        if len(t) > 2:
            e["ref"] = t[2]
        d["skills"][t[0]] = e
json.dump(d, open(sys.argv[1], "w"))' "$1"
}
plugin_json() { local s f=1; { printf '{"skills":['; for s in "$@"; do [ $f = 1 ] || printf ','; f=0; printf '"./skills/x/%s"' "$s"; done; printf ']}\n'; } > "$S/plugin.json"; }

# ---- C1: belegte Ziele -------------------------------------------------------------------
neu; voll; rm -rf "$H/.agents/skills/tdd"; mkdir -p "$H/.agents/skills/tdd"; echo "meine Notizen" > "$H/.agents/skills/tdd/eigen.txt"
rm -rf "$H/.agents/skills/grilling"
laufen install --profil team --programm agenten
erwarte "C1a: Ordner ohne SKILL.md ist Konflikt" "Agenten  tdd  Konflikt: ~/.agents/skills/tdd ist belegt (belegt ohne SKILL.md, eigene Dateien)"
[ "$(cat "$H/.agents/skills/tdd/eigen.txt" 2>/dev/null)" = "meine Notizen" ] && ok || bad "C1a: eigene Datei bleibt erhalten"
log_nicht "C1a: tdd geht nicht an die skills-CLI" '--skill tdd'
erwarte "C1a: freies Ziel wird installiert" "Agenten  grilling  installiert"
rc_ist "C1a: Konflikt heißt Exit 1" 1
neu; voll; rm -rf "$H/.agents/skills/tdd"; mkdir -p "$C/woanders"; echo eigen > "$C/woanders/datei"; ln -s "$C/woanders" "$H/.agents/skills/tdd"
laufen install --profil team --programm agenten
erwarte "C1b: Symlink ist Konflikt" "Agenten  tdd  Konflikt: ~/.agents/skills/tdd ist belegt (Symlink)"
[ -L "$H/.agents/skills/tdd" ] && [ -f "$C/woanders/datei" ] && ok || bad "C1b: Symlink und Ziel bleiben"
log_nicht "C1b: kein Aufruf für tdd" '--skill tdd'
neu; voll; rm -rf "$H/.agents/skills/tdd"; ln -s "$C/gibtsnicht" "$H/.agents/skills/tdd"
laufen install --profil team --programm agenten
erwarte "C1c: kaputter Symlink ist Konflikt" "Agenten  tdd  Konflikt"
neu; voll; rm -rf "$H/.agents/skills/tdd"; mkdir -p "$H/.agents/skills/tdd"; echo rest > "$H/.agents/skills/tdd/rest.txt"
printf 'tdd mattpocock/skills\n' | lock "$H/.agents/.skill-lock.json"
laufen install --profil team --programm agenten
erwarte "C1d: Lock-Eintrag ohne SKILL.md bleibt Konflikt (eigene Dateien möglich)" "Agenten  tdd  Konflikt: ~/.agents/skills/tdd ist belegt (belegt ohne SKILL.md, eigene Dateien)"
[ -f "$H/.agents/skills/tdd/rest.txt" ] && ok || bad "C1d: eigene Datei bleibt"
rc_ist "C1d: Exit 1" 1
neu; voll; rm -rf "$H/.agents/skills/tdd"; mkdir -p "$H/.agents/skills/tdd"; echo rest > "$H/.agents/skills/tdd/rest.txt"
printf 'tdd fremd/skills\n' | lock "$H/.agents/.skill-lock.json"
laufen install --profil team --programm agenten
erwarte "C1e: fremde Herkunft laut Lock-Datei ist Konflikt" "Agenten  tdd  Konflikt"
[ -f "$H/.agents/skills/tdd/rest.txt" ] && ok || bad "C1e: Inhalt bleibt"
# update: neuer Skill aus plugin.json, Ziel belegt
# shellcheck disable=SC2086
neu; voll; plugin_json $MATT neuer-skill; mkdir -p "$H/.agents/skills/neuer-skill"; echo mein > "$H/.agents/skills/neuer-skill/eigen.txt"
laufen update
rc_ist "C1f: update mit Konflikt Exit 1" 1
erwarte "C1f: update meldet Konflikt" "Konflikt: ~/.agents/skills/neuer-skill ist belegt"
[ -f "$H/.agents/skills/neuer-skill/eigen.txt" ] && ok || bad "C1f: update lässt eigene Datei stehen"
log_nicht "C1f: kein add für neuer-skill" '--skill neuer-skill'

# ---- H7: doppelt nur bei echter zweiter Kopie --------------------------------------------
neu; voll; skill_an "$H/.agents/skills" session-handoff
laufen check --profil team --programm agenten
erwarte "H7a: globale Kopie neben Projektkopie ist doppelt" "Agenten  session-handoff  doppelt (Kopie in ~/.agents/skills/session-handoff, die Projektkopie zählt, entfernen: rm -rf ~/.agents/skills/session-handoff)"
rc_ist "H7a: Exit 1" 1
printf 'session-handoff OM-Berlin/OM-Skill-Library\n' | lock "$H/.agents/.skill-lock.json"
laufen check --profil team --programm agenten
erwarte "H7b: aus der skills-CLI: Entfernen über die CLI" "entfernen: npx skills@1.11.0 remove -g session-handoff)"
neu; voll; ln -s "$P/.agents/skills/reflect" "$H/.agents/skills/reflect"
laufen check --profil kunde --programm agenten
nicht "H7c: Symlink auf die Projektkopie ist keine zweite Kopie" "reflect  doppelt"
rc_ist "H7c: Exit 0" 0
neu; voll; mkdir -p "$H/.pi/agent/skills/tdd" "$H/.gemini/config/skills/grilling"
laufen check --profil team --programm agenten
nicht "H7d: Ordner ohne SKILL.md ist nicht doppelt" "doppelt"
rc_ist "H7d: Exit 0" 0
neu; voll; skill_an "$P/.opencode/skills" tdd; skill_an "$H/.claude/skills" grilling; skill_an "$P/.agents/skills" pr
laufen check --profil team --programm agenten
erwarte "H7e: OpenCode-Projektordner" "Agenten  tdd  doppelt (Kopie in .opencode/skills/tdd, entfernen: rm -rf .opencode/skills/tdd)"
erwarte "H7e: ~/.claude/skills liest OpenCode mit" "Agenten  grilling  doppelt (Kopie in ~/.claude/skills/grilling"
erwarte "H7e: Matt-Skill zusätzlich im Projekt" "Agenten  pr  doppelt (Kopie in .agents/skills/pr"
PFAD="$WORK/ohneoc:$PYDIR:/usr/bin:/bin"; mkdir -p "$WORK/ohneoc"; cp "$BIN/pi" "$BIN/npx" "$BIN/node" "$BIN/git" "$WORK/ohneoc/" 2>/dev/null
laufen check --profil team --programm agenten
nicht "H7f: ohne OpenCode zählt ~/.claude/skills nicht" "grilling  doppelt"
erwarte "H7f: .opencode/skills zählt immer" "tdd  doppelt"
neu; voll; skill_an "$P/.claude/skills" session-handoff reflect; cp "$P/.agents/skills/reflect/SKILL.md" "$P/.claude/skills/reflect/SKILL.md"
echo anders > "$P/.claude/skills/session-handoff/SKILL.md"
laufen check --profil kunde --programm agenten
nicht "H7g: gleicher Claude-Spiegel der Projektkopie ist gewollt" "reflect  doppelt"
erwarte "H7g: abweichender Claude-Spiegel ist doppelt (OpenCode liest beide)" "session-handoff  doppelt (Kopie in .claude/skills/session-handoff"

# ---- H9: update prüft nach ---------------------------------------------------------------
# shellcheck disable=SC2086
neu; voll; plugin_json $MATT neuer-skill; FAKE_ENV="FAKE_NPX_SKIP=neuer-skill"
laufen update
rc_ist "H9a: still ausgelassener Skill heißt Exit 1" 1
erwarte "H9a: fehlender Skill genannt" "nach dem update fehlen: neuer-skill"
nicht "H9a: kein update fertig" "update fertig"
[ "$($PY_CMD -c 'import json,sys; print(json.load(open(sys.argv[1]))["neu"])' "$H/.agents/.om-skills-update.json")" = "[]" ] && ok ||
  bad "H9a: Stempel nennt nur wirklich installierte Skills als neu"
# shellcheck disable=SC2086
neu; voll; plugin_json $MATT; mkdir -p "$H/.agents/.om-skills-update.json"
laufen update
rc_ist "H9b: Stempel nicht schreibbar heißt Exit 1" 1
erwarte "H9b: Meldung" "ließ sich nicht schreiben"
nicht "H9b: kein update fertig" "update fertig"

# ---- H10: Speicherort der CLI -------------------------------------------------------------
neu; voll; rm -rf "$H/.agents/skills/tdd"; FAKE_ENV="FAKE_NODE_HOME=$C/userprofile"
laufen install --profil team --programm agenten
erwarte "H10a: abweichender Node-Ort wird gemeldet" "fehlgeschlagen: die skills-CLI schreibt nach $C/userprofile/.agents/skills, geprüft wird ~/.agents/skills"
log_nicht "H10a: kein schreibender Aufruf" '^npx '
rc_ist "H10a: Exit 1" 1
# shellcheck disable=SC2086
plugin_json $MATT; laufen update
rc_ist "H10b: update bricht ab" 1
erwarte "H10b: Grund" "Abbruch: die skills-CLI schreibt nach"
log_nicht "H10b: update ruft die CLI nicht" '^npx '
neu; AGDIR="$C/pruefort/skills"; skill_an "$AGDIR" $MATT; skill_an "$P/.agents/skills" session-handoff reflect; rm -rf "$AGDIR/tdd"
laufen install --profil kunde --programm agenten
log_nicht "H10c: OM_AGENTS_SKILLS_DIR schreibt nie über die CLI" '^npx '
erwarte "H10c: Meldung nennt beide Orte" "geprüft wird $C/pruefort/skills"
neu; voll; rm -rf "$H/.agents/skills/tdd"; ln -s "$H" "$C/home-link"; FAKE_ENV="FAKE_NODE_HOME=$C/home-link"
laufen install --profil team --programm agenten
erwarte "H10d: derselbe Ort über einen Symlink ist in Ordnung" "Agenten  tdd  installiert"

# ---- M3: Sperre --------------------------------------------------------------------------
# shellcheck disable=SC2086
neu; voll; plugin_json $MATT; mkdir "$H/.agents/.om-skills-update.lock"; echo $$ > "$H/.agents/.om-skills-update.lock/pid"
touch -t "$(date -v-2H +%Y%m%d%H%M 2>/dev/null || date -d '2 hours ago' +%Y%m%d%H%M)" "$H/.agents/.om-skills-update.lock"
laufen update
rc_ist "M3a: lebender Besitzer, auch nach 2 Stunden: Exit 0" 0
erwarte "M3a: läuft schon" "update läuft schon"
log_nicht "M3a: kein npx" '^npx '
[ "$(cat "$H/.agents/.om-skills-update.lock/pid")" = "$$" ] && ok || bad "M3a: fremde Sperre bleibt"
( exit 0 ) & tot=$!; wait "$tot"
echo "$tot" > "$H/.agents/.om-skills-update.lock/pid"
laufen update
erwarte "M3b: Sperre eines beendeten Prozesses wird ersetzt" "Sperre eines beendeten update"
log_hat "M3b: update lief" "update -g -y --source mattpocock/skills"
[ -d "$H/.agents/.om-skills-update.lock" ] && bad "M3b: eigene Sperre am Ende weg" || ok
neu; voll; chmod 555 "$H/.agents"
laufen update
chmod 755 "$H/.agents"
rc_ist "M3c: Sperre nicht anlegbar heißt Exit 1" 1
erwarte "M3c: Meldung" "lässt sich nicht anlegen"

# ---- M4: Lock-Datei unter XDG_STATE_HOME --------------------------------------------------
# shellcheck disable=SC2086
neu; voll; plugin_json $MATT; printf 'tdd mattpocock/skills abc\n' | lock "$C/xdg/skills/.skill-lock.json"
FAKE_ENV="XDG_STATE_HOME=$C/xdg"
laufen update
log_hat "M4: Pin aus der Lock-Datei unter XDG_STATE_HOME wird gelöst" "add mattpocock/skills -g -a codex -a pi -y --skill tdd"

# ---- M6: isoliertes Python mit UTF-8 --------------------------------------------------------
grep -q 'pyq() { $PY_CMD -I -X utf8 ' "$ROOT/.claude/scripts/om-skills.sh" && ok || bad "M6: pyq mit -I -X utf8"

echo
echo "om-skills-schutz: $pass grün, $fail rot"
[ "$fail" -eq 0 ]
