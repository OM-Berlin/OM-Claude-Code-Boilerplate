#!/usr/bin/env bash
# Tests für einrichten.sh: Die Geschichte der Vorlage wird nur gelöscht, wenn es
# weder eigene Commits noch ungesicherte Änderungen gibt.
# Schritt 6 (Skills prüfen, Installation in Codex anbieten) läuft mit Attrappen für claude und
# codex, eigenem HOME und eigenem CODEX_HOME; das echte ~/.codex und das Netz bleiben unberührt.
# Lauf: bash .claude/hooks/tests/test-einrichten.sh
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
export GIT_AUTHOR_NAME=Test GIT_AUTHOR_EMAIL=tester.invalid
export GIT_COMMITTER_NAME=Test GIT_COMMITTER_EMAIL=tester.invalid
export EINRICHTEN_SKIP_HOOKTESTS=1
# Nie das echte Terminal oder das echte Benutzerverzeichnis befragen.
export EINRICHTEN_TTY="$WORK/kein-terminal"
export HOME="$WORK/home"; export CODEX_HOME="$WORK/home/.codex"
mkdir -p "$CODEX_HOME"

pass=0; fail=0
ok()  { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); echo "FAIL: $1"; }

# Kleine Vorlage mit Remote, dessen Name "OM-Claude-Code-Boilerplate" enthält.
SRC="$WORK/quelle"
mkdir -p "$SRC"
cp "$ROOT/einrichten.sh" "$ROOT/.env.example" "$ROOT/.gitignore" "$ROOT/.gitattributes" "$SRC/"
git -C "$SRC" init -q -b main 2>/dev/null || { git -C "$SRC" init -q && git -C "$SRC" checkout -q -b main; }
git -C "$SRC" add -A && git -C "$SRC" commit -q -m "vorlage"
git init -q --bare "$WORK/OM-Claude-Code-Boilerplate.git"
git -C "$SRC" remote add origin "$WORK/OM-Claude-Code-Boilerplate.git"
git -C "$SRC" push -q origin main 2>/dev/null || git -C "$SRC" push -q origin HEAD:main

klon() { git clone -q "$WORK/OM-Claude-Code-Boilerplate.git" "$WORK/$1" 2>/dev/null; }
lauf() { (cd "$WORK/$1" && bash einrichten.sh >"$WORK/$1.out" 2>&1); }
hat_remote() { [ -n "$(git -C "$WORK/$1" remote)" ]; }

# 1. Unverändert: Geschichte der Vorlage wird entfernt.
klon sauber; lauf sauber
hat_remote sauber && bad "sauberer Klon: Verweis auf die Vorlage muss weg" || ok
[ "$(git -C "$WORK/sauber" rev-list --count HEAD)" = 1 ] && ok || bad "sauberer Klon: genau ein eigener Commit"

# 2. Eigener Commit: nichts löschen.
klon commit
echo "meins" > "$WORK/commit/notiz.txt"
git -C "$WORK/commit" add -A && git -C "$WORK/commit" commit -q -m "eigene Arbeit"
lauf commit
hat_remote commit && ok || bad "eigener Commit: Geschichte darf nicht gelöscht werden"
git -C "$WORK/commit" log --format=%s | grep -q "eigene Arbeit" && ok || bad "eigener Commit: Commit muss erhalten bleiben"
grep -q "nichts gelöscht" "$WORK/commit.out" && ok || bad "eigener Commit: Erklärung fehlt"

# 3. Ungesicherte Änderung an einer Datei: nichts löschen.
klon geaendert
echo "# geändert" >> "$WORK/geaendert/.env.example"
lauf geaendert
hat_remote geaendert && ok || bad "Änderung: Geschichte darf nicht gelöscht werden"
grep -q "geändert" "$WORK/geaendert/.env.example" && ok || bad "Änderung: Datei muss erhalten bleiben"

# 4. Neue, nicht erfasste Datei: nichts löschen.
klon neu
echo "x" > "$WORK/neu/eigene-datei.txt"
lauf neu
hat_remote neu && [ -f "$WORK/neu/eigene-datei.txt" ] && ok || bad "neue Datei: nichts löschen"

# 5. Schon eigene Geschichte ohne Vorlagen-Remote bleibt, wie bisher.
mkdir "$WORK/eigen" && cp "$ROOT/einrichten.sh" "$ROOT/.env.example" "$ROOT/.gitignore" "$WORK/eigen/"
git -C "$WORK/eigen" init -q && git -C "$WORK/eigen" add -A && git -C "$WORK/eigen" commit -q -m eigen
lauf eigen
[ "$(git -C "$WORK/eigen" log --format=%s | head -1)" = "eigen" ] && ok || bad "eigene Geschichte bleibt"

# 6. Version von Claude Code: ab 2.1.324 gilt der feste Stand der Skills von Matt Pocock.
# Ein falsches `claude` im PATH liefert die Versionszeile; ohne `claude` (Desktop-App) kommt
# kein Hinweis. Das Skript darf in keinem Fall abbrechen.
claude_lauf() { # claude_lauf <name> <ausgabe oder "-" für keinen claude> [fehler]
  local d="$WORK/cl-$1" bin="$WORK/bin-$1"
  mkdir -p "$d" "$bin"
  cp "$ROOT/einrichten.sh" "$ROOT/.env.example" "$ROOT/.gitignore" "$d/"
  git -C "$d" init -q && git -C "$d" add -A && git -C "$d" commit -q -m eigen
  if [ "$2" != "-" ]; then
    printf '#!/bin/sh\n[ -n "%s" ] && echo "%s"\nexit %s\n' "$2" "$2" "${3:-0}" > "$bin/claude"
    chmod +x "$bin/claude"
  fi
  (cd "$d" && PATH="$bin:$PATH" bash einrichten.sh >"$WORK/cl-$1.out" 2>&1)
  CL_RC=$?
}
claude_lauf alt "2.1.300 (Claude Code)"
[ "$CL_RC" = 0 ] && grep -q "claude update" "$WORK/cl-alt.out" && grep -q "2.1.300" "$WORK/cl-alt.out" && grep -q "grilling" "$WORK/cl-alt.out" \
  && ok || bad "zu alte Version: Warnung mit claude update, Version und grilling fehlt"
grep -q "Fertig" "$WORK/cl-alt.out" && ok || bad "zu alte Version: Skript muss bis zum Ende laufen"
claude_lauf knapp "2.1.323 (Claude Code)"
grep -q "claude update" "$WORK/cl-knapp.out" && ok || bad "2.1.323 ist zu alt"
claude_lauf genau "2.1.324 (Claude Code)"
grep -q "claude update" "$WORK/cl-genau.out" && bad "2.1.324 reicht, keine Warnung" || ok
claude_lauf neuer "2.1.1000 (Claude Code)"
grep -q "claude update" "$WORK/cl-neuer.out" && bad "2.1.1000 ist neuer als 2.1.324, keine Warnung" || ok
claude_lauf major "3.0.0 (Claude Code)"
grep -q "claude update" "$WORK/cl-major.out" && bad "3.0.0 reicht, keine Warnung" || ok
claude_lauf unlesbar "Das ist keine Version"
[ "$CL_RC" = 0 ] && grep -q "claude update" "$WORK/cl-unlesbar.out" && grep -q "nicht lesen" "$WORK/cl-unlesbar.out" \
  && ok || bad "unlesbare Version: Warnung mit claude update fehlt oder Abbruch"
claude_lauf kaputt "" 1
[ "$CL_RC" = 0 ] && grep -q "claude update" "$WORK/cl-kaputt.out" && ok || bad "claude --version scheitert: Warnung statt Abbruch"
claude_lauf keiner -
grep -q "claude update" "$WORK/cl-keiner.out" && bad "ohne claude-Befehl keine Warnung" || ok
grep -q "Fertig" "$WORK/cl-keiner.out" && ok || bad "ohne claude-Befehl: Skript muss bis zum Ende laufen"

# 6b. Wie unter Windows: Explorer entpackt ohne Ausführrechte, Git für Windows legt Repos
# mit core.filemode=false an und nutzt core.autocrlf=true. Die Skripte müssen in Git trotzdem
# ausführbar sein (sonst ist test-repo-hygiene.sh rot), und git add darf nicht warnen.
WIN="$WORK/windows"
mkdir -p "$WIN/.claude/hooks/tests"
cp "$ROOT/einrichten.sh" "$ROOT/.env.example" "$ROOT/.gitignore" "$ROOT/.gitattributes" "$WIN/"
printf 'echo hook\n' > "$WIN/.claude/hooks/x.sh"
printf 'echo test\n' > "$WIN/.claude/hooks/tests/test-x.sh"
printf '{\n  "a": 1\n}\n' > "$WIN/daten.json"
find "$WIN" -type f -exec chmod 644 {} +
(cd "$WIN" && GIT_CONFIG_COUNT=2 GIT_CONFIG_KEY_0=core.filemode GIT_CONFIG_VALUE_0=false \
  GIT_CONFIG_KEY_1=core.autocrlf GIT_CONFIG_VALUE_1=true bash einrichten.sh >"$WORK/windows.out" 2>&1)
modes="$(git -C "$WIN" ls-files -s -- '*.sh' | cut -d' ' -f1 | sort -u | tr '\n' ' ')"
[ "$modes" = "100755 " ] && ok || bad "Windows: .sh-Dateien müssen in Git ausführbar sein (bekommen: $modes)"
grep -q "will be replaced" "$WORK/windows.out" && bad "Windows: git add warnt über Zeilenenden" || ok
[ "$(git -C "$WIN" rev-list --count HEAD 2>/dev/null)" = 1 ] && ok || bad "Windows: erster Commit fehlt"
grep -q "\[3/6\]" "$WORK/windows.out" && grep -q "Fertig" "$WORK/windows.out" && ok || bad "Windows: Einrichtung lief nicht durch"

# 6c. Schritt 6: Skills prüfen und die Installation in Codex anbieten. Attrappen für claude und
# codex halten ihren Zustand in Dateien. Die Attrappe codex wechselt nach "plugin add" auf
# "installiert", damit die Nachprüfung "da" melden kann.
SBIN="$WORK/sbin"; mkdir -p "$SBIN"
cat > "$SBIN/codex" <<'FAKE'
#!/bin/sh
echo "codex $*" >> "$SLOG"
S="$SSTATE"
[ "$1 $2" = "plugin list" ] && {
  printf '{"installed":['
  [ -s "$S/plugin" ] && printf '{"pluginId":"mattpocock-skills@mattpocock","installed":true,"enabled":true}'
  printf '],"available":[]}\n'; exit 0; }
[ "$1 $2 $3" = "plugin marketplace list" ] && {
  printf '{"marketplaces":['
  [ -s "$S/mkt" ] && printf '{"name":"mattpocock","root":"/x","marketplaceSource":{"sourceType":"git","source":"https://github.com/mattpocock/skills.git"}}'
  printf ']}\n'; exit 0; }
[ "$1 $2 $3" = "plugin marketplace add" ] && {
  echo x > "$S/mkt"; mkdir -p "$CODEX_HOME"
  printf '[marketplaces.mattpocock]\nsource_type = "git"\nsource = "https://github.com/mattpocock/skills.git"\nref = "%s"\n' "$6" >> "$CODEX_HOME/config.toml"; exit 0; }
[ "$1 $2" = "plugin add" ] && { echo x > "$S/plugin"; exit 0; }
exit 0
FAKE
chmod +x "$SBIN/codex"
SPIN="$(sed -n 's/.*"ref": "\([0-9a-f]\{40\}\)".*/\1/p' "$ROOT/.claude/settings.json" | head -n 1)"
skills_lauf() { # skills_lauf <name> <mit codex: 1|0> <Antwort-Datei oder "-"> [Zustand: leer|fertig]
  local d="$WORK/sk-$1" st="$WORK/sk-$1-state" bin="$WORK/sk-$1-bin"
  mkdir -p "$d" "$st" "$bin"
  cp "$ROOT/einrichten.sh" "$ROOT/.env.example" "$ROOT/.gitignore" "$ROOT/.gitattributes" "$d/"
  cp -R "$ROOT/.claude" "$d/.claude"; mkdir -p "$d/.agents"; cp -R "$ROOT/.agents/skills" "$d/.agents/skills"
  rm -rf "$d/.claude/hooks/tests"
  : > "$WORK/sk-$1.log"
  [ "$2" = 1 ] && cp "$SBIN/codex" "$bin/codex"
  if [ "${4:-leer}" = fertig ]; then
    echo x > "$st/mkt"; echo x > "$st/plugin"
    printf '[marketplaces.mattpocock]\nsource = "https://github.com/mattpocock/skills.git"\nref = "%s"\n' "$SPIN" > "$CODEX_HOME/config.toml"
  else
    rm -f "$CODEX_HOME/config.toml"
  fi
  local tty="$WORK/kein-terminal"
  [ "$3" = "-" ] || { printf '%s\n' "$3" > "$WORK/sk-$1.antwort"; tty="$WORK/sk-$1.antwort"; }
  (cd "$d" && PATH="$bin:/usr/bin:/bin" SLOG="$WORK/sk-$1.log" SSTATE="$st" EINRICHTEN_TTY="$tty" \
    bash einrichten.sh >"$WORK/sk-$1.out" 2>&1)
  SK_RC=$?
}
# Ohne codex: kein Angebot, kein Aufruf, Skript läuft durch.
skills_lauf ohne 0 j
[ "$SK_RC" = 0 ] && grep -q "\[6/6\]" "$WORK/sk-ohne.out" && grep -q "Fertig" "$WORK/sk-ohne.out" \
  && ok || bad "ohne codex: Schritt 6 muss laufen und das Skript zu Ende gehen"
grep -q "in Codex installieren" "$WORK/sk-ohne.out" && bad "ohne codex: kein Installationsangebot" || ok
[ ! -s "$WORK/sk-ohne.log" ] && ok || bad "ohne codex: kein Aufruf von codex erwartet"
# Mit codex ohne Skills, Antwort n: Angebot erscheint, aber kein plugin add. Die Prüfung scheitert.
skills_lauf nein 1 n
grep -q "Nicht alle Basis-Skills sind da" "$WORK/sk-nein.out" && grep -q "Codex  mattpocock-skills@mattpocock  fehlt" "$WORK/sk-nein.out" \
  && ok || bad "Antwort n: gescheiterte Prüfung muss sichtbar sein"
grep -q "Die Skills von Matt Pocock auch in Codex installieren? Das ändert Ihre Codex-Einstellungen im Benutzerordner. \[j/N\]" "$WORK/sk-nein.out" \
  && ok || bad "Antwort n: Frage fehlt oder weicht ab"
grep -q "plugin add" "$WORK/sk-nein.log" && bad "Antwort n: kein codex plugin add erwartet" || ok
grep -q "om-skills.sh install --profil kunde --programm codex" "$WORK/sk-nein.out" && ok || bad "Antwort n: Befehl zum Nachholen fehlt"
# Ohne Terminal: überspringen mit Hinweis.
skills_lauf notty 1 -
grep -q "Kein Terminal" "$WORK/sk-notty.out" && grep -q "om-skills.sh install --profil kunde --programm codex" "$WORK/sk-notty.out" \
  && ok || bad "ohne Terminal: Hinweis mit Befehl fehlt"
grep -q "plugin add" "$WORK/sk-notty.log" && bad "ohne Terminal: kein codex plugin add erwartet" || ok
grep -q "Fertig" "$WORK/sk-notty.out" && ok || bad "ohne Terminal: Skript muss zu Ende laufen"
# Antwort j: genau eine Installation (ein plugin add), danach meldet die Nachprüfung "da".
skills_lauf ja 1 j
[ "$(grep -c '^codex plugin add ' "$WORK/sk-ja.log")" = 1 ] && grep -q '^codex plugin add mattpocock-skills@mattpocock$' "$WORK/sk-ja.log" \
  && ok || bad "Antwort j: genau ein codex plugin add mattpocock-skills@mattpocock erwartet" "$(cat "$WORK/sk-ja.log")"
grep -q "^codex plugin marketplace add mattpocock/skills --ref $SPIN" "$WORK/sk-ja.log" && ok || bad "Antwort j: Marketplace mit Pin fehlt im Log"
grep -q "Nachprüfung" "$WORK/sk-ja.out" && grep -q "Codex  mattpocock-skills@mattpocock  da" "$WORK/sk-ja.out" \
  && ok || bad "Antwort j: Nachprüfung muss da melden" "$(cat "$WORK/sk-ja.out")"
# Schon alles da: keine Frage, keine Installation.
skills_lauf fertig 1 j fertig
grep -q "Alle Basis-Skills sind da" "$WORK/sk-fertig.out" && ok || bad "alles da: Meldung fehlt" "$(cat "$WORK/sk-fertig.out")"
grep -q "plugin add" "$WORK/sk-fertig.log" && bad "alles da: kein plugin add erwartet" || ok
rm -f "$CODEX_HOME/config.toml"

# 7. einrichten.ps1 (nicht ausführbar ohne PowerShell): gleiche Mindestversion und gleicher Rat.
grep -q "2.1.324" "$ROOT/einrichten.ps1" && grep -q "claude update" "$ROOT/einrichten.ps1" \
  && ok || bad "einrichten.ps1 prüft die Version von Claude Code nicht"
# Die README sagt, dass die Einrichtung die Hooks prüft: auch unter Windows, über Git Bash.
grep -q "run-all.sh" "$ROOT/einrichten.ps1" && grep -q "Git Bash" "$ROOT/einrichten.ps1" \
  && ok || bad "einrichten.ps1 startet die Hook-Tests nicht über Git Bash"
[ "$(head -c 3 "$ROOT/einrichten.ps1" | od -An -tx1 | tr -d ' \n')" = "efbbbf" ] \
  && ok || bad "einrichten.ps1 braucht die BOM am Anfang (sonst liest Windows PowerShell 5.1 die Umlaute falsch)"
# Auch einrichten.ps1 macht die Skripte in Git ausführbar (Git für Windows tut es nicht).
grep -q -- "--chmod=+x" "$ROOT/einrichten.ps1" && ok || bad "einrichten.ps1 setzt die Ausführrechte der .sh-Dateien in Git nicht"

grep -q "om-skills.sh" "$ROOT/einrichten.ps1" && grep -q "\[6/6\]" "$ROOT/einrichten.ps1" \
  && ok || bad "einrichten.ps1 braucht Schritt 6 (Skill-Prüfung über Git Bash)"
grep -q "install --profil kunde --programm codex" "$ROOT/einrichten.ps1" && ok || bad "einrichten.ps1 nennt den Installationsbefehl für Codex nicht"

echo "$pass ok, $fail fehlgeschlagen"
[ "$fail" -eq 0 ]
