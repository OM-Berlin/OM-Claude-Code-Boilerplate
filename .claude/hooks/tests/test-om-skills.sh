#!/usr/bin/env bash
# Tests für .claude/scripts/om-skills.sh (T-01 "Nächste Stufe").
# Jeder Fall läuft in einem eigenen Wegwerf-Projekt mit eigenem HOME, eigenem CODEX_HOME und
# Attrappen für claude, codex und git im PATH. Die Attrappen halten ihren Zustand in Dateien,
# geben je nach Zustand JSON aus und schreiben jeden Aufruf in eine Logdatei. Das echte Home,
# das echte ~/.codex, der echte Claude-Plugin-Stand und das Netz bleiben unberührt.
# Geprüft wird: Ausgabezeilen je Programm und Skill, Exitcodes, Profil-Automatik, Reihenfolge der
# Installationsaufrufe (Marketplace vor Plugin, mit Pin), Pin-Abweichung, settings.json bleibt
# byte-gleich, fehlendes Python.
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

PIN="4ae2317ddb22b046e26455e4f9c9b3aaaf62212d"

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
cat > "$BIN/codex" <<'FAKE'
#!/bin/sh
echo "codex $*" >> "$LOGFILE"
echo "$(pwd -P)|codex $*" >> "$LOGFILE.cwd"
S="$FAKE_STATE"
name_of() { case "$1" in mattpocock/skills) echo mattpocock ;; OM-Berlin/OM-Skill-Library) echo om-skills ;; *) echo andere ;; esac; }
[ "$1 $2" = "plugin list" ] && {
  printf '{"installed":['; first=1
  while read -r id en; do
    [ -n "$id" ] || continue
    [ "$first" = 1 ] || printf ','; first=0
    printf '{"pluginId":"%s","installed":true,"enabled":%s}' "$id" "$en"
  done < "$S/codex-plugins.txt"
  printf '],"available":[]}\n'
  exit 0
}
[ "$1 $2 $3" = "plugin marketplace list" ] && {
  printf '{"marketplaces":['; first=1
  while read -r n repo ref; do
    [ -n "$n" ] || continue
    [ "$first" = 1 ] || printf ','; first=0
    printf '{"name":"%s","root":"/x","marketplaceSource":{"sourceType":"git","source":"https://github.com/%s.git"}}' "$n" "$repo"
  done < "$S/codex-mkt.txt"
  printf ']}\n'
  exit 0
}
[ "$1 $2 $3" = "plugin marketplace add" ] && {
  repo="$4"; ref="-"
  [ "${5:-}" = "--ref" ] && ref="$6"
  n="$(name_of "$repo")"
  echo "$n $repo $ref" >> "$S/codex-mkt.txt"
  mkdir -p "$CODEX_HOME"
  { printf '[marketplaces.%s]\nsource_type = "git"\nsource = "https://github.com/%s.git"\n' "$n" "$repo"
    [ "$ref" = "-" ] || printf 'ref = "%s"\n' "$ref"; } >> "$CODEX_HOME/config.toml"
  exit 0
}
[ "$1 $2" = "plugin add" ] && {
  if [ -n "${FAKE_CODEX_ADD_FAIL:-}" ]; then echo "Fehler: kein Zugriff" >&2; exit 1; fi
  echo "$3 true" >> "$S/codex-plugins.txt"; exit 0
}
exit 0
FAKE
cat > "$BIN/git" <<'FAKE'
#!/bin/sh
echo "git $*" >> "$LOGFILE"
[ "$1" = "ls-remote" ] && exit "${FAKE_GIT_RC:-0}"
exit 0
FAKE
chmod +x "$BIN"/*

# ---- Fallaufbau ---------------------------------------------------------------------------
n=0
neu() { # Frisches Projekt mit Skript, find-python und settings.json; Zustandsdateien leer
  n=$((n + 1)); C="$WORK/fall$n"; P="$C/projekt"; S="$C/state"
  mkdir -p "$P/.claude/scripts" "$P/.claude/hooks" "$P/.claude/skills" "$P/.agents/skills" "$P/.om" "$C/home/.codex" "$S"
  cp "$ROOT/.claude/hooks/find-python.sh" "$P/.claude/hooks/"
  [ -f "$ROOT/.claude/scripts/om-skills.sh" ] && cp "$ROOT/.claude/scripts/om-skills.sh" "$P/.claude/scripts/"
  cp "$ROOT/.claude/settings.json" "$P/.claude/settings.json"
  : > "$S/claude-plugins.txt"; : > "$S/claude-mkt.txt"; : > "$S/codex-plugins.txt"; : > "$S/codex-mkt.txt"
  : > "$C/log"; : > "$C/log.cwd"; FAKE_ENV=""
  BASEPATH="$BIN:/usr/bin:/bin"
}
claude_plugin() { echo "$1 ${2:-true} ${3:-user} ${4:-}" >> "$S/claude-plugins.txt"; }
codex_plugin()  { echo "$1 ${2:-true}" >> "$S/codex-plugins.txt"; }
claude_mkt()    { echo "$1 $2 ${3:--}" >> "$S/claude-mkt.txt"; }
codex_mkt() { # name repo ref  (schreibt Zustand und config.toml wie die echte CLI)
  echo "$1 $2 ${3:--}" >> "$S/codex-mkt.txt"
  { printf '[marketplaces.%s]\nsource_type = "git"\nsource = "https://github.com/%s.git"\n' "$1" "$2"
    [ -n "${3:-}" ] && [ "${3:-}" != "-" ] && printf 'ref = "%s"\n' "$3"; } >> "$C/home/.codex/config.toml"
}
voll_claude() { claude_plugin mattpocock-skills@mattpocock; claude_plugin om-core@om-skills
  claude_mkt mattpocock mattpocock/skills "$PIN"; claude_mkt om-skills OM-Berlin/OM-Skill-Library; }
voll_codex()  { codex_plugin mattpocock-skills@mattpocock; codex_plugin om-core@om-skills
  codex_mkt mattpocock mattpocock/skills "$PIN"; codex_mkt om-skills OM-Berlin/OM-Skill-Library; }
kopien() { # $1 = claude|codex|beide
  local n
  for n in session-handoff reflect; do
    case "$1" in claude|beide) mkdir -p "$P/.claude/skills/$n"; echo x > "$P/.claude/skills/$n/SKILL.md" ;; esac
    case "$1" in codex|beide) mkdir -p "$P/.agents/skills/$n"; echo x > "$P/.agents/skills/$n/SKILL.md" ;; esac
  done
}
laufen() { # Argumente an om-skills.sh; setzt OUT und RC
  OUT="$(cd "$P" && env HOME="$C/home" CODEX_HOME="$C/home/.codex" FAKE_STATE="$S" LOGFILE="$C/log" \
    PATH="${LAUFPATH:-$BASEPATH}" $FAKE_ENV bash .claude/scripts/om-skills.sh "$@" 2>&1)"; RC=$?
}
hat() { printf '%s\n' "$OUT" | grep -qF -- "$1"; }
zeilen() { printf '%s\n' "$OUT" | grep -cF -- "$1" || true; }
erwarte() { # $1=Beschreibung $2=Text, der in OUT stehen muss
  if hat "$2"; then ok; else bad "$1" "gesucht: $2 | Ausgabe: $(printf '%s' "$OUT" | tr '\n' '|')"; fi
}
rc_ist() { if [ "$RC" -eq "$2" ]; then ok; else bad "$1" "Exit $RC statt $2 | Ausgabe: $(printf '%s' "$OUT" | tr '\n' '|')"; fi; }

# Ohne das Skript sind alle Fälle rot (Tests zuerst).
[ -f "$ROOT/.claude/scripts/om-skills.sh" ] || echo "HINWEIS: om-skills.sh fehlt noch, alle Fälle sind erwartungsgemäß rot."

# ---- 1. Alles da (Team) -------------------------------------------------------------------
neu; voll_claude; voll_codex
laufen check --profil team
rc_ist "1: Exit 0" 0
if [ "$(zeilen '  da')" -eq 4 ]; then ok; else bad "1: genau vier da-Zeilen" "$OUT"; fi
erwarte "1: Zeile Claude Code mattpocock" "Claude Code  mattpocock-skills@mattpocock  da"
erwarte "1: Zeile Claude Code om-core" "Claude Code  om-core@om-skills  da"
erwarte "1: Zeile Codex mattpocock" "Codex  mattpocock-skills@mattpocock  da"
erwarte "1: Zeile Codex om-core" "Codex  om-core@om-skills  da"
erwarte "1: Profil-Zeile" "Profil: team (--profil)"
if [ "$(printf '%s\n' "$OUT" | head -1)" = "Profil: team (--profil)" ]; then ok; else bad "1: Profil steht in der ersten Zeile" "$OUT"; fi
if grep -q '^git ' "$C/log"; then bad "1: check mit gesetztem Profil ruft kein git" "$(cat "$C/log")"; else ok; fi
if grep -qE 'marketplace add|plugin install|plugin add' "$C/log"; then bad "1: check ändert nichts" "$(cat "$C/log")"; else ok; fi

# ---- 2. Codex ohne om-core ----------------------------------------------------------------
neu; voll_claude; voll_codex
grep -v '^om-core' "$S/codex-plugins.txt" > "$S/x" && mv "$S/x" "$S/codex-plugins.txt"
laufen check --profil team
erwarte "2: Codex om-core fehlt" "Codex  om-core@om-skills  fehlt"
rc_ist "2: Exit 1" 1

# ---- 3. enabled false ---------------------------------------------------------------------
neu; claude_plugin mattpocock-skills@mattpocock false; claude_plugin om-core@om-skills true
claude_mkt mattpocock mattpocock/skills "$PIN"; claude_mkt om-skills OM-Berlin/OM-Skill-Library
voll_codex
laufen check --profil team
erwarte "3: deaktiviertes Plugin fehlt" "Claude Code  mattpocock-skills@mattpocock  fehlt"
erwarte "3: aktives Plugin da" "Claude Code  om-core@om-skills  da"
rc_ist "3: Exit 1" 1

# ---- 4. Programm fehlt --------------------------------------------------------------------
neu; mkdir -p "$C/nurclaude"; cp "$BIN/claude" "$BIN/git" "$C/nurclaude/"
voll_claude; kopien claude
LAUFPATH="$C/nurclaude:/usr/bin:/bin"; laufen check --profil kunde; unset LAUFPATH
erwarte "4a: Codex übersprungen" "Codex  mattpocock-skills@mattpocock  übersprungen (Programm fehlt)"
erwarte "4a: Codex-Kopie übersprungen" "Codex  reflect (Projektkopie)  übersprungen (Programm fehlt)"
erwarte "4a: Claude da" "Claude Code  mattpocock-skills@mattpocock  da"
rc_ist "4a: Exit 0, solange das andere Programm da ist" 0
neu; mkdir -p "$C/leer"
LAUFPATH="$C/leer:/usr/bin:/bin"; laufen check --profil kunde; unset LAUFPATH
rc_ist "4b: beide Programme fehlen, Exit 1" 1
neu; mkdir -p "$C/nurclaude"; cp "$BIN/claude" "$BIN/git" "$C/nurclaude/"; voll_claude; kopien beide
LAUFPATH="$C/nurclaude:/usr/bin:/bin"; laufen check --profil kunde --programm codex; unset LAUFPATH
rc_ist "4c: ausdrücklich verlangtes Codex fehlt, Exit 1" 1
erwarte "4c: übersprungen genannt" "übersprungen (Programm fehlt)"
erwarte "4c: Meldung nennt nur Codex" "Codex ist nicht installiert, nichts geprüft."
if hat "Weder Claude Code"; then bad "4c: keine Weder-noch-Meldung" "$OUT"; else ok; fi
neu; voll_claude; voll_codex; kopien beide
laufen check --profil kunde --programm claude
if hat "Codex  "; then bad "4d: --programm claude zeigt kein Codex" "$OUT"; else ok; fi
rc_ist "4d: Exit 0" 0

# ---- 5. Installieren ----------------------------------------------------------------------
neu
SETTINGS_VORHER="$(cksum < "$P/.claude/settings.json")"
laufen install --profil team
rc_ist "5: Exit 0 nach Installation" 0
erwarte "5: installiert gemeldet" "Codex  om-core@om-skills  installiert"
erwarte "5: Claude installiert gemeldet" "Claude Code  mattpocock-skills@mattpocock  installiert"
codexlog="$(grep '^codex ' "$C/log" | grep -v 'plugin list' | grep -v 'marketplace list')"
erwartet="codex plugin marketplace add mattpocock/skills --ref $PIN
codex plugin marketplace add OM-Berlin/OM-Skill-Library
codex plugin add mattpocock-skills@mattpocock
codex plugin add om-core@om-skills"
if [ "$codexlog" = "$erwartet" ]; then ok; else bad "5: Codex-Aufrufe in Reihenfolge" "Ist:
$codexlog"; fi
claudelog="$(grep '^claude ' "$C/log" | grep -E 'marketplace add|plugin install')"
erwartet="claude plugin marketplace add mattpocock/skills#$PIN --scope local
claude plugin marketplace add OM-Berlin/OM-Skill-Library --scope local
claude plugin install mattpocock-skills@mattpocock --scope local
claude plugin install om-core@om-skills --scope local"
if [ "$claudelog" = "$erwartet" ]; then ok; else bad "5: Claude-Aufrufe in Reihenfolge" "Ist:
$claudelog"; fi
if [ "$SETTINGS_VORHER" = "$(cksum < "$P/.claude/settings.json")" ]; then ok; else bad "5: settings.json byte-gleich"; fi
# erneuter Lauf: nichts mehr zu tun
: > "$C/log"; laufen install --profil team
rc_ist "5: zweiter Lauf Exit 0" 0
if grep -qE 'marketplace add|plugin install|plugin add' "$C/log"; then bad "5: zweiter Lauf installiert nichts" "$(cat "$C/log")"; else ok; fi

# 5b. Marketplaces bekannt: nur Plugins werden installiert
neu; claude_mkt mattpocock mattpocock/skills "$PIN"; claude_mkt om-skills OM-Berlin/OM-Skill-Library
codex_mkt mattpocock mattpocock/skills "$PIN"; codex_mkt om-skills OM-Berlin/OM-Skill-Library
laufen install --profil team
rc_ist "5b: Exit 0" 0
if grep -q 'marketplace add' "$C/log"; then bad "5b: bekannter Marketplace wird nicht neu angelegt" "$(cat "$C/log")"; else ok; fi
if grep -q 'codex plugin add om-core@om-skills' "$C/log"; then ok; else bad "5b: Plugin wird trotzdem installiert" "$(cat "$C/log")"; fi

# 5c. Installation scheitert
neu; FAKE_ENV="FAKE_CLAUDE_INSTALL_FAIL=1"
laufen install --profil team --programm claude
erwarte "5c: fehlgeschlagen mit erster Fehlerzeile" "fehlgeschlagen: Fehler: Netz weg"
if hat "zweite Zeile"; then bad "5c: nur die erste Fehlerzeile" "$OUT"; else ok; fi
rc_ist "5c: Exit 1" 1
neu; FAKE_ENV="FAKE_CODEX_ADD_FAIL=1"
laufen install --profil team --programm codex
erwarte "5c: Codex fehlgeschlagen" "Codex  om-core@om-skills  fehlgeschlagen: Fehler: kein Zugriff"
rc_ist "5c: Codex Exit 1" 1

# ---- 6. Kunde: Projektkopien --------------------------------------------------------------
neu; voll_claude; voll_codex; kopien claude
laufen check --profil kunde
erwarte "6: Codex reflect fehlt" "Codex  reflect (Projektkopie)  fehlt"
erwarte "6: Codex session-handoff fehlt" "Codex  session-handoff (Projektkopie)  fehlt"
erwarte "6: Claude reflect da" "Claude Code  reflect (Projektkopie)  da"
rc_ist "6: Exit 1" 1
if hat "om-core@om-skills"; then bad "6: Kunde hat kein om-core in der Basis" "$OUT"; else ok; fi
# install legt die Kopien nicht an
laufen install --profil kunde
if [ -f "$P/.agents/skills/reflect/SKILL.md" ]; then bad "6: install legt keine Kopie an"; else ok; fi
erwarte "6: Kopie bleibt fehlt" "Codex  reflect (Projektkopie)  fehlt"
rc_ist "6: Exit 1 bei fehlender Kopie" 1
neu; voll_claude; voll_codex; kopien beide
laufen check --profil kunde
rc_ist "6: mit allen Kopien Exit 0" 0
erwarte "6: Codex reflect da" "Codex  reflect (Projektkopie)  da"

# ---- 7. Profil-Automatik ------------------------------------------------------------------
neu; voll_claude; voll_codex; kopien beide
laufen check
erwarte "7a: automatisch team" "Profil: team (automatisch, Zugriff auf OM-Skill-Library)"
if grep -q 'git ls-remote' "$C/log"; then ok; else bad "7a: ls-remote wurde gefragt" "$(cat "$C/log")"; fi
neu; voll_claude; voll_codex; kopien beide; FAKE_ENV="FAKE_GIT_RC=128"
laufen check
erwarte "7b: automatisch kunde" "Profil: kunde (automatisch, kein Zugriff auf OM-Skill-Library)"
neu; voll_claude; voll_codex; kopien beide
printf '{"skillProfil": "kunde"}\n' > "$P/.om/config.json"
laufen check
erwarte "7c: Datei schlägt Automatik" "Profil: kunde (.om/config.json)"
if grep -q '^git ' "$C/log"; then bad "7c: keine Automatik, wenn die Datei entscheidet" "$(cat "$C/log")"; else ok; fi
laufen check --profil team
erwarte "7d: --profil schlägt Datei" "Profil: team (--profil)"
neu; voll_claude; voll_codex; kopien beide
printf '{"skillProfil": "auto"}\n' > "$P/.om/config.json"
laufen check
erwarte "7e: auto heißt automatisch" "(automatisch,"
neu; printf '{"skillProfil": "blödsinn"}\n' > "$P/.om/config.json"
laufen check
rc_ist "7f: unbekanntes Profil in der Datei, Exit 2" 2

# ---- 8. Falscher Aufruf -------------------------------------------------------------------
neu; laufen; rc_ist "8a: ohne Argumente Exit 2" 2
neu; laufen frobnicate; rc_ist "8b: unbekannter Unterbefehl Exit 2" 2
neu; laufen check --profil mittelding; rc_ist "8c: unbekanntes Profil Exit 2" 2
neu; laufen check --programm opencode; rc_ist "8d: unbekanntes Programm Exit 2" 2
neu; laufen check --unfug; rc_ist "8e: unbekannte Option Exit 2" 2

# ---- 9. Quelle und Pin --------------------------------------------------------------------
neu; voll_codex; claude_plugin mattpocock-skills@mattpocock; claude_plugin om-core@om-skills
claude_mkt mattpocock mattpocock/skills; claude_mkt om-skills OM-Berlin/OM-Skill-Library
laufen check --profil team
erwarte "9a: Claude ohne Pin weicht ab" "Claude Code  mattpocock-skills@mattpocock  fehlt (Quelle weicht ab: mattpocock/skills, ohne Ref)"
erwarte "9a: om-core ohne Pin ist ok" "Claude Code  om-core@om-skills  da"
rc_ist "9a: Exit 1" 1
neu; voll_codex; claude_plugin mattpocock-skills@mattpocock; claude_plugin om-core@om-skills
claude_mkt mattpocock mattpocock/skills deadbeef; claude_mkt om-skills OM-Berlin/OM-Skill-Library
laufen check --profil team --programm claude
erwarte "9b: falsche Ref" "fehlt (Quelle weicht ab: mattpocock/skills, Ref deadbeef)"
neu; claude_plugin mattpocock-skills@mattpocock; claude_plugin om-core@om-skills
claude_mkt mattpocock fremd/skills "$PIN"; claude_mkt om-skills OM-Berlin/OM-Skill-Library
laufen check --profil team --programm claude
erwarte "9c: fremde Quelle" "fehlt (Quelle weicht ab: fremd/skills"
neu; voll_claude; codex_plugin mattpocock-skills@mattpocock; codex_plugin om-core@om-skills
codex_mkt mattpocock mattpocock/skills deadbeef; codex_mkt om-skills OM-Berlin/OM-Skill-Library
laufen check --profil team --programm codex
erwarte "9d: Codex falsche Ref" "Codex  mattpocock-skills@mattpocock  fehlt (Quelle weicht ab: mattpocock/skills, Ref deadbeef)"
erwarte "9d: Codex om-core ohne Pin ist ok" "Codex  om-core@om-skills  da"
neu; codex_plugin mattpocock-skills@mattpocock; codex_plugin om-core@om-skills
echo "mattpocock mattpocock/skills -" >> "$S/codex-mkt.txt"; echo "om-skills OM-Berlin/OM-Skill-Library -" >> "$S/codex-mkt.txt"
laufen check --profil team --programm codex
erwarte "9e: Pin nicht prüfbar, wenn config.toml fehlt" "Codex  mattpocock-skills@mattpocock  fehlt (Pin nicht prüfbar)"
rc_ist "9e: Pin nicht prüfbar ist Exit 1" 1
neu; codex_plugin mattpocock-skills@mattpocock; codex_mkt mattpocock mattpocock/skills
codex_mkt om-skills OM-Berlin/OM-Skill-Library
laufen check --profil team --programm codex
erwarte "9f: Codex ohne Ref weicht ab" "Codex  mattpocock-skills@mattpocock  fehlt (Quelle weicht ab: mattpocock/skills, ohne Ref)"
# Install fasst eine abweichende Quelle nicht an
neu; claude_plugin om-core@om-skills; claude_mkt mattpocock mattpocock/skills; claude_mkt om-skills OM-Berlin/OM-Skill-Library
laufen install --profil team --programm claude
erwarte "9g: install meldet Abweichung" "Claude Code  mattpocock-skills@mattpocock  fehlgeschlagen: Marketplace mattpocock weicht ab"
if grep -qE 'marketplace (remove|rm)|plugin install mattpocock' "$C/log"; then bad "9g: install entfernt nichts und installiert nicht auf abweichender Quelle" "$(cat "$C/log")"; else ok; fi
rc_ist "9g: Exit 1" 1

# ---- 10. Python fehlt ---------------------------------------------------------------------
neu; mkdir -p "$C/ohnepy"
OUT="$(cd "$P" && env HOME="$C/home" PATH="$C/ohnepy" /bin/bash .claude/scripts/om-skills.sh check --profil team 2>&1)"; RC=$?
erwarte "10: Meldung ohne Python" "Python 3 fehlt, Prüfung nicht möglich"
rc_ist "10: Exit 1" 1

# ---- 11. Geltungsbereich der Claude-Einträge ----------------------------------------------
# scope project/local zählt nur, wenn projectPath dieses Projekt ist (realpath-Vergleich); user immer.
claude_mkt_voll() { claude_mkt mattpocock mattpocock/skills "$PIN"; claude_mkt om-skills OM-Berlin/OM-Skill-Library; }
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
# Projektpfad über einen Symlink: realpath gleicht ab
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
neu; mkdir -p "$C/anderes-projekt"
OUT="$(cd "$C/anderes-projekt" && env HOME="$C/home" CODEX_HOME="$C/home/.codex" FAKE_STATE="$S" LOGFILE="$C/log" \
  PATH="$BASEPATH" bash "$P/.claude/scripts/om-skills.sh" install --profil team 2>&1)"; RC=$?
rc_ist "12: Exit 0" 0
PREAL="$(cd "$P" && pwd -P)"
if [ -s "$C/log.cwd" ] && ! grep -v "^$PREAL|" "$C/log.cwd" >/dev/null; then ok
else bad "12: jeder claude-/codex-Aufruf läuft im Projektordner" "$(cat "$C/log.cwd")"; fi
if grep -q "^$PREAL|claude plugin install om-core@om-skills --scope local" "$C/log.cwd"; then ok
else bad "12: claude plugin install --scope local im Projektordner" "$(cat "$C/log.cwd")"; fi

# ---- 13. Marketplace fehlt, Plugin aktiv: nicht "da" ------------------------------------------
neu; claude_plugin mattpocock-skills@mattpocock; claude_plugin om-core@om-skills
claude_mkt mattpocock mattpocock/skills "$PIN"
codex_plugin mattpocock-skills@mattpocock; codex_plugin om-core@om-skills
codex_mkt mattpocock mattpocock/skills "$PIN"
laufen check --profil team
erwarte "13a: Claude om-core ohne Marketplace" "Claude Code  om-core@om-skills  fehlt (Quelle unbekannt)"
erwarte "13a: Codex om-core ohne Marketplace" "Codex  om-core@om-skills  fehlt (Quelle unbekannt)"
erwarte "13a: mattpocock bleibt da" "Claude Code  mattpocock-skills@mattpocock  da"
rc_ist "13a: Exit 1" 1
laufen install --profil team
rc_ist "13b: install repariert, Exit 0" 0
if grep -q 'claude plugin marketplace add OM-Berlin/OM-Skill-Library --scope local' "$C/log" \
   && grep -q 'codex plugin marketplace add OM-Berlin/OM-Skill-Library' "$C/log"; then ok
else bad "13b: install legt den fehlenden Marketplace an" "$(cat "$C/log")"; fi
erwarte "13b: om-core gilt danach als installiert" "Claude Code  om-core@om-skills  installiert"
laufen check --profil team
rc_ist "13c: danach check Exit 0" 0

# ---- 14. Python mit CRLF-Ausgabe (natives Windows) -------------------------------------------
neu; voll_claude; voll_codex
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
if [ "$(zeilen '  da')" -eq 4 ]; then ok; else bad "14: vier da-Zeilen trotz CRLF" "$OUT"; fi
rc_ist "14: Exit 0 trotz CRLF" 0

# ---- Abschluss ----------------------------------------------------------------------------
echo
echo "om-skills: $pass grün, $fail rot"
[ "$fail" -eq 0 ]
