#!/usr/bin/env bash
# Tests für selbsttest.sh: Er meldet "alles in Ordnung", wenn die Hooks laufen, und nennt
# sonst das Problem samt Abhilfe (Windows-Zeilenenden, kaputter Hook, fehlendes Python).
# Der Skill-Stand (om-skills.sh check --profil kunde) erscheint als Warnung, nie als Fehler; getestet
# mit einer Attrappe codex und eigenem HOME (nie das echte ~/.agents oder ~/.codex).
# Lauf: bash .claude/hooks/tests/test-selbsttest.sh
set -uo pipefail
unset OM_SCHUTZ_HOOK

ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

pass=0; fail=0
ok()  { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); echo "FAIL: $1"; [ -n "${2:-}" ] && echo "      $2"; }

kit() { # kit <ordner>: Kopie mit allem, was der Selbsttest braucht
  mkdir -p "$1/.claude"
  cp "$ROOT/selbsttest.sh" "$ROOT/einrichten.sh" "$1/"
  cp -R "$ROOT/.claude/hooks" "$ROOT/.claude/settings.json" "$1/.claude/"
}
lauf() { # lauf <ordner> [PATH-Vorsatz]: setzt OUT und RC
  OUT="$(cd "$1" && PATH="${2:-}$PATH" bash selbsttest.sh 2>&1)"; RC=$?
}

# 1. Alles da: Erfolg, Versionen stehen in der Ausgabe.
kit "$WORK/gut"; lauf "$WORK/gut"
[ "$RC" = 0 ] && ok || bad "intaktes Paket: Exitcode $RC statt 0" "$OUT"
case "$OUT" in *"alles in Ordnung"*) ok ;; *) bad "intaktes Paket: 'alles in Ordnung' fehlt" "$OUT" ;; esac
case "$OUT" in *"protect-logs.sh lässt normale Dateiänderungen durch"*) ok ;; *) bad "intaktes Paket: Log-Schutz-Probe fehlt" "$OUT" ;; esac
case "$OUT" in *"bash "*"Git "*"Python "*"Claude Code "*) ok ;; *) bad "Versionen fehlen" "$OUT" ;; esac
case "$OUT" in *FEHLER*) bad "intaktes Paket: keine FEHLER-Zeile erwartet" "$OUT" ;; *) ok ;; esac
[ -z "$(ls -A "$WORK/gut" | grep -v -e '^selbsttest.sh$' -e '^einrichten.sh$' -e '^.claude$')" ] && ok || bad "Selbsttest darf im Ordner nichts anlegen" "$(ls -A "$WORK/gut")"

# 2. Ordner mit Leerzeichen und Umlauten, wie unter Windows üblich.
kit "$WORK/Jürgen Müller/Lehrgang KI"; lauf "$WORK/Jürgen Müller/Lehrgang KI"
[ "$RC" = 0 ] && ok || bad "Pfad mit Leerzeichen und Umlauten: Exitcode $RC" "$OUT"

# 3. Ein Hook mit Windows-Zeilenenden: Fehler mit Dateinamen und Abhilfe.
kit "$WORK/crlf"
sed 's/$/\r/' "$ROOT/.claude/hooks/block-dangerous-commands.sh" > "$WORK/crlf/.claude/hooks/block-dangerous-commands.sh"
lauf "$WORK/crlf"
[ "$RC" = 1 ] && ok || bad "CRLF: Exitcode $RC statt 1" "$OUT"
case "$OUT" in *"block-dangerous-commands.sh hat Windows-Zeilenenden"*"perl -pi"*) ok ;; *) bad "CRLF: Datei und Abhilfe fehlen" "$OUT" ;; esac

# 3b. Alles mit CRLF, auch der Selbsttest: Er läuft trotzdem und nennt die Abhilfe,
# und die Abhilfe repariert das Paket wirklich.
kit "$WORK/alles-crlf"
find "$WORK/alles-crlf" -name '*.sh' -exec perl -pi -e 's/\n/\r\n/' {} +
lauf "$WORK/alles-crlf"
[ "$RC" = 1 ] && ok || bad "alles CRLF: Exitcode $RC statt 1" "$OUT"
case "$OUT" in *"selbsttest.sh hat Windows-Zeilenenden"*"Ergebnis:"*) ok ;; *) bad "alles CRLF: Selbsttest muss trotzdem bis zum Ergebnis laufen" "$OUT" ;; esac
fix="$(printf '%s\n' "$OUT" | sed -n 's/^ *Abhilfe in Git Bash: //p' | head -n 1)"
[ -n "$fix" ] && (cd "$WORK/alles-crlf" && eval "$fix") && lauf "$WORK/alles-crlf"
[ "$RC" = 0 ] && ok || bad "alles CRLF: nach der Abhilfe muss der Selbsttest grün sein" "$fix / $OUT"

# 4. Ein Hook, der nichts sperrt.
kit "$WORK/kaputt"
printf '#!/usr/bin/env bash\ncat >/dev/null\nexit 0\n' > "$WORK/kaputt/.claude/hooks/block-dangerous-commands.sh"
lauf "$WORK/kaputt"
[ "$RC" = 1 ] && ok || bad "kaputter Hook: Exitcode $RC statt 1" "$OUT"
case "$OUT" in *"sperrt git reset --hard nicht"*) ok ;; *) bad "kaputter Hook: Meldung fehlt" "$OUT" ;; esac

# 5. Nur Platzhalter aus dem Microsoft Store statt Python: kein Fehler, aber ein Hinweis.
mkdir -p "$WORK/store"
for n in python3 python py; do
  printf '#!/bin/sh\necho "Python wurde nicht gefunden" >&2\nexit 49\n' > "$WORK/store/$n"
  chmod +x "$WORK/store/$n"
done
# Ohne Python sperrt der Log-Schutz jede Dateiänderung: das ist ein Problem, kein "alles in Ordnung".
kit "$WORK/ohne-py"; lauf "$WORK/ohne-py" "$WORK/store:"
[ "$RC" = 1 ] && ok || bad "ohne Python: Exitcode $RC statt 1 (Log-Schutz sperrt alles)" "$OUT"
case "$OUT" in *"Python 3 fehlt"*"setzen still aus"*) ok ;; *) bad "ohne Python: Hinweis fehlt" "$OUT" ;; esac
case "$OUT" in *"alles in Ordnung"*) bad "ohne Python nicht 'alles in Ordnung'" "$OUT" ;; *) ok ;; esac
case "$OUT" in *"Dateiänderungen durch Claude Code und Codex gesperrt"*) ok ;; *) bad "ohne Python: Folge für Dateiänderungen genannt" "$OUT" ;; esac
case "$OUT" in *"Python 3 installieren"*'"logSchutz": "aus"'*) ok ;; *) bad "ohne Python: beide Abhilfen genannt" "$OUT" ;; esac
# Mit "logSchutz": "aus" sperrt nichts; dann bleibt es beim Hinweis.
mkdir -p "$WORK/ohne-py/.om"; printf '{\n  "logSchutz": "aus"\n}\n' > "$WORK/ohne-py/.om/config.json"
lauf "$WORK/ohne-py" "$WORK/store:"
[ "$RC" = 0 ] && ok || bad "ohne Python, Log-Schutz aus: Exitcode $RC statt 0" "$OUT"
case "$OUT" in *"gesperrt"*) bad "Log-Schutz aus: keine Sperr-Warnung" "$OUT" ;; *) ok ;; esac

# 6. Skill-Stand: fehlen Skills, warnt der Selbsttest mit dem Installationsbefehl und bleibt grün.
SBIN="$WORK/sbin"; mkdir -p "$SBIN"
cat > "$SBIN/codex" <<'FAKE'
#!/bin/sh
S="$SSTATE"
[ "$1 $2" = "plugin list" ] && {
  printf '{"installed":['
  [ -s "$S/plugin" ] && printf '{"pluginId":"mattpocock-skills@mattpocock","installed":true,"enabled":true}'
  printf '],"available":[]}\n'; exit 0; }
exit 0
FAKE
chmod +x "$SBIN/codex"
# Nur Python selbst in den PATH (unter Windows liegt es nicht in /usr/bin); nicht seinen ganzen
# Ordner, sonst kämen codex, npx und Co. von dort mit (Homebrew).
PYDIR="$WORK/py-bin"; mkdir -p "$PYDIR"
for n in python3 python; do command -v "$n" >/dev/null 2>&1 && ln -sf "$(command -v "$n")" "$PYDIR/$n"; done
# Die 27 Skills aus Matts plugin.json (Stand 1.3.2), unabhängig vom Skript aufgeschrieben.
MATT="ask-matt diagnosing-bugs grill-with-docs triage improve-codebase-architecture setup-matt-pocock-skills tdd to-spec to-tickets wayfinder implement implement-spec prototype research domain-modeling codebase-design code-review pr retro wizard grill-me grilling handoff teach to-questionnaire wait-what writing-for-agents"
skillkit() { # skillkit <name> <fertig|leer>: Kit mit Prüfskript, Skill-Kopien und Zustand der Attrappe
  local d="$WORK/$1"
  kit "$d"
  mkdir -p "$d/.claude/scripts" "$d/.agents"
  cp "$ROOT/.claude/scripts/om-skills.sh" "$ROOT/.claude/scripts/om-skills.py" "$d/.claude/scripts/"
  cp -R "$ROOT/.claude/skills" "$d/.claude/skills"; cp -R "$ROOT/.agents/skills" "$d/.agents/skills"
  mkdir -p "$WORK/$1-state" "$WORK/$1-home/.codex"
  if [ "$2" = fertig ]; then
    for s in $MATT; do mkdir -p "$WORK/$1-home/.agents/skills/$s"; echo x > "$WORK/$1-home/.agents/skills/$s/SKILL.md"; done
  fi
}
skilllauf() { # skilllauf <name>: setzt OUT und RC, nur mit Attrappe codex und eigenem Home
  OUT="$(cd "$WORK/$1" && HOME="$WORK/$1-home" CODEX_HOME="$WORK/$1-home/.codex" SSTATE="$WORK/$1-state" \
    PATH="$SBIN:$PYDIR:/usr/bin:/bin" bash selbsttest.sh 2>&1)"; RC=$?
}
skillkit sk-leer leer; skilllauf sk-leer
[ "$RC" = 0 ] && ok || bad "Skills fehlen: Selbsttest muss grün bleiben (Exitcode $RC)" "$OUT"
case "$OUT" in *"WARNUNG"*"Basis-Skills"*"install --profil kunde --programm agenten"*) ok ;; *) bad "Skills fehlen: Warnung mit Installationsbefehl fehlt" "$OUT" ;; esac
case "$OUT" in *FEHLER*) bad "Skills fehlen: darf kein FEHLER sein" "$OUT" ;; *) ok ;; esac
skillkit sk-voll fertig; skilllauf sk-voll
[ "$RC" = 0 ] && case "$OUT" in *"alle Basis-Skills da"*) true ;; *) false ;; esac && ok || bad "Skills da: Meldung 'alle Basis-Skills da' fehlt" "$OUT"
# Matts Skills zusätzlich als Codex-Plugin: Warnung "doppelt" mit Befehl zum Entfernen, weiter grün.
skillkit sk-doppelt fertig; echo x > "$WORK/sk-doppelt-state/plugin"; skilllauf sk-doppelt
[ "$RC" = 0 ] && case "$OUT" in *"WARNUNG"*"doppelt"*"codex plugin remove mattpocock-skills@mattpocock"*) true ;; *) false ;; esac \
  && ok || bad "Skills doppelt: Warnung mit Befehl zum Entfernen fehlt" "$OUT"
# Ohne das Prüfskript: Hinweis, kein Fehler.
kit "$WORK/ohne-skript"; lauf "$WORK/ohne-skript"
[ "$RC" = 0 ] && ok || bad "ohne om-skills.sh: Exitcode $RC statt 0" "$OUT"

echo "$pass ok, $fail fehlgeschlagen"
[ "$fail" -eq 0 ]
