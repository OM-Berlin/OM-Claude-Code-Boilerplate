#!/usr/bin/env bash
# Prüft die tatsächlich ausgelieferten Einstiegspunkte beider Vorlagen.
set -eu
root="$(cd "$(dirname "$0")/../../.." && pwd)"
. "$root/.claude/hooks/find-python.sh"
find_python || { echo "Python fehlt, Konfigurationstest übersprungen"; exit 0; }
$PY_CMD -IB - "$root" <<'PY'
import json
import re
import sys
from pathlib import Path

root = Path(sys.argv[1])
for filename in (".claude/settings.json", ".codex/hooks.json", ".agents/hooks.json"):
    data = json.loads((root / filename).read_text(encoding="utf-8"))
    blocks = list(data.values()) if filename.startswith(".agents") else [data["hooks"]]
    events = {}
    for block in blocks:
        if block.get("enabled") is False:
            continue
        for event, groups in block.items():
            if not isinstance(groups, list):
                continue
            for group in groups:
                for hook in group.get("hooks", [group]):
                    for script in re.findall(r"hooks/([\w.-]+\.sh)", hook["command"]):
                        assert (root / ".claude/hooks" / script).is_file(), (filename, script)
                        events.setdefault(event, set()).add(script)
    assert "mail-draft-only.sh" in events.get("PreToolUse", set()), filename
    assert "skills-auffrischen.sh" in events["SessionStart"], filename
    if filename.startswith(".claude"):
        assert "run-gate.sh" in events.get("Stop", set()), filename
        assert "session-flush.sh" in events["SessionEnd"], filename
    else:
        for event in ("PostToolUse", "Stop"):
            assert "lifecycle.sh" in events.get(event, set()), (filename, event)
    print(filename, "geprüft")
PY
