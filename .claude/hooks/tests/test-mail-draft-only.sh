#!/usr/bin/env bash
# Nur simulierte Werkzeugdaten. Kein Test führt die darin enthaltenen Befehle aus.
set -eu
cd "$(dirname "$0")/../../.."
. .claude/hooks/find-python.sh
find_python
$PY_CMD -B - <<'PY'
import json
import os
from pathlib import Path
import runpy
import subprocess

guard = runpy.run_path(".claude/hooks/mail-draft-only.py")["blocks"]
deny = [
    ("mcp__gmail__send_message", {}),
    ("mcp__codex_apps__gmail_forward_emails", {}),
    ("mcp__codex_apps__gmail_send_email", {}),
    ("mcp__codex_apps__gmail_send_draft", {}),
    ("mcp__Spark__action", {"action_name": "unsubscribe"}),
    ("mcp__workspace__execute", {"operation": "gmail.users.messages.send"}),
    ("mcp__http__post", {"url": "https://gmail.googleapis.com/gmail/v1/users/me/drafts/send"}),
    ("mcp__codex_apps__gmail__send_draft", {}),
    ("mcp__workspace__gmail_users_messages_send", {}),
    ("mcp__outlook__replyAll", {}),
    ("mcp__Spark__action", {"action_name": "send"}),
    ("mcp__Spark__draft", {"allow_send": True}),
    ("mcp__crm__sendEmail", {}),
    ("gmail.forward", {}),
    ("gmail_schedule_send", {}),
    ("mcp__gmail__create_draft", {"send": True}),
    ("mcp__gmail__action", {"action": "reply"}),
    ("send_command_input", {"Input": "gws gmail +send"}),
    ("exec_command", {"cmd": "env A=b sudo gws gmail users drafts send"}),
    ("PowerShell", {"command": "Send-MailMessage -Subject x"}),
    ("Bash", {"command": ["bash", "-lc", "gws gmail +reply-all"]}),
]
deny.extend(("Bash", {"command": command}) for command in [
    "mail root", "mailx localuser", "git send-email patch", "git-send-email patch",
    "git -C repo send-email patch", "curl -X POST https://api.sendgrid.com/v3/mail/send",
    "curl -X POST https://api.resend.com/emails", "curl -X POST https://api.mailgun.net/v3/example.org/messages",
    "sendmail -h 3 -t", "spark action reply", "gws.exe gmail +send",
    "gws gmail +send", "gws gmail +forward", "gws gmail users messages send --draft",
    "gws gmail +send --subject --draft", "gws gmail +send --draft=false",
    "gws gmail +reply --draft", "gws gmail users drafts send --dry-run",
    "env bash -lc 'gws gmail +reply'", "npx @googleworkspace/cli gmail +send",
    "echo x | sendmail -t", "curl https://gmail.googleapis.com/gmail/v1/users/me/messages/send",
    "curl https://graph.microsoft.com/v1.0/me/sendMail", "spark action send",
    "python -c 'import smtplib; s.send_message(m)'", "ls && msmtp -t",
    "node -e 'gmail.users.messages.send({})'", "sh <<EOF\ngws gmail +send\nEOF",
])
allow = [
    ("mcp__gmail__get_send_as", {}), ("mcp__gmail__list_send_as", {}),
    ("Bash", {"command": "git grep send-email"}), ("Bash", {"command": "mail -H"}),
    ("mcp__gmail__create_draft", {"body": "send_message"}),
    ("mcp__gmail__create_reply_draft", {}),
    ("mcp__gmail__list_messages", {}),
    ("mcp__Slack__send_message", {}),
    ("mcp__google_chat__send_message", {}),
    ("mcp__codex_apps__gmail_list_sending_addresses", {}),
    ("mcp__gmail__get_message", {"body": "gws gmail +send"}),
    ("mcp__Spark__draft", {"allow_send": False}),
    ("Read", {"file_path": "gmail/send"}),
    ("Bash", {"command": "gws gmail users drafts create"}),
    ("Bash", {"command": "git grep 'gws gmail +send'"}),
    ("Bash", {"command": "gws gmail users messages list"}),
    ("Bash", {"command": "echo 'sendmail -t'"}),
]
for expected, cases in ((True, deny), (False, allow)):
    for tool, args in cases:
        assert guard(tool, args) is expected, (tool, args)

for config in (".claude/settings.json", ".codex/hooks.json", ".agents/hooks.json"):
    data = json.loads(Path(config).read_text(encoding="utf-8"))
    ag = config.startswith(".agents")
    groups = data["mail-draft-only" if ag else "hooks"]["PreToolUse"]
    handler, = [h for g in groups if g.get("matcher", ".*") == ".*"
                for h in g["hooks"] if "mail-draft-only.sh" in h["command"]]
    for key in (["command", "commandWindows"] if "codex" in config else ["command"]):
        for tool, args, block in [
            ("mcp__gmail__send_message", {}, True),
            ("mcp__gmail__create_draft", {}, False),
            ("run_command", {"CommandLine": "gws gmail +send"}, True) if ag else
            ("Bash", {"command": "gws gmail +send"}, True),
            ("", {}, True),
        ]:
            event = {"toolCall": {"name": tool, "args": args}} if ag else {
                "tool_name": tool, "tool_input": args}
            out = subprocess.check_output(["bash", "-c", handler[key]],
                input=json.dumps(event).encode() if tool else b"{",
                env=dict(os.environ, CLAUDE_PROJECT_DIR=os.getcwd()))
            result = json.loads(out or b"{}")
            if ag:
                assert result["decision"] == ("deny" if block else "allow"), result
            elif block:
                assert result["hookSpecificOutput"]["permissionDecision"] == "deny", result
            else:
                assert result == {}, result
for ag in (True, False):
    cmd = [".claude/hooks/mail-draft-only.sh"] + (["--antigravity"] if ag else [])
    out = subprocess.check_output(
        ["bash", "-c", 'python3() { return 1; }; python() { return 1; }; py() { return 1; }; source "$0"',
         *cmd], input=b"{}")
    assert b"Python 3" in out and b"deny" in out, out
print(f"Entwurfsschutz geprüft, {len(deny)} Sperren, {len(allow)} erlaubte Fälle und vier Startbefehle.")
PY
