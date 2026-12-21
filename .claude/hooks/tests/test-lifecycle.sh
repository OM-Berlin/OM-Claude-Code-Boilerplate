#!/usr/bin/env bash
# Echte Hook-Befehle in einer isolierten Git-Kopie ausführen.
set -eu
cd "$(dirname "$0")/../../.."
. .claude/hooks/find-python.sh
find_python || { echo "Python fehlt, übersprungen"; exit 0; }
$PY_CMD - <<'PY'
import json, os, re, shutil, subprocess, tempfile
from pathlib import Path

root = Path.cwd()
with tempfile.TemporaryDirectory() as work:
    os.chdir(work)
    subprocess.check_call(["git", "init", "-q"])
    shutil.copytree(root / ".claude/hooks", ".claude/hooks")
    Path(".om").mkdir()
    config = Path(".om/config.json")
    Path("src").mkdir()
    Path("src/app.py").touch()
    subprocess.check_call(["git", "add", "src"])
    for codex in (True, False):
        config.write_text('{"runGate":"an"}')
        data = json.loads((root / (".codex" if codex else ".agents") / "hooks.json").read_text())
        hooks = data["hooks"] if codex else data["lifecycle"]
        def fire(kind="Stop", tool="", session="PRIVATE", **extra):
            event = dict(session_id=session, hook_event_name=kind, tool_name=tool,
                         turn_id="1", tool_input={"command":"*** Update File: src/app.py\n*** Add File: ../PRIVATE.py"})
            if not codex:
                event = dict(conversationId=session, hookEventName=kind, fullyIdle=True,
                             terminationReason="NO_TOOL_CALL", toolCall={"name":tool,"args":{"Path":"src/app.py"}})
            event["cwd"] = os.getcwd()
            event.update(extra)
            cmd, = [h["command"] for g in hooks[kind] if re.fullmatch(g.get("matcher",".*"), tool)
                    for h in g.get("hooks",[g]) if "lifecycle.sh" in h["command"]]
            result = subprocess.check_output(["bash","-c",cmd], cwd="src", input=json.dumps(event).encode())
            return json.loads(result or b"{}").get("decision")
        def edit():
            fire("PostToolUse", "apply_patch" if codex else "edit_file")
        def logs():
            return "".join(p.read_text() for p in Path("brainstorms/tageslog").glob("*.md"))
        block = "block" if codex else "continue"
        previous = logs()
        fire("PostToolUse", "Bash" if codex else "run_command")
        assert fire() != block and logs() == previous
        fire("PostToolUse", "Bash" if codex else "run_command")
        if codex:
            fire("PostToolUse", "apply_patch", tool_input={"command":"*** Delete File: src/app.py"})
        else:
            edit()
        assert fire() == block
        fire(stop_hook_active=True, continuationActive=True)
        assert "1 Shellaufruf" in logs()[len(previous):]
        start = logs()
        edit()
        assert fire(session="other") != block
        assert fire() == block and logs() == start
        assert fire(stop_hook_active=True, continuationActive=True) != block
        entry = logs()[len(start):]
        assert re.search(r"## \d\d:\d\d · Session [a-f0-9-]+ · Stop · Zeilen 1-1", entry)
        assert "src/app.py" in entry and "PRIVATE" not in entry and "Offen" in entry
        edit()
        fire("PostToolUse", "Bash" if codex else "run_command")
        assert fire() != block and "Shell" in logs()
        previous = logs()
        fire("SessionEnd" if codex else "Stop")
        assert logs() == previous
        if codex:
            edit()
            fire("SessionEnd")
            assert "SessionEnd" in logs()
        fire("PostToolUse", "apply_patch" if codex else "write_file",
             tool_input={"command":"*** Update File: README.md"},
             toolCall={"name":"write_file","args":{"Path":"README.md"}})
        assert fire() != block and "1 Dokumentbearbeitung" in logs()
        if not codex:
            edit()
            assert fire(executionNum=1) != block
        previous = logs()
        config.write_text('{"sessionFlush":"aus"}')
        edit()
        assert fire() != block and logs() == previous
    if os.name == "posix":
        target = next(Path("brainstorms/tageslog").glob("*.md"))
        saved = Path("saved.md")
        target.rename(saved)
        target.symlink_to(saved.absolute())
        config.write_text("{}")
        edit()
        fire()
        assert saved.read_text() == previous
PY
