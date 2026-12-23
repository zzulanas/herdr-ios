"""python3 -m unittest discover Tools/herdr-review

Runs in a temporary HOME against a stand-in for hc: never a real herdr core.
The fixtures are shared with ReviewCardTests.swift.
"""
import contextlib
import importlib.machinery
import importlib.util
import io
import json
import os
import socket
import stat
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from pathlib import Path
from unittest import mock

HERE = Path(__file__).resolve().parent
TOOL = HERE / "herdr-review"
FIXTURES = HERE.parent.parent / "Packages/HerdrKit/Tests/HerdrKitTests/Fixtures/reviews"

sys.dont_write_bytecode = True
loader = importlib.machinery.SourceFileLoader("herdr_review", str(TOOL))
hr = importlib.util.module_from_spec(importlib.util.spec_from_loader("herdr_review", loader))
loader.exec_module(hr)

# `hc connect`, with doc.get and doc.set as the core does them: the version must match,
# one writer at a time. What a file named `fail` says makes it misbehave.
FAKE_HC = '''#!%s -S
import fcntl, json, os, sys, time
assert sys.argv[1:] == ["connect"]
root = os.path.dirname(os.path.abspath(__file__))
request = json.loads(sys.stdin.readline())
method, params = request["method"], request["params"]
def fail(mode):
    path = os.path.join(root, "fail")
    return os.path.exists(path) and open(path).read() == mode + " " + method
def reply(**r):
    print(json.dumps(dict(r, jsonrpc="2.0", id=1))); sys.exit()
if fail("silent"):
    sys.exit("error: core is gone")
if fail("refuse"):
    reply(error={"code": -32000, "message": "disk is full", "data": {"kind": "internal"}})
with open(os.path.join(root, "lock"), "w") as lock:
    fcntl.flock(lock, fcntl.LOCK_EX)
    path = os.path.join(root, "doc.json")
    doc = json.load(open(path)) if os.path.exists(path) else {"value": None, "version": 0}
    if method == "server.status":
        reply(result=json.loads(os.environ.get("TEST_STATUS", "null")) or
              {"core": {"id": os.environ.get("TEST_CORE", "c0ffee"), "name": "my-box"}})
    assert params["name"] == "herdr-reviews"
    if method == "doc.get":
        reply(result=doc)
    if params["version"] != doc["version"]:
        reply(error={"code": -32000, "message": "stale", "data": {"kind": "conflict"}})
    doc = {"value": params["value"], "version": doc["version"] + 1}
    with open(path + ".new", "w") as f:
        json.dump(doc, f)
    os.replace(path + ".new", path)
    if fail("lost-reply"):
        sys.exit()
    reply(result={"version": doc["version"]})
''' % sys.executable


def fixture(name):
    return json.loads((FIXTURES / name).read_text())


class Shared(unittest.TestCase):
    """What the Swift tests check too."""

    def reason(self, read, *args):
        with self.assertRaises(hr.Problem) as caught:
            read(*args)
        return str(caught.exception)

    def test_mock_cards(self):
        for name in ("change", "report", "question"):
            data = (FIXTURES / name / "card.json").read_bytes()
            card = hr.read_card(data)
            self.assertEqual(card, json.loads(data))
            self.assertEqual(card["kind"], name)
            self.assertEqual(hr.check_card(json.loads(data))[1], [])

    def test_bad_cards(self):
        file = fixture("bad-cards.json")
        self.assertGreater(len(file["cases"]), 100)
        hr.check_card(file["base"])
        for case in file["cases"]:
            with self.subTest(case["change"]):
                self.assertEqual(self.reason(hr.check_card, dict(file["base"], **case["change"])), case["reason"])
        for case in file["raw"]:
            with self.subTest(case["text"][:20]):
                self.assertEqual(self.reason(hr.read_card, case["text"].encode()), case["reason"])

    def test_odd_cards(self):
        file = fixture("odd-cards.json")
        for case in file["cases"]:
            with self.subTest(case["why"]):
                expected = {k: v for k, v in dict(file["base"], **case["reads_as"]).items() if v is not None}
                card = hr.read_card(json.dumps(dict(file["base"], **case["change"])).encode())
                self.assertEqual(card, expected)
                self.assertEqual(hr.check_card(card), (card, []))

    def test_index(self):
        file = fixture("index.json")
        self.assertEqual(hr.read_index(file["index"]), (file["reads_as"], file["problems"]))
        self.assertEqual(hr.read_index(None), ([], []))
        for case in file["bad"]:
            with self.subTest(case["index"]):
                self.assertEqual(self.reason(hr.read_index, case["index"]), case["reason"])

    def test_answers(self):
        file = fixture("answers.json")
        for case in file["good"]:
            self.assertEqual(hr.read_answer(json.dumps(case["answer"]).encode()), case["reads_as"])
        for case in file["bad"]:
            with self.subTest(case["answer"]):
                self.assertEqual(self.reason(hr.read_answer, json.dumps(case["answer"]).encode()), case["reason"])


class TerminalSocket:
    """The socket of the core this terminal is on. It answers any line with the core's id, or with `line`."""

    def __init__(self, path, core, line=None):
        self.listener = socket.socket(socket.AF_UNIX)
        self.listener.bind(path)
        self.listener.listen()
        self.reply = (line or json.dumps({"id": 1, "result": {"core": {"id": core}}})).encode() + b"\n"
        threading.Thread(target=self.serve, daemon=True).start()

    def serve(self):
        with contextlib.suppress(OSError):
            while True:
                with self.listener.accept()[0] as s, contextlib.suppress(OSError):
                    s.recv(4096)
                    s.sendall(self.reply)

    def close(self):
        with contextlib.suppress(OSError):
            self.listener.shutdown(socket.SHUT_RDWR)
        self.listener.close()


class Tool(unittest.TestCase):
    """The commands, in a temporary HOME with a stand-in for hc."""

    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name).resolve()
        self.home, self.bin, self.card = self.root / "home", self.root / "bin", self.root / "card"
        for folder in (self.home, self.bin, self.card):
            folder.mkdir()
        hc = self.bin / "hc"
        hc.write_text(FAKE_HC)
        hc.chmod(0o755)
        self.env = {"HOME": str(self.home), "PATH": str(self.bin), "HC_TERMINAL_ID": "t18",
                    "HC_TERMINAL_SOCKET": str(self.root / "s")}
        self.addCleanup(TerminalSocket(self.env["HC_TERMINAL_SOCKET"], "c0ffee").close)
        patch = mock.patch.dict(os.environ, self.env, clear=True)
        patch.start()
        self.addCleanup(patch.stop)
        self.reviews = self.home / ".local/share/herdr/reviews"
        self.write()

    # MARK: Helpers

    def write(self, **change):
        card = {"v": 1, "kind": "change", "title": "Totals update", "summary": "They do now.",
                "blocks": [{"type": "image", "src": "a.png"}]}
        (self.card / "card.json").write_text(json.dumps(dict(card, **change)))
        (self.card / "a.png").write_bytes((FIXTURES / "question/layouts.png").read_bytes())

    def run_tool(self, *args, code=0):
        out, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            self.assertEqual(hr.main([str(a) for a in args]), code, err.getvalue())
        self.err = err.getvalue()
        return out.getvalue().strip()

    def publish(self):
        return self.run_tool("publish", self.card)

    def refused(self, *expected):
        """Publishing fails, says why, and leaves nothing behind."""
        before = self.doc()
        self.assertEqual(self.run_tool("publish", self.card, code=1), "")
        for text in expected:
            self.assertIn(text, self.err)
        self.assertEqual(self.doc(), before)
        self.assertEqual(list(self.reviews.iterdir()) if self.reviews.exists() else [], [])

    def doc(self):
        path = self.bin / "doc.json"
        return json.loads(path.read_text()) if path.exists() else {"value": None, "version": 0}

    def set_doc(self, value):
        (self.bin / "doc.json").write_text(json.dumps({"value": value, "version": 7}))

    def entries(self):
        return self.doc()["value"]["cards"]

    def fail(self, mode):
        (self.bin / "fail").write_text(mode)

    def answer(self, card_id, **answer):
        (self.reviews / card_id / "answer.json").write_text(json.dumps(dict({"verdict": "approve", "at": int(time.time())}, **answer)))

    # MARK: publish

    def test_publish(self):
        card_id = self.publish()
        self.assertRegex(card_id, r"^\d{8}-\d{4}-totals-update-[0-9a-f]{8}$")
        folder = self.reviews / card_id
        card = json.loads((folder / "card.json").read_text())
        self.assertEqual((card["id"], card["terminal"]), (card_id, "t18"))
        self.assertAlmostEqual(card["created"], time.time(), delta=60)
        self.assertEqual((folder / "a.png").read_bytes(), (self.card / "a.png").read_bytes())
        self.assertEqual(self.entries(), [{"id": card_id, "title": "Totals update", "kind": "change", "terminal": "t18",
                                           "created": card["created"], "state": "waiting"}])
        self.assertEqual(self.err, "")

    def test_the_mock_cards_publish_and_read_back(self):
        for name in ("change", "report", "question"):
            card_id = self.run_tool("publish", FIXTURES / name)
            published = hr.read_card((self.reviews / card_id / "card.json").read_bytes())
            written = json.loads((FIXTURES / name / "card.json").read_text())
            self.assertEqual(published.pop("terminal"), "t18")
            written.pop("terminal")
            for key in ("id", "created"):  # never the ones in the folder
                self.assertNotEqual(published.pop(key), written.pop(key))
            self.assertEqual(published, written)
        self.assertEqual([e["kind"] for e in self.entries()], ["question", "report", "change"])

    def test_only_the_owner_can_read_it(self):
        old = os.umask(0)
        self.addCleanup(os.umask, old)
        folder = self.reviews / self.publish()
        for path in (self.reviews, folder):
            self.assertEqual(stat.S_IMODE(path.stat().st_mode), 0o700, path)
        for path in folder.iterdir():
            self.assertEqual(stat.S_IMODE(path.stat().st_mode), 0o600, path)

    def test_thumbnails(self):
        tool = self.bin / "sips"
        tool.write_text('#!/bin/sh\nfor out; do :; done\necho small > "$out"\n')
        tool.chmod(0o755)
        self.write()
        folder = self.reviews / self.publish()
        self.assertFalse((folder / "thumbs").exists(), "a small image is its own thumbnail")
        image = self.card / "a.png"
        image.write_bytes(image.read_bytes() + bytes(200 * 1024))
        thumb = self.reviews / self.publish() / "thumbs/a.png.jpg"
        self.assertEqual(thumb.read_text(), "small\n")
        self.assertEqual((stat.S_IMODE(thumb.stat().st_mode), stat.S_IMODE(thumb.parent.stat().st_mode)), (0o600, 0o700))
        tool.write_text("#!/bin/sh\nexit 1\n")
        self.assertFalse((self.reviews / self.publish() / "thumbs/a.png.jpg").exists())

    def test_complete_before_listed(self):
        seen = []
        real = hr.call

        def call(method, **params):
            if method == "doc.set":
                folder = self.reviews / params["value"]["cards"][0]["id"]
                seen.append(sorted(p.name for p in folder.iterdir()))
            return real(method, **params)
        with mock.patch.object(hr, "call", call):
            self.publish()
        self.assertEqual(seen, [["a.png", "card.json", "published.json"]])

    def test_skipped_parts_are_pointed_out(self):
        self.write(sumary="typo", blocks=[{"type": "imgae", "src": "a.png"}, {"type": "text", "md": "x", "size": 1}])
        card_id = self.publish()
        for text in ("unknown field sumary", 'skipped blocks[0]: unknown block type "imgae"', "unknown field blocks[1].size"):
            self.assertIn(text, self.err)
        self.assertEqual(json.loads((self.reviews / card_id / "card.json").read_text())["blocks"], [{"type": "text", "md": "x"}])

    def test_tabs_and_windows_line_ends(self):
        self.write(summary="a\tb\r\nc")
        card = json.loads((self.reviews / self.publish() / "card.json").read_text())
        self.assertEqual(card["summary"], "a    b\nc")

    def test_without_a_terminal(self):
        del os.environ["HC_TERMINAL_ID"]
        card_id = self.publish()
        self.assertIn("isn't a herdr terminal", self.err)
        self.assertNotIn("terminal", self.entries()[0])
        self.assertNotIn("terminal", json.loads((self.reviews / card_id / "card.json").read_text()))

    def test_a_terminal_of_another_core_is_left_out(self):
        other = str(self.root / "other")
        self.addCleanup(TerminalSocket(other, "0ddba11").close)
        os.environ["HC_TERMINAL_SOCKET"] = other
        self.published_without_a_terminal("isn't on the herdr core the card goes to")
        self.assertIn("HC_SESSION", self.err)

    def published_without_a_terminal(self, why):
        card_id = self.publish()
        self.assertIn(why, self.err)
        self.assertIn("herdr-review wait", self.err)
        self.assertNotIn("terminal", self.entries()[0])
        self.assertNotIn("terminal", json.loads((self.reviews / card_id / "card.json").read_text()))

    def test_a_terminal_that_does_not_say_its_core_is_left_out(self):
        for path in (str(self.root / "nobody"), "x" * 300, None):
            with self.subTest(path):
                if path:
                    os.environ["HC_TERMINAL_SOCKET"] = path
                else:
                    del os.environ["HC_TERMINAL_SOCKET"]
                self.published_without_a_terminal("can't tell which herdr core")
        lines = ('{"id": 1, "error": {"code": -32601, "message": "no"}}', '{"id": 1, "result": null}', '{"id": 1, "result": []}',
                 '{"id": 1, "result": {"core": []}}', '{"id": 1, "result": {"core": {"id": 7}}}', "null", "[]", "not json", "",
                 "[" * 100000)
        for i, line in enumerate(lines):
            with self.subTest(line[:40]):
                os.environ["HC_TERMINAL_SOCKET"] = str(self.root / ("odd%d" % i))
                self.addCleanup(TerminalSocket(os.environ["HC_TERMINAL_SOCKET"], None, line or " ").close)
                self.published_without_a_terminal("can't tell which herdr core")

    # MARK: refused folders

    def test_bad_cards_leave_nothing(self):
        self.write(title="x" * 121)
        self.refused("title: too long (121 characters, limit 120)")
        (self.card / "card.json").write_text('{"v": 1,}')
        self.refused("card.json: not valid JSON", "line 1")
        (self.card / "card.json").write_text('{"v": 1, "title": "a", "title": "b"}')
        self.refused("the same field is there twice")
        (self.card / "card.json").write_text('{"v": 1, "kind": "report", "title": "\\ud800", "summary": "x"}')
        self.refused("title: isn't valid text")
        (self.card / "card.json").write_text("[" * 30000 + "]" * 30000)
        self.refused("card.json: ")
        (self.card / "card.json").write_bytes(b"\xff\xfe\x00")
        self.refused("card.json: not valid JSON")
        (self.card / "card.json").unlink()
        self.refused("card.json: not in the folder")

    def test_symlinks(self):
        secret = self.root / "secret.png"
        secret.write_bytes((self.card / "a.png").read_bytes())
        (self.card / "a.png").unlink()
        (self.card / "a.png").symlink_to(secret)
        self.refused("a.png: is a symlink")
        self.write()
        (self.card / "card.json").rename(self.root / "card.json")
        (self.card / "card.json").symlink_to(self.root / "card.json")
        self.refused("card.json: is a symlink")
        link = self.root / "link"
        link.symlink_to(self.card)
        for path in (link, str(link) + "/"):
            self.run_tool("publish", path, code=1)
            self.assertIn("is a symlink", self.err)

    def test_files_that_are_not_images(self):
        image = self.card / "a.png"
        image.unlink()
        self.refused("a.png: not in the folder")
        image.mkdir()
        self.refused("a.png: not a regular file")
        image.rmdir()
        os.mkfifo(image)
        self.refused("a.png: not a regular file")
        image.unlink()
        image.write_text("<svg/>")
        self.refused("a.png: not a PNG, JPEG, GIF, WebP or HEIC image")

    def test_image_sizes(self):
        head = b"\x89PNG\r\n\x1a\n"
        (self.card / "a.png").write_bytes(head + bytes(hr.IMAGE_BYTES - 7))
        self.refused("a.png: too big (2097153 bytes, limit 2097152)")
        names = ["%d.png" % i for i in range(6)]
        self.write(blocks=[{"type": "image", "src": n} for n in names])
        for n in names:
            (self.card / n).write_bytes(head + bytes(hr.IMAGE_BYTES - 8))
        self.refused("too big together")

    def test_names_that_differ_only_in_case(self):
        self.write(blocks=[{"type": "compare", "before": "a.png", "after": "A.png"}])
        self.refused("a.png and A.png")

    # MARK: the index

    def test_two_at_once(self):
        run = [sys.executable, str(TOOL), "publish", str(self.card)]
        started = [subprocess.Popen(run, env=self.env, stdout=subprocess.PIPE, stderr=subprocess.PIPE) for _ in range(8)]
        ids = set()
        for p in started:
            out, err = p.communicate(timeout=60)
            self.assertEqual(p.returncode, 0, err)
            ids.add(out.decode().strip())
        self.assertEqual(len(ids), 8)
        self.assertEqual({e["id"] for e in self.entries()}, ids)

    def test_a_newer_or_damaged_index_is_left_alone(self):
        for value, reason in (({"v": 2, "cards": []}, "v: 2 is newer"), ({"v": 1, "cards": "x"}, "cards: must be a list"), ("x", "index: must be an object")):
            self.set_doc(value)
            self.refused(reason)

    def test_an_index_that_becomes_newer_while_publishing(self):
        real = hr.reviews_dir

        def upgraded():
            self.set_doc({"v": 2, "cards": []})
            return real()
        with mock.patch.object(hr, "reviews_dir", upgraded):
            self.run_tool("publish", self.card, code=1)
        self.assertEqual(self.doc()["value"], {"v": 2, "cards": []})
        self.assertEqual(list(self.reviews.iterdir()), [])

    def test_what_it_does_not_know_is_kept(self):
        self.set_doc({"v": 1, "cards": [{"id": "later", "shape": 1}, "?"], "later": True})
        self.publish()
        self.assertEqual(self.doc()["value"]["later"], True)
        self.assertEqual(self.entries()[1:], [{"id": "later", "shape": 1}, "?"])

    def test_the_index_keeps_100_and_drops_answered_ones_first(self):
        entry = {"title": "x", "kind": "report", "created": 1, "state": "waiting"}
        old = [dict(entry, id="c%d" % i, state="answered" if i in (3, 50) else "waiting") for i in range(100)]
        self.set_doc({"v": 1, "cards": old})
        self.publish()
        ids = [e["id"] for e in self.entries()]
        self.assertEqual((len(ids), "c50" in ids, "c3" in ids, "c99" in ids), (100, False, True, True))
        self.publish()
        self.publish()
        ids = [e["id"] for e in self.entries()]
        self.assertEqual((len(ids), "c3" in ids, "c99" in ids, "c98" in ids), (100, False, False, True))

    def test_core_errors(self):
        self.fail("refuse doc.set")
        self.refused("disk is full")
        self.fail("silent doc.get")
        self.refused("core is gone")
        (self.bin / "hc").unlink()
        self.refused("can't find hc")

    def test_a_lost_reply_never_lists_a_missing_card(self):
        self.fail("lost-reply doc.set")
        self.publish()  # the second look finds it listed
        self.assertEqual(len(self.entries()), 1)
        self.assertTrue((self.reviews / self.entries()[0]["id"] / "card.json").exists())
        (self.bin / "doc.json").unlink()
        self.fail("silent doc.set")
        self.run_tool("publish", self.card, code=1)
        self.assertIn("is saved, but may not be listed", self.err)
        self.assertEqual(len(list(self.reviews.iterdir())), 2)

    # MARK: the other commands

    def test_list_and_show(self):
        self.assertEqual(self.run_tool("list"), "")
        card_id = self.publish()
        self.assertRegex(self.run_tool("list"), "^%s  waiting   change    Totals update$" % card_id)
        self.assertIsNone(json.loads(self.run_tool("show", card_id))["answer"])
        self.answer(card_id, verdict="comment", text="Nice")
        self.assertEqual(json.loads(self.run_tool("list", "--json"))[0]["state"], "answered")
        shown = json.loads(self.run_tool("show", card_id))
        self.assertEqual((shown["card"]["title"], shown["folder"], shown["answer"]["text"]), ("Totals update", str(self.reviews / card_id), "Nice"))

    def test_list_skips_bad_entries(self):
        self.set_doc(fixture("index.json")["index"])
        self.assertEqual(len(self.run_tool("list").splitlines()), 3)
        self.assertIn("cards[5].id: not a card id", self.err)

    def test_ids_are_checked(self):
        for command in ("show", "wait", "rm"):
            for bad in ("..", "../../x", "/etc", "", "a/b"):
                self.run_tool(command, bad, code=1)
                self.assertIn("not a card id", self.err)
            self.run_tool(command, "nope", code=1)
            self.assertIn("no card nope here", self.err)

    def test_wait(self):
        card_id = self.publish()
        self.run_tool("wait", card_id, "--timeout", "0", code=3)
        waiting = subprocess.Popen([sys.executable, str(TOOL), "wait", card_id], env=self.env, stdout=subprocess.PIPE)
        time.sleep(0.5)
        (self.reviews / card_id / "answer.json").write_text('{"verdict"')  # half written
        time.sleep(1.2)
        self.assertIsNone(waiting.poll())
        self.answer(card_id, verdict="comment", text="B", at=1798020000)
        self.assertEqual(json.loads(waiting.communicate(timeout=20)[0]), {"verdict": "comment", "text": "B", "at": 1798020000})
        self.assertEqual(waiting.returncode, 0)

    def test_wait_ends_when_the_card_is_removed(self):
        card_id = self.publish()
        waiting = subprocess.Popen([sys.executable, str(TOOL), "wait", card_id], env=self.env, stderr=subprocess.PIPE)
        time.sleep(0.5)
        self.run_tool("rm", card_id)
        self.assertIn(b"it was removed", waiting.communicate(timeout=20)[1])
        self.assertEqual(waiting.returncode, 1)

    def test_rm(self):
        first, second = self.publish(), self.publish()
        self.run_tool("rm", first)
        self.assertEqual([e["id"] for e in self.entries()], [second])
        self.assertEqual([p.name for p in self.reviews.iterdir()], [second])
        self.fail("silent doc.set")
        self.run_tool("rm", second, code=1)
        self.assertTrue((self.reviews / second).exists(), "the files go last")

    def test_rm_refuses_what_it_did_not_publish(self):
        card_id = self.publish()
        (self.reviews / "link").symlink_to(self.reviews / card_id)
        notes = self.reviews / "notes"
        notes.mkdir()
        (notes / "todo.txt").write_text("mine")
        copy = self.reviews / "copy"  # a real card's files under another name
        copy.mkdir()
        for name in ("card.json", "published.json"):
            (copy / name).write_bytes((self.reviews / card_id / name).read_bytes())
        (self.reviews / "file").write_text("x")
        before = self.doc()
        for name in ("link", "notes", "copy", "file"):
            self.run_tool("rm", name, code=1)
            self.assertIn("isn't a card that herdr-review published, so nothing was deleted", self.err)
            self.assertTrue(os.path.lexists(self.reviews / name))
        self.assertTrue((notes / "todo.txt").exists())
        os.environ["TEST_CORE"] = "0ddba11"
        self.run_tool("rm", card_id, code=1)
        self.assertIn("another herdr core", self.err)
        self.assertEqual(self.doc(), before)
        self.assertTrue((self.reviews / card_id / "card.json").exists())

    def test_rm_takes_an_entry_without_files_off_the_list(self):
        self.set_doc({"v": 1, "cards": [{"id": "gone"}]})
        self.run_tool("rm", "gone")
        self.assertEqual(self.entries(), [])

    def test_wait_returns_at_once_for_an_answered_card(self):
        card_id = self.publish()
        (self.reviews / card_id / "answer.json").write_text(
            json.dumps({"verdict": "comment", "text": "Wait\nfor $(Monday)", "at": 1798012800, "from": "x"}))
        with mock.patch.object(hr.time, "sleep", side_effect=AssertionError("it waited")):
            self.assertEqual(json.loads(self.run_tool("wait", card_id)),
                             {"verdict": "comment", "text": "Wait\nfor $(Monday)", "at": 1798012800})

    def test_old_answered_cards_are_deleted(self):
        old, recent, waiting = self.publish(), self.publish(), self.publish()
        long_ago = int(time.time()) - 31 * 86400
        self.answer(old, at=long_ago)
        self.answer(recent)
        (self.reviews / "notes").mkdir()  # not a card
        (self.reviews / "link").symlink_to(self.reviews / old)
        day_ago = time.time() - 90000
        for name, at, core in ((".new-stale", day_ago, "c0ffee"), (".new-fresh", day_ago + 7200, "c0ffee"),
                               (".new-theirs", day_ago, "0ddba11"), (".new-unknown", long_ago, None)):
            (self.reviews / name).mkdir()
            if core:
                (self.reviews / name / "published.json").write_text(json.dumps({"id": name[5:], "core": core}))
            os.utime(self.reviews / name, (at, at))
        new = self.publish()
        self.assertEqual([e["id"] for e in self.entries()], [new, waiting, recent])
        self.assertEqual({p.name for p in self.reviews.iterdir()}, {new, waiting, recent, "notes", "link", ".new-fresh", ".new-theirs", ".new-unknown"})

    def test_cards_that_are_not_listed_are_deleted_when_old(self):
        old, recent, theirs, listed = (self.publish() for _ in range(4))
        folder = self.reviews / theirs
        (folder / "published.json").write_text(json.dumps({"id": theirs, "core": "0ddba11"}))
        (self.reviews / "notes").mkdir()
        self.set_doc({"v": 1, "cards": [e for e in self.entries() if e["id"] == listed]})
        long_ago = time.time() - 31 * 86400
        for name in (old, theirs, listed, "notes"):
            os.utime(self.reviews / name, (long_ago, long_ago))
        new = self.publish()
        self.assertEqual({p.name for p in self.reviews.iterdir()}, {new, recent, theirs, listed, "notes"})
        self.assertEqual([e["id"] for e in self.entries()], [new, listed])

    def test_without_a_core_id_nothing_is_changed(self):
        card_id = self.publish()
        notes = self.reviews / "my-notes"
        notes.mkdir()
        (notes / "todo.txt").write_text("mine")
        long_ago = time.time() - 40 * 86400
        for folder in (notes, self.reviews / card_id):
            os.utime(folder, (long_ago, long_ago))
        before, names = self.doc(), {p.name for p in self.reviews.iterdir()}
        for status in ({"core": {"name": "my-box"}}, {"core": None}, {"core": []}, {"core": {"id": ""}}, {"core": {"id": 7}}, {"live": 0}):
            os.environ["TEST_STATUS"] = json.dumps(status)
            for command in (("publish", self.card), ("rm", card_id), ("rm", "my-notes"), ("rm", "gone")):
                with self.subTest(status=status, command=command[0]):
                    self.run_tool(*command, code=1)
                    self.assertIn("didn't say which core it is, so nothing was changed", self.err)
                    self.assertEqual(self.doc(), before)
                    self.assertEqual({p.name for p in self.reviews.iterdir()}, names)
        # The cleanup itself, whatever it is told.
        for core in (None, "", "c0ffee"):
            hr.delete_expired(core)
            self.assertTrue((notes / "todo.txt").exists(), core)
        del os.environ["TEST_STATUS"]
        self.publish()
        self.assertTrue((notes / "todo.txt").exists())

    def test_an_interrupted_publish_is_cleaned_up_later(self):
        with mock.patch.object(hr, "change_index", side_effect=KeyboardInterrupt):
            self.run_tool("publish", self.card, code=130)
        left, = self.reviews.iterdir()
        self.publish()
        self.assertTrue(left.exists(), "it may still be running")
        long_ago = time.time() - 31 * 86400
        os.utime(left, (long_ago, long_ago))
        self.publish()
        self.assertFalse(left.exists())

    def test_help_is_enough(self):
        done = subprocess.run([sys.executable, str(TOOL), "--help"], env=self.env, stdout=subprocess.PIPE, check=True)
        text = done.stdout.decode()
        for word in ("card.json", "compare", "facts", "https://", "2 MB", "wait", "Exit codes", "only a message"):
            self.assertIn(word, text)
        # The example in it is a good card.
        example = text[text.index("  {\n"):text.index("\n  }\n") + 4]
        card, notes = hr.check_card(dict(json.loads(example), id="x", created=1))
        self.assertEqual((notes, len(card["blocks"])), ([], 4))


if __name__ == "__main__":
    unittest.main()
