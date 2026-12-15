#!/usr/bin/env bash
# Tests für .claude/scripts/om-skills.sh (Claude Code über Plugins, Agenten über ~/.agents/skills).
# Jeder Fall läuft in einem eigenen Wegwerf-Projekt mit eigenem HOME und Attrappen für claude,
# codex, agy, pi, opencode, npx und git im PATH. Die Attrappen halten ihren Zustand in Dateien,
# geben je nach Zustand JSON aus und schreiben jeden Aufruf in eine Logdatei. Das echte Home,
# das echte ~/.agents, der echte Claude-Plugin-Stand und das Netz bleiben unberührt.
# Geprüft wird: Ausgabezeilen je Programm und Skill, Exitcodes, Profil-Automatik, Reihenfolge der
# Installationsaufrufe (Marketplace vor Plugin, mit Pin; skills-CLI mit Pin und Skill-Liste),
# Pin-Abweichung, Doppel-Warnungen (Codex-Plugin, Antigravity-Plugin, Sonderorte), Alias codex,
# Prüfort über OM_AGENTS_SKILLS_DIR, settings.json bleibt byte-gleich, fehlendes Python.
# Lauf: bash .claude/hooks/tests/test-om-skills.sh
# bash 3.2 kompatibel (macOS).
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
. "$ROOT/.claude/hooks/find-python.sh"
find_python || { echo "Python 3 fehlt, Test übersprungen (gesucht: python3, python, py -3)"; exit 0; }
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

pass=0; fail=0
ok()  { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); echo "FAIL: $1"; [ -n "${2:-}" ] && echo "      $2"; }

# Soll-Listen, unabhängig vom Skript aufgeschrieben (Matt: plugin.json 1.3.2).
MATT="ask-matt diagnosing-bugs grill-with-docs triage improve-codebase-architecture setup-matt-pocock-skills tdd to-spec to-tickets wayfinder implement implement-spec prototype research domain-modeling codebase-design code-review pr retro wizard grill-me grilling handoff teach to-questionnaire wait-what writing-for-agents"
# om-core global für die Agenten; session-handoff und reflect kommen als Projektkopie (KOPIEN).
OMCORE="om-okf os-audit om-judge om-grill fable-mode"

# ---- Attrappen ----------------------------------------------------------------------------
BIN="$WORK/bin"; mkdir -p "$BIN"
cat > "$BIN/claude" <<'FAKE'
#!/bin/sh
echo "claude $*" >> "$LOGFILE"
echo "$(pwd -P)|claude $*" >> "$LOGFILE.cwd"
S="$FAKE_STATE"
name_of() { case "$1" in mattpocock/skills) echo mattpocock ;; OM-Berlin/OM-Skill-Library) echo om-skills ;; *) echo andere ;; esac; }
case "$1 $2" in
  "plugin list")
    printf '['; first=1
    while read -r id en scope pfad; do
      [ -n "$id" ] || continue
      [ "$first" = 1 ] || printf ','; first=0
      [ -n "$scope" ] || scope=user
      if [ -n "$pfad" ]; then
        printf '{"id":"%s","scope":"%s","enabled":%s,"projectPath":"%s"}' "$id" "$scope" "$en" "$pfad"
      else
        printf '{"id":"%s","scope":"%s","enabled":%s}' "$id" "$scope" "$en"
      fi
    done < "$S/claude-plugins.txt"
    printf ']\n' ;;
  "plugin marketplace")
    case "$3" in
      list)
        printf '['; first=1
        while read -r n repo ref; do
          [ -n "$n" ] || continue
          [ "$first" = 1 ] || printf ','; first=0
          if [ "$ref" = "-" ]; then
            printf '{"name":"%s","source":"github","repo":"%s"}' "$n" "$repo"
          else
            printf '{"name":"%s","source":"github","repo":"%s","ref":"%s"}' "$n" "$repo" "$ref"
          fi
        done < "$S/claude-mkt.txt"
        printf ']\n' ;;
      add)
        src="$4"; repo="${src%%#*}"; ref="-"
        case "$src" in *"#"*) ref="${src#*#}" ;; esac
        echo "$(name_of "$repo") $repo $ref" >> "$S/claude-mkt.txt" ;;
    esac ;;
  "plugin install")
    if [ -n "${FAKE_CLAUDE_INSTALL_FAIL:-}" ]; then echo "Fehler: Netz weg" >&2; echo "zweite Zeile" >&2; exit 1; fi
    echo "$3 true" >> "$S/claude-plugins.txt" ;;
esac
exit 0
FAKE
# codex und agy: nur plugin list --json (Doppel-Prüfung); jeder andere Aufruf wird protokolliert.
cat > "$BIN/codex" <<'FAKE'
#!/bin/sh
echo "codex $*" >> "$LOGFILE"
echo "$(pwd -P)|codex $*" >> "$LOGFILE.cwd"
if [ "$1 $2" = "plugin list" ]; then
  [ -n "${FAKE_CODEX_KAPUTT:-}" ] && { echo "kein json"; exit 0; }
  printf '{"installed":['; first=1
  while read -r id; do
    [ -n "$id" ] || continue
    [ "$first" = 1 ] || printf ','; first=0
    printf '{"pluginId":"%s","installed":true,"enabled":true}' "$id"
  done < "$FAKE_STATE/codex-plugins.txt"
  printf '],"available":[]}\n'
fi
exit 0
FAKE
cat > "$BIN/agy" <<'FAKE'
#!/bin/sh
echo "agy $*" >> "$LOGFILE"
if [ "$1 $2" = "plugin list" ]; then
  printf '['; first=1
  while read -r n; do
    [ -n "$n" ] || continue
    [ "$first" = 1 ] || printf ','; first=0
    printf '{"name":"%s","enabled":true,"version":"1.0.0","skills":["tdd"]}' "$n"
  done < "$FAKE_STATE/agy-plugins.txt"
  printf ']\n'
fi
exit 0
FAKE
printf '#!/bin/sh\necho "pi $*" >> "$LOGFILE"\nexit 0\n' > "$BIN/pi"
printf '#!/bin/sh\necho "opencode $*" >> "$LOGFILE"\nexit 0\n' > "$BIN/opencode"
# node: nur für den Speicherort der skills-CLI (os.homedir()); FAKE_NODE_HOME spielt Windows nach,
# wo Node USERPROFILE statt HOME nimmt.
printf '#!/bin/sh\nprintf %%s "${FAKE_NODE_HOME:-$HOME}"\n' > "$BIN/node"
# npx: protokolliert den Aufruf und legt jeden --skill unter $HOME/.agents/skills an, wie die
# echte skills-CLI. FAKE_NPX_FAIL=alle|om lässt alle bzw. nur OM-Berlin-Aufrufe scheitern.
cat > "$BIN/npx" <<'FAKE'
#!/bin/sh
echo "npx $*" >> "$LOGFILE"
echo "$(pwd -P)|npx $*" >> "$LOGFILE.cwd"
case "${FAKE_NPX_FAIL:-}" in
  alle) echo "Fehler" >&2; exit 1 ;;
  update) [ "$3" = "update" ] && { echo "Fehler" >&2; exit 1; } ;;
  om) case "$*" in *OM-Berlin*) echo "Fehler: kein Zugriff" >&2; exit 1 ;; esac ;;
esac
prev=""
for a; do
  # FAKE_NPX_SKIP: diesen Skill still auslassen (wie die echte CLI bei einem nicht gefundenen Skill).
  [ "$prev" = "--skill" ] && [ "$a" != "${FAKE_NPX_SKIP:-}" ] && mkdir -p "$HOME/.agents/skills/$a" && echo x > "$HOME/.agents/skills/$a/SKILL.md"
  prev="$a"
done
exit 0
FAKE
# curl: liefert $FAKE_STATE/plugin.json (Matts plugin.json), FAKE_CURL_FAIL=1 heißt kein Netz.
cat > "$BIN/curl" <<'FAKE'
#!/bin/sh
echo "curl $*" >> "$LOGFILE"
[ -n "${FAKE_CURL_FAIL:-}" ] && exit 6
cat "$FAKE_STATE/plugin.json"
FAKE
cat > "$BIN/git" <<'FAKE'
#!/bin/sh
echo "git $*" >> "$LOGFILE"
[ "$1" = "ls-remote" ] && exit "${FAKE_GIT_RC:-0}"
exit 0
FAKE
chmod +x "$BIN"/*

# Ordner des gefundenen Python in jeden PATH (unter Windows liegt es nicht in /usr/bin).
PYDIR="$WORK/py-bin"; mkdir -p "$PYDIR"   # nur Python, nicht sein ganzer Ordner (Homebrew: npx, codex)
ln -sf "$(command -v "${PY_CMD%% *}")" "$PYDIR/${PY_CMD%% *}"

# ---- Fallaufbau ---------------------------------------------------------------------------
n=0
neu() { # Frisches Projekt mit Skript, find-python und settings.json; Zustandsdateien leer
  n=$((n + 1)); C="$WORK/fall$n"; P="$C/projekt"; S="$C/state"; H="$C/home"
  mkdir -p "$P/.claude/scripts" "$P/.claude/hooks" "$P/.claude/skills" "$P/.agents/skills" "$P/.om" "$H/.agents/skills" "$S"
  cp "$ROOT/.claude/hooks/find-python.sh" "$P/.claude/hooks/"
  [ -f "$ROOT/.claude/scripts/om-skills.sh" ] && cp "$ROOT/.claude/scripts/om-skills.sh" "$ROOT/.claude/scripts/om-skills.py" "$P/.claude/scripts/"
  cp "$ROOT/.claude/settings.json" "$P/.claude/settings.json"
  : > "$S/claude-plugins.txt"; : > "$S/claude-mkt.txt"; : > "$S/codex-plugins.txt"; : > "$S/agy-plugins.txt"
  : > "$C/log"; : > "$C/log.cwd"; FAKE_ENV=""; AGDIR="$H/.agents/skills"
  BASEPATH="$BIN:$PYDIR:/usr/bin:/bin"
}
claude_plugin() { echo "$1 ${2:-true} ${3:-user} ${4:-}" >> "$S/claude-plugins.txt"; }
claude_mkt()    { echo "$1 $2 ${3:--}" >> "$S/claude-mkt.txt"; }
voll_claude() { claude_plugin mattpocock-skills@mattpocock; claude_plugin om-core@om-skills
  claude_mkt mattpocock mattpocock/skills; claude_mkt om-skills OM-Berlin/OM-Skill-Library; }
skill_an() { # $1 = Ordner, Rest = Skills
  local d="$1" s; shift
  for s in "$@"; do mkdir -p "$d/$s"; echo x > "$d/$s/SKILL.md"; done
}
# shellcheck disable=SC2086
voll_agenten() { skill_an "$H/.agents/skills" $MATT $OMCORE; skill_an "$P/.agents/skills" session-handoff reflect; }
kopien() { # $1 = claude|agenten|beide
  local k
  for k in session-handoff reflect; do
    case "$1" in claude|beide) skill_an "$P/.claude/skills" "$k" ;; esac
    case "$1" in agenten|beide) skill_an "$P/.agents/skills" "$k" ;; esac
  done
}
laufen() { # Argumente an om-skills.sh; setzt OUT und RC
  OUT="$(cd "$P" && env -u XDG_STATE_HOME HOME="$H" OM_AGENTS_SKILLS_DIR="$AGDIR" FAKE_STATE="$S" LOGFILE="$C/log" \
    PATH="${LAUFPATH:-$BASEPATH}" $FAKE_ENV bash .claude/scripts/om-skills.sh "$@" 2>&1)"; RC=$?
}
nurbin() { # $1 = Ordnername, Rest = Attrappen, die dort liegen sollen; setzt LAUFPATH
  local d="$C/$1" b; shift; mkdir -p "$d"
  for b in "$@"; do cp "$BIN/$b" "$d/"; done
  LAUFPATH="$d:/usr/bin:/bin"
}
hat() { printf '%s\n' "$OUT" | grep -qF -- "$1"; }
zeilen() { printf '%s\n' "$OUT" | grep -cF -- "$1" || true; }
erwarte() { # $1=Beschreibung $2=Text, der in OUT stehen muss
  if hat "$2"; then ok; else bad "$1" "gesucht: $2 | Ausgabe: $(printf '%s' "$OUT" | tr '\n' '|')"; fi
}
nicht() { # $1=Beschreibung $2=Text, der NICHT in OUT stehen darf
  if hat "$2"; then bad "$1" "gefunden: $2 | Ausgabe: $(printf '%s' "$OUT" | tr '\n' '|')"; else ok; fi
}
rc_ist() { if [ "$RC" -eq "$2" ]; then ok; else bad "$1" "Exit $RC statt $2 | Ausgabe: $(printf '%s' "$OUT" | tr '\n' '|')"; fi; }
log_hat() { if grep -qF -- "$2" "$C/log"; then ok; else bad "$1" "gesucht im Log: $2 | Log: $(tr '\n' '|' < "$C/log")"; fi; }
log_nicht() { if grep -qE -- "$2" "$C/log"; then bad "$1" "Log: $(tr '\n' '|' < "$C/log")"; else ok; fi; }

# Ohne das Skript sind alle Fälle rot (Tests zuerst).
[ -f "$ROOT/.claude/scripts/om-skills.sh" ] || echo "HINWEIS: om-skills.sh fehlt noch, alle Fälle sind erwartungsgemäß rot."

# ---- 1. Alles da (Team) -------------------------------------------------------------------
neu; voll_claude; voll_agenten
laufen check --profil team
rc_ist "1: Exit 0" 0
if [ "$(zeilen '  da')" -eq 36 ]; then ok; else bad "1: 36 da-Zeilen (2 Claude, 27 Matt, 5 om-core, 2 Projektkopien)" "$OUT"; fi
erwarte "1: Zeile Claude Code mattpocock" "Claude Code  mattpocock-skills@mattpocock  da"
erwarte "1: Zeile Claude Code om-core" "Claude Code  om-core@om-skills  da"
erwarte "1: Agenten Matt" "Agenten  writing-for-agents  da"
erwarte "1: Agenten om-core" "Agenten  om-okf  da"
erwarte "1: Agenten-Kopf nennt Programme und Ort" "Agenten (codex agy pi opencode) lesen ~/.agents/skills"
if [ "$(printf '%s\n' "$OUT" | head -1)" = "Profil: team (--profil)" ]; then ok; else bad "1: Profil steht in der ersten Zeile" "$OUT"; fi
log_nicht "1: check mit gesetztem Profil ruft kein git" '^git '
log_nicht "1: check ändert nichts" 'marketplace add|plugin install|plugin add|^npx|remove|uninstall'
nicht "1: nichts doppelt" "doppelt"
# Jeder Matt-Skill der Soll-Liste hat eine Zeile
fehlend=""; for s in $MATT; do hat "Agenten  $s  da" || fehlend="$fehlend $s"; done
if [ -z "$fehlend" ]; then ok; else bad "1: alle 27 Matt-Skills geprüft" "fehlt:$fehlend"; fi
# Persönliche Ordner aus Matts Repo gehören nicht zur Soll-Liste
nicht "1: keine Fremdnamen" "Agenten  caveman"

# ---- 2. Agenten: Skill fehlt, Projektkopie, Kunde ----------------------------------------
neu; voll_claude; voll_agenten; rm -rf "$H/.agents/skills/om-judge" "$H/.agents/skills/tdd"
laufen check --profil team --programm agenten
erwarte "2a: om-core-Skill fehlt" "Agenten  om-judge  fehlt"
erwarte "2a: Matt-Skill fehlt" "Agenten  tdd  fehlt"
rc_ist "2a: Exit 1" 1
neu; voll_agenten; rm -rf "$H/.agents/skills/om-okf"; skill_an "$P/.agents/skills" om-okf
laufen check --profil team --programm agenten
erwarte "2b: om-core aus Projektkopie" "Agenten  om-okf  da (Projektkopie)"
erwarte "2b: Team: reflect als Projektkopie" "Agenten  reflect (Projektkopie)  da"
rc_ist "2b: Exit 0" 0
neu; skill_an "$H/.agents/skills" $MATT $OMCORE
laufen check --profil team --programm agenten
erwarte "2b: Team ohne Projektkopie: fehlt" "Agenten  session-handoff (Projektkopie)  fehlt"
rc_ist "2b: Team ohne Projektkopie Exit 1" 1
neu; voll_agenten; rm -rf "$H/.agents/skills/tdd"; skill_an "$P/.agents/skills" tdd
laufen check --profil team --programm agenten
erwarte "2c: Matt-Skill zählt nur global" "Agenten  tdd  fehlt"
neu; voll_agenten; rm -rf "$H/.agents/skills/tdd"; mkdir -p "$H/.agents/skills/tdd"
laufen check --profil team --programm agenten
erwarte "2d: Ordner ohne SKILL.md zählt nicht" "Agenten  tdd  fehlt"
neu; skill_an "$H/.agents/skills" $MATT; kopien agenten
laufen check --profil kunde --programm agenten
rc_ist "2e: Kunde ohne om-core Exit 0" 0
nicht "2e: Kunde prüft kein om-core" "Agenten  om-okf"
erwarte "2e: Kunde prüft Projektkopie" "Agenten  reflect (Projektkopie)  da"

# ---- 3. enabled false ---------------------------------------------------------------------
neu; claude_plugin mattpocock-skills@mattpocock false; claude_plugin om-core@om-skills true
claude_mkt mattpocock mattpocock/skills; claude_mkt om-skills OM-Berlin/OM-Skill-Library
voll_agenten
laufen check --profil team
erwarte "3: deaktiviertes Plugin fehlt" "Claude Code  mattpocock-skills@mattpocock  fehlt"
erwarte "3: aktives Plugin da" "Claude Code  om-core@om-skills  da"
rc_ist "3: Exit 1" 1

# ---- 4. Programm fehlt --------------------------------------------------------------------
neu; voll_claude; kopien claude; nurbin nurclaude claude git
laufen check --profil kunde; unset LAUFPATH
erwarte "4a: Agenten übersprungen" "Agenten  Basis-Skills  übersprungen (Programm fehlt"
erwarte "4a: Claude da" "Claude Code  mattpocock-skills@mattpocock  da"
rc_ist "4a: Exit 0, solange das andere Programm da ist" 0
neu; nurbin leer
laufen check --profil kunde; unset LAUFPATH
rc_ist "4b: alle Programme fehlen, Exit 1" 1
erwarte "4b: Meldung" "Weder Claude Code noch Codex, Antigravity, Pi oder OpenCode ist installiert"
neu; voll_claude; voll_agenten; nurbin nurclaude claude git
laufen check --profil team --programm agenten; unset LAUFPATH
rc_ist "4c: ausdrücklich verlangte Agenten fehlen, Exit 1" 1
erwarte "4c: Meldung nennt die Agenten" "Keines der Programme Codex, Antigravity, Pi, OpenCode ist installiert, nichts geprüft."
neu; voll_claude; voll_agenten
laufen check --profil team --programm claude
nicht "4d: --programm claude zeigt keine Agenten" "Agenten  "
log_nicht "4d: --programm claude fragt codex und agy nicht" '^(codex|agy) '
rc_ist "4d: Exit 0" 0
neu; voll_agenten; nurbin nurpi pi git
laufen check --profil team --programm agenten; unset LAUFPATH
rc_ist "4e: nur Pi installiert reicht" 0
erwarte "4e: Kopf nennt nur pi" "Agenten (pi) lesen"
neu; voll_agenten; nurbin nuropencode opencode git
laufen check --profil team --programm agenten; unset LAUFPATH
rc_ist "4f: nur OpenCode installiert reicht" 0
neu; voll_agenten; skill_an "$H/.gemini/config/skills" tdd; echo mattpocock-skills >> "$S/agy-plugins.txt"
nurbin nurpi pi git
laufen check --profil team --programm agenten; unset LAUFPATH
erwarte "4g: ohne agy kein Plugin-Check, Sonderort trotzdem" "Agenten  tdd  doppelt"
nicht "4g: ohne agy keine Plugin-Zeile" "Antigravity-Plugin"

# ---- 5. Installieren ----------------------------------------------------------------------
neu; kopien agenten
SETTINGS_VORHER="$(cksum < "$P/.claude/settings.json")"
laufen install --profil team
rc_ist "5: Exit 0 nach Installation" 0
erwarte "5: Agenten Matt installiert" "Agenten  tdd  installiert"
erwarte "5: Agenten om-core installiert" "Agenten  om-okf  installiert"
erwarte "5: Claude installiert gemeldet" "Claude Code  mattpocock-skills@mattpocock  installiert"
npxlog="$(grep '^npx ' "$C/log")"
erw_matt="npx --yes skills@1.11.0 add mattpocock/skills -g -a codex -a pi -y"
for s in $MATT; do erw_matt="$erw_matt --skill $s"; done
erw_om="npx --yes skills@1.11.0 add OM-Berlin/OM-Skill-Library -g -a codex -a pi -y"
for s in $OMCORE; do erw_om="$erw_om --skill $s"; done
if [ "$npxlog" = "$erw_matt
$erw_om" ]; then ok; else bad "5: genau zwei skills-Aufrufe (Matt ohne Pin, dann om-core)" "Ist:
$npxlog"; fi
claudelog="$(grep '^claude ' "$C/log" | grep -E 'marketplace add|plugin install')"
erwartet="claude plugin marketplace add mattpocock/skills --scope local
claude plugin marketplace add OM-Berlin/OM-Skill-Library --scope local
claude plugin install mattpocock-skills@mattpocock --scope local
claude plugin install om-core@om-skills --scope local"
if [ "$claudelog" = "$erwartet" ]; then ok; else bad "5: Claude-Aufrufe in Reihenfolge" "Ist:
$claudelog"; fi
log_nicht "5: Codex bekommt kein Plugin mehr" '^codex plugin (add|marketplace)'
if [ "$SETTINGS_VORHER" = "$(cksum < "$P/.claude/settings.json")" ]; then ok; else bad "5: settings.json byte-gleich"; fi
: > "$C/log"; laufen install --profil team
rc_ist "5: zweiter Lauf Exit 0" 0
log_nicht "5: zweiter Lauf installiert nichts" 'marketplace add|plugin install|plugin add|^npx'

# 5b. Teilweise da: nur Fehlendes wird geholt
neu; voll_claude; voll_agenten; rm -rf "$H/.agents/skills/tdd" "$H/.agents/skills/grilling" "$H/.agents/skills/os-audit"
laufen install --profil team --programm agenten
rc_ist "5b: Exit 0" 0
npxlog="$(grep '^npx ' "$C/log")"
if [ "$npxlog" = "npx --yes skills@1.11.0 add mattpocock/skills -g -a codex -a pi -y --skill tdd --skill grilling
npx --yes skills@1.11.0 add OM-Berlin/OM-Skill-Library -g -a codex -a pi -y --skill os-audit" ]; then ok
else bad "5b: nur fehlende Skills" "Ist:
$npxlog"; fi
erwarte "5b: vorhandener Skill bleibt da" "Agenten  pr  da"
neu; voll_agenten; rm -rf "$H/.agents/skills/tdd"
laufen install --profil team --programm agenten
log_nicht "5b: om-core vollständig, kein om-Aufruf" 'OM-Berlin'

# 5c. Installation scheitert
neu; FAKE_ENV="FAKE_CLAUDE_INSTALL_FAIL=1"
laufen install --profil team --programm claude
erwarte "5c: fehlgeschlagen mit erster Fehlerzeile" "fehlgeschlagen: Fehler: Netz weg"
nicht "5c: nur die erste Fehlerzeile" "zweite Zeile"
rc_ist "5c: Exit 1" 1
neu; FAKE_ENV="FAKE_NPX_FAIL=alle"
laufen install --profil team --programm agenten
erwarte "5d: skills-CLI scheitert" "Agenten  tdd  fehlgeschlagen: skills-CLI scheiterte (Exit 1)"
erwarte "5d: Befehl zum Nachmachen" "Hinweis: von Hand: npx --yes skills@1.11.0 add mattpocock/skills -g"
rc_ist "5d: Exit 1" 1
neu; skill_an "$H/.agents/skills" $MATT; FAKE_ENV="FAKE_NPX_FAIL=om"
laufen install --profil team --programm agenten
erwarte "5e: om-core ohne Zugriff" "Agenten  om-judge  fehlgeschlagen: skills-CLI scheiterte (Exit 1)"
erwarte "5e: klare Meldung mit Befehl" "Hinweis: om-core braucht Lesezugriff auf OM-Berlin/OM-Skill-Library. Von Hand: npx --yes skills@1.11.0 add OM-Berlin/OM-Skill-Library -g -a codex -a pi -y --skill om-okf"
erwarte "5e: Matt bleibt da" "Agenten  tdd  da"
rc_ist "5e: Exit 1" 1
neu; nurbin ohnenpx codex claude git
laufen install --profil team --programm agenten; unset LAUFPATH
erwarte "5f: npx fehlt" "Agenten  tdd  fehlgeschlagen: npx fehlt"
rc_ist "5f: Exit 1" 1

# ---- 6. Kunde: Projektkopien --------------------------------------------------------------
neu; voll_claude; skill_an "$H/.agents/skills" $MATT; kopien claude
laufen check --profil kunde
erwarte "6: Agenten reflect fehlt" "Agenten  reflect (Projektkopie)  fehlt"
erwarte "6: Agenten session-handoff fehlt" "Agenten  session-handoff (Projektkopie)  fehlt"
erwarte "6: Claude reflect da" "Claude Code  reflect (Projektkopie)  da"
rc_ist "6: Exit 1" 1
nicht "6: Kunde hat kein om-core in der Basis" "om-core@om-skills"
laufen install --profil kunde
if [ -f "$P/.agents/skills/reflect/SKILL.md" ]; then bad "6: install legt keine Kopie an"; else ok; fi
erwarte "6: Kopie bleibt fehlt" "Agenten  reflect (Projektkopie)  fehlt"
log_nicht "6: Kunde holt kein om-core" 'OM-Berlin/OM-Skill-Library -g'
rc_ist "6: Exit 1 bei fehlender Kopie" 1
neu; voll_claude; skill_an "$H/.agents/skills" $MATT; kopien beide
laufen check --profil kunde
rc_ist "6: mit allen Kopien Exit 0" 0
erwarte "6: Agenten reflect da" "Agenten  reflect (Projektkopie)  da"

# ---- 7. Profil-Automatik ------------------------------------------------------------------
neu; voll_claude; voll_agenten; kopien beide
laufen check
erwarte "7a: automatisch team" "Profil: team (automatisch, Zugriff auf OM-Skill-Library)"
log_hat "7a: ls-remote wurde gefragt" "git ls-remote"
neu; voll_claude; voll_agenten; kopien beide; FAKE_ENV="FAKE_GIT_RC=128"
laufen check
erwarte "7b: automatisch kunde" "Profil: kunde (automatisch, kein Zugriff auf OM-Skill-Library)"
neu; voll_claude; voll_agenten; kopien beide
printf '{"skillProfil": "kunde"}\n' > "$P/.om/config.json"
laufen check
erwarte "7c: Datei schlägt Automatik" "Profil: kunde (.om/config.json)"
log_nicht "7c: keine Automatik, wenn die Datei entscheidet" '^git '
laufen check --profil team
erwarte "7d: --profil schlägt Datei" "Profil: team (--profil)"
neu; voll_claude; voll_agenten; kopien beide
printf '{"skillProfil": "auto"}\n' > "$P/.om/config.json"
laufen check
erwarte "7e: auto heißt automatisch" "(automatisch,"
neu; printf '{"skillProfil": "blödsinn"}\n' > "$P/.om/config.json"
laufen check
rc_ist "7f: unbekanntes Profil in der Datei, Exit 2" 2

# ---- 8. Falscher Aufruf, Alias -------------------------------------------------------------
neu; laufen; rc_ist "8a: ohne Argumente Exit 2" 2
neu; laufen frobnicate; rc_ist "8b: unbekannter Unterbefehl Exit 2" 2
neu; laufen check --profil mittelding; rc_ist "8c: unbekanntes Profil Exit 2" 2
neu; laufen check --programm opencode; rc_ist "8d: unbekanntes Programm Exit 2" 2
neu; laufen check --unfug; rc_ist "8e: unbekannte Option Exit 2" 2
neu; voll_claude; voll_agenten
laufen check --profil team --programm codex
rc_ist "8f: Alias codex Exit 0" 0
erwarte "8f: Alias codex prüft die Agenten" "Agenten  tdd  da"
nicht "8f: Alias codex prüft nicht Claude" "Claude Code  "
A="$OUT"; laufen check --profil team --programm agenten
if [ "$A" = "$OUT" ]; then ok; else bad "8f: codex und agenten geben dasselbe aus"; fi

# ---- 9. Claude: Quelle, kein Pin (decisions/log.md 2026-12-15) ----------------------------
neu; claude_plugin mattpocock-skills@mattpocock; claude_plugin om-core@om-skills
claude_mkt mattpocock mattpocock/skills; claude_mkt om-skills OM-Berlin/OM-Skill-Library
laufen check --profil team --programm claude
erwarte "9a: mattpocock ohne Ref ist da" "Claude Code  mattpocock-skills@mattpocock  da"
erwarte "9a: om-core ohne Ref ist da" "Claude Code  om-core@om-skills  da"
rc_ist "9a: Exit 0" 0
neu; claude_plugin mattpocock-skills@mattpocock; claude_plugin om-core@om-skills
claude_mkt mattpocock mattpocock/skills deadbeef; claude_mkt om-skills OM-Berlin/OM-Skill-Library
laufen check --profil team --programm claude
erwarte "9b: alte Ref stört check nicht" "Claude Code  mattpocock-skills@mattpocock  da"
neu; claude_plugin mattpocock-skills@mattpocock; claude_plugin om-core@om-skills
claude_mkt mattpocock fremd/skills; claude_mkt om-skills OM-Berlin/OM-Skill-Library
laufen check --profil team --programm claude
erwarte "9c: fremde Quelle" "fehlt (Quelle weicht ab: fremd/skills"
neu; claude_plugin om-core@om-skills; claude_mkt mattpocock mattpocock/skills; claude_mkt om-skills OM-Berlin/OM-Skill-Library
laufen install --profil team --programm claude
rc_ist "9h: Marketplace ohne Ref vorhanden, install Exit 0" 0
erwarte "9h: Plugin installiert" "Claude Code  mattpocock-skills@mattpocock  installiert"
log_nicht "9h: kein neues marketplace add" 'marketplace add'
neu; claude_plugin om-core@om-skills; claude_mkt mattpocock fremd/skills; claude_mkt om-skills OM-Berlin/OM-Skill-Library
laufen install --profil team --programm claude
erwarte "9g: install meldet Abweichung" "Claude Code  mattpocock-skills@mattpocock  fehlgeschlagen: Marketplace mattpocock weicht ab"
log_nicht "9g: install entfernt nichts und installiert nicht auf abweichender Quelle" 'marketplace (remove|rm)|plugin install mattpocock'
rc_ist "9g: Exit 1" 1

# ---- 10. Python fehlt ---------------------------------------------------------------------
neu; mkdir -p "$C/ohnepy"
OUT="$(cd "$P" && env HOME="$H" PATH="$C/ohnepy" /bin/bash .claude/scripts/om-skills.sh check --profil team 2>&1)"; RC=$?
erwarte "10: Meldung ohne Python" "Python 3 fehlt, Prüfung nicht möglich"
rc_ist "10: Exit 1" 1

# ---- 11. Geltungsbereich der Claude-Einträge ----------------------------------------------
# scope project/local zählt nur, wenn projectPath dieses Projekt ist (realpath-Vergleich); user immer.
claude_mkt_voll() { claude_mkt mattpocock mattpocock/skills; claude_mkt om-skills OM-Berlin/OM-Skill-Library; }
neu; claude_mkt_voll
claude_plugin mattpocock-skills@mattpocock true project "$C/anderes-projekt"
claude_plugin om-core@om-skills true local "$C/anderes-projekt"
laufen check --profil team --programm claude
erwarte "11a: scope project eines anderen Projekts zählt nicht" "Claude Code  mattpocock-skills@mattpocock  fehlt"
erwarte "11a: scope local eines anderen Projekts zählt nicht" "Claude Code  om-core@om-skills  fehlt"
rc_ist "11a: Exit 1" 1
neu; claude_mkt_voll
claude_plugin mattpocock-skills@mattpocock true project "$P"
claude_plugin om-core@om-skills true local "$P"
laufen check --profil team --programm claude
erwarte "11b: scope project dieses Projekts zählt" "Claude Code  mattpocock-skills@mattpocock  da"
erwarte "11b: scope local dieses Projekts zählt" "Claude Code  om-core@om-skills  da"
rc_ist "11b: Exit 0" 0
neu; claude_mkt_voll; mkdir -p "$C/echt"; ln -s "$C/echt" "$C/link"
claude_plugin mattpocock-skills@mattpocock true project "$C/link/../echt"
claude_plugin om-core@om-skills true user
laufen check --profil team --programm claude
erwarte "11c: scope user zählt immer" "Claude Code  om-core@om-skills  da"
erwarte "11c: fremder Pfad (auch über Umweg) zählt nicht" "Claude Code  mattpocock-skills@mattpocock  fehlt"
neu; claude_mkt_voll; ln -s "$P" "$C/projekt-link"
claude_plugin mattpocock-skills@mattpocock true project "$C/projekt-link"
claude_plugin om-core@om-skills true project "$C/projekt-link"
laufen check --profil team --programm claude
erwarte "11d: Symlink auf dieses Projekt zählt (realpath)" "Claude Code  om-core@om-skills  da"
rc_ist "11d: Exit 0" 0
neu; claude_mkt_voll
claude_plugin mattpocock-skills@mattpocock true project
claude_plugin om-core@om-skills true user
laufen check --profil team --programm claude
erwarte "11e: project ohne projectPath zählt nicht" "Claude Code  mattpocock-skills@mattpocock  fehlt"

# ---- 12. Projektbezogene CLI-Aufrufe laufen im Projektordner ---------------------------------
# Wie install.sh --project B aus Projekt A heraus: Aufruf über den Pfad, Arbeitsordner woanders.
neu; kopien agenten; mkdir -p "$C/anderes-projekt"
OUT="$(cd "$C/anderes-projekt" && env -u XDG_STATE_HOME HOME="$H" OM_AGENTS_SKILLS_DIR="$AGDIR" FAKE_STATE="$S" LOGFILE="$C/log" \
  PATH="$BASEPATH" bash "$P/.claude/scripts/om-skills.sh" install --profil team 2>&1)"; RC=$?
rc_ist "12: Exit 0" 0
PREAL="$(cd "$P" && pwd -P)"
if grep -q "^$PREAL|claude plugin install om-core@om-skills --scope local" "$C/log.cwd"; then ok
else bad "12: claude plugin install --scope local im Projektordner" "$(cat "$C/log.cwd")"; fi
if [ -s "$C/log.cwd" ] && grep -qE '\|(claude|npx) ' "$C/log.cwd" && ! grep -E '\|(claude|npx) ' "$C/log.cwd" | grep -v "^$PREAL|" >/dev/null; then ok
else bad "12: jeder claude- und npx-Aufruf läuft im Projektordner" "$(cat "$C/log.cwd")"; fi

# ---- 13. Marketplace fehlt, Plugin aktiv: nicht "da" ------------------------------------------
neu; claude_plugin mattpocock-skills@mattpocock; claude_plugin om-core@om-skills
claude_mkt mattpocock mattpocock/skills
laufen check --profil team --programm claude
erwarte "13a: Claude om-core ohne Marketplace" "Claude Code  om-core@om-skills  fehlt (Quelle unbekannt)"
erwarte "13a: mattpocock bleibt da" "Claude Code  mattpocock-skills@mattpocock  da"
rc_ist "13a: Exit 1" 1
laufen install --profil team --programm claude
rc_ist "13b: install repariert, Exit 0" 0
log_hat "13b: install legt den fehlenden Marketplace an" "claude plugin marketplace add OM-Berlin/OM-Skill-Library --scope local"
erwarte "13b: om-core gilt danach als installiert" "Claude Code  om-core@om-skills  installiert"
laufen check --profil team --programm claude
rc_ist "13c: danach check Exit 0" 0

# ---- 14. Python mit CRLF-Ausgabe (natives Windows) -------------------------------------------
neu; voll_claude; voll_agenten; echo mattpocock-skills@mattpocock >> "$S/codex-plugins.txt"
REALPY="$(command -v ${PY_CMD%% *})"
mkdir -p "$C/crlf"
cat > "$C/crlf/python3" <<FAKE
#!/bin/bash
t="\$(mktemp)"; "$REALPY" "\$@" > "\$t"; rc=\$?
awk '{ printf "%s\r\n", \$0 }' "\$t"; rm -f "\$t"; exit \$rc
FAKE
chmod +x "$C/crlf/python3"
printf '{"skillProfil": "team"}\n' > "$P/.om/config.json"
LAUFPATH="$C/crlf:$BASEPATH"; laufen check; unset LAUFPATH
erwarte "14: Profil aus der Datei trotz CRLF" "Profil: team (.om/config.json)"
if [ "$(zeilen '  da')" -eq 36 ]; then ok; else bad "14: 36 da-Zeilen trotz CRLF" "$OUT"; fi
erwarte "14: Doppel-Zeile ohne \\r" "codex plugin remove mattpocock-skills@mattpocock)"
if printf '%s' "$OUT" | grep -q "$(printf '\r')"; then bad "14: kein CR in der Ausgabe" "$OUT"; else ok; fi

# ---- 15. Doppelt: zweiter Weg zu denselben Skills ---------------------------------------------
neu; voll_agenten; echo mattpocock-skills@mattpocock >> "$S/codex-plugins.txt"; echo documents@openai >> "$S/codex-plugins.txt"
laufen check --profil team --programm agenten
erwarte "15a: Codex-Plugin Matt doppelt" "Agenten  mattpocock-skills@mattpocock (Codex-Plugin)  doppelt (zusätzlich zu ~/.agents/skills, entfernen: codex plugin remove mattpocock-skills@mattpocock)"
nicht "15a: fremdes Codex-Plugin ist kein Problem" "documents@openai"
rc_ist "15a: Exit 1" 1
log_nicht "15a: nichts entfernt" 'remove|uninstall'
neu; voll_agenten; echo om-core@om-skills >> "$S/codex-plugins.txt"
laufen check --profil team --programm agenten
erwarte "15b: Codex-Plugin om-core doppelt" "Agenten  om-core@om-skills (Codex-Plugin)  doppelt"
rc_ist "15b: Exit 1" 1
neu; voll_agenten; echo mattpocock-skills >> "$S/agy-plugins.txt"; echo firebase >> "$S/agy-plugins.txt"
laufen check --profil team --programm agenten
erwarte "15c: Antigravity-Plugin doppelt" "Agenten  mattpocock-skills (Antigravity-Plugin)  doppelt (zusätzlich zu ~/.agents/skills, entfernen: agy plugin uninstall mattpocock-skills)"
nicht "15c: fremdes agy-Plugin ist kein Problem" "firebase"
rc_ist "15c: Exit 1" 1
neu; voll_agenten; skill_an "$H/.gemini/config/skills" tdd; skill_an "$H/.pi/agent/skills" grilling om-okf
skill_an "$H/.config/opencode/skills" retro; skill_an "$H/.gemini/config/skills" eigener-skill
laufen check --profil team --programm agenten
erwarte "15d: Antigravity-Sonderort" "Agenten  tdd  doppelt (Kopie in ~/.gemini/config/skills/tdd, entfernen: rm -rf ~/.gemini/config/skills/tdd)"
erwarte "15d: Pi-Sonderort" "Agenten  grilling  doppelt (Kopie in ~/.pi/agent/skills/grilling"
erwarte "15d: Pi-Sonderort om-core" "Agenten  om-okf  doppelt (Kopie in ~/.pi/agent/skills/om-okf"
erwarte "15d: OpenCode-Sonderort" "Agenten  retro  doppelt (Kopie in ~/.config/opencode/skills/retro"
nicht "15d: eigene Skills dort sind kein Problem" "eigener-skill"
rc_ist "15d: Exit 1" 1
if [ -f "$H/.gemini/config/skills/tdd/SKILL.md" ] && [ -f "$H/.pi/agent/skills/grilling/SKILL.md" ]; then ok
else bad "15d: Kopien bleiben liegen (nur melden)"; fi
neu; skill_an "$H/.agents/skills" $MATT; kopien agenten; skill_an "$H/.pi/agent/skills" reflect om-okf
laufen check --profil kunde --programm agenten
erwarte "15e: Kunde: Kopie einer Projektkopie doppelt" "Agenten  reflect  doppelt (Kopie in ~/.pi/agent/skills/reflect"
nicht "15e: Kunde: om-okf nicht in der Soll-Liste" "om-okf"
neu; voll_agenten; FAKE_ENV="FAKE_CODEX_KAPUTT=1"
laufen check --profil team --programm agenten
erwarte "15f: kaputte Codex-Liste wird genannt" "Hinweis: codex plugin list --json nicht lesbar"
rc_ist "15f: kaputte Codex-Liste allein ist kein Fehler" 0
neu; voll_agenten; echo mattpocock-skills@mattpocock >> "$S/codex-plugins.txt"
laufen install --profil team --programm agenten
erwarte "15g: install meldet doppelt auch" "(Codex-Plugin)  doppelt"
log_nicht "15g: install entfernt nichts" 'remove|uninstall|^npx'
rc_ist "15g: Exit 1" 1
neu; voll_agenten; echo mattpocock-skills@mattpocock >> "$S/codex-plugins.txt"; echo mattpocock-skills >> "$S/agy-plugins.txt"
nurbin nurpi pi git
laufen check --profil team --programm agenten; unset LAUFPATH
nicht "15h: ohne codex und agy keine Plugin-Prüfung" "Plugin)"
rc_ist "15h: Exit 0" 0

# ---- 16. Prüfort über OM_AGENTS_SKILLS_DIR ------------------------------------------------------
neu; AGDIR="$C/anderswo/skills"; skill_an "$AGDIR" $MATT $OMCORE; kopien agenten
laufen check --profil team --programm agenten
rc_ist "16a: anderer Prüfort, Exit 0" 0
erwarte "16a: Kopf nennt den Prüfort" "lesen $C/anderswo/skills"
neu; voll_agenten; AGDIR="$C/leer/skills"
laufen check --profil team --programm agenten
erwarte "16b: leerer Prüfort, Skill fehlt" "Agenten  tdd  fehlt"
rc_ist "16b: Exit 1" 1

# ---- 17. update: Matt-Skills auffrischen -------------------------------------------------------
plugin_json() { # schreibt Matts plugin.json mit den genannten Skills
  local s first=1
  { printf '{"name":"mattpocock-skills","version":"9.9.9","skills":['
    for s in "$@"; do [ "$first" = 1 ] || printf ','; first=0; printf '"./skills/engineering/%s"' "$s"; done
    printf ']}\n'; } > "$S/plugin.json"
}
lock() { # Zeilen "name source ref" -> ~/.agents/.skill-lock.json
  $PY_CMD -c '
import json, sys
d = {"version": 3, "skills": {}}
for z in sys.stdin.read().splitlines():
    t = z.split()
    if len(t) >= 2:
        e = {"source": t[1], "sourceType": "github"}
        if len(t) > 2 and t[2] != "-":
            e["ref"] = t[2]
        d["skills"][t[0]] = e
json.dump(d, open(sys.argv[1], "w"))' "$H/.agents/.skill-lock.json"
}
stempel() { $PY_CMD -c 'import json,sys; d=json.load(open(sys.argv[1])); print(eval(sys.argv[2]))' "$H/.agents/.om-skills-update.json" "$1" 2>&1; }
# shellcheck disable=SC2086
neu; voll_agenten; plugin_json $MATT
laufen update
rc_ist "17a: update Exit 0" 0
if [ "$(grep '^npx ' "$C/log")" = "npx --yes skills@1.11.0 update -g -y --source mattpocock/skills" ]; then ok
else bad "17a: genau ein update-Aufruf, nur Matts Quelle" "$(grep '^npx ' "$C/log")"; fi
log_hat "17a: plugin.json von GitHub" "raw.githubusercontent.com/mattpocock/skills/main/.claude-plugin/plugin.json"
log_nicht "17a: update fragt kein git (keine Profil-Automatik)" '^git '
nicht "17a: keine Profil-Zeile" "Profil:"
[ "$(stempel "d['ergebnis'], d['letzterErfolg'] == d['letzterVersuch'], len(d['mattSkills'])")" = "('ok', True, 27)" ] && ok ||
  bad "17a: Stempel ok mit Zeitpunkt und Liste" "$(stempel 'd')"
# shellcheck disable=SC2086
neu; voll_agenten; plugin_json $MATT neuer-skill; printf 'retro mattpocock/skills -\ntdd mattpocock/skills -\ncaveman JuliusBrussee/caveman -\n' | lock
sed -i.bak 's#"./skills/engineering/retro",##' "$S/plugin.json"
laufen update
rc_ist "17b: Exit 0" 0
log_hat "17b: neuer Skill wird nachinstalliert, ohne Pin" "npx --yes skills@1.11.0 add mattpocock/skills -g -a codex -a pi -y --skill neuer-skill"
erwarte "17b: entfallener Skill nur gemeldet" "Hinweis: retro steht nicht mehr in Matts plugin.json; nicht gelöscht"
nicht "17b: fremde Quelle nicht gemeldet" "caveman"
if [ -f "$H/.agents/skills/retro/SKILL.md" ]; then ok; else bad "17b: retro bleibt liegen"; fi
[ "$(stempel "d['neu'], d['entfallen']")" = "(['neuer-skill'], ['retro'])" ] && ok || bad "17b: Stempel nennt neu und entfallen" "$(stempel 'd')"
laufen check --profil team --programm agenten
erwarte "17c: check nimmt die gemerkte Liste" "Agenten  neuer-skill  da"
nicht "17c: entfallener Skill nicht mehr Soll" "Agenten  retro  "
# kein Netz: Rückfall, Fehler, letzter Erfolg bleibt stehen
neu; voll_agenten; FAKE_ENV="FAKE_CURL_FAIL=1"
printf '{"letzterErfolg":"2026-01-01T00:00:00Z","mattSkills":["tdd"]}\n' > "$H/.agents/.om-skills-update.json"
laufen update
rc_ist "17d: ohne Netz Exit 1" 1
erwarte "17d: Rückfall genannt" "plugin.json nicht erreichbar, Rückfall auf die feste Liste"
[ "$(stempel "d['ergebnis'], d['letzterErfolg'], d['mattSkills']")" = "('fehler', '2026-01-01T00:00:00Z', ['tdd'])" ] && ok ||
  bad "17d: Stempel fehler, alter Erfolg und alte Liste bleiben" "$(stempel 'd')"
# shellcheck disable=SC2086
neu; voll_agenten; plugin_json $MATT; printf 'tdd mattpocock/skills abc123\npr mattpocock/skills -\n' | lock
laufen update
npxlog="$(grep '^npx ' "$C/log")"
if [ "$npxlog" = "npx --yes skills@1.11.0 add mattpocock/skills -g -a codex -a pi -y --skill tdd
npx --yes skills@1.11.0 update -g -y --source mattpocock/skills" ]; then ok
else bad "17e: gepinnter Skill wird vor dem update ohne Pin neu geholt" "$npxlog"; fi
# shellcheck disable=SC2086
neu; voll_agenten; plugin_json $MATT; FAKE_ENV="FAKE_NPX_FAIL=update"
laufen update
rc_ist "17f: update scheitert, Exit 1" 1
erwarte "17f: Grund genannt" "skills update scheiterte (Exit 1)"
neu; voll_agenten; nurbin ohnenpx curl git
laufen update; unset LAUFPATH
rc_ist "17g: ohne npx Exit 1" 1
erwarte "17g: Meldung" "npx fehlt"
[ "$(stempel "d['ergebnis']")" = "fehler" ] && ok || bad "17g: Stempel fehler" "$(stempel 'd')"

# ---- 18. check: veraltet ist nur eine Warnung -------------------------------------------------
vor_tagen() { $PY_CMD -c 'import datetime,sys; print((datetime.datetime.now(datetime.timezone.utc)-datetime.timedelta(days=int(sys.argv[1]))).strftime("%Y-%m-%dT%H:%M:%SZ"))' "$1"; }
neu; voll_agenten
printf '{"letzterErfolg":"%s"}\n' "$(vor_tagen 20)" > "$H/.agents/.om-skills-update.json"
laufen check --profil team --programm agenten
erwarte "18a: veraltet nach 20 Tagen" "Agenten  Matt-Skills  veraltet (Warnung: letztes erfolgreiches update vor 20 Tagen"
rc_ist "18a: veraltet ist kein Fehler" 0
neu; voll_agenten
printf '{"letzterErfolg":"%s"}\n' "$(vor_tagen 10)" > "$H/.agents/.om-skills-update.json"
laufen check --profil team --programm agenten
nicht "18b: nach 10 Tagen nicht veraltet" "veraltet"
nicht "18b: kein Hinweis noch nie" "noch nie"
neu; voll_agenten
laufen check --profil team --programm agenten
erwarte "18c: ohne Stempel ein Hinweis" "Hinweis: Matt-Skills wurden hier noch nie mit om-skills.sh update aufgefrischt."
rc_ist "18c: Exit 0" 0

# ---- 19. Härtung: CLI-Pin, Skill-Namen, Sperre ------------------------------------------------
# 19a: Die skills-CLI ist gepinnt (Version mit Datum), nirgends mehr @latest.
grep -q '^SKILLS_CLI="skills@[0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*"$' "$ROOT/.claude/scripts/om-skills.sh" && ok || bad "19a: SKILLS_CLI mit fester Version"
grep -q 'gepinnt am [0-9][0-9]*\.[0-9][0-9]*\.20[0-9][0-9]' "$ROOT/.claude/scripts/om-skills.sh" && ok || bad "19a: Pin mit Datum"
grep -q 'skills@latest' "$ROOT/.claude/scripts/om-skills.sh" && bad "19a: skills@latest im Skript" || ok
# 19b: unzulässiger Name in Matts plugin.json: Abbruch, nichts nachinstalliert, Name nie in der Ausgabe.
# shellcheck disable=SC2086
neu; voll_agenten; plugin_json $MATT 'Evil$(touch-x)' neuer-skill
laufen update
rc_ist "19b: unzulässiger Name, Exit 1" 1
erwarte "19b: Grund genannt" "plugin.json enthält einen unzulässigen Skill-Namen, nichts nachinstalliert"
log_nicht "19b: kein add-Aufruf" '^npx .* add '
nicht "19b: Name nicht in der Ausgabe" 'Evil'
nicht "19b: auch der gültige neue Name wird nicht geholt" 'neuer-skill'
[ "$(stempel "d['ergebnis'], d['mattSkills']")" = "('fehler', None)" ] && ok || bad "19b: Stempel fehler, keine Liste gemerkt" "$(stempel 'd')"
for bos in '-tdd' 'Tdd' 'a b' 'ä' 'x.y' 'x_y' 'x;y'; do
  neu; voll_agenten; plugin_json "$bos"
  laufen update
  hat "unzulässigen Skill-Namen" && ok || bad "19b: '$bos' wird abgelehnt" "$OUT"
done
# 19c: unzulässiger Name im Stempel: check bricht mit Fehler ab und gibt ihn nicht aus.
neu; voll_agenten
printf '{"letzterErfolg":"2026-01-01T00:00:00Z","mattSkills":["tdd","$(id)\u001b[31m"]}\n' > "$H/.agents/.om-skills-update.json"
laufen check --profil team --programm agenten
rc_ist "19c: Stempel mit unzulässigem Namen, Exit 1" 1
erwarte "19c: Fehler genannt" "enthält einen unzulässigen Skill-Namen"
nicht "19c: Name nicht in der Ausgabe" '$(id)'
nicht "19c: keine Skill-Zeilen" "Agenten  tdd  "
# 19d: unzulässiger Name in der Lock-Datei wird nicht an die skills-CLI gegeben.
# shellcheck disable=SC2086
neu; voll_agenten; plugin_json $MATT; printf 'Bad;Name mattpocock/skills abc\ntdd mattpocock/skills abc\n' | lock
laufen update
log_nicht "19d: Name aus der Lock-Datei nicht im Aufruf" 'Bad;Name'
log_hat "19d: gültiger gepinnter Skill wird geholt" "add mattpocock/skills -g -a codex -a pi -y --skill tdd"
# 19e: Sperre: läuft schon ein update, tut ein zweites nichts.
# shellcheck disable=SC2086
neu; voll_agenten; plugin_json $MATT; mkdir "$H/.agents/.om-skills-update.lock"
laufen update
rc_ist "19e: Sperre aktiv, Exit 0" 0
erwarte "19e: Meldung" "update läuft schon"
log_nicht "19e: kein npx" '^npx '
[ -d "$H/.agents/.om-skills-update.lock" ] && ok || bad "19e: fremde Sperre bleibt liegen"
[ -f "$H/.agents/.om-skills-update.json" ] && bad "19e: kein Stempel" || ok
# 19f: verwaiste Sperre (älter als 30 Minuten) wird ersetzt; nach dem Lauf ist sie weg.
touch -t "$(date -v-2H +%Y%m%d%H%M 2>/dev/null || date -d '2 hours ago' +%Y%m%d%H%M)" "$H/.agents/.om-skills-update.lock"
laufen update
rc_ist "19f: verwaiste Sperre, Exit 0" 0
erwarte "19f: Hinweis" "verwaiste Sperre"
log_hat "19f: update lief" "update -g -y --source mattpocock/skills"
[ -d "$H/.agents/.om-skills-update.lock" ] && bad "19f: Sperre nach dem Lauf entfernt" || ok
# 19g: Stempel über eigene Temp-Datei: keine Reste, auch bei zwei Läufen gleichzeitig.
# shellcheck disable=SC2086
neu; voll_agenten; plugin_json $MATT
laufen update
reste="$(find "$H/.agents" -maxdepth 1 -name '*.tmp')"
[ -z "$reste" ] && ok || bad "19g: keine Temp-Reste" "$reste"
grep -q 'mkstemp' "$ROOT/.claude/scripts/om-skills.py" && ok || bad "19g: Stempel über mkstemp"
( cd "$P" && for i in 1 2 3 4; do env HOME="$H" $PY_CMD .claude/scripts/om-skills.py stempel-schreiben "$H/.agents/.om-skills-update.json" ok "" "" "" "tdd" & done; wait )
[ "$(stempel "d['mattSkills']")" = "['tdd']" ] && ok || bad "19g: gleichzeitige Schreiber hinterlassen gültiges JSON" "$(stempel 'd')"
[ -z "$(find "$H/.agents" -maxdepth 1 -name '*.tmp')" ] && ok || bad "19g: keine Temp-Reste nach gleichzeitigen Schreibern"

# ---- Abschluss ----------------------------------------------------------------------------
echo
echo "om-skills: $pass grün, $fail rot"
[ "$fail" -eq 0 ]
