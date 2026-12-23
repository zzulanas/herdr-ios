import Foundation
import Testing
@testable import HerdrKit

/// What the store remembers per machine and terminal, and what clears it.
@Suite struct PendingInputTests {
    private let box = UUID(), other = UUID()
    private func at(_ m: UUID, _ address: String = "t4") -> PendingInput.Place { .init(machine: m, address: address) }
    private func dialog(_ q: String = "Do you want to proceed?") -> AgentDialog {
        AgentDialog(question: q, detail: "npm test", options: [.init(key: "1", label: "Yes")], highlighted: 0)
    }
    private func begin(_ p: inout PendingInput, _ key: String, for d: AgentDialog, at place: PendingInput.Place, now: TimeInterval) -> Int? {
        p.beginKey(key, for: d, at: place, now: now)
    }
    private func record(_ word: String?, state: String = "live") -> TerminalRecord {
        var raw: JSONValue = ["address": "t4", "state": .string(state)]
        if let word { raw["status"] = ["state": .string(word)] }
        return TerminalRecord(raw: raw)
    }
    /// A key whose call ended with `outcome` at 10, or is still out (nil).
    private func after(_ outcome: AgentSend.Outcome?) throws -> PendingInput {
        var p = PendingInput()
        let id = try #require(begin(&p, "1", for: dialog(), at: at(box), now: 0))
        if let outcome { p.endKey(id, outcome, at: at(box), now: 10) }
        return p
    }

    @Test func aKeyThatIsOutIsClearedOnlyByItsCallEnding() throws {
        var p = try after(nil)
        for table in [["t4": record("working")], ["t4": record("blocked")], [:]] { p.settle(machine: box, terminals: table) }
        p.showing(dialog("Another?"), at: at(box), now: 500)
        #expect(p.keyCall(at: at(box))?.stage == .out)
        #expect(begin(&p, "1", for: dialog(), at: at(box), now: 500) == nil)
        #expect(begin(&p, "1", for: dialog("Another?"), at: at(box), now: 500) == nil)
        #expect(begin(&p, "1", for: dialog(), at: at(box, "t5"), now: 500) != nil, "other terminals are free")
        #expect(begin(&p, "1", for: dialog(), at: at(other), now: 500) != nil, "and so are other machines")
    }

    @Test(arguments: [AgentSend.Outcome.notSent("no"), .notConnected, .waitingOnChoice])
    func aRefusedKeyLeavesNothing(_ outcome: AgentSend.Outcome) throws {
        #expect(try after(outcome).keyCall(at: at(box)) == nil)
    }

    @Test func aConfirmedKeyLocksItsDialogForFiveSeconds() throws {
        var p = try after(.sent)
        #expect(begin(&p, "1", for: dialog(), at: at(box), now: 14.9) == nil)
        #expect(begin(&p, "1", for: dialog("Another?"), at: at(box), now: 10.9) == nil)
        p.showing(dialog("Another?"), at: at(box), now: 10.9)
        #expect(p.keyCall(at: at(box)) != nil)
        var q = p
        #expect(begin(&q, "1", for: dialog(), at: at(box), now: 15) != nil)
        p.showing(dialog("Another?"), at: at(box), now: 11)
        #expect(p.keyCall(at: at(box)) == nil)
    }

    @Test(arguments: [AgentSend.Outcome.sent, .maybeSent])
    func anEndedKeyIsClearedWhenTheAgentStopsWaitingOrIsGone(_ outcome: AgentSend.Outcome) throws {
        let p = try after(outcome)
        func left(_ machine: UUID, _ table: [String: TerminalRecord]) -> Bool {
            var q = p
            q.settle(machine: machine, terminals: table)
            return q.keyCall(at: at(box)) != nil
        }
        #expect(left(box, ["t4": record("blocked")]))
        #expect(left(other, [:]), "another machine's table says nothing about it")
        for word in ["working", "idle", "done", "error", nil] { #expect(!left(box, ["t4": record(word)])) }
        #expect(!left(box, [:]))
        #expect(!left(box, ["t4": record("blocked", state: "exited")]))
    }

    @Test func noAnswerLocksForAnyLengthOfTime() throws {
        var p = try after(.maybeSent)
        p.showing(dialog("Another?"), at: at(box), now: 9_999)
        #expect(begin(&p, "1", for: dialog("Another?"), at: at(box), now: 9_999) == nil)
    }

    @Test func draftsStayWithTheirMachineAcrossASwitch() {
        var p = PendingInput()
        p.setDraft("for the first box", at: at(box))
        #expect(p.draft(at: at(other)) == nil)
        p.setDraft("for the second", at: at(other))
        #expect(p.draft(at: at(box)) == "for the first box" && p.draft(at: at(other)) == "for the second")
    }

    /// What the store calls when a machine is edited or removed.
    @Test(arguments: [nil, AgentSend.Outcome.sent, .maybeSent])
    func forgettingAMachineClearsItsDraftsAndKeys(_ outcome: AgentSend.Outcome?) throws {
        var p = try after(outcome)
        let id = try #require(p.keyCall(at: at(box))?.id)
        p.setDraft("old", at: at(box)); p.setSending(true, at: at(box))
        p.setDraft("keep", at: at(other))
        let kept = try #require(begin(&p, "2", for: dialog(), at: at(other), now: 0))
        p.forget(machine: box)
        #expect(p.draft(at: at(box)) == nil && !p.isSending(at: at(box)) && p.keyCall(at: at(box)) == nil)
        #expect(p.draft(at: at(other)) == "keep" && p.keyCall(at: at(other))?.id == kept)
        // The old call's result comes in late: it must not touch the new box's key.
        let new = try #require(begin(&p, "1", for: dialog(), at: at(box), now: 20))
        p.endKey(id, .maybeSent, at: at(box), now: 21)
        #expect(p.keyCall(at: at(box))?.id == new && p.keyCall(at: at(box))?.stage == .out)
    }
}
