#!/usr/bin/env bash
# Ballast-Wächter für Anweisungen, die in Sessions laden: CLAUDE.md, CONSTRAINTS.md und
# die Projekt-Skills, -Agents, -Commands und -Rules unter .claude/ sowie die Skills unter
# .agents/skills/ (Codex, Antigravity, Pi). Er schlägt an, wenn
#   (a) eine Zeile ein Verstärkerwort in Großbuchstaben enthält (IMPORTANT, MUST, ALWAYS,
#       NEVER, NOT, WICHTIG, IMMER, NIE, NIEMALS, NICHT, UNBEDINGT, PFLICHT, MUSS, KEINESFALLS),
#   (b) eine Zeile ein Prüfritual verlangt ("doppelt prüfen", "double-check",
#       "extra sorgfältig", "think step by step", "denk gründlich nach" und ähnliche),
#   (c) eine CONSTRAINTS.md länger als ihr Budget ist (5000 Zeichen; eine Zahl in
#       .claude/hooks/tests/constraints-budget.txt ersetzt die 5000).
# Warum: Anthropic hat gemessen, dass solche Sätze aktuelle Modelle teurer machen, ohne
# das Ergebnis zu verbessern ("Unhobbling Agent Harnesses", 08.12.2026). Opus 5.5 prüft
# seine Arbeit selbst; mehr Gründlichkeit stellt man über den Effort ein, nicht mit
# Großbuchstaben. CONSTRAINTS.md liest jeder Agent bei jedem Ticket. Was ein Skript
# prüft, gehört ins Skript, nicht in diese Datei.
# Ausnahme: Eine Zeile mit dem Kommentar <!-- ballast-ok --> wird nicht geprüft.
# CRITICAL fehlt in der Liste, weil es ein Schweregrad ist. Codeblöcke (``` und ~~~) und
# Inline-Code in Backticks zählen nicht.
# Gründlicher und mit Vorschlägen prüft /doctor prompt-audit in einer Claude-Code-Session.
# Lauf: bash .claude/hooks/tests/test-prompt-ballast.sh
# bash 3.2 kompatibel (macOS).
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

MAX_CONSTRAINTS=5000
BUDGET_FILE="$ROOT/.claude/hooks/tests/constraints-budget.txt"
if [ -f "$BUDGET_FILE" ]; then
  MAX_CONSTRAINTS="$(tr -cd '0-9' < "$BUDGET_FILE")"
  [ -n "$MAX_CONSTRAINTS" ] || { echo "FAIL: $BUDGET_FILE enthält keine Zahl"; exit 1; }
fi
BOOST='IMPORTANT|MUST|ALWAYS|NEVER|NOT|WICHTIG|IMMER|NIE|NIEMALS|NICHT|UNBEDINGT|PFLICHT|MUSS|KEINESFALLS'
RITUAL='doppelt (zu )?(prüf|check|kontroll)|(prüf|kontrollier)[a-zäöü]* [^.]*doppelt([ .,;:!]|$)|zweimal (prüf|check|kontroll)|double[- ]check|extra careful|extra sorgfältig|besonders sorgfältig|äußerst sorgfältig|think step[- ]by[- ]step|schritt für schritt (nach)?denk|denk(e)? (gründlich|genau|sorgfältig) nach|think (hard|carefully)'

pass=0; fail=0
ok()  { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); echo "FAIL: $1"; [ -n "${2:-}" ] && echo "      $2"; }

chars() { LC_ALL=C tr -d '\200-\277' < "$1" | wc -c | tr -d ' '; }

# Dateien, die als Anweisung in Sessions laden. Ausgelassen wie beim CLAUDE.md-Wächter:
# Git-Interna, Abhängigkeiten, Build-Ausgaben, raw/ und Arbeitskopien anderer Sitzungen.
rule_files() {
  find "$1" \( -name .git -o -name node_modules -o -name vendor -o -name dist -o -name raw \
    -o -name worktrees -o -name .vibe -o -name .wt -o -name .venv -o -name venv \
    -o -name build -o -name .build -o -name DerivedData -o -name SourcePackages \) -prune \
    -o -type f \( -name CLAUDE.md -o -name CONSTRAINTS.md \) -print 2>/dev/null
  for d in .claude/skills .claude/agents .claude/commands .claude/rules .agents/skills; do
    [ -d "$1/$d" ] && find "$1/$d" -type f -name '*.md' 2>/dev/null
  done
}

# Zeilen außerhalb von Codeblöcken, mit Nummer, ohne Ausnahme-Zeilen und ohne Inline-Code.
prose_lines() {
  awk '/^[ \t]*(```|~~~)/ { fenced = !fenced; next } !fenced && !/ballast-ok/ { gsub(/`[^`]*`/, ""); print NR": "$0 }' "$1"
}

check_repo() {
  local root="$1" f rel hits n
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    rel="${f#"$root"/}"
    hits="$(prose_lines "$f" | grep -E -w "$BOOST" | head -3)"
    [ -n "$hits" ] && printf '%s\n' "$hits" | while IFS= read -r h; do
      echo "$rel:${h%%:*} hat ein Verstärkerwort in Großbuchstaben. Schreiben Sie den Grund statt der Lautstärke, oder stellen Sie den Effort höher."
    done
    hits="$(prose_lines "$f" | grep -i -E "$RITUAL" | head -3)"
    [ -n "$hits" ] && printf '%s\n' "$hits" | while IFS= read -r h; do
      echo "$rel:${h%%:*} verlangt ein Prüfritual. Opus 5.5 prüft seine Arbeit selbst; nennen Sie stattdessen das Abnahmekriterium."
    done
    if [ "$(basename "$f")" = CONSTRAINTS.md ]; then
      n="$(chars "$f")"
      [ "$n" -gt "$MAX_CONSTRAINTS" ] &&
        echo "$rel ist zu lang: $n Zeichen, erlaubt sind $MAX_CONSTRAINTS. Was ein Skript prüft, steht im Skript; hier bleiben Befehle, Grenzwerte und Ausnahmen."
    fi
  done <<EOF
$(rule_files "$root" | sort -u)
EOF
}

# --- 1. Das echte Projekt ---
real="$(check_repo "$ROOT")"
if [ -z "$real" ]; then
  ok
else
  bad "Anweisungen mit Ballast:"
  printf '%s\n' "$real" | sed 's/^/      - /'
fi

# --- 2. Der Wächter selbst ---
clean_fx() {
  rm -rf "$WORK/fx"; mkdir -p "$WORK/fx/.claude/skills/demo" "$WORK/fx/unter"
  printf '# Regeln\n\nBei CRITICAL wird nicht gemergt. Schlüssel liest du nie.\n' > "$WORK/fx/CLAUDE.md"
  printf '# Latte\n\n- check:task: npm run check:task\n' > "$WORK/fx/CONSTRAINTS.md"
  printf -- '---\nname: demo\n---\nTu das.\n' > "$WORK/fx/.claude/skills/demo/SKILL.md"
  echo "$WORK/fx"
}
expect_hit() {
  local out; out="$(check_repo "$2")"
  case "$out" in *"$3"*) ok ;; *) bad "Wächter schlägt nicht an: $1" "erwartet '$3', bekommen: ${out:-nichts}" ;; esac
}
expect_clean() {
  local out; out="$(check_repo "$2")"
  [ -z "$out" ] && ok || bad "Wächter schlägt zu Unrecht an: $1" "$out"
}

fx="$(clean_fx)"; expect_clean "saubere Grundlage (CRITICAL und kleines nie sind erlaubt)" "$fx"

for w in IMPORTANT MUST ALWAYS NEVER NOT WICHTIG IMMER NIE NIEMALS NICHT UNBEDINGT PFLICHT MUSS KEINESFALLS; do
  fx="$(clean_fx)"; printf '\nDas ist %s so.\n' "$w" >> "$fx/CLAUDE.md"
  expect_hit "Verstärker $w" "$fx" "CLAUDE.md:5 hat ein Verstärkerwort"
done
fx="$(clean_fx)"; printf '\n**MUST** read.\n' >> "$fx/.claude/skills/demo/SKILL.md"
expect_hit "Verstärker im Skill" "$fx" ".claude/skills/demo/SKILL.md:6 hat ein Verstärkerwort"
fx="$(clean_fx)"; printf '\nDas ist IMMER so. <!-- ballast-ok -->\n' >> "$fx/CLAUDE.md"
expect_clean "Ausnahme-Kommentar" "$fx"
fx="$(clean_fx)"; printf '\n```\nMUST stays in code\n```\n' >> "$fx/CLAUDE.md"
expect_clean "Codeblock" "$fx"
fx="$(clean_fx)"; printf '\nMUSTER und IMMERGRÜN sind keine Verstärker.\n' >> "$fx/CLAUDE.md"
expect_clean "Wortteile" "$fx"

for p in "Der Hook prüft auf doppelte IDs." "Prüfe die Liste auf doppelte Einträge." "Siehe den step-by-step guide." "Nutze \`grep -w MUST\` und \`ALWAYS.md\`."; do
  fx="$(clean_fx)"; printf '\n%s\n' "$p" >> "$fx/CLAUDE.md"
  expect_clean "kein Ritual oder Verstärker: $p" "$fx"
done
fx="$(clean_fx)"; printf '\n~~~\nNEVER in code\n~~~\n' >> "$fx/CLAUDE.md"
expect_clean "Codeblock mit Tilden" "$fx"
fx="$(clean_fx)"; mkdir -p "$fx/.agents/skills/x"; printf 'Do NOT stop.\n' > "$fx/.agents/skills/x/SKILL.md"
expect_hit "Verstärker in .agents/skills" "$fx" ".agents/skills/x/SKILL.md:1 hat ein Verstärkerwort"

for p in "Prüfe jedes Ergebnis doppelt." "Bitte zweimal prüfen." "Always double-check the order." "Be extra careful here." "Arbeite besonders sorgfältig." "Think step by step before answering." "Denk gründlich nach, bevor du antwortest."; do
  fx="$(clean_fx)"; printf '\n%s\n' "$p" >> "$fx/CLAUDE.md"
  expect_hit "Prüfritual: $p" "$fx" "verlangt ein Prüfritual"
done

fx="$(clean_fx)"; { printf '# L\n'; head -c $((MAX_CONSTRAINTS - 4)) /dev/zero | tr '\0' 'a'; } > "$fx/CONSTRAINTS.md"
expect_clean "CONSTRAINTS.md genau $MAX_CONSTRAINTS Zeichen" "$fx"
fx="$(clean_fx)"; { printf '# L\n'; head -c $((MAX_CONSTRAINTS - 3)) /dev/zero | tr '\0' 'a'; } > "$fx/CONSTRAINTS.md"
expect_hit "CONSTRAINTS.md zu lang" "$fx" "CONSTRAINTS.md ist zu lang"
fx="$(clean_fx)"; mkdir -p "$fx/.scratch/x"; { printf '# L\n'; head -c $((MAX_CONSTRAINTS + 10)) /dev/zero | tr '\0' 'a'; } > "$fx/.scratch/x/CONSTRAINTS.md"
expect_hit "CONSTRAINTS.md im Unterordner zu lang" "$fx" ".scratch/x/CONSTRAINTS.md ist zu lang"

echo "$pass ok, $fail fehlgeschlagen"
[ "$fail" -eq 0 ]
