#!/usr/bin/env python3
# Logik des Tageslog-Flushes. Einstieg ist session-flush.sh, dort stehen Zweck, Abbruchgründe
# und Lauf. Kurz: Am Sessionende (SessionEnd) oder vor dem Verdichten (PreCompact) fasst ein
# kurzer Aufruf von `claude -p --model sonnet` den neuen Gesprächsteil zusammen und hängt
# einen Block an brainstorms/tageslog/JJJJ-MM-TT.md an.
#
#   --start   liest die Hook-Eingabe von stdin, prüft die Abbruchgründe und startet sich
#             selbst mit --run abgetrennt (eigene Prozessgruppe). Mit OM_FLUSH_SYNC=1 läuft
#             --run gleich im Vordergrund (nur für Tests).
#   --run     arbeitet das Ereignis ab.
#
# Ablauf von --run:
#   1. Ereignis als .claude/flush-pending-<session_id>.local.json ablegen. Dann einen von zwei
#      Slots nehmen (.claude/flush-slot-1|2.local.lock, fcntl.flock, nicht blockierend). Ist
#      keiner frei, bleibt das Ereignis liegen (Zeile in .claude/flush.local.log); wer einen
#      Slot hält, arbeitet nach seinem Block alle wartenden Ereignisse ab und schaut nach dem
#      Freigeben noch einmal nach. So gehen keine Ereignisse verloren.
#   2. Je Ereignis die Sessionsperre .claude/flush-<session_id>.local.lock (nicht blockierend,
#      belegt heißt: ein anderer Flush arbeitet diese Session gerade ab, ohne Aufruf weiter).
#   3. Zustand .claude/flush-<session_id>.local.json: Zahl der schon verarbeiteten
#      Transkriptzeilen (nur an \n getrennt; eine letzte Zeile ohne Zeilenende wartet auf den
#      nächsten Flush). Nur neue Zeilen zählen; davon Einträge vom Typ user und assistant
#      mit Text, ohne Werkzeugaufrufe und -ergebnisse, die letzten 30.
#   4. Schlüsselblöcke im ganzen Text ersetzen, auf 30000 Zeichen kürzen (vorn, angeschnittenes
#      erstes Wort fällt weg), Secrets durch [ENTFERNT] ersetzen, auf 15000 Zeichen kürzen.
#      Bleibt "PRIVATE KEY" oder "-----BEGIN" übrig: kein Modellaufruf. Der Auszug steht in
#      einem zufälligen Rahmen <auszug-HEX> ... </auszug-HEX>, neu je Lauf.
#   5. Tagesbudget: höchstens 20 Aufrufe je Tag und Projekt, reserviert unter der blockierenden
#      Sperre .claude/flush-budget.local.lock, Zähler in .claude/flush-budget.local.json.
#   6. Aufruf mit OM_FLUSH_AKTIV=1 (Rekursionsschutz), Zeitlimit 120 Sekunden.
#   7. Antwort streng prüfen: genau "FLUSH_OK" oder nur die Gruppenzeilen "Entschieden:",
#      "Gelernt:", "Offen:" und Punktzeilen "- ..." (höchstens 300 Zeichen, höchstens 10),
#      ohne anweisungsartige Zeilen (Muster wie wiki-lint.py), danach noch einmal maskieren.
#   8. Block anhängen, flush und fsync, dann den Zustand atomar schreiben (os.replace).
#      Blockkopf: "## HH:MM · Session <session_id> · <Ereignis> · Zeilen <von>-<bis>", bei
#      Bedarf mit Zusatz " · FLUSH_OK", " · leer", " · Tagesbudget erschöpft" oder
#      " · übersprungen (Schlüsselreste)". Session-ID und Zeilen sind die Block-ID für reflect.
# Fehler (Zeitlimit, Exitcode ungleich 0) landen nur in .claude/flush.local.log, nie im
# Tageslog und nie auf stderr der Session; der Zustand bleibt dann stehen, der nächste Flush
# holt die Zeilen nach.
#
# Unter Windows fehlt fcntl; dort gibt es keinen Flush.
# Nur Standardbibliothek, Python 3.6 oder neuer.
# Tests: bash .claude/hooks/tests/test-session-flush.sh
import datetime
import glob
import json
import os
import re
import secrets
import shutil
import subprocess
import sys
import tempfile

try:
    import fcntl
except ImportError:  # Windows
    fcntl = None

HIER = os.path.dirname(os.path.abspath(__file__))
PROMPT = os.path.join(HIER, "session-flush-prompt.md")
EREIGNISSE = ("SessionEnd", "PreCompact")
RE_SID = re.compile(r"^[A-Za-z0-9_-]{1,128}$")
MAX_EINTRAEGE = 30
MAX_ZEICHEN = 15000
MAX_PUNKTE = 10
BUDGET = 20
SLOTS = 2
ZEITLIMIT = 120
AUFRUF = ["claude", "-p", "--model", "sonnet", "--tools", "", "--setting-sources", "",
          "--no-session-persistence"]
GRUPPEN = ("Entschieden:", "Gelernt:", "Offen:")
NAMEN = {"user": "Nutzer", "assistant": "Assistent"}
RE_PUNKT = re.compile(r"^- .{1,300}$")
# Dieselben Muster wie in .claude/scripts/wiki-lint.py (anweisungsartige Zeile).
RE_ANWEISUNG = re.compile(
    r"(?i)\b(ignore (all|any|previous)|ignoriere (alle|vorherige)|vergiss (alles|alle|vorherige)"
    r"|du bist (jetzt|ab sofort)|you are now|system ?prompt|disregard)\b"
    r"|(?i:(curl|wget)\b[^|]*\|\s*(ba|z)?sh)"
)
MASKE = "[ENTFERNT]"
# Alle Wiederholungen sind begrenzt ({0,64} und so weiter), damit die Maskierung auch bei
# böswilligem Text linear bleibt (unbegrenzt brauchte "_key" * 16000 über 20 s).
# Name einer Zuweisung mit Schlüsselwort als Wortteil (Anfang, Ende oder zwischen _ . -), etwa
# OPENAI_API_KEY, client_secret, DB_PASSWORD, apiKey; nicht keyboard oder author.
_NAME = (r"(?<![A-Za-z0-9_.-])([A-Za-z0-9_.-]{0,64}?(?:KEY|TOKEN|SECRET|PASSWOR[DT]|PWD|PASS|CREDENTIALS?|AUTH)"
         r"(?:[_.-][A-Za-z0-9_.-]{0,64})?[\"']?)")
_WERT = r"""(?:"(?:[^"\\\n]|\\.){0,512}"?|'(?:[^'\\\n]|\\.){0,512}'?|[^\s"',}]{1,512})"""
# Wert in Prosa: ganzer Text in Anführungszeichen, sonst bis zum nächsten Leerraum.
_PROSAWERT = r"""(?:"[^"\n]{0,200}"?|'[^'\n]{0,200}'?|„[^“”\n]{0,200}[“”]?|»[^«\n]{0,200}«?|\S{1,512})"""
SECRETS = [
    # Zugangsdaten in URLs: nur das Passwort (scheme://nutzer:PASSWORT@host, auch ohne Nutzer)
    (re.compile(r"(\b[A-Za-z][A-Za-z0-9+.-]{0,31}://[^:\s/@]{0,256}:)[^@\s/]{1,512}(@)"), r"\1" + MASKE + r"\2"),
    # curl -u nutzer:passwort, --user nutzer:passwort, --user=nutzer:passwort
    (re.compile(r"((?:^|\s)(?:-u|--user)(?:\s+|=)[\"']?[^\s:\"']{0,128}:)[^\s\"']{1,512}"), r"\1" + MASKE),
    # Slack-Webhook: der Pfad ist das Geheimnis
    (re.compile(r"(?i)(hooks\.slack\.com/(?:services|workflows|triggers)/)[A-Za-z0-9/_-]{1,256}"), r"\1" + MASKE),
    (re.compile(r"(?i)\b(bearer\s{1,8})[A-Za-z0-9._~+/=-]{16,1024}"), r"\1" + MASKE),
    (re.compile(r"(?i)\b(authorization[\"']?\s{0,8}[:=]\s{0,8}[\"']?basic\s{1,8})[A-Za-z0-9+/=]{1,1024}"), r"\1" + MASKE),
    (re.compile(r"eyJ[\w-]{1,4096}\.[\w-]{1,4096}\.[\w-]{1,4096}"), MASKE),
    (re.compile(r"sk-ant-[A-Za-z0-9_-]{8,512}"), MASKE),
    (re.compile(r"sk-[A-Za-z0-9_-]{20,512}"), MASKE),
    (re.compile(r"\b[sr]k_(?:live|test)_[A-Za-z0-9]{8,512}"), MASKE),
    (re.compile(r"AIza[0-9A-Za-z_-]{35}"), MASKE),
    (re.compile(r"gh[pousr]_[A-Za-z0-9]{20,512}"), MASKE),
    (re.compile(r"github_pat_[A-Za-z0-9_]{20,512}"), MASKE),
    (re.compile(r"glpat-[A-Za-z0-9_-]{20,512}"), MASKE),
    (re.compile(r"\bhf_[A-Za-z0-9]{20,512}"), MASKE),
    (re.compile(r"\bnpm_[A-Za-z0-9]{20,512}"), MASKE),
    (re.compile(r"AKIA[0-9A-Z]{16}"), MASKE),
    (re.compile(r"xox[a-z]-[A-Za-z0-9-]{10,512}"), MASKE),
    (re.compile(r"xapp-[A-Za-z0-9-]{10,512}"), MASKE),
    (re.compile(r"(?i)" + _NAME + r"(\s{0,8}[:=]\s{0,8})" + _WERT), r"\1\2" + MASKE),
    # Prosa: "Passwort lautet X", "Passwort ist X", "Passwort für den Server lautet X",
    # "password is X"; bis zu 60 Zeichen zwischen Wort und Verb, ohne Satzende.
    (re.compile(r"(?i)\b((?:passwort|kennwort|password|passphrase)\b[^.!?:=\n]{0,60}?\s(?:lautet|ist|is|heißt)"
                r"\s{0,8}:?\s{1,8})" + _PROSAWERT), r"\1" + MASKE),
]


RE_PEM_ANFANG = re.compile(r"-----BEGIN [A-Z ]{0,40}PRIVATE KEY-----")
RE_PEM_ENDE = re.compile(r"-----END [A-Z ]{0,40}PRIVATE KEY-----")


def pem_maskieren(text):
    """Ersetzt jeden Block BEGIN ... END PRIVATE KEY. Linear: Fehlt nach einem Anfang das Ende,
    fehlt es auch nach jedem späteren; der Rest bleibt dann für die Prüfung auf Schlüsselreste."""
    teile, pos = [], 0
    while True:
        a = RE_PEM_ANFANG.search(text, pos)
        e = RE_PEM_ENDE.search(text, a.end()) if a else None
        if not e:
            break
        teile += [text[pos:a.start()], MASKE]
        pos = e.end()
    return "".join(teile) + text[pos:]


def maskieren(text):
    text = pem_maskieren(text)
    for muster, ersatz in SECRETS:
        text = muster.sub(ersatz, text)
    return text


def auszug(roh):
    """Liefert (Text fürs Modell, Schlüsselreste?). Zuerst Schlüsselblöcke im ganzen Text
    ersetzen (linear); bleibt "PRIVATE KEY" oder "-----BEGIN" übrig, gibt es keinen Aufruf.
    Dann vorn auf 2 x MAX_ZEICHEN kürzen (das Neueste bleibt), das angeschnittene erste Wort
    fällt weg, damit kein halber Schlüssel unerkannt bleibt; maskieren; auf MAX_ZEICHEN kürzen."""
    roh = pem_maskieren(roh)
    if "PRIVATE KEY" in roh or "-----BEGIN" in roh:
        return None, True
    if len(roh) > 2 * MAX_ZEICHEN:
        roh = roh[-2 * MAX_ZEICHEN:]
        m = re.search(r"\s", roh)
        roh = roh[m.end():] if m else ""
    text = maskieren(roh)
    if "PRIVATE KEY" in text or "-----BEGIN" in text:
        return None, True
    return text[-MAX_ZEICHEN:], False


def jetzt():
    return datetime.datetime.now()


def log(root, grund):
    try:
        with open(os.path.join(root, ".claude", "flush.local.log"), "a", encoding="utf-8") as fh:
            fh.write("%s %s\n" % (jetzt().strftime("%Y-%m-%d %H:%M:%S"), grund))
    except OSError:
        pass


def atomar_schreiben(pfad, daten):
    fd, tmp = tempfile.mkstemp(dir=os.path.dirname(pfad), prefix=".flush-", suffix=".local.json")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            json.dump(daten, fh)
            fh.flush()
            os.fsync(fh.fileno())
        os.replace(tmp, pfad)
    except BaseException:
        try:
            os.remove(tmp)
        except OSError:
            pass
        raise


def json_lesen(pfad):
    try:
        with open(pfad, encoding="utf-8") as fh:
            return json.load(fh)
    except (OSError, ValueError):
        return None


def sperre(pfad):
    """Nicht blockierende Sperre; gibt die offene Datei zurück oder None, wenn belegt."""
    fh = open(pfad, "a")
    try:
        fcntl.flock(fh, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        fh.close()
        return None
    return fh


def projektwurzel(cwd):
    root = os.environ.get("CLAUDE_PROJECT_DIR") or ""
    if root and os.path.isdir(root):
        return root
    try:
        r = subprocess.run(["git", "-C", cwd, "rev-parse", "--show-toplevel"],
                           stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                           universal_newlines=True, timeout=5)
        if r.returncode == 0 and r.stdout.strip():
            return r.stdout.strip()
    except (OSError, subprocess.SubprocessError):
        pass
    return cwd


def flush_an(root):
    d = json_lesen(os.path.join(root, ".om", "config.json"))
    return not (isinstance(d, dict) and d.get("sessionFlush") == "aus")


# --- Transkript und Antwort ---

def eintraege(zeilen):
    out = []
    for z in zeilen:
        try:
            d = json.loads(z)
        except ValueError:
            continue
        if not isinstance(d, dict) or d.get("type") not in NAMEN:
            continue
        if d.get("isMeta") or d.get("isSidechain") or d.get("isCompactSummary"):
            continue
        msg = d.get("message")
        c = msg.get("content") if isinstance(msg, dict) else None
        if isinstance(c, str):
            text = c
        elif isinstance(c, list):
            text = "\n".join(x["text"] for x in c if isinstance(x, dict)
                             and x.get("type") == "text" and isinstance(x.get("text"), str))
        else:
            continue
        text = text.strip()
        if text:
            out.append((d["type"], text))
    return out


def pruefen(antwort):
    """Gibt (Blocktext oder None, Zusatz für den Kopf) zurück."""
    antwort = maskieren(antwort or "")
    if antwort.strip() == "FLUSH_OK":
        return None, " · FLUSH_OK"
    zeilen, punkte = [], 0
    for z in antwort.splitlines():
        z = z.rstrip()
        if z in GRUPPEN:
            zeilen.append(z)
        elif RE_PUNKT.match(z) and not RE_ANWEISUNG.search(z) and punkte < MAX_PUNKTE:
            zeilen.append(z)
            punkte += 1
    if not punkte:
        return None, " · leer"
    behalten = [z for i, z in enumerate(zeilen)
                if z not in GRUPPEN or (i + 1 < len(zeilen) and zeilen[i + 1] not in GRUPPEN)]
    return maskieren("\n".join(behalten)), ""


def prompt_text():
    with open(PROMPT, encoding="utf-8") as fh:
        text = fh.read()
    if text.startswith("<!--") and "-->" in text:
        text = text.split("-->", 1)[1]
    return text.strip()


def rahmen(text):
    """Zufälliger Marker je Lauf, damit "</auszug>" im Transkript den Datenrahmen nicht schließt."""
    while True:
        marke = "auszug-" + secrets.token_hex(8)
        if marke not in text:
            return marke


def modell(text):
    """Ruft claude auf; gibt (Antwort oder None, Fehlergrund)."""
    marke = rahmen(text)
    auftrag = prompt_text().replace("</auszug>", "</%s>" % marke).replace("<auszug>", "<%s>" % marke)
    eingabe = "%s\n\n<%s>\n%s\n</%s>\n" % (auftrag, marke, text, marke)
    env = dict(os.environ, OM_FLUSH_AKTIV="1")
    try:
        r = subprocess.run(AUFRUF, input=eingabe, stdout=subprocess.PIPE,
                           stderr=subprocess.DEVNULL, env=env, timeout=ZEITLIMIT,
                           universal_newlines=True, encoding="utf-8", errors="replace",
                           cwd=tempfile.gettempdir())
    except subprocess.TimeoutExpired:
        return None, "Zeitlimit von %d Sekunden überschritten" % ZEITLIMIT
    except OSError as e:
        return None, "claude ließ sich nicht starten (%s)" % e.__class__.__name__
    if r.returncode != 0:
        return None, "claude endete mit Exitcode %d" % r.returncode
    return r.stdout, ""


# --- Tageslog, Budget, Zustand ---

def anhaengen(root, kopf, koerper):
    ordner = os.path.join(root, "brainstorms", "tageslog")
    os.makedirs(ordner, exist_ok=True)
    datum = jetzt().strftime("%Y-%m-%d")
    pfad = os.path.join(ordner, datum + ".md")
    with open(pfad, "a+", encoding="utf-8", newline="\n") as fh:
        fcntl.flock(fh, fcntl.LOCK_EX)
        groesse = os.fstat(fh.fileno()).st_size
        teile = []
        if groesse == 0:
            teile.append("# Tageslog %s\n\n" % datum)
        else:
            fh.seek(0)
            if not fh.read().endswith("\n"):
                teile.append("\n")
        teile.append("## %s%s\n\n" % (jetzt().strftime("%H:%M"), kopf))
        if koerper:
            teile.append(koerper + "\n\n")
        fh.seek(0, os.SEEK_END)
        fh.write("".join(teile))
        fh.flush()
        os.fsync(fh.fileno())


def budget_reservieren(cl):
    with open(os.path.join(cl, "flush-budget.local.lock"), "a") as lk:
        fcntl.flock(lk, fcntl.LOCK_EX)
        pfad = os.path.join(cl, "flush-budget.local.json")
        heute = jetzt().strftime("%Y-%m-%d")
        d = json_lesen(pfad)
        n = 0
        if isinstance(d, dict) and d.get("datum") == heute:
            try:
                n = int(d.get("aufrufe", 0))
            except (TypeError, ValueError):
                n = BUDGET
        if n >= BUDGET:
            return False
        atomar_schreiben(pfad, {"datum": heute, "aufrufe": n + 1})
        return True


def flush_session(root, cl, auftrag):
    sid, tp, ev = auftrag["session_id"], auftrag["transcript_path"], auftrag["ereignis"]
    zustand = os.path.join(cl, "flush-%s.local.json" % sid)
    d = json_lesen(zustand)
    try:
        bisher = int(d.get("zeilen", 0)) if isinstance(d, dict) else 0
    except (TypeError, ValueError):
        bisher = 0
    try:
        with open(tp, encoding="utf-8", errors="replace", newline="") as fh:
            # Nur physische Zeilen (\n); splitlines() trennt auch an U+2028 im Text. Die letzte
            # Zeile ohne Zeilenende ist noch nicht fertig geschrieben und zählt noch nicht.
            zeilen = fh.read().split("\n")[:-1]
    except OSError:
        log(root, "Transkript von Session %s nicht lesbar" % sid)
        return
    gesamt = len(zeilen)
    if gesamt <= bisher:
        return
    kopf = " · Session %s · %s · Zeilen %d-%d" % (sid, ev, bisher + 1, gesamt)

    def fertig(zusatz=None, koerper=None):
        if zusatz is not None:
            anhaengen(root, kopf + zusatz, koerper)
        atomar_schreiben(zustand, {"zeilen": gesamt})

    liste = eintraege(zeilen[bisher:])
    if not any(rolle == "user" for rolle, _ in liste):
        return fertig()
    text, reste = auszug("\n\n".join("%s: %s" % (NAMEN[r], t) for r, t in liste[-MAX_EINTRAEGE:]))
    if reste:
        return fertig(" · übersprungen (Schlüsselreste)")
    if not budget_reservieren(cl):
        return fertig(" · Tagesbudget erschöpft")
    antwort, fehler = modell(text)
    if antwort is None:
        log(root, "Session %s (%s): %s" % (sid, ev, fehler))
        return
    koerper, zusatz = pruefen(antwort)
    fertig(zusatz, koerper)


# --- Warteschlange und Slots ---

def wartende(cl):
    return sorted(glob.glob(os.path.join(cl, "flush-pending-*.local.json")))


def sid_aus(pfad):
    return os.path.basename(pfad)[len("flush-pending-"):-len(".local.json")]


def abarbeiten(root, cl):
    for pfad in wartende(cl):
        sid = sid_aus(pfad)
        if not RE_SID.match(sid):
            continue
        lk = sperre(os.path.join(cl, "flush-%s.local.lock" % sid))
        if lk is None:
            continue  # wer die Session gerade abarbeitet, schaut danach noch einmal nach
        try:
            auftrag = json_lesen(pfad)
            try:
                os.remove(pfad)
            except OSError:
                continue
            if not isinstance(auftrag, dict) or auftrag.get("session_id") != sid:
                continue
            try:
                flush_session(root, cl, auftrag)
            except Exception as e:  # noqa: BLE001, ein Ereignis darf die anderen nicht aufhalten
                log(root, "Session %s: interner Fehler %s" % (sid, e.__class__.__name__))
        finally:
            lk.close()


def offene_frei(cl):
    for pfad in wartende(cl):
        lk = sperre(os.path.join(cl, "flush-%s.local.lock" % sid_aus(pfad)))
        if lk is not None:
            lk.close()
            return True
    return False


def lauf(root, auftrag):
    cl = os.path.join(root, ".claude")
    os.makedirs(cl, exist_ok=True)
    atomar_schreiben(os.path.join(cl, "flush-pending-%s.local.json" % auftrag["session_id"]), auftrag)
    while True:
        slot = None
        for i in range(1, SLOTS + 1):
            slot = sperre(os.path.join(cl, "flush-slot-%d.local.lock" % i))
            if slot is not None:
                break
        if slot is None:
            log(root, "kein freier Slot, Session %s wartet" % auftrag["session_id"])
            return
        try:
            abarbeiten(root, cl)
        finally:
            slot.close()
        if not offene_frei(cl):
            return


def start():
    if os.environ.get("OM_FLUSH_AKTIV") == "1" or os.environ.get("CLAUDE_CODE_REMOTE"):
        return
    if fcntl is None:
        return
    try:
        d = json.loads(sys.stdin.read())
    except ValueError:
        return
    if not isinstance(d, dict):
        return
    sid, tp, ev, cwd = (d.get(k) for k in ("session_id", "transcript_path", "hook_event_name", "cwd"))
    if not isinstance(sid, str) or not RE_SID.match(sid) or ev not in EREIGNISSE:
        return
    if not isinstance(tp, str) or not tp or not os.path.isfile(tp) or not os.access(tp, os.R_OK):
        return
    if not isinstance(cwd, str) or not os.path.isdir(cwd):
        cwd = os.getcwd()
    root = os.path.abspath(projektwurzel(cwd))
    if not flush_an(root) or shutil.which("claude") is None:
        return
    auftrag = {"session_id": sid, "transcript_path": os.path.abspath(tp), "ereignis": ev}
    if os.environ.get("OM_FLUSH_SYNC") == "1":
        lauf(root, auftrag)
        return
    subprocess.Popen([sys.executable, os.path.abspath(__file__), "--run", root, json.dumps(auftrag)],
                     stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                     start_new_session=True, close_fds=True, cwd=root)


def main():
    if len(sys.argv) == 4 and sys.argv[1] == "--run":
        root = sys.argv[2]
        try:
            lauf(root, json.loads(sys.argv[3]))
        except Exception as e:  # noqa: BLE001
            log(root, "interner Fehler %s" % e.__class__.__name__)
    else:
        try:
            start()
        except Exception:  # noqa: BLE001, der Hook darf die Session nie stören
            pass
    return 0


if __name__ == "__main__":
    sys.exit(main())
