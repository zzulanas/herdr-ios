#!/usr/bin/env python3
"""herdr-notify: push notifications for Herdr for iOS, sent from your box.

Follows `hc events` and sends an Apple push to every registered phone when an
agent starts needing you (blocked), finishes a turn, or publishes a review card
(Tools/herdr-review). It talks to Apple directly over HTTP/2 (curl); nothing goes
through a third-party relay.

Files (all under ~/.config/herdr-ios):
  apns.json      {"key_id", "team_id", "bundle_id", "key_path"}  (the app writes it)
  AuthKey.p8     your APNs auth key (chmod 600)
  devices/*.json {"token", "env": "sandbox"|"production", "name"}  (one per phone)
  notify.json    optional: {"on": ["blocked", "done"], "subagents": false, "reviews": true, "detail": true}
                 "reviews": false sends nothing about review cards
                 "detail": false keeps what the agent's screen and title say, and what a
                 card says, off the lock screen
  notify-state.json  what you were already told, kept across restarts (this script writes it)

Usage: herdr-notify.py            run (systemd user service herdr-notify)
       herdr-notify.py --test     send a test notification to every phone
       herdr-notify.py --version  print the version

The main thread follows events and only updates memory and the state file, so it
never falls behind. The Sender's two threads read screens and talk to Apple: one for
agents on other machines, which can be slow to answer, one for everything else. Cards
reads the list of review cards.
"""
import base64, collections, contextlib, errno, glob, hashlib, json, os, re, stat, subprocess, sys, threading, time, unicodedata

VERSION = "2.1.0"

HOME = os.path.expanduser("~")
DIR = os.path.join(HOME, ".config", "herdr-ios")
STATE = os.path.join(DIR, "notify-state.json")
HC = next((p for p in [os.path.join(HOME, ".local/bin/hc"), "/usr/local/bin/hc", "/usr/bin/hc"] if os.path.exists(p)), "hc")
BUSY = {"working", "blocked"}
WAITING = {"blocked", "error"}
RESTART = 5                   # seconds before following `hc events` again
RETRIES = (3, 15, 60, 240)    # seconds before each new try of a failed push
QUEUE = 200                   # agents with a push waiting; past it the oldest is dropped
DELAYED = 5                   # seconds in the queue after which "finished" is checked again
PATIENCE = 10                 # seconds a "finished" waits for the list of review cards to be read
STALE = 10 * 60               # a turn that ended longer ago than this, unseen, is old news


def log(*a):
    try:
        print(time.strftime("%H:%M:%S"), *a, flush=True)
    except (OSError, ValueError):
        pass  # a full disk or a closed log must not stop the pushes


def load(path, default):
    try:
        with open(path, encoding="utf-8") as f:
            return json.load(f)
    except Exception:
        return default


def save(path, value):
    """Replaces `path` in one step, readable only by you."""
    tmp = path + ".tmp"
    with open(os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), "w", encoding="utf-8") as f:
        json.dump(value, f)
    os.replace(tmp, path)


def config():
    path = os.path.join(DIR, "notify.json")
    cfg = load(path, None)
    if not isinstance(cfg, dict):
        if not os.path.exists(path):
            return {}
        log("can't read notify.json: using the defaults, with detail off")
        return {"detail": False}  # it may have been there to say so
    if "on" in cfg:
        on = cfg["on"] if isinstance(cfg["on"], list) else None
        known = [k for k in ("blocked", "done") if k in (on or [])]
        if on is None or (on and not known):
            log("notify.json: \"on\" takes a list of \"blocked\" and \"done\"; using both")
            known = ["blocked", "done"]
        cfg["on"] = known
    return cfg


# ---------------------------------------------------------------- APNs

HOSTS = {"sandbox": "https://api.sandbox.push.apple.com", "production": "https://api.push.apple.com"}


def b64url(b):
    return base64.urlsafe_b64encode(b).rstrip(b"=").decode()


def der_to_raw(sig):
    """ECDSA DER signature -> raw r||s (64 bytes) as JWT ES256 wants."""
    i = 2 + (1 if sig[1] & 0x80 else 0)  # skip SEQUENCE header
    rl = sig[i + 1]; r = sig[i + 2:i + 2 + rl]; i += 2 + rl
    sl = sig[i + 1]; s = sig[i + 2:i + 2 + sl]
    return r.lstrip(b"\0").rjust(32, b"\0") + s.lstrip(b"\0").rjust(32, b"\0")


def curl_quote(s):
    """A value in a curl config file."""
    for a, b in (("\\", "\\\\"), ('"', '\\"'), ("\n", "\\n"), ("\r", "\\r"), ("\t", "\\t")):
        s = s.replace(a, b)
    return f'"{s}"'


Reply = collections.namedtuple("Reply", "code reason at")  # at: when Apple saw the token die (410), ms


class APNs:
    def __init__(self):
        self.cfg = load(os.path.join(DIR, "apns.json"), None)
        self.jwt, self.jwt_at = None, 0
        self.files = threading.Lock()  # both Sender threads may correct the same phone's file

    def ready(self):
        return bool(isinstance(self.cfg, dict) and all(self.cfg.get(k) for k in ("key_id", "team_id", "bundle_id")))

    def token(self):
        jwt = self.jwt  # the other thread may drop it
        if jwt and time.time() - self.jwt_at < 50 * 60:
            return jwt
        key_path = os.path.expanduser(self.cfg.get("key_path") or os.path.join(DIR, "AuthKey.p8"))
        head = b64url(json.dumps({"alg": "ES256", "kid": self.cfg["key_id"]}).encode())
        body = b64url(json.dumps({"iss": self.cfg["team_id"], "iat": int(time.time())}).encode())
        msg = f"{head}.{body}".encode()
        try:
            from cryptography.hazmat.primitives import hashes, serialization
            from cryptography.hazmat.primitives.asymmetric import ec
            with open(key_path, "rb") as f:
                key = serialization.load_pem_private_key(f.read(), password=None)
            der = key.sign(msg, ec.ECDSA(hashes.SHA256()))
        except ImportError:
            der = subprocess.run(["openssl", "dgst", "-sha256", "-sign", key_path], input=msg,
                                 capture_output=True, check=True).stdout
        jwt = f"{head}.{body}.{b64url(der_to_raw(der))}"
        self.jwt, self.jwt_at = jwt, time.time()
        return jwt

    def devices(self):
        found = [(p, load(p, None)) for p in sorted(glob.glob(os.path.join(DIR, "devices", "*.json")))]
        return [(p, d) for p, d in found if isinstance(d, dict) and d.get("token")]

    def post(self, env, token, payload, collapse):
        """One request to Apple. Code 0: no answer."""
        lines = [("url", f"{HOSTS[env]}/3/device/{token}"),
                 ("header", f"authorization: bearer {self.token()}"),
                 ("header", f"apns-topic: {self.cfg['bundle_id']}"),
                 ("header", "apns-push-type: alert"),
                 ("header", "apns-priority: 10")]
        if collapse:
            lines.append(("header", f"apns-collapse-id: {collapse}"))
        lines.append(("data-binary", json.dumps(payload, ensure_ascii=False)))
        # Everything goes in on stdin: other users can read a command line in the process list.
        conf = "".join(f"{k} = {curl_quote(v)}\n" for k, v in lines)
        r = subprocess.run(["curl", "-sS", "--http2", "-o", "-", "-w", "\n%{http_code}", "--max-time", "15", "--config", "-"],
                           input=conf.encode("utf-8", "replace"), capture_output=True, timeout=30)
        body, _, code = r.stdout.decode(errors="replace").rpartition("\n")
        if not code.isdigit() or int(code) == 0 or (r.returncode != 0 and code != "200"):
            return Reply(0, r.stderr.decode(errors="replace").strip()[:200] or f"curl exit {r.returncode}", None)
        try:
            answer = json.loads(body)
            return Reply(int(code), str(answer.get("reason") or ""), answer.get("timestamp"))
        except Exception:
            return Reply(int(code), body.strip()[:200], None)

    def deliver(self, path, device, payload, collapse=None):
        """Pushes to one phone: "ok", "retry" (may work later) or "failed" (won't)."""
        name = device.get("name") or os.path.basename(path)
        env = "production" if device.get("env") == "production" else "sandbox"
        try:
            r = self.post(env, device["token"], payload, collapse)
            if (r.code, r.reason) == (400, "BadDeviceToken"):
                # Also what Apple's other service says about a perfectly good token, so ask that
                # one too. Only a token both refuse is dead.
                other = "sandbox" if env == "production" else "production"
                r2 = self.post(other, device["token"], payload, collapse)
                if r2.code == 200:
                    log(f"{name} is registered with {other}, not {env}: corrected")
                    self.update(path, device, env=other, problem=None)
                    return "ok"
                if (r2.code, r2.reason) != (400, "BadDeviceToken") and r2.code != 410:
                    log(f"push to {name} failed: {env} says BadDeviceToken, {other} says {r2.code} {r2.reason}; keeping it")
                    self.update(path, device, problem=r.reason)
                    return "retry" if self.passing(r2) else "failed"
                r = r2._replace(code=410)
        except Exception as e:
            r = Reply(0, f"{type(e).__name__}: {e}", None)
        if r.code == 200:
            if device.get("problem"):
                self.update(path, device, problem=None)
            return "ok"
        log(f"push to {name} failed: {r.code} {r.reason}")
        if r.code == 403:
            self.jwt = None  # sign a new one next time
        if r.code == 410:
            self.retire(path, device, r, name)
        return "retry" if self.passing(r) else "failed"

    @staticmethod
    def passing(r):
        return r.code in (0, 429) or r.code >= 500 or r.reason == "ExpiredProviderToken"

    def same(self, path, device):
        """The app may have written a new registration since we read this one."""
        now = load(path, None)
        return isinstance(now, dict) and all(now.get(k) == device.get(k) for k in ("token", "env", "updated"))

    def update(self, path, device, **fields):
        new = {k: v for k, v in dict(device, **fields).items() if v is not None}
        try:
            with self.files:
                if new != device and self.same(path, device):
                    save(path, new)
        except OSError as e:
            log("can't update", path, e)

    def retire(self, path, device, r, name):
        """Forgets a token Apple says is gone, unless the phone registered it again after that."""
        updated = device.get("updated")
        if isinstance(r.at, (int, float)) and isinstance(updated, (int, float)) and updated * 1000 > r.at:
            self.update(path, device, problem=r.reason or "Unregistered")
            return
        try:
            with self.files:
                if self.same(path, device):
                    os.unlink(path)
                    log(f"forgot {name}: its push token is no longer valid")
        except OSError as e:
            log("can't delete", path, e)


# ---------------------------------------------------------------- herdr

def hc(*args, timeout=8):
    """(exit code, stdout) of an hc command; None instead of a code if it couldn't run."""
    try:
        r = subprocess.run([HC, *args], stdin=subprocess.DEVNULL, capture_output=True, timeout=timeout)
        return r.returncode, r.stdout.decode(errors="replace")
    except Exception:
        return None, ""


def hc_json(*args, timeout=8):
    code, out = hc(*args, "--json", timeout=timeout)
    try:
        value = json.loads(out) if code == 0 else None
    except ValueError:
        value = None
    return value if isinstance(value, dict) else None


def label(rec, detail=True):
    """("Tab name", "space") from herdr's `where` label, else the title. Without `detail`,
    the space or "Agent" instead: a title is the agent's own text about its task."""
    where = (rec.get("labels") or {}).get("where") or ""
    if " / " in where:
        space, tab = where.split(" / ", 1)
        if not tab.isdigit():
            return tab, space
        if not detail:
            return space.strip() or "Agent", None
        return (rec.get("title") or tab), space
    if not detail:
        return "Agent", None
    return (rec.get("title") or rec.get("address") or "Agent"), None


def read_screen(address):
    r = hc_json("read", address, "--lines", "0")
    return r["text"] if r and isinstance(r.get("text"), str) else ""


def push_id(core, address):
    """Names an agent across machines, for apns-collapse-id (64 bytes at most) and thread-id."""
    full = f"{core}:{address}" if core else address
    if len(full.encode("utf-8", "replace")) <= 64 and re.fullmatch(r"[!-~]+", full):
        return full
    return f"{(core or '')[:23]}:{hashlib.sha256(full.encode('utf-8', 'replace')).hexdigest()[:40]}"


# ---------------------------------------------------------------- dialogs
# A port of HerdrKit's AgentDialog.swift, tested on the same screens. Keep them in step.

Option = collections.namedtuple("Option", "number column marked text")
Dialog = collections.namedtuple("Dialog", "question detail options highlighted")  # options: [(label, detail)]

# Unicode's Default_Ignorable_Code_Point, less the emoji variation selectors.
IGNORABLE = [(0xAD, 0xAD), (0x34F, 0x34F), (0x61C, 0x61C), (0x115F, 0x1160), (0x17B4, 0x17B5), (0x180B, 0x180F),
             (0x200B, 0x200F), (0x202A, 0x202E), (0x2060, 0x206F), (0x3164, 0x3164), (0xFE00, 0xFE0D), (0xFEFF, 0xFEFF),
             (0xFFA0, 0xFFA0), (0xFFF0, 0xFFF8), (0x1BCA0, 0x1BCA3), (0x1D173, 0x1D17A), (0xE0000, 0xE0FFF)]


# Unicode's Emoji property outside ASCII, which Python doesn't have (from Swift's isEmoji).
EMOJI = [(int(a, 16), int(b or a, 16)) for a, _, b in (r.partition("-") for r in """
    A9 AE 203C 2049 2122 2139 2194-2199 21A9-21AA 231A-231B 2328 23CF 23E9-23F3 23F8-23FA 24C2 25AA-25AB 25B6 25C0
    25FB-25FE 2600-2604 260E 2611 2614-2615 2618 261D 2620 2622-2623 2626 262A 262E-262F 2638-263A 2640 2642
    2648-2653 265F-2660 2663 2665-2666 2668 267B 267E-267F 2692-2697 2699 269B-269C 26A0-26A1 26A7 26AA-26AB
    26B0-26B1 26BD-26BE 26C4-26C5 26C8 26CE-26CF 26D1 26D3-26D4 26E9-26EA 26F0-26F5 26F7-26FA 26FD 2702 2705
    2708-270D 270F 2712 2714 2716 271D 2721 2728 2733-2734 2744 2747 274C 274E 2753-2755 2757 2763-2764 2795-2797
    27A1 27B0 27BF 2934-2935 2B05-2B07 2B1B-2B1C 2B50 2B55 3030 303D 3297 3299 1F004 1F0CF 1F170-1F171 1F17E-1F17F
    1F18E 1F191-1F19A 1F1E6-1F1FF 1F201-1F202 1F21A 1F22F 1F232-1F23A 1F250-1F251 1F300-1F321 1F324-1F393
    1F396-1F397 1F399-1F39B 1F39E-1F3F0 1F3F3-1F3F5 1F3F7-1F4FD 1F4FF-1F53D 1F549-1F54E 1F550-1F567 1F56F-1F570
    1F573-1F57A 1F587 1F58A-1F58D 1F590 1F595-1F596 1F5A4-1F5A5 1F5A8 1F5B1-1F5B2 1F5BC 1F5C2-1F5C4 1F5D1-1F5D3
    1F5DC-1F5DE 1F5E1 1F5E3 1F5E8 1F5EF 1F5F3 1F5FA-1F64F 1F680-1F6C5 1F6CB-1F6D2 1F6D5-1F6D8 1F6DC-1F6E5 1F6E9
    1F6EB-1F6EC 1F6F0 1F6F3-1F6FC 1F7E0-1F7EB 1F7F0 1F90C-1F93A 1F93C-1F945 1F947-1F9FF 1FA70-1FA7C 1FA80-1FA8A
    1FA8E-1FAC6 1FAC8 1FACD-1FADC 1FADF-1FAEA 1FAEF-1FAF8
    """.split())]


def is_emoji(c):
    return any(a <= ord(c) <= b for a, b in EMOJI)


def is_hidden(c):
    u = ord(c)
    if u < 0x80:
        return (u < 0x20 and c != "\n") or u == 0x7F
    if u in (0xFE0E, 0xFE0F):
        return False
    return u == 0x2800 or any(a <= u <= b for a, b in IGNORABLE) or unicodedata.category(c) in ("Cc", "Cf", "Zl", "Zp")


def visible(s):
    """`s` with invisible and text-reordering characters written out, as `\\u{202E}`.
    A joiner between two emoji is left alone (one family, not three people)."""
    return "".join("\\u{%X}" % ord(c) if is_hidden(c) and not joins_emoji(s, i) else c for i, c in enumerate(s))


def joins_emoji(s, i):
    if s[i] != "\u200d" or i + 1 >= len(s) or not is_emoji(s[i + 1]):
        return False
    # The emoji before it may carry a skin tone (an emoji itself) or a presentation mark.
    before = i - 1
    if before > 0 and s[before] == "\ufe0f":
        before -= 1
    return before >= 0 and is_emoji(s[before])


class Line:
    def __init__(self, raw):
        raw = visible(raw).replace("\xa0", " ")
        bare = raw.lstrip(" ")
        if bare.startswith("│"):  # the gutter beside a wrapped command or question
            raw = raw[:len(raw) - len(bare)] + " " + bare[1:]
        self.indent = len(raw) - len(raw.lstrip(" "))
        self.text = raw.strip()
        m = re.fullmatch(r"([❯›]\s*)?([0-9]{1,2})[.)]\s+(\S.*)", self.text)
        self.option = m and Option(int(m[2]), self.indent + len(m[1] or ""), m[1] is not None, m[3])
        self.blank = not self.text
        # Rules start in the first column; anything a command or plan prints is indented.
        rule = self.indent == 0 and len(self.text) >= 20
        self.solid = rule and set(self.text) == {"─"}
        self.dashed = rule and set(self.text) == {"╌"}
        self.rule = self.solid or self.dashed

    def wrapped(self, into, width):
        """Whether `into` is this line carried on: its first word didn't fit."""
        return self.indent + len(self.text) + 1 + len(into.text.split(" ")[0]) > width - 2


def last(lines, test):
    return next((i for i in range(len(lines) - 1, -1, -1) if test(lines[i])), None)


def first_at(lines, start, end, test):
    return next((i for i in range(start, end) if test(lines[i])), None)


def parse_dialog(screen):
    """The numbered dialog at the bottom of `screen`, or None if anything about it is
    uncertain: the rules, and why, are in AgentDialog.swift."""
    lines = [Line(l) for l in screen.split("\n")]
    marked = last(lines, lambda l: l.option and l.option.marked)
    if marked is None:
        return None
    column = lines[marked].option.column

    def option(i):
        o = lines[i].option
        return o if o and o.column == column else None

    # Up from the marked option to option 1, over descriptions only.
    first = marked
    while option(first).number > 1:
        i = first - 1
        while i >= 0 and not option(i):
            if lines[i].rule or not (lines[i].blank or lines[i].indent > column):
                return None
            i -= 1
        if i < 0 or option(i).number != option(first).number - 1:
            return None
        first = i
    top = dialog_top(lines, first) if option(first).number == 1 else None
    if top is None:
        return None
    width = len(lines[top].text)

    # Down from option 1 to the end of the screen.
    options, highlighted, footer = [], None, []
    for i in range(first, len(lines)):
        l, o = lines[i], option(i)
        if l.blank:
            continue
        if l.rule:
            return None
        if o and not footer:
            if o.number != len(options) + 1 or o.number > 9 or re.match(r"\[[ xX✔✓]?\]", o.text):
                return None
            if o.marked:
                if highlighted is not None:
                    return None
                highlighted = len(options)
            options.append([o.text, ""])
        elif l.indent > column and not footer and not lines[i - 1].blank:
            if options[-1][1]:
                options[-1][1] += " " + l.text
            elif lines[i - 1].wrapped(l, width):
                options[-1][0] += " " + l.text
            else:
                options[-1][1] = l.text
        else:
            # One paragraph of key hints; anything past it means the dialog isn't what's on top.
            if footer and lines[i - 1].blank:
                return None
            footer.append(l)
    if (len(options) < 2 or highlighted is None or not is_footer(footer)
            or any("toggle" in l.text.lower() for l in footer)
            or any(is_doubtful(s) for o in options for s in o)):
        return None

    # The question is the paragraph next to the options; the rest is the detail.
    above = lines[top + 1:first]
    while above and above[-1].blank:
        above.pop()
    start = last(above, lambda l: l.blank or l.rule)
    start = 0 if start is None else start + 1
    question = " ".join(l.text for l in above[start:])
    detail = dialog_detail(above[:start])
    if not question or not detail or is_shortened(detail):
        return None
    return Dialog(question, detail, [tuple(o) for o in options], highlighted)


def read_dialog(screen):
    """The dialog, or failing that its text without options."""
    return parse_dialog(screen) or text_only(screen)


def text_only(screen):
    lines = [Line(l) for l in screen.split("\n")]
    while lines and lines[-1].blank:
        lines.pop()
    gap = last(lines, lambda l: l.blank)
    if gap is None or not is_footer(lines[gap + 1:]):
        return None
    marked = last(lines[:gap], lambda l: l.text.startswith(("❯", "›")))
    top = dialog_top(lines, marked) if marked is not None else None
    if top is None or top + 1 >= gap:
        return None
    q = question_lines(lines, top + 1, gap)
    around = [lines[top + 1:q[0]], lines[q[1]:gap]] if q else [lines[top + 1:gap]]
    return Dialog(" ".join(l.text for l in lines[q[0]:q[1]]) if q else "",
                  "\n\n".join(d for d in map(dialog_detail, around) if d), [], 0)


def question_lines(lines, start, end):
    """Where a text-only dialog says its question, in the two places never seen to hold a
    command: its heading, or the paragraph under an "Ask …" heading."""
    heading = first_at(lines, start, end, lambda l: not l.blank)
    if heading is None:
        return None

    def paragraph_end(i):
        stop = first_at(lines, i, end, lambda l: l.blank or l.rule)
        return end if stop is None else stop

    if paragraph_end(heading) == heading + 1 and lines[heading].text.endswith("?"):
        return heading, heading + 1
    ask = first_at(lines, start, end, lambda l: re.match(r"Ask( ·|  )", l.text))
    if ask is None or any(l.rule for l in lines[start:ask]):
        return None
    begin = first_at(lines, ask + 1, end, lambda l: not l.blank)
    if begin is None:
        return None
    # The options may follow with no blank line between.
    stop = first_at(lines, begin, paragraph_end(begin), lambda l: l.text.endswith("?"))
    return None if stop is None else (begin, stop + 1)


def is_doubtful(s):
    """An option that is cut short, a checkbox, or has a preview drawn beside it."""
    return s.endswith(("…", "...")) or s.startswith(tuple("☐☑☒◯◉○●")) or any(0x2500 <= ord(c) <= 0x259F for c in s)


def is_shortened(s):
    return re.search(r"…\s*\+?\d|\+\d+ (more )?lines?\b|\bto expand\)|…\s*(\n|\Z)", s) is not None


def is_footer(lines):
    return "esc to cancel" in " ".join(l.text for l in lines).lower()


def dialog_top(lines, above):
    """The `─` line that starts the dialog, or None if it isn't on the screen."""
    top = last(lines[:above], lambda l: l.solid)
    if top is None:
        return None
    # A plan has a second one between the plan and its options: carry on past the plan.
    before = last(lines[:top], lambda l: not l.blank)
    if before is not None and lines[before].dashed:
        top = last(lines[:before], lambda l: l.solid)
        if top is None:
            return None
    # An unpaired dashed line: part of what is being approved is off the screen.
    return None if sum(l.dashed for l in lines[top:above]) % 2 else top


def dialog_detail(lines):
    blocks = [[]]
    for l in lines:
        if l.rule:
            blocks.append([])
        else:
            blocks[-1].append(l)
    out = []
    for block in blocks:
        indent = min((l.indent for l in block if not l.blank), default=0)
        out.append("\n".join("" if l.blank else " " * (l.indent - indent) + l.text for l in block).strip("\n"))
    return "\n\n".join(b for b in out if b)


# ---------------------------------------------------------------- review cards
# What a push needs of a card, by the rules of Tools/herdr-review and with its reasons. A card is
# untrusted: an agent may have copied its text from anywhere. Pictures are never opened.

LISTED = 100               # the newest cards are enough: herdr-review keeps no more
REVIEWS = "herdr-reviews"  # the core's document that lists the cards
CARDS = os.path.join(HOME, ".local/share/herdr/reviews")
CARD_BYTES = 64 * 1024
CARD_ID = re.compile(r"(?!-)[a-z0-9-]{1,100}")
TERMINAL = re.compile(r"[A-Za-z0-9._/-]{1,64}")
Entry = collections.namedtuple("Entry", "id terminal created waiting")  # created: seconds
Card = collections.namedtuple("Card", "title summary terminal created")


def card_ref(card):
    """What a card is called outside this machine, in the log and in the state file. Its id has
    words of its title in it. The app finds the card by the same hash."""
    return hashlib.sha256(card.encode()).hexdigest()[:16]


class NoAnswer(Exception):
    """The core didn't say; it may the next time."""


def card_text(value, name, limit, lines):
    if value is None:
        raise ValueError(f"{name}: missing")
    if not isinstance(value, str):
        raise ValueError(f"{name}: must be text")
    s = visible(value)
    if all(c == "\n" or unicodedata.category(c) == "Zs" for c in s):
        raise ValueError(f"{name}: is empty")
    if len(s) > limit:
        raise ValueError(f"{name}: too long ({len(s)} characters, limit {limit})")
    if s.count("\n") >= lines:
        raise ValueError(f"{name}: " + ("must be one line" if lines == 1 else f"too many lines ({s.count(chr(10)) + 1}, limit {lines})"))
    return s


def check_version(value):
    if value is None:
        raise ValueError("v: missing")
    if type(value) not in (int, float) or not 1 <= value < 2 ** 63 or value != int(value):
        raise ValueError("v: must be 1")
    if value > 1:
        raise ValueError(f"v: {int(value)} is newer than this version can read (1)")


def without_mark(value):
    """Text without a byte order mark before it: Swift's JSON reader drops one too."""
    return value[1:] if isinstance(value, str) and value.startswith("\ufeff") else value


def parse_card(data):
    def reject(word):
        raise ValueError(word)

    twice = []

    def pairs(items):
        o = {k: without_mark(v) for k, v in items}
        if len(o) != len(items):
            twice.append(o)
        return o
    if len(data) > CARD_BYTES:
        raise ValueError(f"card.json: too big ({len(data)} bytes, limit {CARD_BYTES})")
    try:
        value = json.loads(data.decode("utf-8-sig"), parse_constant=reject, object_pairs_hook=pairs)
    except (ValueError, RecursionError):
        raise ValueError("card.json: not valid JSON") from None
    if twice:
        raise ValueError("card.json: the same field is there twice")
    if not isinstance(value, dict):
        raise ValueError("card.json: must be an object")
    return value


def check_card(value):
    check_version(value.get("v"))
    return Card(card_text(value.get("title"), "title", 120, 1), card_text(value.get("summary"), "summary", 400, 4),
                value.get("terminal"), value.get("created"))


def read_card(card):
    """A card that still waits for an answer; None if it was answered or deleted."""
    try:
        return open_card(card)
    except OSError as e:  # said without the path: it has the id in it
        if e.errno in (errno.ENOTDIR, errno.ELOOP, errno.EACCES, errno.EPERM):
            raise ValueError(f"can't be opened: {e.strerror}") from None  # and won't be the next time
        raise OSError(e.errno, e.strerror) from None


def open_card(card):
    try:
        folder = os.open(os.path.join(CARDS, card), os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC)
    except FileNotFoundError:
        return None
    try:
        try:
            os.stat("answer.json", dir_fd=folder, follow_symlinks=False)
            return None  # it's saved before the list says so
        except FileNotFoundError:
            pass
        try:
            # NONBLOCK: opening a pipe would otherwise wait forever.
            fd = os.open("card.json", os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC, dir_fd=folder)
        except FileNotFoundError:
            return None
        with os.fdopen(fd, "rb") as f:
            if not stat.S_ISREG(os.fstat(fd).st_mode):
                raise ValueError("card.json: not a regular file")
            data = f.read(CARD_BYTES + 1)
    finally:
        os.close(folder)
    value = parse_card(data)
    if value.get("id") != card:
        raise ValueError("id: not this card's")
    return check_card(value)


def check_index(value):
    """The newest cards by their `card_ref`, newest first. One it can't read is skipped."""
    if value is None:
        return {}
    if not isinstance(value, dict):
        raise ValueError("index: must be an object")
    check_version(value.get("v"))
    if not isinstance(value.get("cards"), list):
        raise ValueError("cards: must be a list")
    entries = {}
    for e in value["cards"][:LISTED]:
        if not isinstance(e, dict):
            continue
        card, terminal, created = e.get("id"), e.get("terminal"), e.get("created")
        try:
            card_text(e.get("title"), "title", 120, 1)
        except ValueError:
            continue
        if (isinstance(card, str) and CARD_ID.fullmatch(card) and type(created) in (int, float)
                and 1 <= created <= 253402300799 and created == int(created)
                and e.get("kind") in ("change", "report", "question") and e.get("state") in ("waiting", "answered")
                and (terminal is None or isinstance(terminal, str) and TERMINAL.fullmatch(terminal))):
            entries.setdefault(card_ref(card), Entry(card, terminal, int(created), e["state"] == "waiting"))
    return entries


def read_index():
    # The hc command has no way to read a document, but speaks the core's protocol.
    ask = {"jsonrpc": "2.0", "id": 1, "method": "doc.get", "params": {"name": REVIEWS}}
    try:
        out = subprocess.run([HC, "connect"], input=(json.dumps(ask) + "\n").encode(), capture_output=True, timeout=20).stdout
    except (OSError, subprocess.SubprocessError) as e:
        raise NoAnswer(type(e).__name__) from None
    for line in out.splitlines():
        try:
            reply = json.loads(line)
        except ValueError:
            continue
        if isinstance(reply, dict) and reply.get("id") == 1:
            if isinstance(reply.get("result"), dict):
                return check_index(reply["result"].get("value"))
            raise ValueError("the core refused doc.get")
    raise NoAnswer("no reply from the core")


# ---------------------------------------------------------------- what a push says

PLAIN = "Waiting for your answer"


def cut(s, n):
    s = " ".join(s.split())
    return s if len(s) <= n else s[:n - 1].rstrip() + "…"


def dialog_text(d):
    """The question, what is being approved, and the options. Short: anyone near the
    phone can read it, and nothing is answered from it."""
    if not d or not d.question:
        return PLAIN
    head, _, rest = d.detail.partition("\n\n")
    body = [cut(d.question, 200), cut(" · ".join(head.split("\n")), 80)]
    rows = [l for l in rest.split("\n") if l.strip()]
    shown = [cut(l, 100) for l in rows[:3]]
    if len(rows) > 3:
        shown[-1] = shown[-1].rstrip("…") + " …"
    body += shown
    if d.options:
        body.append("  ·  ".join(f"{i + 1}. {cut(o[0], 40)}" for i, o in enumerate(d.options)))
    return "\n".join(b for b in body if b)


def shows_detail(cfg):
    return cfg.get("detail", True) is True  # any other value was meant to turn it off


def make_payload(kind, rec, core, cfg):
    detail = shows_detail(cfg)
    title, space = label(rec, detail)
    if kind == "blocked":
        head, level = f"{cut(title, 100)} needs you", "time-sensitive"
        body = dialog_text(read_dialog(read_screen(rec["address"]))) if detail else PLAIN
    else:
        head, level = f"{cut(title, 100)} finished", "active"
        body = cut(rec.get("title") or "", 200) if detail else ""
        body = body or "Ready for you"
    alert = {"title": head, "body": body}
    if space:
        alert["subtitle"] = cut(space, 100)
    return pack(alert, level, 1.0 if kind == "blocked" else 0.5, rec["address"], core)


def card_payload(entry, card, core, cfg):
    detail = shows_detail(cfg)
    alert = {"title": "Review ready" + (f": {cut(card.title, 120)}" if detail else ""),
             "body": cut(next(l for l in card.summary.split("\n") if l.strip()), 200) if detail else "Open Herdr to see it"}
    # "t" too: an app that doesn't know about cards opens the agent.
    return pack(alert, "active", 0.7, entry.terminal, core, card=card_ref(entry.id))


def pack(alert, level, score, address, core, **more):
    info = dict(more)
    if address:
        info["t"] = address
    if core.id:
        info["core"] = core.id
    if core.name:
        info["name"] = cut(core.name, 60)
    payload = {"aps": {"alert": alert, "sound": "default", "thread-id": push_id(core.id, address or "reviews"),
                       "interruption-level": level, "relevance-score": score},
               "herdr": info}
    while len(json.dumps(payload, ensure_ascii=False).encode("utf-8", "replace")) > 4000 and len(alert["body"]) > 2:  # Apple takes 4096
        alert["body"] = alert["body"][:len(alert["body"]) // 2] + "…"
    return payload


# ---------------------------------------------------------------- sending

class Core:
    """Which machine this is: the core's permanent id, and its name (the hostname by default)."""
    def __init__(self, id=None, name=None):
        self.id, self.name = id, name

    def refresh(self):
        info = (hc_json("server", "status", timeout=5) or {}).get("core")
        if isinstance(info, dict) and info.get("id"):
            self.id, self.name = str(info["id"]), str(info.get("name") or "") or None


class Job:
    """A push to send. `address` is the agent's, or a review card's `card_ref`."""
    def __init__(self, kind, address, rec=None, check_age=False, began=None, heard=0):
        self.kind, self.address, self.rec = kind, address, rec and dict(rec)
        self.key = f"review:{address}" if kind == "review" else address  # also its collapse id: a card replaces only itself
        self.check_age = check_age  # ask how long ago it finished
        self.began = began          # when this piece of work began, ms
        self.heard = heard          # the changes to the list of cards that came before it
        self.queued = self.due = time.monotonic()
        self.tries = 0
        self.phones = None  # paths still to reach; None: everyone

    @property
    def afar(self):
        return self.kind != "review" and "/" in self.address


class Sender:
    """Sends pushes one at a time, the newest per agent, and "needs you" first. A failed one waits
    its turn to be tried again without holding up the others. Agents on other machines have a
    thread of their own: asking about one can take seconds, and nothing here should wait for that."""
    def __init__(self, apns, cfg, core):
        self.apns, self.cfg, self.core = apns, cfg, core
        self.lock = threading.Condition()  # also guards the Watcher and the Cards
        self.jobs = {}                     # key -> Job, until it is sent or given up
        self.word = lambda address: None   # the Watcher's last word for an agent
        self.settled = lambda address: None
        self.cards = None

    def start(self):
        for afar in (False, True):
            threading.Thread(target=self.run, args=(afar,), daemon=True).start()

    def put(self, job):
        with self.lock:
            self.jobs.pop(job.key, None)
            self.jobs[job.key] = job
            if len(self.jobs) > QUEUE:
                # The oldest of the least important ones; maybe the new one itself.
                old = min(self.jobs.values(), key=lambda j: ("review", "done", "blocked").index(j.kind))
                log(f"too many pushes waiting: dropped {old.key}")
                self.finish(old, lost=True)
            self.lock.notify_all()

    def cancel(self, key, kind=None):
        with self.lock:
            if key in self.jobs and kind in (None, self.jobs[key].kind):
                del self.jobs[key]

    def current(self, job):
        with self.lock:
            return self.jobs.get(job.key) is job

    def finish(self, job, lost=False):
        with self.lock:
            if not self.current(job):
                return
            del self.jobs[job.key]
            # The push is out. An error here must not end this thread: after a restart it would be sent again.
            try:
                if job.kind == "review":
                    self.cards.settle(job.address, lost)
                else:
                    self.settled(job.address)
            except Exception as e:
                log(f"can't note that {job.key} is done: {type(e).__name__}: {e}")

    def run(self, afar):
        ends_with_me(lambda: self.work(afar), "the sender")

    def next(self, afar):
        """The job to do now, or None and how long to wait for one."""
        now, jobs = time.monotonic(), [j for j in self.jobs.values() if j.afar == afar]
        for j in jobs:
            if j.due <= now and j.kind == "done" and self.cards and self.cards.undecided(j):
                j.due = now + 0.1  # a card may say it better
        ready = [j for j in jobs if j.due <= now]
        if ready:
            return min(ready, key=lambda j: (j.kind != "blocked", j.due)), 0
        return None, min((j.due - now for j in jobs), default=None)

    def work(self, afar=False):
        while True:
            with self.lock:
                job, wait = self.next(afar)
                if job is None:
                    self.lock.wait(wait)
                    continue
            try:
                again = self.attempt(job)
            except Exception as e:
                log(f"push {job.key} error: {type(e).__name__}: {e}")
                again = True
            with self.lock:
                if again and job.tries < len(RETRIES):
                    job.due = time.monotonic() + RETRIES[job.tries]
                    job.tries += 1
                    continue
                if again:
                    log(f"gave up on push {job.key}")
                self.finish(job, lost=again)

    def attempt(self, job):
        """Whether to try again later."""
        devices = [(p, d) for p, d in self.apns.devices() if job.phones is None or p in job.phones]
        if not devices:
            if job.phones is None:
                log("no phones registered yet (open Herdr on the phone while connected)")
            return False
        if job.kind == "review":
            payload = self.cards.payload(job.address)
            if payload is None:
                return False
        elif job.kind == "done" and self.cards and self.cards.cover(job):
            log(f"skip {job.address}: its review card says it")
            return False
        else:
            payload = make_payload(job.kind, job.rec, self.core, self.cfg)
        # After the screen is read, so a dialog that was answered meanwhile isn't sent.
        if job.kind != "review" and not self.still_true(job):
            log(f"skip {job.address}: {'no longer waiting' if job.kind == 'blocked' else 'working again, or finished long ago'}")
            return False
        title = "Review ready" if job.kind == "review" else payload["aps"]["alert"]["title"]
        log(f"push {job.key}: {title}" + (f" (try {job.tries + 1})" if job.tries else ""))
        left = set()
        for path, device in devices:
            if not self.current(job):
                return False  # answered, or something newer to say
            if self.apns.deliver(path, device, payload, push_id(self.core.id, job.key)) == "retry":
                left.add(path)
        job.phones = left
        return bool(left)

    def still_true(self, job):
        if job.kind != "blocked" and not job.check_age and not job.tries and time.monotonic() - job.queued < DELAYED:
            return True
        rec = hc_json("get", job.address)
        if rec and "state" in rec:
            word = (rec.get("status") or {}).get("state") if rec["state"] == "live" else None
            if job.check_age and is_old(rec):
                return False
            job.check_age = False
        else:
            word = self.word(job.address)
        return word in WAITING if job.kind == "blocked" else word not in BUSY


def ends_with_me(work, name):
    try:
        work()
    except BaseException as e:
        log(f"{name} stopped: {type(e).__name__}: {e}")
    finally:
        # Without this thread the service looks healthy and sends nothing. End it: systemd
        # starts it again, and the state file still has what wasn't sent.
        os._exit(1)


# ---------------------------------------------------------------- watching

class Cards:
    """One push per review card. The core says when its list of cards changed; a thread reads it
    then, because that takes a moment.

    Cards go by their `card_ref`. `known` are those you were told about, or that needed no push. The state file holds them,
    so a card published or still unsent while this service was down is new. The first time, what
    was published before `since` stays quiet.

    `at` is when a listed card was published, ms: what it says itself, but not later than when it
    was first seen. 0 once it has stood in for a "finished", which it does for one piece of work,
    or its push was given up.
    """
    def __init__(self, sender, cfg, core):
        self.sender, self.cfg, self.core, self.lock = sender, cfg, core, sender.lock
        self.store = lambda: None
        self.heard, self.read = 0, 0  # changes to the list, and how many of them the last reading covers
        self.start_over()

    def start_over(self):
        self.entries, self.at, self.known, self.since = {}, {}, None, now_ms()
        self.age = getattr(self, "age", 0) + 1

    def restore(self, s):
        if isinstance(s, dict) and type(s.get("since")) is int:
            self.since = s["since"]
            if isinstance(s.get("known"), list):
                self.known = dict.fromkeys(c for c in s["known"] if isinstance(c, str))
            if isinstance(s.get("at"), dict):
                self.at = {c: t for c, t in s["at"].items() if type(t) is int}

    def saved(self):
        return {"since": self.since, "known": None if self.known is None else list(self.known), "at": self.at}

    def start(self):
        threading.Thread(target=ends_with_me, args=(self.work, "the reader of review cards"), daemon=True).start()

    def changed(self):
        with self.lock:
            self.heard += 1
            self.lock.notify_all()

    def work(self):
        failed = 0
        while True:
            with self.lock:
                while self.read == self.heard:
                    self.lock.wait()
                heard, age = self.heard, self.age
            try:
                entries = read_index()
                failed = 0
            except NoAnswer as e:
                if not failed:
                    log(f"can't read the list of review cards: {e}; trying again")
                with self.lock:
                    # Not longer than until the core says something new about it: then it's back.
                    self.lock.wait_for(lambda: self.heard != heard, min(RESTART * 2 ** failed, 60))
                failed = min(failed + 1, 10)
                continue
            except Exception as e:  # whatever is in the list, it mustn't stop the other pushes
                log(f"can't read the list of review cards: {e if type(e) is ValueError else type(e).__name__}")
                entries = None  # until it changes
            with self.lock:
                if age != self.age:
                    continue  # it was another core's
                if entries is not None:
                    self.take(entries)
                self.read = heard
                self.lock.notify_all()

    def take(self, entries):
        for card in self.entries:
            if card not in entries:
                self.sender.cancel(f"review:{card}")
        self.entries = entries
        self.at = {card: self.at.get(card, min(e.created * 1000 + 999, now_ms())) for card, e in entries.items()}
        if self.known is None:
            self.known = dict.fromkeys(c for c, e in entries.items() if e.created * 1000 + 999 < self.since)
        for card, e in reversed(entries.items()):
            if not e.waiting:
                self.sender.cancel(f"review:{card}")
                self.known[card] = None
            elif card not in self.known and f"review:{card}" not in self.sender.jobs:
                self.sender.put(Job("review", card))
        # A card can leave the list and come back; the last ones are enough to remember.
        for card in [c for c in self.known if c not in entries][:max(0, len(self.known) - 200)]:
            del self.known[card]
        self.store()

    def settle(self, card, lost):
        if lost and card in self.at:
            self.at[card] = 0  # nobody was told, so it can't stand in for a "finished"; also after a restart
        if self.known is not None:
            self.known[card] = None
        self.store()

    def payload(self, card):
        """None if there's nothing to say any more."""
        with self.lock:
            entry = self.entries.get(card)
        try:
            found = read_card(entry.id) if entry and entry.waiting else None
        except ValueError as e:
            log(f"skip review {card}: {e}")
            return None
        if found is None:
            log(f"skip review {card}: answered or deleted")
            return None
        return card_payload(entry, found, self.core, self.cfg)

    def undecided(self, job):
        """Whether it's too early to say if a card stands in for this "finished"."""
        if self.read < job.heard and time.monotonic() - job.queued <= PATIENCE:
            return True  # one published before it may not be known yet
        return any(f"review:{card}" in self.sender.jobs for card in self.published_in(job))  # its push may still fail

    def published_in(self, job):
        """The cards from the work that just finished, that you're told about and haven't answered."""
        if job.began is None:
            return []
        return [card for card, e in self.entries.items() if e.waiting and e.terminal == job.address
                and self.at[card] >= max(job.began, self.since)]

    def cover(self, job):
        """Whether such a card stands in for this "finished"."""
        with self.lock:
            mine = {card: self.entries[card] for card in self.published_in(job)}
        covered = False
        for e in mine.values():
            try:
                found = read_card(e.id)
                # The card itself must say the same: the list could name any terminal.
                covered = covered or found is not None and (found.terminal, found.created) == (e.terminal, e.created)
            except (ValueError, OSError):
                pass  # there's no push about this one
        if covered:
            with self.lock:
                self.at.update((card, 0) for card in mine if card in self.at)
                self.store()
        return covered


Mark = collections.namedtuple("Mark", "word turn")  # `turn` goes up each time the agent stops working
NEVER = Mark(None, 0)


def mark(rec):
    turn = rec.get("turn")
    return Mark((rec.get("status") or {}).get("state"), turn if isinstance(turn, int) else 0)


class Watcher:
    """Turns herdr's snapshots and events into pushes, once per change.

    `seen` is each agent's state as we last heard it. `told` is the same, but moves on only
    when the push about a change was sent, given up or not needed; it is what the state file
    holds. So a change made while `hc events` was down shows as `seen` differing from the
    new snapshot, and one made (or still unsent) while this service was down shows as `told`
    differing from it.

    Without a state file there is nothing to compare with, and everything already waiting
    stays quiet: that is a first install, and a burst about agents you know of helps nobody.
    """
    def __init__(self, sender, cfg, core):
        self.sender, self.cfg, self.core, self.lock = sender, cfg, core, sender.lock
        self.recs, self.seen, self.told = {}, {}, {}
        self.began = {}  # agent -> when its current or last piece of work began, ms
        self.last = now_ms()  # when we last heard anything
        self.cards = Cards(sender, cfg, core) if cfg.get("reviews", True) is True else None
        self.since = {}  # machine ("" is this one) -> when we first heard of it, ms
        self.saved = None
        sender.word = lambda a: self.seen.get(a, NEVER).word
        sender.settled = self.settle
        sender.cards = self.cards
        if self.cards:
            self.cards.store = self.store
        self.restore()

    # State file

    def restore(self):
        s = load(STATE, None)
        agents, since = (s.get("agents"), s.get("since")) if isinstance(s, dict) else (None, None)
        if not isinstance(agents, dict) or not isinstance(since, dict):
            return
        # An entry of the wrong shape is skipped, not fatal.
        self.told = {a: Mark(*m) for a, m in agents.items() if isinstance(m, list) and len(m) == 2
                     and isinstance(m[0], (str, type(None))) and type(m[1]) is int}
        self.seen = dict(self.told)
        self.since = {m: t for m, t in since.items() if type(t) is int}
        self.core.id = s.get("core") if isinstance(s.get("core"), str) else None
        # New in 2.1.0; 2.0.0 ignores and drops it.
        began = s.get("began")
        self.began = {a: t for a, t in began.items() if type(t) is int} if isinstance(began, dict) else {}
        with contextlib.suppress(OSError):
            self.last = int(os.stat(STATE).st_mtime * 1000)  # every change of an agent's state is saved
        if self.cards:
            self.cards.restore(s.get("reviews"))

    def store(self):
        s = {"core": self.core.id, "since": self.since, "agents": self.told, "began": self.began}
        if self.cards:  # without, turning them on again starts quietly
            s["reviews"] = self.cards.saved()
        text = json.dumps(s, sort_keys=True)
        if text == self.saved:
            return
        try:
            save(STATE, s)
            self.saved = text
        except OSError as e:
            log("can't save", STATE, e)

    def settle(self, address):
        """You know all there is to know about this agent."""
        with self.lock:
            if address in self.seen:
                self.told[address] = self.seen[address]
            else:
                self.told.pop(address, None)
            self.store()

    # Changes

    def snapshot(self, terminals, connected=False):
        """Everything as it is now: on a new `hc events` (`connected`), or after `missed`."""
        before = self.core.id
        if connected:
            self.core.refresh()
        if self.cards:
            self.cards.changed()  # before any "finished" is queued: it may have a card
        with self.lock:
            if before and self.core.id != before:
                # Another core (its state was wiped): its t1 is not the old t1.
                log("this is a new core: starting over")
                self.recs, self.seen, self.told, self.since, self.began = {}, {}, {}, {}, {}
                self.sender.jobs.clear()
                if self.cards:
                    self.cards.start_over()
            self.since.setdefault("", now_ms())
            recs = {t["address"]: t for t in terminals if isinstance(t, dict) and t.get("address")}
            for a in [a for a in self.seen if a not in recs]:
                # Other machines are missing until this core has reached them again.
                if "/" not in a or len(self.seen) > 2000:
                    self.forget(a)
            self.recs = {}
            for rec in recs.values():
                self.arrive(rec)
            self.last = now_ms()
            self.store()

    def arrive(self, rec):
        """A whole record: compare it with what we last heard."""
        address = rec["address"]
        before = self.seen.get(address)
        if before is None:
            # Started while we weren't listening, or on a machine we didn't know. What it
            # said before we knew the machine is not news.
            machine = address.rpartition("/")[0]
            known = self.since.setdefault(machine, now_ms())
            # `created_ms` too: see `is_old` for why `status_ms` can be behind.
            newest = max(rec.get("status_ms") or 0, rec.get("created_ms") or 0)
            before = NEVER if newest > known else mark(rec)
        self.recs[address] = rec
        self.change(rec, before, gap=True)

    def forget(self, address):
        self.recs.pop(address, None)
        self.seen.pop(address, None)
        self.sender.cancel(address, "blocked")
        if address not in self.sender.jobs:
            self.told.pop(address, None)
            self.began.pop(address, None)

    def apply(self, ev):
        if ev.get("type") == "doc":
            # Another machine's cards are on that machine, for its own notifier.
            if self.cards and not ev.get("machine") and (ev.get("data") or {}).get("name") == REVIEWS:
                self.cards.changed()
            return
        with self.lock:
            self.last = now_ms()
            addr, typ, data = ev.get("terminal"), ev.get("type"), ev.get("data")
            data = data if isinstance(data, dict) else {}
            if typ in ("created", "restarted") and data.get("address"):
                self.arrive(data)
            elif typ == "removed":
                self.forget(addr)
            elif addr in self.recs:
                self.fact(self.recs[addr], typ, data)
            if typ in ("created", "restarted", "removed", "status", "turn"):
                self.store()

    def fact(self, rec, typ, data):
        if typ == "status":
            before = mark(rec)
            rec["status"], rec["status_ms"] = data.get("status"), now_ms()
            if before.word == "working" and mark(rec).word != "working":
                rec["turn"] = before.turn + 1  # as herdr counts; its own `turn` event follows
            self.change(rec, before)
        elif typ == "turn":
            rec["turn"] = data.get("turn", rec.get("turn"))
            self.change(rec, mark(rec))
        elif typ == "title":
            rec["title"] = data.get("title", rec.get("title"))
        elif typ == "labels":
            rec["labels"] = data.get("labels") or (data.get("record") or {}).get("labels") or rec.get("labels")
        elif typ == "finished":
            rec["state"] = "finished"

    def change(self, rec, before, gap=False):
        address = rec["address"]
        now = self.seen[address] = mark(rec)
        self.note_beginning(rec, before, now, gap)
        kind = self.news(rec, before, now, gap)
        if kind:
            self.sender.put(Job(kind, address, rec, check_age=kind == "done" and gap and is_old(rec),
                                began=self.began.get(address), heard=self.cards.heard if self.cards else 0))
            return
        if self.seen[address].word not in WAITING:
            self.sender.cancel(address, "blocked")
        if address not in self.sender.jobs:
            self.told[address] = self.seen[address]

    def note_beginning(self, rec, before, now, gap):
        """A piece of work goes on while the agent waits for you, so "blocked" doesn't begin one."""
        address = rec["address"]
        if before.word in BUSY:
            if gap and now.turn > before.turn + 1:
                self.began[address] = self.last  # it did more than finish that work while we weren't listening
            elif address not in self.began:
                self.began[address] = rec.get("status_ms") or now_ms()
        elif now.word in BUSY or gap and now.turn > before.turn:
            self.began[address] = self.last if gap else now_ms()

    def news(self, rec, before, now, gap):
        """The push this change deserves: "blocked", "done" or None."""
        if rec.get("state") != "live" or (rec.get("parent") and not self.cfg.get("subagents", False)):
            return None
        on = set(self.cfg.get("on", ["blocked", "done"]))
        # Across a gap the same word can hide a turn: it worked, and stopped again.
        again = gap and now.turn > before.turn
        if now.word in WAITING and "blocked" in on:
            return "blocked" if before.word not in WAITING or again else None
        if now.word is None or now.word in BUSY or "done" not in on:
            return None
        if before.word in BUSY or again:
            # On another machine only that machine knows, so the Sender asks it.
            return None if gap and "/" not in rec["address"] and is_old(rec) else "done"
        return None


def now_ms():
    return int(time.time() * 1000)


def is_old(rec):
    """Whether it has said the same for long, as far as this record knows.

    herdr's copy of an agent on another machine (`other/t1`) gets new words but keeps the
    `status_ms` it had when the machines connected, or none: recent is true, old may not be.
    `hc get` asks the machine itself. If that fails nobody can say, and the push is sent: a
    late "finished" costs a glance, a dropped one is lost.
    """
    at = rec.get("status_ms")
    if not at:
        return "/" in rec["address"]
    return now_ms() - at > STALE * 1000


# ---------------------------------------------------------------- service

def follow(watcher):
    """One `hc events`, until it ends. The first line is a snapshot; so is `missed`."""
    p = subprocess.Popen([HC, "events", "--json"], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                         encoding="utf-8", errors="replace", bufsize=1)
    connected = True
    for line in p.stdout:
        try:
            o = json.loads(line)
            body = o.get("params", o)
            if isinstance(body.get("terminals"), list):
                watcher.snapshot(body["terminals"], connected)
                connected = False
            elif body.get("type"):
                watcher.apply(body)
        except Exception as e:
            log(f"event error: {type(e).__name__}: {e}")
    return p.wait()


def run():
    cfg, apns = config(), APNs()
    while not apns.ready():
        log("waiting for ~/.config/herdr-ios/apns.json (set up from the app's Settings)")
        time.sleep(30)
        apns = APNs()
    core = Core()
    sender = Sender(apns, cfg, core)
    watcher = Watcher(sender, cfg, core)  # lives on when `hc events` ends, to compare
    sender.start()
    if watcher.cards:
        watcher.cards.start()
    log(f"herdr-notify {VERSION}")
    while True:
        log("following hc events")
        try:
            ended = follow(watcher)
        except OSError as e:
            ended = e
        log(f"hc events ended ({ended}); restarting in {RESTART}s")
        time.sleep(RESTART)


def test():
    a = APNs()
    if not a.ready():
        sys.exit("not set up: ~/.config/herdr-ios/apns.json missing")
    devices = a.devices()
    if not devices:
        log("no phones registered yet (open Herdr on the phone while connected)")
    payload = {"aps": {"alert": {"title": "Herdr", "body": "Notifications from this box work."}, "sound": "default"}}
    results = [a.deliver(p, d, payload) for p, d in devices]
    if results and "ok" not in results:
        sys.exit("no phone accepted the test (see above)")
    print("sent")


if __name__ == "__main__":
    for stream in (sys.stdout, sys.stderr):
        stream.reconfigure(errors="replace")
    if "--version" in sys.argv:
        print("herdr-notify", VERSION)
    elif "--test" in sys.argv:
        test()
    elif len(sys.argv) > 1:
        sys.exit("usage: herdr-notify.py [--test | --version]")
    else:
        run()
