import XCTest
@testable import HerdrKit

final class AgentAddressTests: XCTestCase {
    func testSplits() {
        XCTAssertEqual(AgentAddress("t4"), AgentAddress(machine: nil, local: "t4"))
        XCTAssertEqual(AgentAddress("other/t4"), AgentAddress(machine: "other", local: "t4"))
        XCTAssertEqual(AgentAddress("other/third/t4"), AgentAddress(machine: "other", local: "third/t4"))
        XCTAssertEqual(AgentAddress("/t4").machine, nil)
        for a in ["t4", "other/t4", "a/b/t4", "/t4", ""] { XCTAssertEqual(AgentAddress(a).description, a) }
    }

    func testShortensOnlyWithItsOwnHome() {
        let here = AgentAddress("t4"), there = AgentAddress("other/t4")
        XCTAssertEqual(here.shortened("/home/dev/projects", home: "/home/dev"), "~/projects")
        XCTAssertEqual(here.shortened("/home/dev", home: "/home/dev"), "~")
        XCTAssertEqual(here.shortened("/home/developer", home: "/home/dev"), "/home/developer")
        XCTAssertEqual(here.shortened("", home: "/home/dev"), "~")
        XCTAssertEqual(there.shortened("/home/dev/projects", home: "/home/dev"), "/home/dev/projects")
        XCTAssertEqual(there.shortened("/home/dev", home: "/home/dev"), "/home/dev")
        XCTAssertEqual(there.shortened("", home: "/home/dev"), "")
        XCTAssertEqual(here.shortened("/home/dev", home: "~"), "/home/dev", "home not learned yet")
    }
}

final class MachineConfigTests: XCTestCase {
    /// Exactly what the app saved before `coreID`. If this fails, updating wipes people's machines.
    private let saved = #"[{"id":"00000000-0000-0000-0000-00000000D3A0","label":"my-box","host":"my-box.local","port":22,"user":"dev","usePassword":false},{"user":"dev","port":2222,"host":"other-box.local","usePassword":true,"label":"other-box","id":"00000000-0000-0000-0000-00000000D3A1"}]"#

    func testDecodesWhatOlderVersionsSaved() throws {
        let ms = try JSONDecoder().decode([MachineConfig].self, from: Data(saved.utf8))
        XCTAssertEqual(ms.map(\.label), ["my-box", "other-box"])
        XCTAssertEqual(ms.map(\.port), [22, 2222])
        XCTAssertEqual(ms.map(\.usePassword), [false, true])
        XCTAssertEqual(ms.map(\.coreID), [nil, nil])
        XCTAssertEqual(ms[0].id.uuidString, "00000000-0000-0000-0000-00000000D3A0")
    }

    /// Going back to an older version must not lose them either: it ignores the new key.
    func testKeepsTheOldKeysAndTheCoreID() throws {
        var m = try JSONDecoder().decode([MachineConfig].self, from: Data(saved.utf8))[0]
        let before = try JSONSerialization.jsonObject(with: JSONEncoder().encode(m)) as? [String: Any]
        XCTAssertEqual(Set(before?.keys ?? [:].keys), ["id", "label", "host", "port", "user", "usePassword"])
        m.coreID = "c0ffee"
        XCTAssertEqual(try JSONDecoder().decode(MachineConfig.self, from: JSONEncoder().encode(m)), m)
    }

    func testSamePlace() {
        let a = MachineConfig(label: "a", host: "my-box.local", user: "dev", coreID: "c0ffee")
        var b = a; b.label = "b"; b.usePassword = true; b.coreID = nil
        XCTAssertTrue(a.samePlace(as: b))
        for change in [{ $0.host = "other" }, { $0.port = 23 }, { $0.user = "x" }] as [(inout MachineConfig) -> Void] {
            var c = a; change(&c)
            XCTAssertFalse(a.samePlace(as: c))
        }
    }
}

final class PendingOpenTests: XCTestCase {
    private let my = MachineConfig(label: "my-box", host: "my-box.local", coreID: "core-my")
    private let other = MachineConfig(label: "other-box", host: "other-box.local", coreID: "core-other")
    private let new = MachineConfig(label: "new-box", host: "new-box.local")

    /// Connected to my-box, which has t4 and lists other-box as "other".
    private func at(_ change: (inout PendingOpen.Situation) -> Void = { _ in }) -> PendingOpen.Situation {
        var s = PendingOpen.Situation(machines: [my, other], active: my.id, core: "core-my", connected: true,
                                      terminals: ["t4", "other/t7"], listed: ["core-other": "other"])
        change(&s)
        return s
    }
    private func push(_ t: String, from core: String?) -> PendingOpen { PendingOpen(core: core, name: "a-box", address: t) }

    func testReadsPushes() {
        XCTAssertEqual(PendingOpen(push: ["aps": [:], "herdr": ["t": "t4", "core": "core-my", "name": "my-box"]]),
                       PendingOpen(core: "core-my", name: "my-box", address: "t4"))
        XCTAssertEqual(PendingOpen(push: ["herdr": ["t": "t4"]]), PendingOpen(core: nil, address: "t4"))
        XCTAssertNil(PendingOpen(push: ["herdr": ["t": "t4", "core": ""]])?.core)
        XCTAssertNil(PendingOpen(push: ["aps": [:]]))
        XCTAssertNil(PendingOpen(push: ["herdr": ["t": ""]]))
    }

    // MARK: Review cards

    private static let ref = ReviewCard.ref("totals-a1")
    private func review(from core: String?, _ t: String = "t4") -> PendingOpen {
        PendingOpen(core: core, name: "a-box", address: t, card: Self.ref)
    }

    /// The notifier's tests read the same file.
    func testRefs() throws {
        let file = Bundle.module.resourceURL!.appendingPathComponent("Fixtures/reviews/refs.json")
        let json = try JSONValue.parse(Data(contentsOf: file))
        let cards = try XCTUnwrap(json["cards"].array)
        XCTAssertGreaterThan(cards.count, 4)
        for c in cards {
            let id = try XCTUnwrap(c["id"].string)
            XCTAssertEqual(ReviewCard.ref(id), c["ref"].string, id)
            XCTAssertTrue(ReviewCard.isRef(ReviewCard.ref(id)))
        }
        for bad in try XCTUnwrap(json["bad"].array) { XCTAssertFalse(ReviewCard.isRef(try XCTUnwrap(bad.string)), "\(bad)") }
    }

    func testReadsPushesAboutReviews() {
        func read(_ herdr: [String: Any]) -> PendingOpen? { PendingOpen(push: ["herdr": herdr]) }
        XCTAssertEqual(read(["t": "t4", "core": "core-my", "name": "my-box", "card": Self.ref]),
                       PendingOpen(core: "core-my", name: "my-box", address: "t4", card: Self.ref))
        XCTAssertEqual(read(["core": "core-my", "card": Self.ref]), PendingOpen(core: "core-my", address: "", card: Self.ref),
                       "a card published outside an agent")
        // Anything but a hash is never looked up: the agent opens.
        for bad in ["", "../x", "totals-a1", Self.ref.uppercased(), Self.ref + "0"] {
            XCTAssertEqual(read(["t": "t4", "core": "core-my", "card": bad]), PendingOpen(core: "core-my", address: "t4"), bad)
            XCTAssertNil(read(["core": "core-my", "card": bad]), bad)
        }
        XCTAssertEqual(read(["t": "t4", "core": "core-my", "card": 7]), PendingOpen(core: "core-my", address: "t4"))
        XCTAssertEqual(read(["t": "t4", "card": Self.ref]), PendingOpen(core: nil, address: "t4"), "nobody knows whose card it is")
    }

    func testAReviewOpensOnItsOwnMachine() {
        let here = PendingOpen.Step.review(core: "core-my", card: "totals-a1")
        let cards = ["other-a1", "totals-a1"]
        XCTAssertEqual(review(from: "core-my").next(at { $0.cards = cards }), here)
        XCTAssertEqual(review(from: "core-my", "t9").next(at { $0.cards = cards }), here, "its agent may be gone")
        XCTAssertEqual(review(from: "core-my").next(at { $0.cards = cards; $0.connected = false }), here, "it may be on this phone")
        XCTAssertEqual(review(from: "core-my").next(at { $0.cards = ["other-a1"] }), .missingCard(core: "core-my"))
        XCTAssertEqual(review(from: "core-my").next(at { $0.connected = false }), .wait, "the list may be behind")
        // The same card name on another machine is another card.
        XCTAssertEqual(review(from: "core-other").next(at { $0.cards = cards }), .connect(other.id))
        XCTAssertEqual(review(from: "core-my").next(at { $0.connected = false; $0.stopped = true }), .wait)
        // my-box lists other-box and its agent, but doesn't have its cards.
        XCTAssertEqual(review(from: "core-other", "t7").next(at()), .connect(other.id))
        XCTAssertEqual(review(from: "core-other", "t7").next(at { $0.listed = nil }), .connect(other.id), "no need to ask")
        XCTAssertEqual(review(from: "core-other", "t7").next(at { $0.machines = [self.my] }), .unknownMachine(unsure: false))
        XCTAssertEqual(review(from: "core-x").next(at { $0.machines.append(self.new) }), .unknownMachine(unsure: true))
        XCTAssertEqual(review(from: "core-x").next(at { $0.connected = false }), .wait)
        XCTAssertEqual(review(from: "core-my").next(at { $0.core = "" }), .unidentified)
    }

    // MARK: Agents

    func testTheActiveMachine() {
        XCTAssertEqual(push("t4", from: "core-my").next(at()), .open("t4"))
        XCTAssertEqual(push("other/t7", from: "core-my").next(at()), .open("other/t7"))
        XCTAssertEqual(push("t9", from: "core-my").next(at()), .missing("t9"))
    }

    /// Back from the background: the agents are still on screen, so no need to wait for the link.
    func testWhileReconnecting() {
        let s = at { $0.connected = false; $0.listed = nil }
        XCTAssertEqual(push("t4", from: "core-my").next(s), .open("t4"))
        XCTAssertEqual(push("t9", from: "core-my").next(s), .wait, "it may have started since")
        XCTAssertEqual(push("t4", from: "core-other").next(s), .connect(other.id))
    }

    func testColdLaunch() {
        let s = at { $0.connected = false; $0.core = nil; $0.terminals = []; $0.listed = nil }
        XCTAssertEqual(push("t4", from: "core-my").next(s), .wait)
        XCTAssertEqual(push("t4", from: nil).next(s), .wait)
        XCTAssertEqual(push("t4", from: "core-other").next(s), .connect(other.id))
        XCTAssertEqual(push("t4", from: "core-x").next(s), .wait, "the active machine may list it")
    }

    func testAnotherSavedMachine() {
        // my-box lists other-box, but not this agent.
        XCTAssertEqual(push("t4", from: "core-other").next(at()), .connect(other.id))
        XCTAssertEqual(push("t4", from: "core-other").next(at { $0.listed = [:] }), .connect(other.id))
        // Not before asking: opening it in place is better than changing machines.
        XCTAssertEqual(push("t7", from: "core-other").next(at { $0.listed = nil }), .askForMachines)
        // An agent of a third machine that other-box lists.
        XCTAssertEqual(push("third/t4", from: "core-other").next(at { $0.listed = nil }), .connect(other.id))
    }

    func testAListedMachine() {
        XCTAssertEqual(push("t7", from: "core-other").next(at()), .open("other/t7"))
        let unsaved = at { $0.machines = [self.my] }
        XCTAssertEqual(push("t7", from: "core-other").next(unsaved), .open("other/t7"))
        XCTAssertEqual(push("t4", from: "core-other").next(unsaved), .missing("other/t4"))
        // The connected core's "third" isn't necessarily other-box's.
        XCTAssertEqual(push("third/t7", from: "core-other").next(unsaved { $0.terminals.insert("third/t7") }), .unknownMachine(unsure: false))
    }

    func testAnUnknownMachine() {
        XCTAssertEqual(push("t4", from: "core-x").next(at()), .unknownMachine(unsure: false))
        XCTAssertEqual(push("t4", from: "core-x").next(at { $0.machines.append(self.new) }), .unknownMachine(unsure: true))
    }

    func testAnOldPayloadOpensOnTheActiveMachine() {
        XCTAssertEqual(push("t4", from: nil).next(at()), .open("t4"))
        XCTAssertEqual(push("t9", from: nil).next(at { $0.connected = false }), .open("t9"))
    }

    /// The other machine couldn't be reached and someone went back to my-box: its t4 isn't the one.
    func testAFailedSwitchNeverOpensAnotherMachinesAgent() {
        let tap = push("t4", from: "core-other")
        let failed = at { $0.active = self.other.id; $0.core = nil; $0.connected = false; $0.terminals = []; $0.listed = nil }
        XCTAssertEqual(tap.next(failed), .wait)
        // It answers after all.
        XCTAssertEqual(tap.next(at { $0.active = self.other.id; $0.core = "core-other"; $0.listed = nil }), .open("t4"))
        // Every situation there is: only core-other's own t4 is ever opened.
        for core in [nil, "core-my", "core-x", "core-other"] {
            for connected in [true, false] {
                for listed in [nil, [:], ["core-other": "other"]] as [[String: String]?] {
                    for active in [my.id, other.id, nil] {
                        let s = PendingOpen.Situation(machines: [my, other], active: active, core: core, connected: connected,
                                                      terminals: ["t4", "other/t7"], listed: listed)
                        if case .open = tap.next(s) { XCTAssertEqual(core, "core-other") }
                    }
                }
            }
        }
    }

    func testAfterDisconnectingByHandTheOldListOpensNothing() {
        let s = at { $0.stopped = true; $0.connected = false; $0.listed = nil }
        XCTAssertEqual(push("t4", from: "core-my").next(s), .wait)
        XCTAssertEqual(push("t4", from: nil).next(s), .wait)
        XCTAssertEqual(push("t4", from: "core-other").next(s), .connect(other.id))
        XCTAssertEqual(push("t4", from: "core-my").next(s { $0.connected = true }), .open("t4"))
    }

    func testACoreWithoutAnID() {
        XCTAssertEqual(push("t4", from: "core-my").next(at { $0.core = ""; $0.listed = [:] }), .unidentified)
        XCTAssertEqual(push("t4", from: "core-my").next(at { $0.core = ""; $0.connected = false }), .wait)
    }

    func testChoosingAMachineWhileATapWaits() {
        let vpn = MachineConfig(label: "other over VPN", host: "other-vpn", coreID: "core-other")
        XCTAssertTrue(push("t4", from: "core-other").survives(choosing: vpn))
        XCTAssertFalse(push("t4", from: "core-other").survives(choosing: my))
        XCTAssertFalse(push("t4", from: nil).survives(choosing: new), "neither says which core")
    }

    func testOnlyTheLastQuestionOfTheLastTapCounts() {
        var hand = TapInHand()
        hand.take(push("t9", from: "core-my"))
        let first = hand.ask()
        XCTAssertTrue(hand.awaits(first))
        hand.take(push("t4", from: "core-my"))
        XCTAssertFalse(hand.awaits(first), "an older tap's answer")
        let second = hand.ask(), third = hand.ask()
        XCTAssertFalse(hand.awaits(second), "asked again since")
        XCTAssertTrue(hand.awaits(third))
        hand.stopAsking()
        XCTAssertFalse(hand.awaits(third))
        let last = hand.ask()
        hand.take(nil)
        XCTAssertFalse(hand.awaits(last), "opened, or given up")
    }

    func testTwoEntriesForOneBox() {
        let vpn = MachineConfig(label: "other over VPN", host: "other-vpn", coreID: "core-other")
        let s = at { $0.machines = [self.other, vpn]; $0.active = vpn.id; $0.connected = false; $0.core = nil; $0.terminals = [] }
        XCTAssertEqual(push("t4", from: "core-other").next(s), .wait, "already connecting to it")
    }

    func testLookup() {
        XCTAssertEqual(PendingOpen.lookup(nil), .there)
        XCTAssertEqual(PendingOpen.lookup(HerdrError(kind: "not_found", message: "")), .gone)
        XCTAssertEqual(PendingOpen.lookup(HerdrError(kind: "unavailable", message: "")), .unreachable)
        XCTAssertEqual(PendingOpen.lookup(HerdrError.lost), .noAnswer)
        XCTAssertEqual(PendingOpen.lookup(HerdrError.notConnected), .noAnswer)
    }

    func testListedMachines() throws {
        let r = try JSONValue.parse(Data(#"{"machines":[{"name":"other","target":"dev@other-box","id":"core-other","host":"other-box","state":"connected"},{"name":"broken"}]}"#.utf8))
        XCTAssertEqual(HerdrClient.listedMachines(r), ["core-other": "other"])
        XCTAssertEqual(HerdrClient.listedMachines(.null), [:])
    }
}

private extension PendingOpen.Situation {
    func callAsFunction(_ change: (inout Self) -> Void) -> Self { var s = self; change(&s); return s }
}

final class RemoteAlertTests: XCTestCase {
    private func rec(_ address: String, parent: String? = nil) -> TerminalRecord {
        TerminalRecord(raw: .object(["address": .string(address), "parent": parent.map(JSONValue.string) ?? .null]))
    }
    func testWhoMayAlert() {
        XCTAssertTrue(AttentionTracker.mayAlert(rec("t4"), placed: true, known: false))
        XCTAssertFalse(AttentionTracker.mayAlert(rec("t4"), placed: false, known: true), "parked")
        XCTAssertTrue(AttentionTracker.mayAlert(rec("other/t4"), placed: false, known: true))
        XCTAssertFalse(AttentionTracker.mayAlert(rec("other/t4"), placed: false, known: false), "its machine just came back")
        XCTAssertFalse(AttentionTracker.mayAlert(rec("other/t5", parent: "other/t4"), placed: false, known: true))
    }
}

final class PushRegistrationsTests: XCTestCase {
    func testByCoreAndToken() {
        var r = PushRegistrations()
        r.record("aa", on: "core-my")
        XCTAssertTrue(r.has("aa", on: "core-my"))
        XCTAssertFalse(r.has("bb", on: "core-my"), "this phone has a new token")
        XCTAssertFalse(r.has("aa", on: "core-other"))
        XCTAssertTrue(r.hasAny(on: "core-my"))
        r.forget("core-my")
        XCTAssertFalse(r.hasAny(on: "core-my"))
    }
    /// The answer to the upload was lost.
    func testMayHaveTheToken() {
        var r = PushRegistrations()
        r.mayHave(on: "core-my")
        XCTAssertTrue(r.hasAny(on: "core-my"))
        XCTAssertFalse(r.has("aa", on: "core-my"))
        r.record("aa", on: "core-my"); r.mayHave(on: "core-my")
        XCTAssertTrue(r.has("aa", on: "core-my"))
    }

    private let a = MachineConfig(label: "a", host: "my-box.local", coreID: "core-my")
    private let b = MachineConfig(label: "b", host: "my-box.vpn", coreID: "core-my")
    private func moved(_ m: MachineConfig, to host: String) -> MachineConfig {
        var n = MachineConfig(id: m.id, label: m.label, host: host, coreID: "stale, from the form")
        n.edited(from: m)
        return n
    }

    func testAnotherHostKeepsTheOldCoreUntilOneAnswers() throws {
        var m = moved(a, to: "elsewhere")
        XCTAssertNil(m.coreID)
        XCTAssertEqual(m.movedFrom, "core-my")
        m = moved(m, to: "elsewhere-2")
        XCTAssertEqual(m.movedFrom, "core-my", "edited twice before anything answered")
        XCTAssertEqual(try JSONDecoder().decode(MachineConfig.self, from: JSONEncoder().encode(m)), m, "lost on quitting")
        m.answered(by: "core-x")
        XCTAssertEqual(m.lastCore, "core-x")
        XCTAssertNil(m.movedFrom)
        XCTAssertEqual(moved(a, to: a.host).coreID, "core-my")
    }

    func testABoxLeftBehind() {
        let r = PushRegistrations(["core-my": "aa"]), m = moved(a, to: "elsewhere")
        XCTAssertNil(r.leftBehind(by: m, now: "core-my", machines: [m]), "the same box under another name")
        XCTAssertEqual(r.leftBehind(by: m, now: "core-x", machines: [m]), "core-my")
        XCTAssertEqual(r.leftBehind(by: a, now: "core-x", machines: [a]), "core-my", "another core at the same address")
        XCTAssertNil(PushRegistrations().leftBehind(by: m, now: "core-x", machines: [m]), "it had no token")
        XCTAssertNil(r.leftBehind(by: m, now: "core-x", machines: [m, b]), "b still wants its pushes")
        XCTAssertNil(r.leftBehind(by: MachineConfig(host: "new"), now: "core-x", machines: []))
    }

    /// Two entries for one box: only the last one takes the token and the warning with it.
    func testTwoEntriesForOneBox() {
        XCTAssertTrue(PushRegistrations.shares(a, with: [a, b]))
        XCTAssertFalse(PushRegistrations.shares(b, with: [b]))
        // a's address was changed: until it answers, b is the last known entry.
        let m = moved(a, to: "elsewhere")
        XCTAssertFalse(PushRegistrations.shares(b, with: [m, b]))
        XCTAssertTrue(PushRegistrations.shares(m, with: [m, b]))
        XCTAssertFalse(PushRegistrations.shares(MachineConfig(), with: [MachineConfig()]), "two that never connected")
    }

    func testReadsTheFileOnTheBox() {
        XCTAssertEqual(PushRegistrations.token(inFile: Data(#"{"env":"sandbox","token":"aa","updated":1}"#.utf8)), "aa")
        for bad in ["", "{", "[]", #"{"token":""}"#, #"{"env":"sandbox"}"#] {
            XCTAssertNil(PushRegistrations.token(inFile: Data(bad.utf8)), bad)
        }
    }
}

final class NotifierVersionTests: XCTestCase {
    private func v(_ s: String) -> NotifierVersion? { NotifierVersion(script: "VERSION = \"\(s)\"") }

    func testReadsTheLine() {
        XCTAssertEqual(v("2.0.0")?.description, "2.0.0")
        XCTAssertEqual(NotifierVersion(script: "import os\n\nVERSION = '2.1'  # bump me\nprint(VERSION)\n")?.parts, [2, 1])
        for none in ["", "import os\nHOME = 1", "  VERSION = \"2.0.0\"", "VERSION = None", "MIN_VERSION = \"2.0.0\"", "VERSION = \"two\""] {
            XCTAssertNil(NotifierVersion(script: none), none)
        }
    }
    func testOrder() {
        XCTAssertTrue(v("2.0.0")! < v("2.0.1")!)
        XCTAssertTrue(v("2.9")! < v("2.10")!)
        XCTAssertEqual(v("2.0"), v("2.0.0"))
    }
    func testWhenToOfferAnUpdate() {
        XCTAssertTrue(NotifierVersion.offersUpdate(installed: v("2.0.0"), bundled: v("2.1.0")))
        XCTAssertFalse(NotifierVersion.offersUpdate(installed: v("2.1.0"), bundled: v("2.1.0")))
        XCTAssertFalse(NotifierVersion.offersUpdate(installed: v("3.0.0"), bundled: v("2.1.0")), "never go back")
        XCTAssertTrue(NotifierVersion.offersUpdate(installed: nil, bundled: v("2.0.0")), "from before versions")
        XCTAssertFalse(NotifierVersion.offersUpdate(installed: nil, bundled: nil))
        XCTAssertFalse(NotifierVersion.offersUpdate(installed: v("2.0.0"), bundled: nil))
    }
}
