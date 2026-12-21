// OpenCode-Plugin: Vor jedem Aufruf von bash, read, grep, glob und list fragt es denselben
// Hook wie Claude Code (.claude/hooks/block-dangerous-commands.sh), vor write, edit,
// multiedit und apply_patch den Log-Schutz (.claude/hooks/protect-logs.sh). Sperrt der Hook
// (Exitcode 2), wirft das Plugin einen Fehler mit seiner Meldung; OpenCode bricht den Aufruf
// ab und zeigt dem Modell den Grund. Eigene Regeln stehen hier keine.
//
// Offene Übergaben: Die Liste aus .claude/hooks/list-recent-handoffs.sh (HANDOFF_AGENT=opencode)
// wird einmal je Start gelesen und über "experimental.chat.system.transform" an den
// System-Prompt jeder Sitzung gehängt. OpenCode kennt kein eigenes Startereignis für Plugins;
// der Hook ist als experimentell markiert und kann sich mit einer neuen Version ändern.
//
// OpenCode -> Claude Code:
// Grenzen: Befehle, Pfade und Muster über 32 KB sperrt es ohne Prüfung. Nur Exitcode 0 des
// Hooks gibt frei, 2 sperrt mit seiner Meldung, jeder andere Ausgang (anderer Exitcode,
// Zeitlimit 10 Sekunden, Signal, Startfehler, fehlende Hook-Datei) sperrt mit "konnte nicht prüfen".
//
//   bash { command }               -> Bash { command }
//   read { filePath }              -> Read { file_path }
//   grep { path, include }         -> Grep { path, glob }
//   glob, list { path }            -> Grep { path }
//   write { filePath, content }    -> Write { file_path, content }
//   edit { filePath, oldString, newString, replaceAll } -> Edit { ..., replace_all }
//   multiedit { filePath, edits }  -> MultiEdit { file_path, edits }
//   apply_patch, patch { patchText } -> apply_patch { command } (Patch-Format wie bei Codex)
//
// OpenCode lädt jede .js- oder .ts-Datei in .opencode/plugins/ von selbst. Das Plugin braucht
// keine Pakete, nur Node-Standard und bash. Unter Windows sucht es Git Bash an den üblichen
// Orten und nimmt nie das bash von WSL (unter Windows ungeprüft). Fehlt bash oder das ganze
// Hook-Verzeichnis, lässt es alles durch: Es ist eine Bremse, keine Sicherheitsgrenze.
// Geprüft mit OpenCode 1.19.6. Tests: bash .claude/hooks/tests/test-harness-hooks.sh
import { spawnSync } from "node:child_process";
import { existsSync } from "node:fs";
import { dirname, join, resolve, win32 } from "node:path";

const HOOK = join(".claude", "hooks", "block-dangerous-commands.sh");
const LOG_HOOK = join(".claude", "hooks", "protect-logs.sh");
const HANDOFF_HOOK = join(".claude", "hooks", "list-recent-handoffs.sh");
const BLOCKED_EXIT = 2;
const MAX_BYTES = 32 * 1024;
const TIMEOUT_MS = 10000;
const WSL_DIRS = [
  "\\windows\\system32",
  "\\windows\\sysnative",
  "\\windows\\syswow64",
  "\\windowsapps",
];

// Pfad zu einem bash, das die Hook-Skripte ausführen kann, sonst undefined.
function findBash(platform = process.platform, env = process.env, exists = existsSync) {
  if (platform !== "win32") return "bash";
  const candidates = [];
  const bases = [
    env.ProgramFiles,
    env["ProgramFiles(x86)"],
    env.LOCALAPPDATA ? win32.join(env.LOCALAPPDATA, "Programs") : undefined,
  ];
  for (const base of bases) if (base) candidates.push(win32.join(base, "Git", "bin", "bash.exe"));
  const dirs = (env.PATH ?? env.Path ?? "").split(";").filter(Boolean);
  for (const dir of dirs) {
    if (exists(win32.join(dir, "git.exe")) || exists(win32.join(dir, "git.cmd"))) {
      candidates.push(win32.join(dir, "bash.exe"), win32.join(dir, "..", "bin", "bash.exe"));
    }
  }
  for (const candidate of candidates) if (exists(candidate)) return candidate;
  for (const dir of dirs) {
    if (
      WSL_DIRS.some((wsl) =>
        dir
          .toLowerCase()
          .replace(/[\\/]+$/, "")
          .endsWith(wsl),
      )
    )
      continue;
    const candidate = win32.join(dir, "bash.exe");
    if (exists(candidate)) return candidate;
  }
  return undefined;
}

const text = (v) => typeof v === "string";

// Welcher Hook prüft den Aufruf, und mit welchem JSON (wie bei Claude Code)? Sonst undefined.
function hookCall(tool, args, cwd) {
  const a = args && typeof args === "object" ? args : {};
  const gefahr = (tool_name, tool_input) => ({ hook: HOOK, payload: { tool_name, tool_input } });
  const log = (tool_name, tool_input) => ({
    hook: LOG_HOOK,
    payload: { tool_name, cwd, tool_input },
  });
  switch (tool) {
    case "bash":
      return text(a.command) ? gefahr("Bash", { command: a.command }) : undefined;
    case "read":
      return text(a.filePath) ? gefahr("Read", { file_path: a.filePath }) : undefined;
    case "grep":
      return gefahr("Grep", {
        ...(text(a.path) && { path: a.path }),
        ...(text(a.include) && { glob: a.include }),
      });
    case "glob":
    case "list":
      return text(a.path) ? gefahr("Grep", { path: a.path }) : undefined;
    case "write":
      return log("Write", { file_path: a.filePath, content: a.content });
    case "edit":
      return log("Edit", {
        file_path: a.filePath,
        old_string: a.oldString,
        new_string: a.newString,
        replace_all: a.replaceAll === true,
      });
    case "multiedit": {
      const edits = Array.isArray(a.edits) ? a.edits : [];
      return log("MultiEdit", {
        file_path: a.filePath,
        edits: edits.map((e) => ({
          old_string: e?.oldString,
          new_string: e?.newString,
          replace_all: e?.replaceAll === true,
        })),
      });
    }
    case "apply_patch":
    case "patch":
      return log("apply_patch", { command: a.patchText });
    default:
      return undefined;
  }
}

function findRoot(start) {
  for (let dir = resolve(start); ; dir = dirname(dir)) {
    if (existsSync(join(dir, HOOK))) return dir;
    if (dirname(dir) === dir) return undefined;
  }
}

// Startet einen Hook mit bash; Git Bash versteht C:/Pfad sicherer als Rückwärtsstriche.
function runHook(root, hook, input, env) {
  const bash = findBash();
  if (!bash) return undefined;
  return spawnSync(bash, [join(root, hook).replace(/\\/g, "/")], {
    input,
    encoding: "utf8",
    timeout: TIMEOUT_MS,
    // HOOK_AUSGABE=json aus der Shell ließe den Hook mit 0 enden: hier zählt der Exitcode.
    env: { ...process.env, CLAUDE_PROJECT_DIR: root, HOOK_AUSGABE: "", ...env },
  });
}

// Gibt den Grund zurück, wenn der Hook sperrt, sonst undefined.
function check(cwd, tool, args) {
  const call = hookCall(tool, args, resolve(cwd));
  const root = call ? findRoot(cwd) : undefined;
  if (!call || !root) return undefined;
  const name = call.hook.split(/[\\/]/).pop();
  const payload = JSON.stringify(call.payload);
  // Sehr lange Befehle bremsen die Prüfung in bash; nach dem Zeitlimit wäre sonst alles offen.
  if (call.hook === HOOK && Buffer.byteLength(payload, "utf8") > MAX_BYTES) {
    return "Gesperrt vom Plugin schutz-hooks: Der Aufruf ist größer als 32 KB und wird nicht geprüft. Teil den Befehl auf oder leg lange Inhalte in eine Datei.";
  }
  const run = runHook(root, call.hook, payload, {});
  if (!run) return undefined;
  // Kein Exitcode (Zeitlimit, Signal) oder Startfehler: Der Hook hat nicht geprüft, also sperren.
  if (run.error || run.status === null) {
    const why = run.error ? run.error.message : `Signal ${run.signal ?? "unbekannt"}`;
    return `Gesperrt vom Plugin schutz-hooks: Der Hook ${name} lief nicht zu Ende (${why}), deshalb ist der Aufruf gesperrt.`;
  }
  if (run.status === 0) return undefined;
  if (run.status === BLOCKED_EXIT) return (run.stderr || "").trim() || `Gesperrt vom Hook ${name}`;
  // Jeder andere Exitcode (1, 127 für eine fehlende Hook-Datei, ...): nicht geprüft, also sperren.
  return `Gesperrt vom Plugin schutz-hooks: Der Hook ${name} konnte den Aufruf nicht prüfen (Exitcode ${run.status}), deshalb ist der Aufruf gesperrt.`;
}

// Liste der offenen Übergaben (leer: keine oder der Hook fehlt).
function handoffs(cwd) {
  const root = findRoot(cwd);
  const run = root ? runHook(root, HANDOFF_HOOK, "", { HANDOFF_AGENT: "opencode" }) : undefined;
  return run && run.status === 0 ? (run.stdout || "").trim() : "";
}

async function server({ directory, worktree } = {}) {
  const start = directory || worktree || process.cwd();
  let liste;
  return {
    "tool.execute.before": async (input, output) => {
      const reason = check(start, input?.tool, output?.args);
      if (reason) throw new Error(reason);
    },
    "experimental.chat.system.transform": async (input, output) => {
      // Nur Sitzungen, nicht Hilfsaufrufe wie die Titelvergabe (ohne sessionID).
      if (!input?.sessionID || !Array.isArray(output?.system)) return;
      if (liste === undefined) liste = handoffs(start);
      if (liste) output.system.push(liste);
    },
  };
}

// Für die Tests, OpenCode ruft nur server() auf.
server.intern = { findBash, hookCall };

export default { id: "om-schutz-hooks", server };
