// Pi-Erweiterung: Vor jedem Aufruf von bash, powershell, read und grep fragt sie
// denselben Hook wie Claude Code (.claude/hooks/block-dangerous-commands.sh), vor write
// und edit den Log-Schutz (.claude/hooks/protect-logs.sh), und sperrt, was er sperrt.
// Beim ersten Auftrag einer neuen Sitzung gibt sie die offenen Übergaben
// (.claude/hooks/list-recent-handoffs.sh mit HANDOFF_AGENT=pi) als Nachricht in den
// Kontext. Eigene Regeln stehen hier keine.
//
// Pi -> Claude Code:
//   bash, powershell { command }            -> Bash { command }
//   read { path }                           -> Read { file_path }
//   grep { path, glob }                     -> Grep { path, glob }
//   write { path, content }                 -> Write { file_path, content }
//   edit  { path, edits: [{ oldText, newText }] } -> MultiEdit { file_path, edits: [{ old_string, new_string }] }
//   Ältere Formen von edit (edits als JSON-Text, ein einzelnes Objekt, oldText und newText
//   oben) werden wie bei Pi selbst in die Liste übernommen.
//
// Pi lädt die Datei nur, wenn Sie dem Ordner vertrauen (Frage beim Start oder /trust).
// Grenzen: Befehle, Pfade und Muster über 32 KB sperrt sie ohne Prüfung. Endet der Hook nicht
// (Zeitlimit 10 Sekunden) oder startet er nicht, sperrt sie ebenfalls.
// Sie braucht keine Pakete, nur Node und bash. Unter Windows sucht sie Git Bash an den
// üblichen Orten (Program Files, Benutzerordner, neben git) und nimmt nie das bash von
// WSL. Fehlt bash oder der Hook, lässt sie alles durch und meldet das einmal auf stderr:
// Sie ist eine Bremse, keine Sicherheitsgrenze. Unter Windows nur mit Attrappen geprüft.
// Tests: bash .claude/hooks/tests/test-harness-hooks.sh
import { spawnSync } from "node:child_process";
import { existsSync } from "node:fs";
import { dirname, join, resolve, win32 } from "node:path";

const HOOK = join(".claude", "hooks", "block-dangerous-commands.sh");
const LOG_HOOK = join(".claude", "hooks", "protect-logs.sh");
const HANDOFF_HOOK = join(".claude", "hooks", "list-recent-handoffs.sh");
const BLOCKED_EXIT = 2;
const MAX_BYTES = 32 * 1024;
const TIMEOUT_MS = 10000;

// Ordner, in denen bash.exe ein Starter für WSL ist (versteht keine Windows-Pfade).
const WSL_DIRS = ["\\windows\\system32", "\\windows\\sysnative", "\\windows\\syswow64", "\\windowsapps"];

type Env = Record<string, string | undefined>;

// Pfad zu einem bash, das die Hook-Skripte ausführen kann, sonst undefined.
// Außerhalb von Windows genügt "bash" aus dem PATH.
export function findBash(
  platform: string = process.platform,
  env: Env = process.env,
  exists: (path: string) => boolean = existsSync,
): string | undefined {
  if (platform !== "win32") return "bash";
  const candidates: string[] = [];
  const bases = [env.ProgramFiles, env["ProgramFiles(x86)"], env.LOCALAPPDATA ? win32.join(env.LOCALAPPDATA, "Programs") : undefined];
  for (const base of bases) if (base) candidates.push(win32.join(base, "Git", "bin", "bash.exe"));
  const dirs = (env.PATH ?? env.Path ?? "").split(";").filter(Boolean);
  for (const dir of dirs) {
    // git.exe liegt in ...\Git\cmd oder ...\Git\bin, bash.exe in ...\Git\bin
    if (exists(win32.join(dir, "git.exe")) || exists(win32.join(dir, "git.cmd"))) {
      candidates.push(win32.join(dir, "bash.exe"), win32.join(dir, "..", "bin", "bash.exe"));
    }
  }
  for (const candidate of candidates) if (exists(candidate)) return candidate;
  for (const dir of dirs) {
    if (WSL_DIRS.some((wsl) => dir.toLowerCase().replace(/[\\/]+$/, "").endsWith(wsl))) continue;
    const candidate = win32.join(dir, "bash.exe");
    if (exists(candidate)) return candidate;
  }
  return undefined;
}

// Sucht bash beim ersten Aufruf und merkt sich das Ergebnis. Fehlt bash, gibt es genau
// eine Meldung; die Aufrufe laufen dann ungeprüft weiter (die Sperre ist nicht aktiv).
export function makeBashResolver(find: () => string | undefined = findBash, log: (msg: string) => void = console.error) {
  let searched = false;
  let found: string | undefined;
  return () => {
    if (!searched) {
      searched = true;
      found = find();
      if (!found) {
        log("schutz-hooks: Git Bash wurde nicht gefunden, die Sperre gefährlicher Befehle ist nicht aktiv. Installieren Sie Git für Windows (es bringt Git Bash mit) und starten Sie Pi neu.");
      }
    }
    return found;
  };
}

const resolveBash = makeBashResolver();

// Pi-Werkzeug -> [Werkzeug bei Claude Code, Feld bei Pi, Feld bei Claude Code]
const TOOLS: Record<string, [string, string, string]> = {
  bash: ["Bash", "command", "command"],
  powershell: ["Bash", "command", "command"],
  read: ["Read", "path", "file_path"],
};

export function claudePayload(toolName: string, input: Record<string, unknown>): string | undefined {
  if (toolName === "grep") {
    // Pfad und Dateimuster (glob) prüft der Hook beide, etwa glob ".env*".
    const toolInput: Record<string, string> = {};
    if (input && typeof input.path === "string") toolInput.path = input.path;
    if (input && typeof input.glob === "string") toolInput.glob = input.glob;
    return Object.keys(toolInput).length ? JSON.stringify({ tool_name: "Grep", tool_input: toolInput }) : undefined;
  }
  const tool = TOOLS[toolName];
  const value = tool && input ? input[tool[1]] : undefined;
  if (typeof value !== "string") return undefined;
  return JSON.stringify({ tool_name: tool[0], tool_input: { [tool[2]]: value } });
}

// Die Änderungen eines edit-Aufrufs als Liste für MultiEdit.
function piEdits(input: Record<string, unknown>): unknown[] {
  let edits: unknown = input.edits;
  if (typeof edits === "string") {
    try {
      edits = JSON.parse(edits);
    } catch {
      edits = [];
    }
  }
  if (edits && typeof edits === "object" && !Array.isArray(edits)) edits = [edits];
  const list: unknown[] = Array.isArray(edits) ? [...edits] : [];
  if (typeof input.oldText === "string" && typeof input.newText === "string") list.push({ oldText: input.oldText, newText: input.newText });
  return list.map((e: any) => (e && typeof e === "object" ? { old_string: e.oldText, new_string: e.newText } : e));
}

// Welcher Hook prüft den Aufruf, und mit welchem JSON (wie bei Claude Code)? Sonst undefined.
export function hookCall(toolName: string, input: Record<string, unknown>, cwd: string): { hook: string; payload: string } | undefined {
  if ((toolName === "write" || toolName === "edit") && input && typeof input.path === "string") {
    const toolInput = toolName === "write"
      ? { file_path: input.path, content: input.content }
      : { file_path: input.path, edits: piEdits(input) };
    const tool_name = toolName === "write" ? "Write" : "MultiEdit";
    return { hook: LOG_HOOK, payload: JSON.stringify({ tool_name, cwd: resolve(cwd), tool_input: toolInput }) };
  }
  const payload = claudePayload(toolName, input);
  return payload ? { hook: HOOK, payload } : undefined;
}

export function findRoot(start: string): string | undefined {
  for (let dir = resolve(start); ; dir = dirname(dir)) {
    if (existsSync(join(dir, HOOK))) return dir;
    if (dirname(dir) === dir) return undefined;
  }
}

// Pfad zum Hook. Git Bash versteht C:/Pfad mit Schrägstrichen sicherer als Rückwärtsstriche.
export function hookPath(root: string, hook: string = HOOK): string {
  return join(root, hook).replace(/\\/g, "/");
}

// Austauschbar nur für die Tests (Windows-Zweig ohne Windows prüfen).
type Deps = { bash?: () => string | undefined; spawn?: typeof spawnSync };

// Gibt den Grund zurück, wenn der Hook sperrt, sonst undefined.
export function check(cwd: string, toolName: string, input: Record<string, unknown>, deps: Deps = {}): string | undefined {
  const call = hookCall(toolName, input, cwd);
  const root = call ? findRoot(cwd) : undefined;
  if (!call || !root) return undefined;
  const name = call.hook.split(/[\\/]/).pop();
  // Sehr lange Befehle bremsen die Prüfung in bash; nach dem Zeitlimit wäre sonst alles offen.
  if (call.hook === HOOK && Buffer.byteLength(call.payload, "utf8") > MAX_BYTES) {
    return `Gesperrt von der Erweiterung schutz-hooks: Der Aufruf ist größer als 32 KB und wird nicht geprüft. Teil den Befehl auf oder leg lange Inhalte in eine Datei.`;
  }
  const bash = (deps.bash ?? resolveBash)();
  if (!bash) return undefined;
  const run = (deps.spawn ?? spawnSync)(bash, [hookPath(root, call.hook)], {
    input: call.payload,
    encoding: "utf8",
    timeout: TIMEOUT_MS,
    // HOOK_AUSGABE=json aus der Shell ließe den Hook mit 0 enden: Pi braucht den Exitcode.
    env: { ...process.env, CLAUDE_PROJECT_DIR: root, HOOK_AUSGABE: "" },
  });
  // Kein Exitcode (Zeitlimit, Signal) oder Startfehler: Der Hook hat nicht geprüft, also sperren.
  if (run.error || run.status === null) {
    const why = run.error ? run.error.message : `Signal ${run.signal ?? "unbekannt"}`;
    return `Gesperrt von der Erweiterung schutz-hooks: Der Hook ${name} lief nicht zu Ende (${why}), deshalb ist der Aufruf gesperrt.`;
  }
  if (run.status !== BLOCKED_EXIT) return undefined;
  return (run.stderr || "").trim() || `Gesperrt vom Hook ${name}`;
}

// Liste der offenen Übergaben (leer: keine oder der Hook fehlt).
export function handoffs(cwd: string, deps: Deps = {}): string {
  const root = findRoot(cwd);
  const bash = root ? (deps.bash ?? resolveBash)() : undefined;
  if (!root || !bash) return "";
  const run = (deps.spawn ?? spawnSync)(bash, [hookPath(root, HANDOFF_HOOK)], {
    input: "",
    encoding: "utf8",
    timeout: 10000,
    env: { ...process.env, CLAUDE_PROJECT_DIR: root, HANDOFF_AGENT: "pi" },
  });
  return run.status === 0 ? (run.stdout || "").trim() : "";
}

export default function (pi: any) {
  // Nur nach einem echten Start oder /new, nicht nach resume, fork oder reload (Kontext ist da).
  let handoffOffen = false;
  pi.on("session_start", async (event: any) => {
    handoffOffen = event?.reason === "startup" || event?.reason === "new";
  });
  pi.on("before_agent_start", async (_event: any, ctx: any) => {
    if (!handoffOffen) return undefined;
    handoffOffen = false;
    const text = handoffs(ctx?.cwd ?? process.cwd());
    if (!text) return undefined;
    return { message: { customType: "om-handoffs", content: text, display: true } };
  });
  pi.on("tool_call", async (event: any, ctx: any) => {
    const reason = check(ctx?.cwd ?? process.cwd(), event.toolName, event.input);
    if (reason) return { block: true, reason };
    return undefined;
  });
}
