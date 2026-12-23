"""Review cards in App/Resources/Notify/herdr-notify.py: one push per card, never two for one piece of work."""
import hashlib, importlib.util, json, os, re, time, unittest
from importlib.machinery import SourceFileLoader

import test_herdr_notify as base
from test_herdr_notify import DONE, NEEDS, PHONE, ROOT, agent

FIXTURES = os.path.join(ROOT, "Packages/HerdrKit/Tests/HerdrKitTests/Fixtures/reviews")


def shared(name):
    with open(os.path.join(FIXTURES, name), encoding="utf-8") as f:
        return json.load(f)


REFS = shared("refs.json")


def ref(card):
    return hashlib.sha256(card.encode()).hexdigest()[:16]


def herdr_review():
    path = os.path.join(ROOT, "Tools/herdr-review/herdr-review")
    spec = importlib.util.spec_from_loader("herdr_review", SourceFileLoader("herdr_review", path))
    m = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(m)
    return m


class Box(base.Box):
    def setUp(self):
        super().setUp()
        self.cards = []

    def card(self, card, terminal="t1", title="Totals update", summary="They change as you type.\nBefore, they didn't.",
             ago=0, listed=True, **more):
        """As `herdr-review publish` leaves it."""
        folder = os.path.join(self.home, ".local/share/herdr/reviews", card)
        os.makedirs(folder)
        created = int(time.time() - ago)
        with open(os.path.join(folder, "card.json"), "w", encoding="utf-8") as f:
            json.dump(dict({"v": 1, "id": card, "kind": "change", "title": title, "summary": summary, "blocks": [],
                            "terminal": terminal, "created": created}, **more), f)
        self.cards.insert(0, {"id": card, "title": title, "kind": "change", "terminal": terminal, "created": created, "state": "waiting"})
        if listed:
            self.list()

    def file(self, card, name):
        return os.path.join(self.home, ".local/share/herdr/reviews", card, name)

    def list(self, event=True, **more):
        self.put("docs.json", {"herdr-reviews": dict({"v": 1, "cards": self.cards}, **more)})
        if event:
            self.line({"jsonrpc": "2.0", "method": "event", "params": {"type": "doc", "data": {"name": "herdr-reviews", "version": 2}, "seq": 3}})

    def answer(self, card, event=True):
        with open(self.file(card, "answer.json"), "w") as f:
            f.write('{"verdict": "approve", "text": "", "at": 1798012800}')
        for c in self.cards:
            if c["id"] == card:
                c["state"] = "answered"
        self.list(event)

    def ready(self, *recs):
        """Running, and past its first look at the list."""
        self.start()
        self.connect(*recs)
        self.known()

    def known(self, *cards):
        def test():
            known = (self.state().get("reviews") or {}).get("known")
            return known is not None and all(ref(c) in known for c in cards)
        self.until(test, f"{cards} in the state file")

    def titles(self):
        return [t for _, t in self.arrived()]


READY = "Review ready: Totals update"


class OnePushPerCard(Box):
    def test_what_it_says(self):
        self.ready(agent("t1", "working"))
        self.card("totals-a1")
        self.arrives(("t1", READY))
        r = self.requests()[0]
        aps = r["payload"]["aps"]
        self.assertEqual(aps["alert"], {"title": READY, "body": "They change as you type."})
        self.assertEqual((aps["interruption-level"], aps["sound"]), ("active", "default"))
        self.assertEqual(r["payload"]["herdr"], {"t": "t1", "core": base.CORE, "name": "devbox", "card": ref("totals-a1")})
        # It replaces nothing the agent said, and groups with it.
        self.assertIn(f"apns-collapse-id: {base.CORE}:review:" + ref("totals-a1"), r["headers"])
        self.assertEqual(aps["thread-id"], f"{base.CORE}:t1")

    def test_long_ids_have_their_own_collapse_id(self):
        self.ready(agent("t1", "working"))
        ids = ["20261223-0930-" + "x" * 40 + end for end in ("-a1", "-a2")]
        for card in ids:
            self.card(card)
        self.until(lambda: len(self.arrived()) == 2, "2 pushes")
        collapse = [h for r in self.requests() for h in r["headers"] if "collapse" in h]
        self.assertEqual(len(set(collapse)), 2)
        self.assertTrue(all(len(h.split(": ")[1]) <= 64 for h in collapse))

    def test_detail_off_says_nothing_about_the_card(self):
        self.write("notify.json", {"detail": False})
        self.ready(agent("t1", "working"))
        self.card("totals-a1", title="Secret title", summary="Secret summary")
        self.arrives(("t1", "Review ready"))
        self.assertNotIn("Secret", json.dumps(self.requests()))
        self.stop()
        with open(os.path.join(self.box, "log")) as f:
            self.assertNotIn("Secret", f.read())

    def test_no_word_of_the_title_leaves_with_detail_off(self):
        """An id as herdr-review makes it has the title's words in it."""
        hr = herdr_review()
        title = "Fire Jane Doe after the audit"
        cards = [hr.new_id(title, time.time() + i) for i in range(4)]
        self.assertIn("fire-jane-doe", cards[0])
        self.write("notify.json", {"detail": False})
        self.apple(**{"sandbox__" + PHONE: [[503, None], [200, None]]})
        self.ready(agent("t1", "working"))
        self.card(cards[0], title=title, summary=title)
        self.arrives(("t1", "Review ready"))
        # What goes wrong is logged too: unreadable, not to be opened, answered.
        self.card(cards[1], title=title, summary=title, v=2)
        self.known(cards[1])
        self.apple(**{"sandbox__" + PHONE: [[503, None]]})
        self.card(cards[2], title=title, summary=title, listed=False)
        os.rename(self.file(cards[2], "card.json"), self.file(cards[2], "real"))
        os.symlink("real", self.file(cards[2], "card.json"))
        self.list()
        self.card(cards[3], title=title, summary=title)
        self.known(cards[2], cards[3])
        self.assertEqual({r["payload"]["herdr"]["card"] for r in self.requests()}, {ref(cards[0]), ref(cards[3])})
        self.stop()
        said = {"requests": json.dumps(self.requests()), "state": json.dumps(self.state())}
        for name in ("log", "hc.log"):
            with open(os.path.join(self.box, name)) as f:
                said[name] = f.read()
        for what in ("gave up", "newer than", "review:" + ref(cards[0]), "can't be opened"):
            self.assertIn(what, said["log"])
        for name, text in said.items():
            self.assertIsNone(re.search(r"fire|jane|doe\b|after|audit", text, re.I), name)

    def test_a_card_without_a_terminal(self):
        self.ready(agent("t1", "working"))
        self.card("totals-a1", terminal=None)
        r = self.until(self.requests, "push")[0]
        self.assertEqual(r["payload"]["herdr"], {"core": base.CORE, "name": "devbox", "card": ref("totals-a1")})

    def test_turned_off(self):
        self.write("notify.json", {"reviews": False})
        self.start()
        self.connect(agent("t1", "working"))
        self.heard("t1", "working")
        self.card("totals-a1")
        self.says("t1", "idle")
        self.arrives(("t1", DONE))
        self.assertNotIn("reviews", self.state())

    def test_another_machines_list_is_not_read(self):
        self.ready(agent("t1", "working"))
        self.card("totals-a1", listed=False)
        self.list(event=False)
        self.line({"method": "event", "params": {"type": "doc", "machine": "other", "data": {"name": "herdr-reviews", "version": 2}}})
        self.line({"method": "event", "params": {"type": "doc", "data": {"name": "herdr-app", "version": 2}}})
        self.says("t1", "blocked")
        self.arrives(("t1", NEEDS))

    def test_many_changes_are_one_push_each(self):
        self.put("doc-delay.json", 0.2)
        self.ready(agent("t1", "working"))
        for i in range(5):
            self.card(f"card-{i}", title=f"Card {i}")
            self.list()
        self.until(lambda: len(self.arrived()) >= 5, "5 pushes")
        self.known(*[f"card-{i}" for i in range(5)])
        self.assertEqual(sorted(self.titles()), [f"Review ready: Card {i}" for i in range(5)])


class Restarts(Box):
    def test_the_first_start_is_quiet_about_cards_already_there(self):
        self.card("old-a1", ago=60)
        self.ready(agent("t1", "working"))
        self.known("old-a1")
        self.card("new-a1", title="New")
        self.arrives(("t1", "Review ready: New"))

    def test_an_update_from_2_0_0_is_quiet_about_cards_already_there(self):
        self.card("old-a1", ago=60)
        self.write("notify-state.json", {"core": base.CORE, "since": {"": base.OLD}, "agents": {"t1": ["working", 1], "t2": ["working", 0]}})
        self.ready(agent("t1", "idle", turn=2, status_ms=int(time.time() * 1000)), agent("t2", "working"))
        self.known("old-a1")
        self.arrives(("t1", DONE))      # what 2.0.0 knew still counts

    def test_the_state_file_is_still_one_2_0_0_can_read(self):
        self.ready(agent("t1", "idle", turn=4))
        self.card("totals-a1")
        self.known("totals-a1")
        s = self.state()
        self.assertEqual((s["core"], s["agents"]), (base.CORE, {"t1": ["idle", 4]}))
        self.assertIs(type(s["since"][""]), int)

    def test_only_cards_published_meanwhile_are_pushed_after_a_restart(self):
        self.ready(agent("t1", "idle"))
        self.card("one-a1", title="One")
        self.known("one-a1")
        self.restart()
        self.card("two-a1", title="Two")
        self.connect(agent("t1", "idle"))
        self.start()
        self.known("two-a1")
        self.assertEqual(self.titles(), ["Review ready: One", "Review ready: Two"])

    def test_an_unsent_push_survives_a_restart(self):
        self.apple(**{"sandbox__" + PHONE: [[503, None]]})
        self.start(retries="30")
        self.connect(agent("t1", "idle"))
        self.known()
        self.card("totals-a1")
        self.until(self.requests, "attempt")
        self.restart()
        self.apple()
        self.connect(agent("t1", "idle"))
        self.start()
        self.arrives(("t1", READY))
        self.known("totals-a1")

    def test_a_gap_in_the_events_loses_nothing(self):
        self.ready(agent("t1", "idle"))
        self.disconnect()
        self.card("one-a1", title="One", listed=False)
        self.list(event=False)
        self.connect(agent("t1", "idle"))
        self.known("one-a1")
        self.card("two-a1", title="Two", listed=False)
        self.list(event=False)
        self.missed(agent("t1", "idle"))
        self.known("two-a1")
        self.assertEqual(self.titles(), ["Review ready: One", "Review ready: Two"])

    def test_a_core_that_does_not_answer_is_asked_again(self):
        self.ready(agent("t1", "idle"))
        self.put("doc-down.json", True)
        self.card("totals-a1")
        time.sleep(0.3)
        self.put("doc-down.json", False)
        self.arrives(("t1", READY))

    def test_a_new_core_starts_over(self):
        self.ready(agent("t1", "idle"))
        self.card("one-a1", title="One")
        self.known("one-a1")
        self.disconnect()
        self.put("core.json", {"id": "beef" * 8, "name": "devbox"})
        self.cards = []
        self.card("its-a1", title="Its own", ago=60, listed=False)
        self.list(event=False)
        self.connect(agent("t1", "idle"))
        self.known("its-a1")
        self.card("two-a1", title="Two")
        self.known("two-a1")
        self.assertEqual(self.titles(), ["Review ready: One", "Review ready: Two"])

    def test_a_broken_part_of_the_state_file(self):
        for reviews in (3, [], {"since": "x", "known": []}, {"since": 5, "known": 3}, {"since": 5, "known": [[], "a"]}):
            self.write("notify-state.json", {"core": None, "since": {}, "agents": {}, "began": reviews, "reviews": reviews})
            m = base.load_script(self.home)
            core = m.Core()
            m.Watcher(m.Sender(None, {}, core), {}, core).store()


class LongLists(Box):
    def test_only_the_newest_100_are_read(self):
        m = base.load_script(self.home)
        cards = [{"id": f"card-{i}", "title": "T", "kind": "change", "created": 5, "state": "waiting"} for i in range(5000)]
        entries = m.check_index({"v": 1, "cards": cards})
        self.assertEqual([e.id for e in entries.values()], [f"card-{i}" for i in range(100)])

    def test_needs_you_is_dropped_last(self):
        m = base.load_script(self.home)
        m.log = lambda *a: None
        core = m.Core()
        sender = m.Sender(None, {}, core)
        watcher = m.Watcher(sender, {}, core)
        m.save = lambda *a: None
        watcher.cards.known = {}
        sender.put(m.Job("blocked", "t0", agent("t0")))
        sender.put(m.Job("done", "t1", agent("t1")))
        for i in range(m.QUEUE):
            sender.put(m.Job("review", f"{i:016x}"))
        self.assertEqual(len(sender.jobs), m.QUEUE)
        self.assertEqual(list(sender.jobs)[:3], ["t0", "t1", f"review:{2:016x}"])
        for i in range(m.QUEUE):
            sender.put(m.Job("blocked", f"t{i + 2}", agent(f"t{i + 2}")))
        self.assertEqual({j.kind for j in sender.jobs.values()}, {"blocked"})

    def test_a_list_that_breaks_the_reader_stops_nothing(self):
        broken = base.LAUNCH.replace("m.run()", "def no(): raise RecursionError\nm.read_index = no\nm.run()")
        self.start(launch=broken)
        self.connect(agent("t1", "working"))
        self.card("totals-a1")
        self.says("t1", "blocked")
        self.arrives(("t1", NEEDS))
        self.says("t1", "idle")
        self.arrives(("t1", NEEDS), ("t1", DONE))
        self.assertIsNone(self.service.poll())


class NothingToReview(Box):
    def slow(self):
        """The push takes a try that fails, then a while."""
        self.apple(**{"sandbox__" + PHONE: [[503, None], [200, None]]})
        self.start(retries="0.6")
        self.connect(agent("t1", "idle"), agent("t2", "working"))
        self.known()
        self.card("totals-a1")
        self.until(self.requests, "attempt")

    def then_only_t2(self):
        self.known("totals-a1")
        time.sleep(0.8)
        self.says("t2", "blocked")
        self.arrives(("t2", NEEDS))

    def test_answered_before_it_was_sent(self):
        self.slow()
        self.answer("totals-a1")
        self.then_only_t2()

    def test_answered_but_the_list_does_not_say_so_yet(self):
        self.slow()
        self.answer("totals-a1", event=False)
        self.then_only_t2()

    def test_deleted_before_it_was_sent(self):
        self.slow()
        os.unlink(self.file("totals-a1", "card.json"))
        self.then_only_t2()

    def test_taken_off_the_list_before_it_was_sent(self):
        self.slow()
        self.cards = []
        self.list()
        time.sleep(0.8)
        self.says("t2", "blocked")
        self.arrives(("t2", NEEDS))

    def test_an_answered_card_is_never_pushed(self):
        self.ready(agent("t1", "working"))
        self.card("totals-a1", listed=False)
        self.answer("totals-a1")
        self.known("totals-a1")
        self.assertEqual(self.arrived(), [])


class OneWorkOnePush(Box):
    def test_a_card_stands_in_for_finished(self):
        self.ready(agent("t1", "idle"))
        self.says("t1", "working")
        self.card("totals-a1")
        self.says("t1", "idle")
        self.heard("t1", "idle", 1)
        self.known("totals-a1")
        self.assertEqual(self.titles(), [READY])
        # The next piece of work is news again.
        time.sleep(1.1)     # a card's time is in whole seconds
        self.says("t1", "working")
        self.says("t1", "idle")
        self.arrives(("t1", READY), ("t1", DONE))

    def test_also_when_the_list_is_slow_to_read(self):
        self.put("doc-delay.json", 0.5)
        self.ready(agent("t1", "idle"))
        self.says("t1", "working")
        self.card("totals-a1")
        self.says("t1", "idle")
        self.known("totals-a1")
        self.heard("t1", "idle", 1)
        self.assertEqual(self.titles(), [READY])

    def test_a_card_stands_in_once(self):
        """Its time is in whole seconds, so work begun in the same one looks like the card's."""
        self.ready(agent("t1", "idle"))
        self.says("t1", "working")
        self.card("totals-a1")
        self.says("t1", "idle")
        self.heard("t1", "idle", 1)
        self.says("t1", "working")
        self.says("t1", "idle")
        self.arrives(("t1", READY), ("t1", DONE))

    def test_a_date_in_the_future_is_now(self):
        self.ready(agent("t1", "idle"))
        self.card("totals-a1", ago=-10 ** 9)     # while nothing runs in t1
        self.known("totals-a1")
        self.restart()
        self.connect(agent("t1", "idle"))
        self.start()
        self.says("t1", "working")
        self.says("t1", "idle")
        self.arrives(("t1", READY), ("t1", DONE))

    def test_a_list_that_names_another_terminal_holds_nothing_back(self):
        self.ready(agent("t1", "idle"), agent("t2", "idle"))
        self.says("t2", "working")
        self.card("totals-a1", listed=False)
        self.cards[0]["terminal"] = "t2"
        self.list()
        self.says("t2", "idle")
        self.until(lambda: len(self.arrived()) == 2, "2 pushes")
        self.assertEqual(sorted(self.titles()), [DONE, READY])

    def test_finished_comes_if_the_cards_push_fails_after_it(self):
        self.apple(**{"sandbox__" + PHONE: [[503, None]] * 4 + [[200, None]]})
        self.start(retries="0.2,0.2,0.2")
        self.connect(agent("t1", "idle"))
        self.known()
        self.says("t1", "working")
        self.card("totals-a1")
        self.until(self.requests, "attempt")
        self.says("t1", "idle")
        self.arrives(("t1", DONE))

    def test_a_given_up_card_holds_nothing_back_after_a_restart(self):
        """Apple can't be reached for longer than all tries take, and the box is restarted."""
        self.apple(**{"sandbox__" + PHONE: [[503, None]]})
        self.start(retries="0.1,0.1,0.1,2")
        self.connect(agent("t1", "idle"))
        self.known()
        self.says("t1", "working")
        self.card("totals-a1")
        self.says("t1", "idle")
        self.known("totals-a1")     # given up; now "finished" has its own tries
        self.until(lambda: self.requests()[-1]["payload"]["aps"]["alert"]["title"] == DONE, "a try for finished")
        self.restart()
        self.apple()
        self.connect(*self.now.values())
        self.start()
        self.arrives(("t1", DONE))
        self.heard("t1", "idle", 1)
        time.sleep(0.5)
        self.assertEqual(self.arrived(), [("t1", DONE)])

    def test_a_folder_that_cannot_be_opened_is_not_tried_again(self):
        self.start(retries="30")
        self.connect(agent("t1", "idle"))
        self.known()
        self.says("t1", "working")
        self.card("totals-a1", listed=False)
        folder = self.file("totals-a1", "").rstrip("/")
        os.rename(folder, folder + ".real")
        with open(folder, "w"):
            pass
        self.list()
        self.says("t1", "idle")
        self.arrives(("t1", DONE))

    def test_needs_you_is_never_held_back(self):
        self.ready(agent("t1", "idle"))
        self.says("t1", "working")
        self.card("totals-a1")
        self.says("t1", "blocked")
        self.until(lambda: len(self.arrived()) == 2, "2 pushes")
        self.assertEqual(sorted(self.titles()), [NEEDS, READY])
        # Answering that question doesn't make it another piece of work.
        self.says("t1", "working")
        self.says("t1", "idle")
        self.heard("t1", "idle")
        self.assertEqual(len(self.arrived()), 2)

    def test_finished_after_the_card_was_answered(self):
        """Approved, and it went on: that it's finished now is news."""
        self.ready(agent("t1", "idle"))
        self.says("t1", "working")
        self.card("totals-a1")
        self.known("totals-a1")
        self.answer("totals-a1")
        self.says("t1", "idle")
        self.arrives(("t1", READY), ("t1", DONE))

    def test_another_agents_card_holds_nothing_back(self):
        self.ready(agent("t1", "idle"), agent("t2", "idle"))
        self.says("t2", "working")
        self.card("totals-a1", terminal="t1")
        self.says("t2", "idle")
        self.until(lambda: len(self.arrived()) == 2, "2 pushes")
        self.assertEqual(sorted(self.titles()), [DONE, READY])

    def test_a_card_that_is_not_pushed_holds_nothing_back(self):
        self.ready(agent("t1", "idle"))
        self.says("t1", "working")
        self.card("totals-a1", v=2)
        self.says("t1", "idle")
        self.arrives(("t1", DONE))

    def test_a_push_that_was_given_up_holds_nothing_back(self):
        self.apple(**{"sandbox__" + PHONE: [[503, None]]})
        self.ready(agent("t1", "idle"))
        self.says("t1", "working")
        self.card("totals-a1")
        self.known("totals-a1")
        self.apple()
        self.says("t1", "idle")
        self.arrives(("t1", DONE))

    def test_a_card_from_before_the_first_start_holds_nothing_back(self):
        self.card("totals-a1", ago=5)
        self.ready(agent("t1", "working", status_ms=int(time.time() * 1000) - 60_000))
        self.says("t1", "idle")
        self.arrives(("t1", DONE))

    def test_card_and_end_both_while_the_service_was_down(self):
        self.ready(agent("t1", "idle"))
        self.says("t1", "working")
        self.heard("t1", "working")
        self.restart()
        self.card("totals-a1", listed=False)
        self.list(event=False)
        self.connect(agent("t1", "idle", turn=1, status_ms=int(time.time() * 1000)))
        self.start()
        self.heard("t1", "idle", 1)
        self.known("totals-a1")
        self.assertEqual(self.titles(), [READY])

    def test_a_list_that_cannot_be_read_delays_finished_but_keeps_it(self):
        self.ready(agent("t1", "working"))
        self.list(v=2)
        self.says("t1", "idle")
        self.arrives(("t1", DONE))


class Reading(Box):
    """By the rules of Tools/herdr-review, and with its reasons."""

    def setUp(self):
        super().setUp()
        self.m = base.load_script(self.home)
        self.m.log = lambda *a: None

    def read(self, card):
        return self.m.check_card(self.m.parse_card(json.dumps(card).encode()))

    def reason(self, check, value):
        try:
            check(value)
        except ValueError as e:
            return str(e)

    def test_bad_and_odd_cards(self):
        file, looked = shared("bad-cards.json"), 0
        for case in file["cases"]:
            card = dict(file["base"], **case["change"])
            if set(case["change"]) <= {"v", "title", "summary"}:
                looked += 1
                with self.subTest(case["change"]):
                    self.assertEqual(self.reason(self.read, card), case["reason"])
        self.assertGreater(looked, 10)
        for case in file["raw"]:
            with self.subTest(case["text"][:20]):
                self.assertEqual(self.reason(lambda t: self.m.parse_card(t.encode()), case["text"]), case["reason"])
        file = shared("odd-cards.json")
        for case in file["cases"]:
            card = dict(file["base"], **case["change"])
            with self.subTest(case["why"]):
                expected = dict(card, **case["reads_as"])
                self.assertEqual(self.read(card)[:2], (expected["title"], expected["summary"]))

    def test_the_list(self):
        file = shared("index.json")
        self.assertEqual([(e.id, e.terminal, e.created, e.waiting) for e in self.m.check_index(file["index"]).values()],
                         [(e["id"], e.get("terminal"), e["created"], e["state"] == "waiting") for e in file["reads_as"]][:100])
        for case in file["bad"]:
            with self.subTest(case):
                self.assertIsNotNone(self.reason(self.m.check_index, case["index"]))

    def test_refs(self):
        """The app's tests read the same file."""
        for c in REFS["cards"]:
            self.assertEqual(self.m.card_ref(c["id"]), c["ref"])

    def test_files_it_does_not_follow_or_wait_for(self):
        for card in ("link", "pipe", "big", "half", "wrong-id"):
            self.card(card)
            path = self.file(card, "card.json")
            if card == "wrong-id":
                with open(path, "w") as f:
                    json.dump({"v": 1, "id": "x", "title": "T", "summary": "S"}, f)
                continue
            os.rename(path, path + ".real")
            if card == "link":
                os.symlink(path + ".real", path)
            elif card == "pipe":
                os.mkfifo(path)
            else:
                with open(path, "w") as f:
                    f.write('{"v": 1' + (" " * 70000 if card == "big" else ""))
            began = time.monotonic()
            with self.assertRaises((ValueError, OSError)):
                self.m.read_card(card)
            self.assertLess(time.monotonic() - began, 1)
        with self.assertRaises(ValueError):
            self.m.read_card("wrong-id")
        os.symlink(self.file("half", ""), self.file("folder-link", "").rstrip("/"))
        with self.assertRaisesRegex(ValueError, "can't be opened"):
            self.m.read_card("folder-link")
        self.assertIsNone(self.m.read_card("not-there"))


if __name__ == "__main__":
    unittest.main()
