"""Tests for App/Resources/Notify/herdr-notify.py.

    python3 -m unittest discover -s NotifyTests

The script runs as it does on a box, but with a fake `hc` and a fake `curl`
(written below), in a temporary HOME. Nothing here reaches Apple or a real core.
"""
import contextlib, importlib.util, io, json, os, re, shutil, stat, subprocess, sys, tempfile, threading, time, unittest
from http.server import BaseHTTPRequestHandler, HTTPServer

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SCRIPT = os.path.join(ROOT, "App/Resources/Notify/herdr-notify.py")
DIALOGS = os.path.join(ROOT, "Packages/HerdrKit/Tests/HerdrKitTests/Fixtures/dialogs")
CORE = "c0de" * 8
PHONE, TABLET = "aa" * 32, "bb" * 32
OLD = 1_700_000_000_000  # long before any test runs, ms

FAKE_HC = '''#!%s
import json, os, sys, time
box, args = os.environ["FAKE_BOX"], [a for a in sys.argv[1:] if a != "--json"]
def load(name, default=None):
    try:
        with open(os.path.join(box, name), encoding="utf-8") as f: return json.load(f)
    except OSError: return default
def show(v): sys.stdout.write(json.dumps(v) + "\\n"); sys.stdout.flush()
with open(os.path.join(box, "hc.log"), "a") as f: f.write(json.dumps(args) + "\\n")
if args == ["events"]:
    n = 0
    while os.path.exists(os.path.join(box, "ended-%%d" %% n)): n += 1
    path, at = os.path.join(box, "events-%%d" %% n), 0
    while True:
        done = os.path.exists(os.path.join(box, "ended-%%d" %% n))
        try:
            with open(path, encoding="utf-8") as f: f.seek(at); new = f.read(); at = f.tell()
        except OSError: new = ""
        sys.stdout.write(new); sys.stdout.flush()
        if done: sys.exit(0)
        time.sleep(0.01)
elif args == ["server", "status"]:
    core = load("core.json")
    if core is None: sys.exit("no core running")
    show({"core": core, "version": "0.0.0"})
elif args == ["connect"]:
    ask = json.loads(sys.stdin.readline())
    time.sleep(load("doc-delay.json", 0))
    if ask["method"] != "doc.get" or load("doc-down.json"): sys.exit("fake hc: no answer")
    show({"jsonrpc": "2.0", "id": ask["id"], "result": {"value": load("docs.json", {}).get(ask["params"]["name"]), "version": 1}})
elif args[0] == "get":
    time.sleep(load("get-delay.json", {}).get(args[1], 0))
    t = (load("terminals.json") or {}).get(args[1])
    if t is None: sys.exit("no terminal " + args[1])
    show(t)
elif args[0] == "read":
    time.sleep(load("read-delay.json", 0))
    show({"text": load("screens.json", {}).get(args[1], ""), "complete": True})
else: sys.exit("fake hc: " + " ".join(args))
''' % sys.executable

FAKE_CURL = '''#!%s
import json, os, re, sys, time
box, conf = os.environ["FAKE_BOX"], sys.stdin.buffer.read().decode("utf-8")
pairs = [(k, json.loads(v)) for k, v in re.findall(r'^([a-z-]+) = (".*")$', conf, re.M)]
url = dict(pairs)["url"]
req = {"argv": sys.argv[1:], "url": url, "headers": [v for k, v in pairs if k == "header"],
       "payload": json.loads(dict(pairs)["data-binary"]), "at": time.time()}
with open(os.path.join(box, "curl.json"), encoding="utf-8") as f: rules = json.load(f)
time.sleep(rules.get("delay", 0))
env, token = ("sandbox" if "sandbox" in url else "production"), url.rsplit("/", 1)[1]
left = rules["replies"].get(env + "/" + token) or [[200, None]]
code, body = left[0]
if len(left) > 1:
    rules["replies"][env + "/" + token] = left[1:]
    with open(os.path.join(box, "curl.json"), "w", encoding="utf-8") as f: json.dump(rules, f)
req["code"] = code
with open(os.path.join(box, "pushes"), "a", encoding="utf-8") as f: f.write(json.dumps(req) + "\\n")
if code == 0:
    sys.stdout.write("\\n000"); sys.stderr.write("curl: (6) Could not resolve host"); sys.exit(6)
sys.stdout.write((json.dumps(body) if body else "") + "\\n" + str(code))
''' % sys.executable

# Runs the real script with shorter waits, and without signing (there is no key).
LAUNCH = '''
import importlib.util, sys
spec = importlib.util.spec_from_file_location("herdr_notify", sys.argv[1])
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
m.RESTART, m.RETRIES, m.DELAYED = 0.05, tuple(float(x) for x in sys.argv[2].split(",")), 0.5
m.APNs.token = lambda self: "test.jwt.secret"
m.run()
'''


def load_script(home):
    """The script as a module, with its files under `home`."""
    old = os.environ.get("HOME")
    os.environ["HOME"] = home
    try:
        spec = importlib.util.spec_from_file_location("herdr_notify", SCRIPT)
        m = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(m)
        return m
    finally:
        os.environ["HOME"] = old if old is not None else ""


def fixture(name):
    with open(os.path.join(DIALOGS, name + ".txt"), encoding="utf-8") as f:
        return f.read()


def agent(address, word=None, turn=0, title="Task", name="Checkout", status_ms=OLD, **more):
    rec = {"address": address, "state": "live", "title": title, "turn": turn, "labels": {"where": f"webapp / {name}"},
           "status": {"state": word} if word else None, "status_ms": status_ms if word else None, "parent": None}
    return dict(rec, **more)


class Box(unittest.TestCase):
    """A machine: a temporary HOME, a fake core and a fake Apple."""

    def setUp(self):
        self.home = tempfile.mkdtemp(prefix="herdr-notify-test-")
        self.addCleanup(shutil.rmtree, self.home, True)
        self.dir = os.path.join(self.home, ".config/herdr-ios")
        self.box = os.path.join(self.home, "box")
        os.makedirs(os.path.join(self.dir, "devices"))
        os.makedirs(self.box)
        for folder, name, text in ((".local/bin", "hc", FAKE_HC), ("bin", "hc", FAKE_HC), ("bin", "curl", FAKE_CURL)):
            path = os.path.join(self.home, folder, name)
            os.makedirs(os.path.dirname(path), exist_ok=True)
            with open(path, "w", encoding="utf-8") as f:
                f.write(text)
            os.chmod(path, 0o755)
        self.env = dict(os.environ, HOME=self.home, FAKE_BOX=self.box, PYTHONDONTWRITEBYTECODE="1",
                        PATH=os.path.join(self.home, "bin") + os.pathsep + "/usr/bin:/bin")
        self.write("apns.json", {"key_id": "K" * 10, "team_id": "T" * 10, "bundle_id": "com.example.herdr"})
        self.phone(PHONE)
        self.put("core.json", {"id": CORE, "name": "devbox"})
        self.apple()
        self.now, self.stream, self.service = {}, 0, None
        self.addCleanup(self.stop)

    # The machine's files

    def put(self, name, value):
        tmp = os.path.join(self.box, name + ".tmp")
        with open(tmp, "w", encoding="utf-8") as f:
            json.dump(value, f)
        os.replace(tmp, os.path.join(self.box, name))

    def write(self, name, value):
        with open(os.path.join(self.dir, name), "w", encoding="utf-8") as f:
            json.dump(value, f)

    def phone(self, token, env="sandbox", name="Phone", updated=1_700_000_000):
        self.write(f"devices/{name}.json", {"token": token, "env": env, "name": name, "updated": updated})

    def device(self, name="Phone"):
        try:
            with open(os.path.join(self.dir, "devices", name + ".json"), encoding="utf-8") as f:
                return json.load(f)
        except OSError:
            return None

    def state(self):
        try:
            with open(os.path.join(self.dir, "notify-state.json"), encoding="utf-8") as f:
                return json.load(f)
        except OSError:
            return {"agents": {}}

    def apple(self, delay=0, **replies):
        """What Apple answers, per "env/token": a list, whose last item repeats."""
        self.put("curl.json", {"delay": delay, "replies": {k.replace("__", "/"): v for k, v in replies.items()}})

    # The core

    def line(self, value):
        with open(os.path.join(self.box, f"events-{self.stream}"), "a", encoding="utf-8") as f:
            f.write(json.dumps(value) + "\n")

    def terminals(self, *recs):
        self.now = {r["address"]: r for r in recs}
        self.put("terminals.json", self.now)

    def connect(self, *recs):
        """The snapshot a new `hc events` starts with."""
        self.terminals(*recs)
        self.line({"seq": 1, "terminals": list(recs)})

    def missed(self, *recs):
        self.terminals(*recs)
        self.line({"jsonrpc": "2.0", "method": "missed", "params": {"seq": 9, "terminals": list(recs)}})

    def disconnect(self):
        """`hc events` ends, as on a core restart."""
        open(os.path.join(self.box, f"ended-{self.stream}"), "w").close()
        self.stream += 1

    def event(self, address, typ, data):
        self.line({"jsonrpc": "2.0", "method": "event", "params": {"type": typ, "terminal": address, "data": data, "seq": 2}})

    def says(self, address, word):
        """A status change, with the `turn` event herdr sends after it."""
        rec = self.now[address]
        was = (rec["status"] or {}).get("state")
        rec["status"], rec["status_ms"] = {"state": word}, int(time.time() * 1000)
        ended = was == "working" and word != "working"
        rec["turn"] += ended
        self.put("terminals.json", self.now)
        self.event(address, "status", {"status": rec["status"], "records": {}, "reported": True})
        if ended:
            self.event(address, "turn", {"turn": rec["turn"], "state": word})

    def screens(self, **by_address):
        self.put("screens.json", by_address)

    # The service

    def start(self, retries="0.1,0.1,0.1", launch=LAUNCH, stdout=None):
        self.log = open(os.path.join(self.box, "log"), "a", encoding="utf-8")
        self.addCleanup(self.log.close)
        self.service = subprocess.Popen([sys.executable, "-c", launch, SCRIPT, retries], env=self.env,
                                        stdout=stdout or self.log, stderr=self.log, start_new_session=True)

    def stop(self):
        """As systemd stops it: everything it started goes too."""
        if self.service:
            with contextlib.suppress(ProcessLookupError):
                os.killpg(self.service.pid, 15)
            self.service.wait()
            self.service = None

    # What happened

    def requests(self):
        try:
            with open(os.path.join(self.box, "pushes"), encoding="utf-8") as f:
                return [json.loads(l) for l in f if l.endswith("\n")]
        except OSError:
            return []

    def arrived(self):
        """(address, title) of what reached a phone."""
        return [(r["payload"]["herdr"]["t"], r["payload"]["aps"]["alert"]["title"]) for r in self.requests() if r["code"] == 200]

    def until(self, test, what, seconds=10):
        end = time.monotonic() + seconds
        while time.monotonic() < end:
            value = test()
            if value:
                return value
            time.sleep(0.01)
        with open(os.path.join(self.box, "log"), encoding="utf-8") as f:
            self.fail(f"no {what} after {seconds}s; arrived: {self.arrived()}; log:\n{f.read()}")

    def arrives(self, *expected):
        """Exactly these pushes, in order."""
        self.until(lambda: len(self.arrived()) >= len(expected), f"{len(expected)} pushes")
        self.assertEqual(self.arrived(), list(expected))

    def arrive(self, *expected):
        """These, in any order: agents on other machines have their own thread."""
        self.until(lambda: len(self.arrived()) >= len(expected), f"{len(expected)} pushes")
        self.assertEqual(sorted(self.arrived()), sorted(expected))

    def heard(self, address, word, turn=None):
        """The service has taken this in and has nothing left to send about it."""
        def test():
            told = self.state()["agents"].get(address)
            return told and told[0] == word and turn in (None, told[1])
        self.until(test, f"{address} {word} in the state file")

    def restart(self):
        """Stops the service, and leaves a new `hc events` for the next one."""
        self.stop()
        self.disconnect()


NEEDS, DONE = "Checkout needs you", "Checkout finished"


class NoLostChanges(Box):
    def test_events_push_once_each(self):
        self.start()
        self.connect(agent("t1", "working"))
        self.says("t1", "blocked")
        self.arrives(("t1", NEEDS))
        self.says("t1", "working")
        self.says("t1", "idle")
        self.arrives(("t1", NEEDS), ("t1", DONE))

    def test_change_while_hc_events_restarts(self):
        self.start()
        self.connect(agent("t1", "working", turn=3), agent("t2", "working"), agent("t3", "blocked"), agent("t4", "idle", turn=1))
        self.heard("t1", "working")
        self.disconnect()
        now = int(time.time() * 1000)
        self.connect(agent("t1", "blocked", turn=4), agent("t2", "idle", turn=1, status_ms=now), agent("t3", "blocked"), agent("t4", "idle", turn=1))
        self.heard("t1", "blocked")
        self.heard("t2", "idle")
        self.arrives(("t1", NEEDS), ("t2", DONE))

    def test_change_during_missed(self):
        self.start()
        self.connect(agent("t1", "working"), agent("t2", "blocked", turn=1))
        self.heard("t1", "working")
        self.missed(agent("t1", "blocked", turn=1), agent("t2", "blocked", turn=1))
        self.heard("t1", "blocked")
        self.missed(agent("t1", "blocked", turn=1), agent("t2", "blocked", turn=1))
        self.says("t2", "working")
        self.says("t2", "idle")
        self.arrives(("t1", NEEDS), ("t2", DONE))

    def test_a_turn_hidden_by_the_same_word(self):
        """Answered at the desk, worked on, and waiting again: two different questions."""
        self.start()
        self.connect(agent("t1", "blocked", turn=1), agent("t2", "idle", turn=5))
        self.heard("t2", "idle")
        now = int(time.time() * 1000)
        self.missed(agent("t1", "blocked", turn=2, status_ms=now), agent("t2", "idle", turn=6, status_ms=now))
        self.arrives(("t1", NEEDS), ("t2", DONE))

    def test_no_duplicate_when_the_turn_event_is_lost(self):
        self.start()
        self.connect(agent("t1", "working", turn=1))
        self.event("t1", "status", {"status": {"state": "blocked"}})
        self.now["t1"].update(status={"state": "blocked"}, turn=2)
        self.put("terminals.json", self.now)
        self.arrives(("t1", NEEDS))
        self.disconnect()
        self.connect(agent("t1", "blocked", turn=2), agent("t2", "working"))
        self.says("t2", "idle")
        self.arrives(("t1", NEEDS), ("t2", DONE))

    def test_first_start_is_quiet_about_what_already_waits(self):
        self.start()
        self.connect(agent("t1", "blocked", turn=2), agent("t2", "idle", turn=9), agent("t3", "working"))
        self.says("t3", "blocked")
        self.arrives(("t3", NEEDS))

    def test_service_restart_pushes_only_what_changed_meanwhile(self):
        self.start()
        self.connect(agent("t1", "blocked", turn=1), agent("t2", "working"), agent("t3", "working"))
        self.heard("t3", "working")
        self.restart()
        # t2 began waiting while the service was down; t3 finished hours ago; t4 is new.
        now = int(time.time() * 1000)
        self.connect(agent("t1", "blocked", turn=1), agent("t2", "blocked", turn=1), agent("t3", "idle", turn=1),
                     agent("t4", "blocked", turn=1, status_ms=now))
        self.start()
        self.arrives(("t2", NEEDS), ("t4", NEEDS))
        self.heard("t3", "idle")
        self.heard("t4", "blocked")
        self.restart()
        self.connect(*self.now.values())
        self.start()
        self.says("t2", "working")
        self.says("t2", "idle")
        self.arrives(("t2", NEEDS), ("t4", NEEDS), ("t2", DONE))

    def test_unsent_push_survives_a_service_restart(self):
        self.apple(**{"sandbox__" + PHONE: [[0, None]]})
        self.start(retries="30")
        self.connect(agent("t1", "working"))
        self.says("t1", "blocked")
        self.until(self.requests, "attempt")
        self.assertEqual(self.state()["agents"]["t1"][0], "working")
        self.restart()
        self.apple()
        self.connect(*self.now.values())
        self.start()
        self.arrives(("t1", NEEDS))

    def test_a_new_core_starts_over(self):
        """Its t1 is another agent, not the t1 we knew."""
        self.start()
        self.connect(agent("t1", "working"))
        self.heard("t1", "working")
        self.disconnect()
        self.put("core.json", {"id": "beef" * 8, "name": "devbox"})
        self.connect(agent("t1", "blocked", turn=1), agent("t2", "working"))
        self.says("t2", "blocked")
        self.arrives(("t2", NEEDS))
        self.assertEqual(self.requests()[0]["payload"]["herdr"]["core"], "beef" * 8)

    def test_agents_on_another_machine(self):
        """Known ones are compared when their machine is back; a machine we first meet is quiet."""
        self.start()
        self.connect(agent("t1", "idle"), agent("gpu/t1", "working"))
        self.heard("gpu/t1", "working")
        self.disconnect()
        self.connect(agent("t1", "idle"))
        for a in ("new/t1", "new/t2"):
            self.now[a] = agent(a, "blocked", turn=1)
            self.event(a, "created", self.now[a])
        self.now["gpu/t1"] = agent("gpu/t1", "blocked", turn=1)
        self.put("terminals.json", self.now)
        self.event("gpu/t1", "created", self.now["gpu/t1"])
        self.arrives(("gpu/t1", NEEDS))
        self.assertEqual(self.requests()[0]["payload"]["herdr"]["core"], CORE)

    def test_finished_on_another_machine_during_a_restart(self):
        """The core's copy keeps an old time, or none; only the other machine has the real one."""
        now = int(time.time() * 1000)
        names = ("gpu/new", "gpu/none", "gpu/old", "gpu/gone")
        self.start()
        self.connect(*(agent(a, "working") for a in names), agent("t1", "working"))
        self.heard("t1", "working")
        self.disconnect()
        copies = [agent(a, "idle", turn=1, status_ms=None if a == "gpu/none" else OLD) for a in names]
        self.terminals(agent("gpu/new", "idle", turn=1, status_ms=now), agent("gpu/none", "idle", turn=1, status_ms=now),
                       agent("gpu/old", "idle", turn=1, status_ms=OLD), agent("t1", "working"))
        self.line({"seq": 1, "terminals": copies + [agent("t1", "working")]})
        self.says("t1", "idle")
        # gpu/gone can't be asked: sent, rather than lost.
        self.arrive(("gpu/new", DONE), ("gpu/none", DONE), ("gpu/gone", DONE), ("t1", DONE))
        self.heard("gpu/old", "idle")

    def test_new_agent_on_another_machine_during_a_restart(self):
        self.start()
        self.connect(agent("gpu/t1", "idle"), agent("t1", "working"))
        self.heard("gpu/t1", "idle")
        self.disconnect()
        now = int(time.time() * 1000)
        self.connect(agent("gpu/t1", "idle"), agent("t1", "working"), agent("gpu/t2", "blocked", turn=1, created_ms=now, status_ms=None),
                     agent("gpu/t3", "blocked", turn=1, created_ms=OLD))
        self.says("t1", "idle")
        self.arrive(("gpu/t2", NEEDS), ("t1", DONE))

    def test_a_wrong_entry_in_the_state_file_is_skipped(self):
        state = {"core": CORE, "since": {"": OLD, "gpu": "x"}, "agents": {
            "t1": [["blocked"], 1], "t2": ["idle", "1"], "t3": [{}, 0], "t4": 3, "t5": ["idle"], "t6": ["idle", True], "ok": ["working", 0]}}
        self.write("notify-state.json", state)
        self.start()
        self.connect(*(agent(f"t{i}", "idle") for i in range(1, 7)), agent("ok", "blocked", turn=1))
        self.arrives(("ok", NEEDS))
        self.heard("t1", "idle", 0)
        self.assertIsNone(self.service.poll())

    def test_bad_settings(self):
        m = load_script(self.home)
        m.log = lambda *a: None
        both = ["blocked", "done"]
        for on, want in ((None, both), ("blocked", both), (3, both), ({}, both), (["nope"], both), ([["done"]], both),
                         ([], []), (["done"], ["done"]), (["blocked", "nope"], ["blocked"])):
            self.write("notify.json", {"on": on})
            self.assertEqual(m.config()["on"], want, on)
        m.read_screen = lambda a: fixture("bash-short-80")
        for detail in ("false", "true", 0, 1, None, [], False):
            self.write("notify.json", {"detail": detail})
            p = m.make_payload("blocked", agent("t1", "blocked"), m.Core(), m.config())
            self.assertEqual(p["aps"]["alert"]["body"], "Waiting for your answer", detail)
        for text, shown in (('{"detail": true}', True), ("{}", True), ('{"detail": false,}', False), ("[]", False)):
            with open(os.path.join(self.dir, "notify.json"), "w") as f:
                f.write(text)
            p = m.make_payload("blocked", agent("t1", "blocked"), m.Core(), m.config())
            self.assertEqual("build.log" in p["aps"]["alert"]["body"], shown, text)

    def test_null_on_does_not_stop_the_pushes(self):
        self.write("notify.json", {"on": None})
        self.start()
        self.connect(agent("t1", "working"))
        self.says("t1", "blocked")
        self.arrives(("t1", NEEDS))

    def test_config_still_works(self):
        self.write("notify.json", {"on": ["blocked"]})
        self.start()
        self.connect(agent("t1", "working"), agent("t2", "working", parent="t1"), agent("t3", "working"))
        self.says("t1", "idle")
        self.says("t2", "blocked")
        self.says("t3", "blocked")
        self.arrives(("t3", NEEDS))
        self.heard("t3", "blocked")
        self.stop()
        os.remove(os.path.join(self.box, "pushes"))
        self.disconnect()
        self.write("notify.json", {"subagents": True})
        self.connect(agent("t1", "idle", turn=1), agent("t2", "working", turn=1, parent="t1"), agent("t3", "blocked", turn=1))
        self.start()
        self.says("t2", "blocked")
        self.arrives(("t2", NEEDS))

    def test_the_state_file_is_private_and_small(self):
        self.start()
        self.connect(agent("t1", "idle", title="Secret plan"))
        self.heard("t1", "idle")
        path = os.path.join(self.dir, "notify-state.json")
        self.assertEqual(stat.S_IMODE(os.stat(path).st_mode), 0o600)
        self.assertEqual(self.state()["agents"], {"t1": ["idle", 0]})
        with open(path) as f:
            self.assertNotIn("Secret", f.read())

    def test_a_broken_state_file_is_a_first_start(self):
        for text in ("{", "[]", '{"agents": {"t1": 3}, "since": {}}'):
            with open(os.path.join(self.dir, "notify-state.json"), "w") as f:
                f.write(text)
            m = load_script(self.home)
            core = m.Core()
            self.assertEqual(m.Watcher(m.Sender(None, {}, core), {}, core).told, {})


class Sending(Box):
    def test_slow_sends_and_reads_never_hold_up_events(self):
        self.apple(delay=0.6)
        self.put("read-delay.json", 0.4)
        self.start()
        self.connect(agent("t1", "working"), agent("t2", "working"), agent("t3", "working"))
        self.says("t1", "blocked")
        self.until(lambda: ["read", "t1", "--lines", "0"] in self.calls(), "screen read")
        began = time.monotonic()
        for _ in range(150):
            self.says("t2", "blocked")
            self.says("t2", "working")
        self.says("t3", "blocked")
        self.says("t2", "blocked")
        # Everything after the 300 events is known while the first push is still on its way.
        self.event("t9", "created", agent("t9", "idle"))
        self.heard("t9", "idle")
        self.assertEqual(self.arrived(), [])
        self.assertLess(time.monotonic() - began, 1.0)
        # One push per agent, for how things are now.
        self.arrives(("t1", NEEDS), ("t3", NEEDS), ("t2", NEEDS))

    def calls(self):
        with contextlib.suppress(OSError):
            with open(os.path.join(self.box, "hc.log")) as f:
                return [json.loads(l) for l in f if l.endswith("\n")]
        return []

    def test_a_log_that_cannot_be_written_does_not_stop_the_pushes(self):
        self.apple(**{"sandbox__" + PHONE: [[503, None], [200, None]]})
        read, write = os.pipe()
        os.close(read)  # every write fails, as on a full disk
        self.start(stdout=write)
        os.close(write)
        self.connect(agent("t1", "working"), agent("t2", "working"))
        self.says("t1", "blocked")
        self.arrives(("t1", NEEDS))
        self.says("t2", "blocked")
        self.arrives(("t1", NEEDS), ("t2", NEEDS))
        self.assertIsNone(self.service.poll())

    def test_a_dead_sender_ends_the_service_and_the_push_is_kept(self):
        broken = LAUNCH.replace("m.run()", "m.Sender.attempt = lambda self, job: sys.exit('broken')\nm.run()")
        self.start(launch=broken)
        self.connect(agent("t1", "working"))
        self.says("t1", "blocked")
        self.until(lambda: self.service.poll() is not None, "exit")
        self.assertEqual(self.service.returncode, 1)
        self.restart()
        self.connect(*self.now.values())
        self.start()  # as systemd does
        self.arrives(("t1", NEEDS))

    def test_the_queue_is_bounded(self):
        m = load_script(self.home)
        m.log = lambda *a: None
        sender = m.Sender(None, {}, m.Core())
        for i in range(m.QUEUE + 5):
            sender.put(m.Job("done", f"t{i}", agent(f"t{i}")))
        self.assertEqual(len(sender.jobs), m.QUEUE)
        self.assertNotIn("t4", sender.jobs)
        self.assertIn("t5", sender.jobs)

    def test_retries_network_errors_429_and_5xx(self):
        self.apple(**{"sandbox__" + PHONE: [[0, None], [429, {"reason": "TooManyRequests"}], [503, {"reason": "ServiceUnavailable"}], [200, None]]})
        self.start(retries="0.1,0.2,0.4")
        self.connect(agent("t1", "working"))
        self.says("t1", "blocked")
        self.arrives(("t1", NEEDS))
        self.heard("t1", "blocked")
        r = self.requests()
        self.assertEqual([x["code"] for x in r], [0, 429, 503, 200])
        self.assertGreater(r[3]["at"] - r[2]["at"], r[1]["at"] - r[0]["at"])

    def test_gives_up_after_a_few_tries_and_on_final_answers(self):
        self.apple(**{"sandbox__" + PHONE: [[500, None]]})
        self.start()
        self.connect(agent("t1", "working"), agent("t2", "working"))
        self.says("t1", "blocked")
        self.heard("t1", "blocked")
        self.assertEqual(len(self.requests()), 4)
        self.apple(**{"sandbox__" + PHONE: [[400, {"reason": "PayloadEmpty"}]]})
        self.says("t2", "blocked")
        self.heard("t2", "blocked")
        self.assertEqual(len(self.requests()), 5)

    def test_a_retry_reaches_only_the_phone_that_missed_it(self):
        self.phone(TABLET, name="Tablet")
        self.apple(**{"sandbox__" + PHONE: [[503, None], [200, None]]})
        self.start()
        self.connect(agent("t1", "working"))
        self.says("t1", "blocked")
        self.heard("t1", "blocked")
        self.assertEqual(sorted(r["url"][-4:] for r in self.requests() if r["code"] == 200), ["aaaa", "bbbb"])
        self.assertEqual(len(self.requests()), 3)

    def test_one_failing_push_does_not_hold_up_another_agent(self):
        self.apple(**{"sandbox__" + PHONE: [[503, None], [200, None]]})
        self.start(retries="1")
        self.connect(agent("t1", "working"), agent("t2", "working"))
        self.says("t1", "blocked")
        self.until(self.requests, "attempt")
        self.says("t2", "blocked")
        self.arrives(("t2", NEEDS), ("t1", NEEDS))

    def test_no_retry_once_answered(self):
        self.apple(**{"sandbox__" + PHONE: [[503, None], [200, None]]})
        self.start(retries="0.5")
        self.connect(agent("t1", "working"), agent("t2", "working"))
        self.says("t1", "blocked")
        self.until(self.requests, "attempt")
        self.says("t1", "working")
        self.heard("t1", "working")
        time.sleep(0.7)
        self.says("t2", "idle")
        self.arrives(("t2", DONE))

    def test_asks_the_core_before_sending(self):
        """The core already knows it was answered, though the event hasn't come."""
        self.start()
        self.connect(agent("t1", "working"), agent("t2", "working"))
        self.now["t1"]["status"] = {"state": "working"}
        self.event("t1", "status", {"status": {"state": "blocked"}})
        self.heard("t1", "blocked")
        self.says("t2", "blocked")
        self.arrives(("t2", NEEDS))

    def test_a_late_finished_is_dropped_if_it_works_again(self):
        self.apple(**{"sandbox__" + PHONE: [[503, None], [200, None]]})
        self.start(retries="0.4")
        self.connect(agent("t1", "working"), agent("t2", "working"))
        self.says("t1", "idle")
        self.until(self.requests, "attempt")
        self.says("t1", "working")
        self.heard("t1", "working")
        self.says("t2", "idle")
        self.arrives(("t2", DONE))


    def test_an_error_after_sending_does_not_send_again(self):
        """The push is out: ending the service here would repeat it at every start."""
        broken = LAUNCH.replace("m.run()", """
def settle(self, address):
    if address == "t1": raise RuntimeError("no")
    real(self, address)
real, m.Watcher.settle = m.Watcher.settle, settle
m.run()""")
        self.start(launch=broken)
        self.connect(agent("t1", "working"), agent("t2", "working"))
        self.says("t1", "blocked")
        self.arrives(("t1", NEEDS))
        self.says("t2", "blocked")
        self.arrives(("t1", NEEDS), ("t2", NEEDS))
        self.assertIsNone(self.service.poll())

    def test_a_slow_machine_holds_up_only_its_own_agents(self):
        far = [f"other/t{i}" for i in range(1, 4)]
        self.put("get-delay.json", {a: 1.5 for a in far})
        self.start()
        self.connect(agent("t1", "working"), *[agent(a, "working") for a in far])
        self.heard("t1", "working")
        # They finished during a gap, so their machine is asked how long ago.
        self.missed(agent("t1", "working"), *[agent(a, "idle", turn=1) for a in far])
        self.until(lambda: ["get", far[0]] in self.calls(), "question")
        began = time.monotonic()
        self.says("t1", "blocked")
        self.arrives(("t1", NEEDS))
        self.assertLess(time.monotonic() - began, 1.2)

    def test_needs_you_goes_first(self):
        m = load_script(self.home)
        sender = m.Sender(None, {}, m.Core())
        for kind, address in (("done", "t1"), ("done", "other/t1"), ("blocked", "t2"), ("blocked", "other/t2")):
            sender.put(m.Job(kind, address, agent(address)))
        self.assertEqual([sender.next(afar)[0].address for afar in (False, True)], ["t2", "other/t2"])


class DeadTokens(Box):
    BAD = [400, {"reason": "BadDeviceToken"}]

    def push(self, **replies):
        self.apple(**replies)
        self.start()
        self.connect(agent("t1", "working"))
        self.says("t1", "blocked")
        self.heard("t1", "blocked")
        self.stop()

    def test_410_deletes_only_that_phone(self):
        self.phone(TABLET, name="Tablet")
        self.push(**{"sandbox__" + PHONE: [[410, {"reason": "Unregistered", "timestamp": 1_800_000_000_000}]]})
        self.assertIsNone(self.device())
        self.assertIsNotNone(self.device("Tablet"))
        self.assertEqual(self.arrived(), [("t1", NEEDS)])

    def test_410_keeps_a_phone_that_registered_since(self):
        self.push(**{"sandbox__" + PHONE: [[410, {"reason": "Unregistered", "timestamp": 1_600_000_000_000}]]})
        self.assertEqual(self.device()["problem"], "Unregistered")

    def test_bad_token_on_both_services_is_deleted(self):
        self.push(**{"sandbox__" + PHONE: [self.BAD], "production__" + PHONE: [self.BAD]})
        self.assertIsNone(self.device())
        self.assertEqual(len(self.requests()), 2)

    def test_wrong_environment_is_corrected_not_deleted(self):
        for env, right in (("sandbox", "production"), ("production", "sandbox")):
            with self.subTest(env):
                self.phone(PHONE, env=env)
                m = load_script(self.home)
                m.log = lambda *a: None
                apns, asked = m.APNs(), []

                def post(env, token, payload, collapse):
                    asked.append(env)
                    return m.Reply(200, "", None) if env == right else m.Reply(400, "BadDeviceToken", None)
                apns.post = post
                (path, d), = apns.devices()
                self.assertEqual(apns.deliver(path, d, {}), "ok")
                self.assertEqual(asked, [env, right])
                self.assertEqual((self.device()["env"], self.device()["token"]), (right, PHONE))

    def test_bad_token_is_only_marked_when_the_other_service_cannot_say(self):
        for other in ([403, {"reason": "BadEnvironmentKeyInToken"}], [503, None], [0, None]):
            with self.subTest(other):
                self.phone(PHONE)
                with contextlib.suppress(OSError):
                    os.remove(os.path.join(self.dir, "notify-state.json"))
                self.push(**{"sandbox__" + PHONE: [self.BAD], "production__" + PHONE: [other]})
                self.assertEqual((self.device()["token"], self.device()["problem"]), (PHONE, "BadDeviceToken"))
                self.disconnect()

    def test_a_registration_written_meanwhile_is_kept(self):
        m = load_script(self.home)
        m.log = lambda *a: None
        apns = m.APNs()
        (path, d), = apns.devices()
        self.phone(TABLET)  # the app hands over a new token during the request
        apns.post = lambda *a: m.Reply(410, "Unregistered", None)
        self.assertEqual(apns.deliver(path, d, {}), "failed")
        self.assertEqual(self.device()["token"], TABLET)

    def test_other_errors_never_delete(self):
        m = load_script(self.home)
        m.log = lambda *a: None
        apns = m.APNs()
        for code, reason in ((400, "DeviceTokenNotForTopic"), (400, "TopicDisallowed"), (403, "InvalidProviderToken"), (404, "BadPath"), (0, "")):
            (path, d), = apns.devices()
            apns.post = lambda *a: m.Reply(code, reason, None)
            apns.deliver(path, d, {})
            self.assertEqual(self.device()["token"], PHONE, reason)


class Payload(Box):
    def test_names_the_machine_and_keeps_t(self):
        self.screens(t1=fixture("bash-short-80"))
        self.start()
        self.connect(agent("t1", "working"))
        self.says("t1", "blocked")
        self.arrives(("t1", NEEDS))
        r = self.requests()[0]
        self.assertEqual(r["payload"]["herdr"], {"t": "t1", "core": CORE, "name": "devbox"})
        aps = r["payload"]["aps"]
        self.assertEqual(aps["thread-id"], CORE + ":t1")
        self.assertIn(f"apns-collapse-id: {CORE}:t1", r["headers"])
        self.assertEqual(aps["alert"]["subtitle"], "webapp")
        self.assertEqual(aps["alert"]["body"], "Do you want to proceed?\nBash command · Run shell command\ntouch build.log\n"
                         "1. Yes  ·  2. Yes, and always allow access to /privat…  ·  3. Yes, and switch to auto mode · auto mod…  ·  4. No")

    def test_pushes_without_a_core_id(self):
        os.remove(os.path.join(self.box, "core.json"))
        self.start()
        self.connect(agent("t1", "working"))
        self.says("t1", "blocked")
        self.arrives(("t1", NEEDS))
        self.assertEqual(self.requests()[0]["payload"]["herdr"], {"t": "t1"})
        self.assertEqual(self.requests()[0]["payload"]["aps"]["thread-id"], "t1")

    def test_ids_fit_64_bytes_and_stay_distinct(self):
        m = load_script(self.home)
        self.assertEqual(m.push_id(CORE, "box/t12"), CORE + ":box/t12")
        long = [m.push_id(c, a) for c in (CORE, "beef" * 8) for a in ("x" * 60 + "/t1", "x" * 60 + "/t2", "bücher/t1", "a\r\nb/t1")]
        self.assertEqual(len(set(long)), len(long))
        for i in long:
            self.assertRegex(i, r"\A[!-~]{1,64}\Z")

    def test_detail_off_keeps_the_screen_and_title_off_the_lock_screen(self):
        self.write("notify.json", {"detail": False})
        self.screens(t1=fixture("bash-short-80"))
        self.start()
        self.connect(agent("t1", "working", title="Secret plan"))
        self.says("t1", "blocked")
        self.arrives(("t1", NEEDS))
        self.says("t1", "idle")
        self.arrives(("t1", NEEDS), ("t1", DONE))
        self.assertEqual([r["payload"]["aps"]["alert"]["body"] for r in self.requests()], ["Waiting for your answer", "Ready for you"])
        with open(os.path.join(self.box, "hc.log")) as f:
            self.assertNotIn('"read"', f.read())

    def test_detail_off_never_uses_the_title_as_a_name(self):
        """In nothing that is sent or logged, on the first try or a retry."""
        self.write("notify.json", {"detail": False})
        self.apple(**{"sandbox__" + PHONE: [[503, None], [200, None]]})
        places = {"t1": ("webapp / 2", "webapp"), "t2": (None, "Agent"), "t3": (" / 2", "Agent"), "t4": ("webapp / Checkout", "Checkout")}
        self.start()
        self.connect(*(agent(a, "working", title="Secret plan", labels={"where": w} if w else {}) for a, (w, _) in places.items()))
        expected = []
        for word, says in (("blocked", "needs you"), ("idle", "finished")):
            for a, (_, name) in places.items():
                self.event(a, "title", {"title": "Secret plan, step 2"})
                self.says(a, word)
                expected.append((a, f"{name} {says}"))
                self.arrives(*expected)
                self.heard(a, word)
        self.assertEqual([r["code"] for r in self.requests()].count(503), 1)
        subtitles = {r["payload"]["herdr"]["t"]: r["payload"]["aps"]["alert"].get("subtitle") for r in self.requests()}
        self.assertEqual(subtitles, {"t1": None, "t2": None, "t3": None, "t4": "webapp"})
        self.assertNotIn("Secret", json.dumps(self.requests()))
        for path in (os.path.join(self.box, "log"), os.path.join(self.dir, "notify-state.json")):
            with open(path, encoding="utf-8") as f:
                self.assertNotIn("Secret", f.read())

    def test_with_detail_the_title_still_names_an_unnamed_tab(self):
        m = load_script(self.home)
        self.assertEqual(m.label(agent("t1", name="2", title="Fix login")), ("Fix login", "webapp"))
        self.assertEqual(m.label(agent("t1", title="Fix login", labels={})), ("Fix login", None))

    def test_never_over_apples_size_limit(self):
        m = load_script(self.home)
        screen = fixture("bash-short-80").replace("touch build.log", "\n ".join(["😀" * 300] * 5)).replace("4. No", "4. " + "😀" * 300)
        m.read_screen = lambda a: screen
        p = m.make_payload("blocked", agent("t1", "blocked", name="😀" * 500), m.Core(CORE, "😀" * 500), {})
        self.assertLessEqual(len(json.dumps(p, ensure_ascii=False).encode()), 4096)
        self.assertIn("Do you want to proceed?", p["aps"]["alert"]["body"])


class Secrets(Box):
    def test_nothing_private_on_the_command_line(self):
        self.screens(t1=fixture("bash-short-80"))
        self.start()
        self.connect(agent("t1", "working"))
        self.says("t1", "blocked")
        self.arrives(("t1", NEEDS))
        r = self.requests()[0]
        self.assertIn("authorization: bearer test.jwt.secret", r["headers"])
        argv = " ".join(r["argv"])
        for private in ("bearer", "test.jwt.secret", PHONE, "build.log", "com.example"):
            self.assertNotIn(private, argv)

    @unittest.skipUnless(shutil.which("curl"), "no curl")
    def test_real_curl_reads_the_config(self):
        """Quoting, against a server in this process."""
        got = {}

        class Handler(BaseHTTPRequestHandler):
            def do_POST(self):
                got.update(path=self.path, headers=dict(self.headers), body=self.rfile.read(int(self.headers["Content-Length"])))
                answer = b'{"reason": "BadDeviceToken"}'
                self.send_response(400)
                self.send_header("Content-Length", str(len(answer)))
                self.end_headers()
                self.wfile.write(answer)

            def log_message(self, *a):
                pass

        server = HTTPServer(("127.0.0.1", 0), Handler)
        self.addCleanup(server.server_close)
        thread = threading.Thread(target=server.handle_request, daemon=True)
        thread.start()
        m = load_script(self.home)
        m.HOSTS["sandbox"] = f"http://127.0.0.1:{server.server_port}"
        apns = m.APNs()
        apns.token = lambda: "a.b.c"
        payload = {"body": 'quote " backslash \\ line\nbreak\ttab # é 日本 😀 @file \\n'}
        r = apns.post("sandbox", PHONE, payload, "id:t1")
        thread.join(5)
        self.assertEqual((r.code, r.reason), (400, "BadDeviceToken"))
        self.assertEqual(json.loads(got["body"]), payload)
        self.assertEqual(got["path"], "/3/device/" + PHONE)
        headers = {k.lower(): v for k, v in got["headers"].items()}
        self.assertEqual((headers["authorization"], headers["apns-collapse-id"]), ("bearer a.b.c", "id:t1"))


class Flags(Box):
    def flag(self, *args):
        return subprocess.run([sys.executable, SCRIPT, *args], env=self.env, capture_output=True, text=True, timeout=20)

    def test_version(self):
        r = self.flag("--version")
        self.assertRegex(r.stdout, r"\Aherdr-notify \d+\.\d+\.\d+\n\Z")
        # The app can read it without running the file (a box may still have one without the flag).
        with open(SCRIPT, encoding="utf-8") as f:
            self.assertEqual(re.findall(r'^VERSION = "(.+)"$', f.read(), re.M), [r.stdout.split()[1]])

    def test_an_unknown_flag_does_not_start_a_second_service(self):
        self.assertNotEqual(self.flag("--nope").returncode, 0)

    @unittest.skipUnless(shutil.which("openssl"), "no openssl")
    def test_test_flag_signs_and_sends(self):
        key = os.path.join(self.dir, "AuthKey.p8")
        subprocess.run(["openssl", "genpkey", "-algorithm", "EC", "-pkeyopt", "ec_paramgen_curve:P-256", "-out", key],
                       check=True, capture_output=True)
        r = self.flag("--test")
        self.assertEqual((r.returncode, r.stdout.strip()), (0, "sent"), r.stderr)
        jwt = next(h for h in self.requests()[0]["headers"] if h.startswith("authorization")).split()[-1]
        self.assertRegex(jwt, r"\A[\w-]+\.[\w-]+\.[\w-]{86}\Z")

    def test_test_flag_reports_a_refusal(self):
        self.apple(**{"sandbox__" + PHONE: [[403, {"reason": "InvalidProviderToken"}]]})
        r = subprocess.run([sys.executable, "-c", LAUNCH.replace("m.run()", "m.test()"), SCRIPT, "1"], env=self.env, capture_output=True, text=True)
        self.assertEqual(r.returncode, 1)
        self.assertIn("InvalidProviderToken", r.stdout)

    def test_test_flag_without_phones_still_succeeds(self):
        os.remove(os.path.join(self.dir, "devices/Phone.json"))
        self.assertEqual(self.flag("--test").returncode, 0)


# ---------------------------------------------------------------- dialogs

RULE, DASHES = "─" * 60, "╌" * 60


def permission(command, options=" ❯ 1. Yes\n   2. No", footer=" tab to amend · esc to cancel"):
    return (f"⏺ Running it now.\n\n{RULE}\n Bash command\n\n{DASHES}\n {command}\n{DASHES}\n\n"
            f" Do you want to proceed?\n{options}\n\n{footer}\n")


BASH_OPTIONS = [("Yes", ""), ("Yes, and always allow access to /private/tmp/webapp from this project", ""),
                ("Yes, and switch to auto mode · auto mode handles these prompts for you", ""), ("No", "")]
PLAN = ("Would you like to proceed?",
        ["Ready to code?", "Context: greet()", "Change: in src/greet.js", "Verify: import greet", "returns Hi, Sam."],
        [("Yes, and use auto mode", ""), ("Yes, manually approve edits", ""),
         ("Tell Claude what to change", "shift+tab to approve with this feedback")])
# The same expectations as AgentDialogTests.swift: question, parts of the detail, options, highlighted.
EXPECTED = {
    "bash-short": ("Do you want to proceed?", ["Bash command", "Run shell command", "touch build.log"], BASH_OPTIONS, 0),
    "bash-long": ("Do you want to proceed?", ["Bash command", "echo alpha bravo", "november oscar papa", "tango > words.txt"], BASH_OPTIONS, 0),
    "file-edit": ("Do you want to make this edit to greet.js?",
                  ["Edit file", "src/greet.js", '2 -  return "Hello " + name;', '2 +  return "Hi there, " + name;'],
                  [("Yes", ""), ("Yes, and switch to accept edits (auto-approve file edits and common file commands) for this session (shift+tab)", ""), ("No", "")], 0),
    "plan": PLAN + (0,),
    "plan-option3": PLAN + (2,),
    "question-described": ("Which database should we use?", ["Ask · Storage"],
                           [("Postgres", "Runs on the box already"), ("SQLite", "One file, no server"),
                            ("Redis", "Fast, but keeps data in memory"), ("Type something else", "")], 0),
    "question-wrapped": ("How should we roll out the new checkout page, given that the old one still has to work for saved carts?",
                         ["Ask · Release"],
                         [("Ship it to everyone at once and keep the old page behind a hidden link for one more release",
                           "Simplest, but a mistake reaches every visitor"),
                          ("Ship it to one in ten visitors first, then widen the share each day while errors stay low",
                           "Slower, and both pages must work side by side for about two weeks"),
                          ("Wait", "Do nothing yet"), ("Type something else", "")], 0),
    "question-two": ("Which accent color?", ["Color", "Font", "Submit"],
                     [("Blue", "Calm"), ("Orange", "Loud"), ("Type something else", "")], 0),
    "question-free-text": ("Which theme?", ["Planning: ", "Ask · Theme"],
                           [("Light", "Bright"), ("Dark", "Dim"), ("Type something else", "")], 2),
}
TEXT_ONLY = {"multi-select-80", "multi-select-45", "multi-select-checked-80", "folder-trust-80"}
NO_DIALOG = {"prose-list-80", "prose-list-45", "idle-prompt-80", "idle-plan-mode-80", "idle-plan-mode-45"}


class Dialogs(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.m = load_script(tempfile.gettempdir())

    def body(self, screen):
        return self.m.dialog_text(self.m.read_dialog(screen))

    def test_every_real_screen(self):
        names = sorted(f[:-4] for f in os.listdir(DIALOGS) if f.endswith(".txt"))
        numbered = [n for n in names if n[:-3] in EXPECTED]
        self.assertEqual(set(names) - set(numbered), TEXT_ONLY | NO_DIALOG)
        self.assertEqual((len(names), len(numbered)), (25, 16))
        for name in names:
            with self.subTest(name):
                screen = fixture(name)
                d = self.m.parse_dialog(screen)
                body = self.body(screen)
                self.assertLess(len(body), 700)
                if name in numbered:
                    question, detail, options, highlighted = EXPECTED[name[:-3]]
                    self.assertEqual((d.question, d.options, d.highlighted), (question, options, highlighted))
                    for part in detail:
                        self.assertIn(part, d.detail)
                    for c in "─╌│⏺":
                        self.assertNotIn(c, d.detail)
                    self.assertTrue(body.startswith(question + "\n"))
                    for i in range(len(options)):
                        self.assertIn(f"{i + 1}. {options[i][0][:20]}", body)
                else:
                    self.assertIsNone(d)
                    if name in NO_DIALOG:
                        self.assertIsNone(self.m.read_dialog(screen))
                        self.assertEqual(body, "Waiting for your answer")

    def test_dialogs_without_a_digit_to_press_still_show_their_text(self):
        for name in TEXT_ONLY - {"folder-trust-80"}:
            d = self.m.read_dialog(fixture(name))
            self.assertEqual((d.question, d.options), ("Which checks should run before a release?", []))
            self.assertIn("1. [ ] Lint", d.detail)
            self.assertNotIn("esc to cancel", d.detail)
        body = self.body(fixture("folder-trust-80"))
        self.assertTrue(body.startswith("Trust this folder?\n/private/tmp/webapp\n"))

    def test_refuses_what_is_not_surely_a_dialog(self):
        self.assertEqual(self.m.parse_dialog(permission("npm test")),
                         ("Do you want to proceed?", "Bash command\n\nnpm test", [("Yes", ""), ("No", "")], 0))
        for options in ("   1. Yes\n   2. No", " ❯ 1. Yes\n ❯ 2. No", " ❯ 1. Yes\n   3. No", " ❯ 1. Yes\n   1. No",
                        " ❯ 2. Yes\n   3. No", " ❯ 1. Yes", " ❯ 1. [ ] A\n   2. [✔] B", " ❯ 1. ◯ A\n   2. ◉ B",
                        " ❯ 1. Yes\n   2. Yes, and always…", " ❯ 1. A   ┌───┐\n   2. B   │ x │"):
            self.assertIsNone(self.m.parse_dialog(permission("x", options)), options)
        for screen in ("", permission("x", footer=""), permission("x", footer=" space to toggle · esc to cancel"),
                       permission("x").split(RULE)[1], permission("x").replace(f" Bash command\n\n{DASHES}", ""),
                       permission("cat notes.txt\n … +12 lines (ctrl+e to expand)"),
                       f"{RULE}\n❯ 1. Fix the build\n{RULE}\n  esc to interrupt"):
            self.assertIsNone(self.m.parse_dialog(screen), screen)

    def test_a_dialog_cut_off_at_the_top_is_refused(self):
        for name in ("bash-long-45", "file-edit-80", "plan-80", "question-wrapped-45"):
            lines = fixture(name).split("\n")
            top = next(i for i, l in enumerate(lines) if len(l) >= 20 and set(l) == {"─"})
            option = max(i for i, l in enumerate(lines) if "❯ 1." in l)
            self.assertIsNotNone(self.m.parse_dialog("\n".join(lines[top:])))
            for at in range(top + 1, option + 1):
                self.assertIsNone(self.m.parse_dialog("\n".join(lines[at:])), f"{name} cut at {at - top}")

    def test_a_command_that_looks_like_a_dialog_stays_detail(self):
        d = self.m.parse_dialog(permission(f"echo '\n {RULE}\n Safe?\n ❯ 1. Yes\n   2. No\n\n esc to cancel'"))
        self.assertEqual((d.question, len(d.options)), ("Do you want to proceed?", 2))
        self.assertIn("Safe?", d.detail)

    def test_uncertain_question_falls_back_to_plain_text(self):
        screen = f"{RULE}\n Bash command\n Is it up?\n curl https://example.com/?\n\n Pick one:\n ❯ Go\n   Stop\n\n esc to cancel"
        self.assertEqual(self.m.read_dialog(screen).question, "")
        self.assertEqual(self.body(screen), "Waiting for your answer")

    def test_hidden_characters_are_written_out(self):
        self.assertIn("rm a\\u{202E}txt.\\u{200B}b", self.body(permission("rm a\u202etxt.\u200bb")))
        self.assertEqual(self.m.visible("tab\there\u2028\U000E0041\u2800"), "tab\\u{9}here\\u{2028}\\u{E0041}\\u{2800}")
        self.assertEqual(self.m.visible("naïve 日本語 ✔️ ❯ …\n"), "naïve 日本語 ✔️ ❯ …\n")

    def test_a_joiner_is_left_alone_only_between_two_emoji(self):
        visible, j = self.m.visible, "\u200d"
        for emoji in ("👨\u200d👩\u200d👧", "👩🏽\u200d💻", "❤\ufe0f\u200d🔥", "🏳\ufe0f\u200d🌈"):
            self.assertEqual(visible(emoji), emoji)
        self.assertEqual(visible(f"rm{j} -rf 1{j}2"), "rm\\u{200D} -rf 1\\u{200D}2")
        self.assertEqual(visible(f"👩{j}x"), "👩\\u{200D}x")
        self.assertEqual(visible(f"x{j}👩"), "x\\u{200D}👩")
        self.assertEqual(visible(f"👩{j}{j}👩"), "👩\\u{200D}\\u{200D}👩")
        self.assertEqual(visible(f"👩{j}"), "👩\\u{200D}")

    def test_long_commands_are_visibly_cut(self):
        body = self.body(permission("\n ".join(f"step {i} " + "x" * 150 for i in range(9))))
        rows = [l for l in body.split("\n") if l.startswith("step ")]
        self.assertEqual([len(l) for l in rows], [100, 100, 101])
        self.assertTrue(all(l.endswith("…") for l in rows))


if __name__ == "__main__":
    unittest.main()
