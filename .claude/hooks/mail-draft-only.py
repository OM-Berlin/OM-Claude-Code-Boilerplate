#!/usr/bin/env python3
"""Sperrt erkennbare direkte Mailaktionen vor dem Werkzeugaufruf.

Prüft nur sichtbare Argumente. Browserklicks, externe Skripte und dynamisch
erzeugte Befehle können der Prüfung entgehen. Keine Berechtigungssperre.
"""
import json
import re
import shlex
import sys

REASON = "E-Mails nur als Entwurf speichern. Versand, Antwort und Weiterleitung sind gesperrt."
CONTEXT = re.compile(r"mail|outlook|spark|imap|smtp|ms365|m365|o365|exchange|zoho|sendgrid")
VERB = re.compile(r"(?:^|_)(?:send|reply|forward|schedule|resend|sendmail|replyall)(?:_|$)")


def normalize(value: str) -> str:
    name = re.sub(r"(?<=[a-z0-9])(?=[A-Z])", "_", value)
    return re.sub(r"[^a-z0-9]+", "_", name.lower())


def mcp_sends(tool: str, args: dict) -> bool:
    name = normalize(tool)
    url = args.get("url", args.get("uri", ""))
    if isinstance(url, str) and MAIL_API.search(url):
        return True
    operation = normalize(str(args.get("operation", args.get("method", ""))))
    if CONTEXT.search(operation) and VERB.search(operation):
        return True
    if not CONTEXT.search(name):
        return False
    for key, value in args.items():
        field = normalize(key)
        if field in {"send", "allow_send", "send_now", "send_at", "schedule_send", "send_later"}:
            if value and str(value).strip().lower() not in {"false", "0", "no", "off"}:
                return True
        if field in {"action", "action_name", "operation", "method", "tool", "tool_name"}:
            action = normalize(str(value).strip())
            if "spark" in name and action in {"unschedule", "unsubscribe"}:
                return True
            if VERB.search(action):
                return True
    if re.search(r"_(?:create|update|save)_(?:reply|forward)_draft$", name):
        return False
    if name.endswith(("_get_send_as", "_list_send_as")):
        return False
    return bool(VERB.search(name) or name.endswith(("_sendemail", "_sendmessage")))


# --- Shell: vocabulary -----------------------------------------------------------
MAIL_ROUTE = re.compile(
    r"send-email|sendgrid|mailgun|resend\.com|gws|gmail|smtp|imap|sendmail|msmtp|swaks|spark|zoho|outlook|osascript"
    r"|(?-i:\b(?:mailx?|mutt|neomutt|himalaya|s-nail)\b)",
    re.IGNORECASE,
)
# A mail client stored for later use, any case: M=Mail, M=/usr/bin/MUTT, M+=mailx.
CLIENT_STORED = re.compile(
    r"(?:^|[\s;&|(])[A-Za-z_]\w*\+?=['\"]?(?:[\w./~-]*/)?"
    r"(?:mailx?|mutt|neomutt|himalaya|s-nail|msmtp|sendmail|swaks|ssmtp)\b",
    re.IGNORECASE,
)
RUNNERS = {"bash", "sh", "zsh", "dash", "ksh", "fish", "tcsh", "csh"}
EVALUATORS = {"eval", "source", "."}
WRAPPERS = {"env", "sudo", "nohup", "time", "command", "exec", "builtin", "xargs",
            "nice", "caffeinate", "stdbuf", "doas", "unbuffer", "noglob", "script",
            "watch", "parallel", "npx", "uvx", "bunx", "pipx", "flock"}
WRAPPERS_WITH_ARG = {"timeout", "gtimeout", "repeat"}
# Options of wrappers that take a value (the value is not the program).
WRAPPER_VALUE_OPTS = {"-n", "-I", "-u", "-S", "-L", "-P", "-a", "-d", "-E", "-s", "-k", "-g",
                      "-C", "-D", "-p", "-j", "--signal", "--kill-after", "--user", "--package"}
# Launchers with a sub-command: "uv run X", "pnpm dlx X", "npm exec -- X".
LAUNCHERS = {"uv": {"run", "tool"}, "poetry": {"run"}, "pipenv": {"run"}, "hatch": {"run"},
             "rye": {"run"}, "pnpm": {"dlx", "exec"}, "npm": {"exec"}, "yarn": {"dlx", "exec"},
             "bun": {"x", "run"}, "pdm": {"run"}, "conda": {"run"}, "mise": {"exec", "x"}}
# Shell keywords in front of a command: "do gws ...", "then gws ...", "! gws ...".
KEYWORDS = {"do", "then", "else", "elif", "!", "{", "}", "if", "while", "until"}
MAIL_CLIENTS = {"sendmail", "msmtp", "swaks", "mutt", "neomutt", "s-nail", "ssmtp", "aerc"}
GWS_SEND = re.compile(
    r"^gmail\s+(?:\+(?:send|reply|reply-all|forward)\b|users\s+(?:messages|drafts)\s+send\b)",
    re.IGNORECASE,
)
HELP_FLAGS = {"--help", "-h"}
# Options that take a value: a safe flag right after one of them is that value.
VALUE_OPTS = {
    "--to", "--cc", "--bcc", "--from", "--subject", "--body", "--html-body",
    "--message-id", "--thread-id", "--in-reply-to", "--attach", "-a",
    "--params", "--json", "--format", "--label", "--query", "-q",
    "--account", "--profile", "--config", "--output", "-o", "--api-version", "--page-limit",
}
SPARK_SEND = re.compile(r"\baction\s+(?:send|reply|forward|schedule|unschedule|unsubscribe)\b|--allow-send\b", re.IGNORECASE)
CURL_SMTP = re.compile(r"smtps?://|--mail-rcpt\b|--mail-from\b", re.IGNORECASE)
# REST send endpoints of Gmail and Microsoft Graph.
MAIL_API = re.compile(
    r"googleapis\.com/\S*gmail/\S*(?:messages|drafts)/send\b"
    r"|api(?:\.eu)?\.sendgrid\.com/v3/mail/send\b"
    r"|api\.resend\.com/emails(?:/batch)?(?:[?#\s]|$)"
    r"|api(?:\.eu)?\.mailgun\.net/v3/[^/\s]+/messages(?:\.mime)?\b"
    r"|graph\.microsoft\.com/\S*/(?:sendMail|send|reply|replyAll|forward)\b",
    re.IGNORECASE,
)
# Words that make a runtime-built command look like a send, not just a mail mention.
SEND_HINT = re.compile(
    r"\+(?:send|reply|reply-all|forward)\b|\bsend(?:mail|_mail)?\b|smtps?://|--mail-rcpt"
    r"|\b(?:mailx?|mutt)\s+-s\b|\$[A-Za-z_]\w*\s+-s\b|\bswaks\b|\bmsmtp\b",
    re.IGNORECASE,
)
ZOHO_CALL = re.compile(r"zoho|/books/v3/|/crm/v[\d.]+/|\b(?:crm|books)-(?:post|put)\b", re.IGNORECASE)
ZOHO_SEND_PATH = re.compile(
    r"/email\b|\bsend_mail\b|\bsend=true\b|/sendmail\b|/paymentreminder\b|\bmail\.zoho\.",
    re.IGNORECASE,
)
ZOHO_READ = re.compile(r"\b(?:crm|books)-get\b|-X\s*GET\b|--request\s+GET\b", re.IGNORECASE)
ZOHO_POST = re.compile(r"-X\s*POST\b|--request\s+POST\b|\b(?:crm|books)-(?:post|put)\b", re.IGNORECASE)
BUILT_LAST_PATH_WORD = re.compile(r"/\w*\$\{?\w+\}?\w*(?=[\"'\s?]|$)", re.MULTILINE)
# Programs that only show, search or store text; their arguments are data.
DATA_PROGRAMS = {"echo", "printf", "git", "grep", "rg", "egrep", "fgrep", "cat", "less",
                 "head", "tail", "sed", "wc", "sort", "uniq", "ls", "find", "cd", "mkdir",
                 "cp", "mv", "rm", "touch", "diff", "jq", "test", "[", "true", "false",
                 "read", "export", "local", "tee", "cut", "tr", "basename", "dirname",
                 "realpath", "stat", "file", "open", "pbcopy", "which", "type", "column",
                 "man", "info", "whatis", "apropos", "tldr", "brew", "apt", "apt-get", "port"}
# Two linear searches instead of one [\s\S]* pattern (quadratic on long input).
OSASCRIPT_APP = re.compile(
    r"app(?:lication)?\s*\(?\s*(?:id\s+)?[\"']?(?:/Applications/)?(?:mail|com\.apple\.mail"
    r"|microsoft outlook|outlook|com\.microsoft\.outlook|spark|com\.readdle\.smartemail)\b",
    re.IGNORECASE,
)
OSASCRIPT_VERB = re.compile(r"\b(?:send|reply|forward)\b", re.IGNORECASE)
# "do shell script" and Terminal's "do script" both run shell code.
OSASCRIPT_SHELL = re.compile(
    r"(?:do\s+(?:shell\s+)?script|write\s+text)\s+\"((?:[^\"\\]|\\.)*)\"", re.IGNORECASE)
APPLESCRIPT_STRING = re.compile(r"\"(?:[^\"\\]|\\.)*\"")
SCRIPT_LIB = re.compile(
    r"smtplib|nodemailer|googleapiclient|gmail|mail\.send|graph\.microsoft|net/smtp|Net::SMTP"
    r"|Email::Sender|PHPMailer",
    re.IGNORECASE,
)
SCRIPT_SEND_CALL = re.compile(
    r"\.(?:sendmail|send_message|sendMail|deliver)\s*\(|\bsend_message\b|\bmail\s*\(",
    re.IGNORECASE,
)
# Gmail API client call: users().messages().send(...) needs no library name next to it.
GMAIL_API_CALL = re.compile(r"\b(?:messages|drafts)(?:\(\))?\s*\.\s*send\s*\(")
GMAIL_CLIENT = re.compile(r"googleapiclient|gmail|users\(\)\s*\.\s*(?:messages|drafts)\(\)", re.IGNORECASE)
PLAIN_SEND_CALL = re.compile(r"\.send\s*\(")


def script_sends(code: str) -> bool:
    if GMAIL_API_CALL.search(code) or MAIL_API.search(code):
        return True  # Gmail client call, or an HTTP call to a mail send endpoint.
    if SCRIPT_LIB.search(code) and SCRIPT_SEND_CALL.search(code):
        return True
    # msgs = svc.users().messages(); msgs.send(...)
    return bool(GMAIL_CLIENT.search(code) and PLAIN_SEND_CALL.search(code))
SCRIPT_LANGS = ("python", "node", "ruby", "perl", "php", "deno", "bun")
SCRIPT_SHELL = re.compile(r"os\.system|subprocess|popen|child_process|execSync|spawnSync|\bexec\(")
HEREDOC = re.compile(r"<<(-?)\s*(['\"]?)([A-Za-z_][\w.-]*)\2")
ASSIGNMENT = re.compile(r"^[A-Za-z_]\w*(?:\[[^\]]*\])?\+?=")
EXPANSION = re.compile(r"[$`]|\{")
SUB = "§SUB§"
MAX_DEPTH = 4
MAX_CHARS = 200_000

# Shell glue that only the shell turns into a word (v2): $'\x67ws', ${x:-s}, $''.
GLUE = re.compile(r"\$''|\$\"\"|\$\{[^}]*\}|\$\w+")
BRACE_ONE = re.compile(r"\{(\w)\.\.\1\}")
ANSI_C = re.compile(r"\$'((?:[^'\\]|\\.)*)'", re.DOTALL)
ANSI_C_NUMBER = re.compile(
    r"\\(?:x\{([0-9a-fA-F]{1,8})\}|x([0-9a-fA-F]{1,2})|u([0-9a-fA-F]{1,4})"
    r"|U([0-9a-fA-F]{1,8})|([0-7]{1,3}))"
)
PARAM_WORD = re.compile(r"\$\{[\w@*]*(?:\[[^\]}]{0,40}\])?:?[-=+]([^}$]{0,200})\}")


def _ansi_c_text(match) -> str:
    def char(number) -> str:
        hex_digits = number.group(1) or number.group(2) or number.group(3) or number.group(4)
        code = int(hex_digits, 16) if hex_digits else int(number.group(5), 8)
        return chr(code) if 0 < code < 0x110000 else ""

    return ANSI_C_NUMBER.sub(char, match.group(1))


def glue_spells_route(text: str) -> bool:
    """True when shell glue spells a mail route word that the plain text hides."""
    plain = text.replace('"', "").replace("'", "").replace("\\", "")
    if MAIL_ROUTE.search(plain):
        return False  # The word is visible as it is: nothing hidden by glue.
    decoded = ANSI_C.sub(_ansi_c_text, text)
    resolved = decoded
    for _ in range(4):
        resolved = PARAM_WORD.sub(r"\1", resolved)
    for candidate in (decoded, resolved):
        candidate = BRACE_ONE.sub(r"\1", GLUE.sub("", candidate))
        candidate = candidate.replace('"', "").replace("'", "").replace("\\", "")
        if MAIL_ROUTE.search(candidate):
            return True
    return False


# --- Shell: parsing ----------------------------------------------------------------
def dequote(text: str) -> str:
    """What the shell sees after quote removal (+se""nd -> +send, 'gm'ail -> gmail)."""
    text = BRACE_ONE.sub(r"\1", text)
    return text.replace('"', "").replace("'", "").replace("\\", "")


def split_heredocs(cmd: str):
    """(text without heredoc bodies, [(line that opened it, body)])."""
    lines = cmd.split("\n")
    kept, bodies = [], []
    i = 0
    while i < len(lines):
        line = lines[i]
        kept.append(line)
        i += 1
        for match in HEREDOC.finditer(line):
            strip_tabs, delim = match.group(1) == "-", match.group(3)
            body = []
            while i < len(lines):
                candidate = lines[i].lstrip("\t") if strip_tabs else lines[i]
                i += 1
                if candidate == delim:
                    break
                body.append(lines[i - 1])
            bodies.append((line, "\n".join(body)))
    return "\n".join(kept), bodies


def split_commands(text: str):
    """Split shell text into commands at unquoted ; & | ( ) and newlines.

    Command substitutions ($(..), `..`, <(..)) are code even inside double quotes:
    their content is returned separately and replaced by a placeholder word.
    Single-quoted text stays inside its command as data; comments are dropped.
    """
    commands, subs, current = [], [], []
    quote = None
    i, n = 0, len(text)
    while i < n:
        ch = text[i]
        if quote == "'":
            current.append(ch)
            if ch == "'":
                quote = None
        elif ch == "\\" and i + 1 < n:
            current.append(text[i:i + 2])
            i += 1
        elif ch == "`" or text.startswith(("$(", "<(", ">("), i):
            start = i + (1 if ch == "`" else 2)
            if ch == "`":
                end = text.find("`", start)
                end = n if end < 0 else end
            else:
                depth, end = 1, start
                while end < n and depth:
                    if text[end] == "(":
                        depth += 1
                    elif text[end] == ")":
                        depth -= 1
                    end += 1
                end = end - 1 if depth == 0 else n
            subs.append(text[start:end])
            current.append(SUB)
            i = end
        elif quote == '"':
            current.append(ch)
            if ch == '"':
                quote = None
        elif ch in "'\"":
            quote = ch
            current.append(ch)
        elif ch == "#" and (not current or current[-1][-1:].isspace()):
            nl = text.find("\n", i)
            i = n if nl < 0 else nl
            continue
        elif ch in ";&|()\n":
            commands.append("".join(current))
            current = []
        else:
            current.append(ch)
        i += 1
    commands.append("".join(current))
    return [c.strip() for c in commands if c.strip()], subs


def shell_words(command: str):
    """Shell words of one command; falls back to whitespace split on bad quoting."""
    try:
        return shlex.split(command, posix=True)
    except ValueError:
        return dequote(command).split()


def raw_tokens(command: str):
    """Shell words with their quotes kept: 'gm'ail and X='a b' stay one word each."""
    tokens, current, quote = [], [], None
    i = 0
    while i < len(command):
        ch = command[i]
        if quote:
            current.append(ch)
            if ch == "\\" and quote == '"' and i + 1 < len(command):
                current.append(command[i + 1])
                i += 1
            elif ch == quote:
                quote = None
        elif ch == "\\" and i + 1 < len(command):
            current.append(command[i:i + 2])
            i += 1
        elif ch in "'\"":
            quote = ch
            current.append(ch)
        elif ch.isspace():
            if current:
                tokens.append("".join(current))
                current = []
        else:
            current.append(ch)
        i += 1
    if current:
        tokens.append("".join(current))
    return tokens


def program_and_args(command: str):
    """(raw program word, args as shell words) after assignments and wrappers."""
    raw = raw_tokens(command)
    words = [dequote(token) for token in raw]
    # Drop redirections that precede the program (>/dev/null eval ...).
    while raw and re.match(r"^\d*[<>]", raw[0]):
        raw, words = raw[1:], words[1:]
    while raw and ASSIGNMENT.match(raw[0]):
        raw, words = raw[1:], words[1:]
    while raw:
        base = dequote(raw[0]).rsplit("/", 1)[-1]
        if raw[0] in KEYWORDS:
            raw, words = raw[1:], words[1:]
            while raw and ASSIGNMENT.match(raw[0]):
                raw, words = raw[1:], words[1:]
        elif base in WRAPPERS:
            raw, words = raw[1:], words[1:]
            while raw and (raw[0].startswith("-") or ASSIGNMENT.match(raw[0])):
                skip_value = raw[0] in WRAPPER_VALUE_OPTS
                raw, words = raw[1:], words[1:]
                if skip_value and raw:
                    raw, words = raw[1:], words[1:]
        elif base in LAUNCHERS and len(words) > 1 and words[1] in LAUNCHERS[base]:
            raw, words = raw[2:], words[2:]
            while raw and (raw[0].startswith("-") or ASSIGNMENT.match(raw[0])):
                skip_value = raw[0] in WRAPPER_VALUE_OPTS or raw[0] in {"--with", "--from", "--python"}
                raw, words = raw[1:], words[1:]
                if skip_value and raw:
                    raw, words = raw[1:], words[1:]
        elif base in WRAPPERS_WITH_ARG:
            raw, words = raw[1:], words[1:]
            while raw and raw[0].startswith("-"):
                skip_value = raw[0] in WRAPPER_VALUE_OPTS
                raw, words = raw[1:], words[1:]
                if skip_value and raw:
                    raw, words = raw[1:], words[1:]
            raw, words = raw[1:], words[1:]
        else:
            break
    if not raw:
        return "", []
    return raw[0], words[1:]


def program_name(raw: str) -> str:
    """Basename of the program; a runtime-built word with a literal tail keeps the tail."""
    plain = dequote(raw)
    if plain.lower().startswith("@googleworkspace/"):
        return "gws"  # npx @googleworkspace/cli is the gws CLI.
    if plain.startswith("@"):
        plain = plain.split("/", 1)[-1]  # other scoped npm package: @scope/name
    tail = plain.rsplit("/", 1)[-1]
    if "@" in tail and not tail.startswith("@"):
        tail = tail.split("@", 1)[0]  # gws@latest, cli@1.2.3
    if tail not in DATA_PROGRAMS and re.search(r"[?*\[]", tail):
        return ""  # /bin/ba?h: the shell picks the program by glob.
    if "/" in plain and not EXPANSION.search(tail) and SUB not in tail:
        return tail.lower()
    if EXPANSION.search(raw) or SUB in raw:
        return ""
    return tail.lower()


REDIRECT = re.compile(r"^\d*(?:>>?|<<?|&>|>&|<>)$")


def flags_of(args):
    """Safe flags given as real flags: not an option's value, not a redirect target."""
    found, prev = set(), ""
    for word in args:
        if word == "--":
            break
        name, _, value = word.partition("=")
        if value.lower() in {"false", "0", "no", "off"}:
            prev = word
            continue
        if name in HELP_FLAGS and prev not in VALUE_OPTS and not REDIRECT.match(prev):
            found.add(name)
        prev = word
    return found


HTTP_WRITE = re.compile(
    r"-X\s*(?:POST|PUT|PATCH)\b|--request\s+(?:POST|PUT|PATCH)\b|(?:^|\s)(?:-d|-F|--data\S*|--form\S*|--json|-T|--upload-file)(?:\s|=|$)",
    re.IGNORECASE,
)


def zoho_read(command: str) -> bool:
    """A Zoho call that only reads: books-get/crm-get, -X GET, or curl/wget without a body."""
    if ZOHO_READ.search(command):
        return True
    name = program_name(program_and_args(command)[0])
    return name in {"curl", "wget", "http", "https", "xh"} and not HTTP_WRITE.search(command)


def names_mail(command: str) -> bool:
    """A mail route word in this one command, visible or spelled by shell glue."""
    return bool(MAIL_ROUTE.search(dequote(command)) or CLIENT_STORED.search(command)
                or glue_spells_route(command))


class Scan:
    def __init__(self, root: str):
        text, _ = split_heredocs(root.replace("\\\n", ""))
        commands, subs = split_commands(text)  # comments are dropped here
        code = "\n".join(commands + subs)
        self.route_text = dequote(code)
        self.mail_named = bool(
            MAIL_ROUTE.search(self.route_text) or CLIENT_STORED.search(code) or glue_spells_route(code)
        )
        # A runtime-built program counts as a send only next to a send verb, not next
        # to any mail word (cd ./gmail && $PYTHON -m pytest is fine).
        # Send verbs count only in commands that run something: "git log --grep send" is data.
        # Substitutions always count: their output becomes code ($(echo gws gmail +send) ...).
        active = dequote("\n".join(
            [c for c in commands if program_name(program_and_args(c)[0]) not in DATA_PROGRAMS] + subs))
        self.send_suspect = bool(
            CLIENT_STORED.search(code) or glue_spells_route(code)
            or (self.mail_named and SEND_HINT.search(active))
        )
        # A mail route hidden from plain view (M=mutt, $'\x67'mail) or inside a substitution.
        self.hidden_route = bool(CLIENT_STORED.search(code) or glue_spells_route(code))
        self.subs_named = any(names_mail(sub) for sub in subs)
        self.zoho = bool(ZOHO_CALL.search(self.route_text))

    def shell_sends(self, cmd: str, depth: int = 0) -> bool:
        if depth > MAX_DEPTH:
            return self.mail_named
        text, bodies = split_heredocs(cmd.replace("\\\n", ""))
        seen = {}
        for line, body in bodies:
            # Many heredocs on one line share its parse (12,000 <<E must stay fast).
            if line not in seen:
                seen[line] = split_commands(line)[0]
            if self.heredoc_sends(seen[line], body, depth):
                return True
        commands, subs = split_commands(text)
        if any(self.shell_sends(sub, depth + 1) for sub in subs):
            return True
        if self.zoho_split(commands, text):
            return True
        return any(self.command_sends(c, depth) for c in commands)

    def heredoc_sends(self, commands, body: str, depth: int) -> bool:
        if not body.strip():
            return False
        for command in commands:
            raw, _ = program_and_args(command)
            name = program_name(raw)
            if raw and not name:
                return self.send_suspect  # Runtime-built program fed by a heredoc.
            if name in RUNNERS | EVALUATORS | {"ssh"} and self.shell_sends(body, depth + 1):
                return True
            if name.startswith(SCRIPT_LANGS) and (script_sends(body) or (
                    SCRIPT_SHELL.search(body) and SEND_HINT.search(body) and MAIL_ROUTE.search(body))):
                return True
            if name == "osascript" and self.osascript_sends(body, depth):
                return True
            if name in MAIL_CLIENTS | {"mail", "mailx"}:
                return True
        return False

    def osascript_sends(self, script: str, depth: int) -> bool:
        # The verb must be code, not text in a string ("Send Later" is a mailbox name).
        if OSASCRIPT_APP.search(script) and OSASCRIPT_VERB.search(APPLESCRIPT_STRING.sub('""', script)):
            return True
        return any(self.shell_sends(m.group(1).replace('\\"', '"'), depth + 1)
                   for m in OSASCRIPT_SHELL.finditer(script))

    def zoho_split(self, commands, text: str) -> bool:
        """Zoho call whose send path sits in a variable set elsewhere in the command."""
        if not self.zoho:
            return False
        if all(zoho_read(c) for c in commands if ZOHO_CALL.search(c)):
            return False  # Only reads (books-get, -X GET): no send.
        calls = [c for c in commands if program_name(program_and_args(c)[0]) not in DATA_PROGRAMS
                 and (ZOHO_CALL.search(c) or ZOHO_POST.search(c))]
        if not calls:
            return False
        code = "\n".join(c for c in commands
                         if program_name(program_and_args(c)[0]) not in DATA_PROGRAMS)
        if ZOHO_SEND_PATH.search(dequote(code)):
            return True
        return any(ZOHO_POST.search(c) and BUILT_LAST_PATH_WORD.search(c) for c in calls)

    def command_sends(self, command: str, depth: int) -> bool:
        if self.basic_sends(command, depth):
            return True
        # Behind a wrapper (time -p, caffeinate -t 600, flock /tmp/l, script -q f ...) option
        # values are hard to tell from the program. Try each later plain word as the start.
        tokens = raw_tokens(command)
        while tokens and (ASSIGNMENT.match(tokens[0]) or re.match(r"^\d*[<>]", tokens[0])):
            tokens = tokens[1:]
        if not tokens or depth > MAX_DEPTH:
            return False
        first = dequote(tokens[0]).rsplit("/", 1)[-1]
        # Behind any program with a mail word in this same command (arch -arm64 sendmail,
        # chronic gws ..., tmux new -d gws ...), not only behind known wrappers.
        plain_words = " ".join(t for t in tokens if t[:1] not in "'\"$")
        if first not in WRAPPERS | WRAPPERS_WITH_ARG | set(LAUNCHERS) and not (
                first not in DATA_PROGRAMS and MAIL_ROUTE.search(plain_words)):
            return False
        if first == "env":  # env -S 'a b c' / --split-string='...'
            for i, token in enumerate(tokens[:-1]):
                if token in {"-S", "--split-string"} and self.shell_sends(dequote(tokens[i + 1]), depth + 1):
                    return True
            for token in tokens:
                if token.startswith("--split-string=") and self.shell_sends(
                        dequote(token.split("=", 1)[1]), depth + 1):
                    return True
        tried = 0
        for i in range(1, len(tokens)):
            if tokens[i].startswith("-") or ASSIGNMENT.match(tokens[i]):
                continue
            if not program_name(tokens[i]):
                continue  # Runtime-built words are judged by the runtime rule, not here.
            tried += 1
            if tried > 6:
                break
            if self.basic_sends(" ".join(tokens[i:]), depth + 1):
                return True
        return False

    def basic_sends(self, command: str, depth: int) -> bool:
        raw, args = program_and_args(command)
        if not raw:
            return False
        name = program_name(raw)
        rest = " ".join(args)
        if not name:
            # Program built at runtime: suspect next to a send verb anywhere, or next to a
            # mail word in this same command ($G gmail +list). A mail word in another
            # command (cd ./gmail && $PYTHON ...) does not count.
            # A send verb elsewhere (pytest -k 'send') does not count: only a mail word in this
            # command, a hidden route, or a substitution that builds the program from one.
            return bool(names_mail(command) or self.hidden_route or (SUB in raw and self.subs_named))
        if name in {"find", "fd"} and any(w in {"-exec", "-execdir", "-ok", "-x", "--exec"} for w in args):
            start = next(i for i, w in enumerate(args) if w in {"-exec", "-execdir", "-ok", "-x", "--exec"})
            inner = []
            for word in args[start + 1:]:
                if word in {";", "\\;", "+"}:
                    break
                inner.append(word)
            return self.words_send(inner, depth)
        if name in {"git-send-email", "git-send-email.exe"}:
            return True
        if name in {"git", "git.exe"}:
            skip = False
            for arg in args:
                if skip:
                    skip = False
                elif arg in {"-C", "-c", "--git-dir", "--work-tree", "--namespace", "--config-env"}:
                    skip = True
                elif not arg.startswith("-"):
                    return arg == "send-email"
        if name in DATA_PROGRAMS:
            return False
        if name in {"tmux", "screen"}:
            # new-session '...', send-keys '...' Enter: quoted arguments are shell code.
            return any(self.shell_sends(dequote(t), depth + 1) for t in raw_tokens(command)[1:]
                       if t[:1] in "'\"" and " " in t)
        if MAIL_API.search(rest):
            return True  # Any tool posting to a mail send endpoint (az rest, http, xh ...).
        if name in {"nc", "ncat", "netcat", "telnet", "socat"} and re.search(
                r"(?:^|[\s:])(?:25|465|587)\b|smtp", rest, re.IGNORECASE):
            return True
        if name.startswith("php") and re.search(r"\bmail\s*\(", rest):
            return True
        if name.startswith("python") and re.search(r"(?:^|\s)-m\s*smtplib\b", rest):
            return True  # python -m smtplib is a small SMTP client.
        if name == "mgc" and re.search(r"\bsend-?mail\b|\bsend\b", rest, re.IGNORECASE):
            return True  # Microsoft Graph CLI
        if name == "openssl" and args and args[0] == "s_client":
            return bool(re.search(r"smtp|:(?:25|465|587)\b|-starttls\s+smtp", rest, re.IGNORECASE))
        if name in RUNNERS:
            for i, word in enumerate(args):
                if word.startswith("-") and not word.startswith("--") and "c" in word[1:]:
                    return i + 1 < len(args) and self.shell_sends(args[i + 1], depth + 1)
            raw = raw_tokens(command)
            for i, token in enumerate(raw[:-1]):
                if token == "<<<" and self.shell_sends(dequote(raw[i + 1]), depth + 1):
                    return True  # bash <<< 'code'
            operands = [w for w in args if not w.startswith("-") and not REDIRECT.match(w)
                        and not re.match(r"^\d*[<>]", w)]
            if self.send_suspect and not operands:
                return True  # ... | bash: code comes from a pipe we cannot read.
            return False  # A script file: accepted gap.
        if name in EVALUATORS:
            return self.shell_sends(" ".join(args), depth + 1)
        if name == "ssh":
            remote, skip = [], False
            for word in args:
                if skip:
                    skip = False
                elif word.startswith("-"):
                    skip = word in {"-i", "-o", "-l", "-p", "-F", "-J", "-b", "-c", "-D", "-E",
                                    "-e", "-L", "-R", "-S", "-W", "-w", "-m", "-O", "-Q", "-B", "-I"}
                else:
                    remote.append(word)
            return self.shell_sends(" ".join(remote[1:]), depth + 1)
        if name == "find":
            pass  # handled below via -exec
        if name in {"docker", "podman", "kubectl", "nerdctl"} and args and args[0] == "exec":
            inner = args[args.index("--") + 1:] if "--" in args else None
            if inner is None:
                rest_args, skip = args[1:], False
                inner = []
                for i, word in enumerate(rest_args):
                    if skip:
                        skip = False
                    elif word.startswith("-"):
                        skip = word in {"-e", "-u", "-w", "--env", "--user", "--workdir", "-c", "-n"}
                    else:
                        inner = rest_args[i + 1:]  # first operand is the container
                        break
            return self.words_send(inner, depth)
        if name in {"send-mailmessage", "send-mgusermail", "send-mgusermessage"}:
            return True
        if name in {"gws", "gws.exe"}:
            return self.gws_sends(command, args)
        if name == "spark":
            return bool(SPARK_SEND.search(rest))
        if name in MAIL_CLIENTS:
            return args != ["--help"]
        if name in {"mail", "mailx"}:
            return args not in (["-H"], ["-e"], ["--help"], ["--version"])
        if name == "himalaya":
            return bool(re.search(r"\b(send|reply|forward|write)\b", rest))
        if name in {"curl", "wget", "http", "https", "xh"} and (CURL_SMTP.search(rest) or MAIL_API.search(rest)):
            return True
        if name == "osascript":
            return self.osascript_sends(" ".join(
                t[1:-1] if len(t) > 1 and t[0] == t[-1] and t[0] in "'\"" else t
                for t in raw_tokens(command)[1:]), depth)
        if name.startswith(SCRIPT_LANGS):
            if script_sends(rest):
                return True
            # Inline code that starts a program and itself names a mail route plus a send verb.
            return bool(SCRIPT_SHELL.search(rest) and MAIL_ROUTE.search(rest) and SEND_HINT.search(rest))
        if zoho_read(command):
            return False  # A Zoho read is no send, even on an /email path.
        return bool(ZOHO_CALL.search(rest) and ZOHO_SEND_PATH.search(rest))

    def words_send(self, words, depth: int) -> bool:
        """Judge an argument list that is itself a command (find -exec, docker exec)."""
        if not words:
            return False
        return self.command_sends(" ".join(shlex.quote(w) for w in words), depth + 1)

    def gws_sends(self, command: str, args) -> bool:
        gws_value_opts = {"--format", "--params", "--json", "--config", "--account", "--profile",
                          "--api-version", "--page-limit", "-o", "--output", "--upload"}
        positional, skip = [], False
        for word in args:
            if skip:
                skip = False
            elif word.startswith("-"):
                skip = word in gws_value_opts
            else:
                positional.append(word)
        if not positional:
            return False
        flag_args = args
        args = positional
        service = args[0]
        if EXPANSION.search(service) or SUB in service:
            return True  # gws $X ... : service built at runtime.
        if service.lower() != "gmail":
            return False
        verb = args[1] if len(args) > 1 else ""
        if EXPANSION.search(verb) or SUB in verb:
            return True  # gws gmail +$VERB
        joined = " ".join(args).replace(".", " ")
        if not GWS_SEND.search(joined):
            return False
        flags = flags_of(flag_args)
        return not (flags & HELP_FLAGS)


def bash_sends(command: str) -> bool:
    if len(command) > MAX_CHARS:
        return bool(MAIL_ROUTE.search(command))
    return Scan(command).shell_sends(command)


COMMANDS = {
    "bash": "command", "powershell": "command", "shell": "command",
    "exec_command": "cmd", "run_command": "CommandLine",
    "send_command_input": "Input", "manage_task": "Input", "write_stdin": "chars",
}


def blocks(tool: str, args: dict) -> bool:
    if not isinstance(tool, str) or not tool.strip():
        return True
    field = COMMANDS.get(tool.lower())
    if not field:
        return mcp_sends(tool, args) if isinstance(args, dict) else bool(CONTEXT.search(tool.lower()))
    if not isinstance(args, dict):
        return True
    if field == "Input" and field not in args:
        return False  # Statusabfrage ohne Eingabe.
    command = args.get(field)
    if isinstance(command, list):
        command = " ".join(shlex.quote(word) for word in command)
    return not isinstance(command, str) or bash_sends(command)


def main() -> None:
    ag = "--antigravity" in sys.argv
    try:
        data = json.load(sys.stdin)
        if ag:
            call = data["toolCall"]
            denied = blocks(call["name"], call.get("args", {}))
        else:
            denied = blocks(data["tool_name"], data.get("tool_input", {}))
        reason = REASON
    except Exception:
        denied = True
        reason = "Der Entwurfsschutz konnte die Eingabe nicht prüfen."
    if ag:
        print(json.dumps({"decision": "deny", "reason": reason} if denied else {"decision": "allow"}))
    elif denied:
        print(json.dumps({"hookSpecificOutput": {
            "hookEventName": "PreToolUse",
            "permissionDecision": "deny",
            "permissionDecisionReason": reason,
        }}))


if __name__ == "__main__":
    main()
