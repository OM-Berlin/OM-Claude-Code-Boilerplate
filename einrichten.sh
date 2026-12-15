#!/usr/bin/env bash
# =========================================================================
# einrichten.sh: macht aus dem Startpaket Ihr eigenes Projekt. Einmal ausführen:
#
#   bash einrichten.sh
#
# Was passiert, alles nur in diesem Ordner:
#   1. .env.local wird aus .env.example angelegt (echte Schlüssel nur dorthin)
#   2. die Hook-Skripte werden ausführbar gemacht (auf der Platte und in Git)
#   3. Git beginnt eine eigene Geschichte für dieses Projekt (erster Commit)
#   4. es wird geprüft, dass .env.local nie hochgeladen wird
#   5. die Hooks werden mit ihren Tests geprüft (wenn Python 3 da ist)
#   6. die Basis-Skills werden geprüft (Claude Code, Codex, Antigravity, Pi, OpenCode; Profil
#      kunde). Fehlen die Skills von Matt Pocock im gemeinsamen Ordner ~/.agents/skills, den
#      Codex, Antigravity, Pi und OpenCode lesen, fragt das Skript, ob es sie dort installieren
#      soll (Antwort aus dem Terminal; ohne Terminal oder bei "n" nennt es nur den Befehl)
#   Danach prüft das Skript noch, ob Ihr Claude Code neu genug für die Skills von
#   Matt Pocock ist (ab 2.1.324), und warnt sonst; abgebrochen wird deshalb nicht.
#
# Globale Einstellungen auf Ihrem Rechner fasst das Skript nicht an, außer Sie antworten bei
# Schritt 6 mit "j": Dann legt es die Skills in Ihrem Benutzerordner unter ~/.agents/skills ab.
# Tests: bash .claude/hooks/tests/test-einrichten.sh
# Läuft gefahrlos mehrfach: Vorhandenes wird nicht überschrieben.
# =========================================================================
set -uo pipefail
cd "$(dirname "$0")" || exit 1

echo "Projekt einrichten in: $(pwd)"

# 1. .env.local
if [ -f .env.local ]; then
  echo "  [1/6] .env.local ist schon da und bleibt unverändert."
else
  cp .env.example .env.local
  echo "  [1/6] .env.local angelegt. Echte Schlüssel tragen Sie nur dort ein."
fi

# 2. Hooks ausführbar
chmod +x .claude/hooks/*.sh .claude/hooks/tests/*.sh 2>/dev/null
echo "  [2/6] Hook-Skripte sind ausführbar."

# 3. Eigene Git-Geschichte
if ! command -v git >/dev/null 2>&1; then
  echo "  [3/6] Git fehlt. Bitte Git installieren und das Skript noch einmal starten."
  exit 1
fi
first_commit() {
  git add -A
  # Git für Windows kennt keine Ausführrechte (core.filemode=false) und würde die Skripte
  # ohne sie aufnehmen. Hier bekommen sie sie ausdrücklich, auf jedem Rechner gleich.
  git add --chmod=+x -- '*.sh' 2>/dev/null
  if git commit -q -m "chore: Projekt aus dem Startpaket angelegt" 2>/dev/null; then
    echo "  [3/6] $1, erster Commit gemacht."
  else
    echo "  [3/6] $1. Den ersten Commit hat Git abgelehnt, meist weil Git Ihren Namen"
    echo "        noch nicht kennt. Nicht schlimm: Bitten Sie später Claude, Git für Sie"
    echo "        einzurichten und den ersten Commit zu machen."
  fi
}
# Eigene Arbeit heißt: Commits, die auf keinem Remote liegen, oder ungesicherte Änderungen.
eigene_arbeit() {
  [ -n "$(git rev-list HEAD --not --remotes 2>/dev/null)" ] && return 0
  [ -n "$(git status --porcelain 2>/dev/null)" ] && return 0
  return 1
}
vorlage="$(git remote get-url origin 2>/dev/null || true)"
if [ -d .git ] && printf '%s' "$vorlage" | grep -q 'OM-Claude-Code-Boilerplate'; then
  if eigene_arbeit; then
    echo "  [3/6] Dieser Ordner hängt noch an der Vorlage, enthält aber schon Ihre eigenen"
    echo "        Änderungen. Deshalb wird nichts gelöscht. Wenn Sie die Geschichte der Vorlage"
    echo "        loswerden wollen: Sichern Sie Ihre Dateien, entpacken Sie das ZIP neu in einen"
    echo "        leeren Ordner und kopieren Sie Ihre Dateien hinein. Oder bitten Sie Claude,"
    echo "        den Verweis auf die Vorlage zu entfernen."
  else
    rm -rf .git
    git init -q
    first_commit "Geschichte der Vorlage entfernt, eigene begonnen"
  fi
elif [ -d .git ]; then
  echo "  [3/6] Git-Geschichte ist schon Ihre eigene und bleibt."
else
  git init -q
  first_commit "Git angelegt"
fi

# 4. Schlüssel werden nie hochgeladen
if git check-ignore -q .env.local; then
  echo "  [4/6] Geprüft: Git ignoriert .env.local."
else
  echo "  [4/6] ACHTUNG: Git würde .env.local hochladen. Bitte .gitignore prüfen, bevor Sie etwas hochladen."
  exit 1
fi

# 5. Hooks prüfen
if [ -n "${EINRICHTEN_SKIP_HOOKTESTS:-}" ]; then
  echo "  [5/6] Hook-Tests übersprungen (nur für die Tests dieses Skripts)."
elif . .claude/hooks/find-python.sh 2>/dev/null && find_python; then
  if bash .claude/hooks/tests/run-all.sh >/dev/null 2>&1; then
    echo "  [5/6] Alle Hook-Tests grün."
  else
    echo "  [5/6] Mindestens ein Hook-Test ist rot. Details: bash .claude/hooks/tests/run-all.sh"
  fi
else
  echo "  [5/6] Hook-Tests übersprungen, weil Python 3 fehlt (gesucht: python3, python, py -3). Die Handoff-Hooks bleiben dann still."
fi

# 6. Skills prüfen (alle fünf Programme). Der Aufruf liest nur; installiert wird nur nach "j".
skills_befehl="bash .claude/scripts/om-skills.sh install --profil kunde --programm agenten"
if [ ! -f .claude/scripts/om-skills.sh ]; then
  echo "  [6/6] Skill-Prüfung übersprungen, weil .claude/scripts/om-skills.sh fehlt."
else
  skills_out="$(bash .claude/scripts/om-skills.sh check --profil kunde 2>&1 </dev/null)"
  skills_rc=$?
  if [ "$skills_rc" -eq 0 ]; then
    echo "  [6/6] Alle Basis-Skills sind da (Profil kunde)."
  else
    echo "  [6/6] Nicht alle Basis-Skills sind da:"
    printf '%s\n' "$skills_out" | sed 's/^/        /'
    # Anbieten nur, wenn Matts Skills im gemeinsamen Ordner fehlen (nicht bei fehlenden Projektkopien).
    if printf '%s\n' "$skills_out" | grep '^Agenten  ' | grep -v 'Projektkopie' | grep -q '  fehlt$'; then
      # Antwort aus dem Terminal. EINRICHTEN_TTY ersetzt es nur für die Tests dieses Skripts.
      tty_quelle="${EINRICHTEN_TTY:-/dev/tty}"
      if ! { : <"$tty_quelle"; } 2>/dev/null; then
        echo "        Kein Terminal für eine Rückfrage. Zum Installieren: $skills_befehl"
      else
        printf '%s' "        Die Skills von Matt Pocock für Codex, Antigravity, Pi und OpenCode installieren? Das legt sie in Ihrem Benutzerordner unter ~/.agents/skills ab. [j/N] "
        antwort=""
        { read -r antwort; } 2>/dev/null <"$tty_quelle"
        echo
        case "$antwort" in
          j|J|ja|Ja|JA)
            bash .claude/scripts/om-skills.sh install --profil kunde --programm agenten 2>&1 </dev/null | sed 's/^/        /'
            echo "        Nachprüfung:"
            bash .claude/scripts/om-skills.sh check --profil kunde --programm agenten 2>&1 </dev/null | sed 's/^/        /' ;;
          *) echo "        Nicht installiert. Später nachholen: $skills_befehl" ;;
        esac
      fi
    else
      echo "        Prüfen jederzeit: bash .claude/scripts/om-skills.sh check --profil kunde"
    fi
  fi
fi

# Hinweis: Der feste Stand der Skills von Matt Pocock (.claude/settings.json, Feld ref)
# braucht Claude Code ab 2.1.324. Bei einer älteren Version fehlt der Skill grilling.
# Die Desktop-App hat keinen Befehl claude und aktualisiert sich selbst: dann kein Hinweis.
MIN_CLAUDE="2.1.324"
version_zahl() { # "2.1.324" -> 2001324, damit sich Versionen vergleichen lassen
  local a b c
  IFS=. read -r a b c <<<"$1"
  echo $((10#${a:-0} * 1000000 + 10#${b:-0} * 1000 + 10#${c:-0}))
}
if command -v claude >/dev/null 2>&1; then
  claude_version="$(claude --version 2>/dev/null | head -n 1 | grep -Eo '[0-9]+\.[0-9]+\.[0-9]+' | head -n 1)"
  echo
  if [ -z "$claude_version" ]; then
    echo "HINWEIS: Die Version von Claude Code ließ sich nicht lesen. Die Skills von Matt Pocock"
    echo "(zum Beispiel grilling) brauchen Version $MIN_CLAUDE oder neuer. Geben Sie 'claude update'"
    echo "ein und starten Sie Claude Code danach neu."
  elif [ "$(version_zahl "$claude_version")" -lt "$(version_zahl "$MIN_CLAUDE")" ]; then
    echo "HINWEIS: Ihr Claude Code hat die Version $claude_version. Die Skills von Matt Pocock"
    echo "(zum Beispiel grilling) brauchen $MIN_CLAUDE oder neuer, sonst wird der Skill grilling nicht"
    echo "angeboten. Geben Sie 'claude update' ein und starten Sie Claude Code danach neu."
  fi
fi

echo
echo "Fertig. Starten Sie jetzt 'claude' (oder 'codex') in diesem Ordner."
echo "Ob die Hooks laufen, zeigt jederzeit: bash selbsttest.sh"
