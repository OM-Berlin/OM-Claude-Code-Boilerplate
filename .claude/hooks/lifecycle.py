"""Codex und Antigravity: Werkzeugereignisse zählen, Code prüfen, Tageslog ergänzen.

Zeilen im Blockkopf zählen Werkzeugereignisse im Block. Die zufällige Block-ID
ersetzt die private Sitzungskennung. Transkripte werden nie geöffnet.
"""
import hashlib
import json
import os
import re
import stat
import subprocess
import sys
import uuid
from datetime import datetime
from pathlib import Path

CODE = set("py js mjs cjs ts tsx jsx sh bash zsh rb go rs php java kt swift c cc cpp h cs lua sql ps1".split())
DOC = {"md", "mdx", "txt", "json", "css", "html", "yaml", "yml"}
PATCH = re.compile(r"^\*\*\* (?:Update File|Add File|Delete File|Move to): (.+)$", re.M)
LIMIT = 5
REASON = ("Run-Gate: Nach der Codeänderung fehlt ein Shellaufruf. "
          "Führe den Code oder einen passenden Test aus und zeige die Ausgabe. "
          "Falls das hier unmöglich ist, erkläre den Grund.")


def regular(path):
    if path.is_symlink() or path.resolve() != path.absolute():
        raise ValueError
    if path.exists():
        info = path.stat()
        if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1:
            raise ValueError
    return path


def lock(file):
    if os.name == "nt":
        import msvcrt
        file.seek(0)
        msvcrt.locking(file.fileno(), msvcrt.LK_LOCK, 1)
    else:
        import fcntl
        fcntl.flock(file, fcntl.LOCK_EX)


def safe_path(name):
    # Nur kurze, bereits versionierte Quellpfade. Keine privaten Ablagen,
    # Markdown-Syntax, Schlüssel, langen Kennungen oder ungeprüften Dateinamen.
    return (re.fullmatch(r"(?:(?:src|lib|app|tests?|scripts|components|pages|utils|api|server|client)/)*"
                         r"[a-zA-Z][a-zA-Z0-9._-]{0,39}\.[a-z]+", name)
            and name.split(".")[-1] in CODE
            and not re.search(r"secret|private|passw|token|key|auth|credential|[0-9]{5}|[a-z0-9]{22}", name, re.I)
            and len(name) <= 90)


def tracked(paths, cwd):
    candidates = []
    for path in paths:
        try:
            name = (Path(cwd) / path).resolve().relative_to(Path.cwd()).as_posix()
        except (ValueError, OSError, RuntimeError):
            continue
        if safe_path(name):
            candidates.append(name)
        if len(candidates) == LIMIT:
            break
    if not candidates:
        return []
    try:
        result = subprocess.check_output(["git", "ls-files", "--", *candidates],
                                         stderr=subprocess.DEVNULL, timeout=1)
        return sorted(set(candidates).intersection(result.decode().splitlines()))
    except (OSError, ValueError, subprocess.SubprocessError):
        return []


def record(state, event, codex, flush):
    call = event.get("toolCall", {})
    tool = event.get("tool_name") if codex else call.get("name")
    if tool in ("Bash", "run_command"):
        state["shell"] += 1
        state["pending"] = False
        return
    if codex:
        paths = PATCH.findall(event["tool_input"]["command"])
    else:
        args = call["args"]
        paths = [args.get("Path") or args.get("TargetFile")]
    code = [p for p in paths if isinstance(p, str) and Path(p.strip()).suffix[1:].lower() in CODE]
    if any(isinstance(p, str) and Path(p.strip()).suffix[1:].lower() in DOC for p in paths):
        state["docs"] += 1
    if not code:
        return
    state["pending"] = True
    state["edits"] += 1
    if flush:
        names = tracked(code, event.get("cwd") or ".")
        state["files"] = sorted(set(state["files"] + names))[:LIMIT]


def append(state, agent, kind):
    now = datetime.now()
    day = now.date().isoformat()
    dest = regular(Path("brainstorms/tageslog", day + ".md"))
    dest.parent.mkdir(parents=True, exist_ok=True)
    total = state["edits"] + state["shell"] + state["docs"]
    def count(key, noun):
        n = state[key]
        return f"{n} {noun}" + ("" if n == 1 else "en" if noun.endswith("ung") else "e")

    lines = [f"## {now:%H:%M} · Session {uuid.uuid4()} · {kind} · Zeilen 1-{total}", "",
             "Gelernt:", f"- {agent} verzeichnete {count('edits', 'Codebearbeitung')}, "
             f"{count('docs', 'Dokumentbearbeitung')} und "
             f"{count('shell', 'Shellaufruf')}."]
    files = [p for p in state["files"] if safe_path(p)][:LIMIT]
    if files:
        lines.append("- Bearbeitete Projektdateien (Auswahl) " + ", ".join(files))
    if state["pending"]:
        lines.extend(["Offen:", "- Nach der letzten Codeänderung fehlt ein Shellaufruf."])
    elif state["edits"] and state["shell"]:
        lines.append("- Nach der letzten Codeänderung lief ein Shellbefehl. Das Testergebnis ist unbekannt.")
    with dest.open("a+b") as file:
        lock(file)
        prefix = "\n" if os.fstat(file.fileno()).st_size else f"# Tageslog {day}\n\n"
        file.write((prefix + "\n".join(lines) + "\n\n").encode())
        file.flush()


def handle(event, codex, kind, path, config):
    flush = config.get("sessionFlush") != "aus"
    gate = config.get("runGate") == "an"
    state = {"docs": 0, "shell": 0, "edits": 0, "pending": False, "files": []}
    if path.exists():
        state = json.loads(path.read_text(encoding="utf-8"))
        if any(type(state[k]) is not int or state[k] < 0 for k in ("docs", "edits", "shell")):
            raise ValueError
    turn = hashlib.sha256(str(event.get("turn_id", "")).encode()).hexdigest()
    if kind == "PostToolUse":
        if event.get("error") or not (gate or flush):
            return
        if codex and state.get("turn") != turn:
            if path.exists() and flush and (state["edits"] or state["docs"]):
                append(state, "Codex", "PostToolUse")
            if path.exists():
                path.unlink()
            state = {"docs": 0, "shell": 0, "edits": 0, "pending": False, "files": [], "turn": turn}
        record(state, event, codex, flush)
        if state["edits"] or state["docs"] or state["shell"]:
            path.write_text(json.dumps(state), encoding="utf-8")
        return
    if not state["edits"] and not state["docs"]:
        path.unlink(missing_ok=True)
        return
    normal = state.get("turn") == turn if codex else event.get("terminationReason") in ("NO_TOOL_CALL", "TERMINAL_STEP_TYPE")
    active = event.get("stop_hook_active") if codex else event.get("continuationActive") or event.get("executionNum")
    if kind == "Stop" and gate and state["pending"] and normal and not active and not state.get("blocked"):
        state["blocked"] = True
        path.write_text(json.dumps(state), encoding="utf-8")
        return {"decision": "block" if codex else "continue", "reason": REASON}
    if flush:
        append(state, "Codex" if codex else "Antigravity", kind)
    path.unlink()


def main():
    event = json.load(sys.stdin)
    codex = sys.argv[1] == "codex"
    kind = event.get("hook_event_name" if codex else "hookEventName")
    sid = event.get("session_id" if codex else "conversationId")
    if not isinstance(sid, str) or not sid or kind not in ("PostToolUse", "Stop", "SessionEnd"):
        return
    key = hashlib.sha256((sys.argv[1] + sid).encode()).hexdigest()
    config_path = Path(".om/config.json")
    config = json.loads(config_path.read_text(encoding="utf-8")) if config_path.exists() else {}
    with regular(Path(".claude/lifecycle.local.lock")).open("a+b") as file:
        lock(file)
        reply = handle(event, codex, kind, regular(Path(f".claude/lifecycle-{key}.local.json")), config)
    if reply or not codex:
        print(json.dumps(reply or ({"decision": "stop"} if kind == "Stop" else {})))


if __name__ == "__main__":
    os.umask(0o077)
    try:
        main()
    except (OSError, ValueError, KeyError, TypeError, AttributeError, RuntimeError):
        print("Tageslog und Run-Gate konnten das Ereignis nicht verarbeiten.", file=sys.stderr)
