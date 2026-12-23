import Foundation
import Testing
@testable import HerdrKit

@Suite struct AnswerCardTests {
    private final class Clock { var t: TimeInterval = 100 }
    private let clock = Clock()

    private static let rule = String(repeating: "─", count: 60), dashes = String(repeating: "╌", count: 60)
    private func screen(_ command: String) -> String {
        "\(Self.rule)\n Bash command\n\n\(Self.dashes)\n \(command)\n\(Self.dashes)\n\n Do you want to proceed?\n ❯ 1. Yes\n   2. No\n\n esc to cancel\n"
    }
    private var a: String { screen("npm test") }
    private var b: String { screen("rm -rf build") }

    private func record(_ word: String = "blocked", _ msg: String = "approve") -> TerminalRecord {
        TerminalRecord(raw: ["address": "t1", "state": "live", "status": ["state": .string(word), "msg": .string(msg)]])
    }
    private func newCard() -> AnswerCard { AnswerCard { [clock] in clock.t } }

    /// A card showing `s`, old enough to answer.
    private func ready(_ s: String) -> AnswerCard {
        var c = newCard()
        c.read(s)
        clock.t += 1; c.refresh()
        return c
    }
    private func tap(_ c: inout AnswerCard, _ key: String = "1") -> Int? {
        c.dialog.flatMap { c.tapped(key, on: $0, request: "approve") }
    }

    // MARK: The delay after a dialog appears

    @Test func aFreshCardCantBeAnsweredForASecond() {
        var c = newCard()
        #expect(!c.canAnswer && tap(&c) == nil)
        c.read(a)
        #expect(c.choices.count == 2 && c.note == nil)
        #expect(!c.canAnswer && tap(&c) == nil)
        clock.t += 0.99
        #expect(!c.canAnswer)
        clock.t += 0.01
        #expect(c.canAnswer && tap(&c) != nil)
    }

    @Test func aPolledReplacementLocksAndSaysSo() {
        var c = ready(a)
        c.read(a)
        #expect(c.canAnswer, "the same dialog again changes nothing")
        c.read(b)
        #expect(c.note == .newQuestion && !c.canAnswer && tap(&c) == nil)
        // It changes again: the second starts over.
        clock.t += 0.9
        c.read(a)
        clock.t += 0.9; c.refresh()
        #expect(!c.canAnswer)
        clock.t += 0.1; c.refresh()
        #expect(c.canAnswer)
    }

    @Test func aGapBetweenTwoDialogsDoesNotHideTheChange() {
        var c = ready(a)
        c.read("half drawn")
        #expect(c.dialog == nil && !c.canAnswer)
        c.read(b)
        #expect(c.note == .newQuestion && !c.canAnswer)
    }

    /// Double tap: the first finds another dialog, the second must not answer it.
    @Test func aSecondTapDoesNotAnswerTheDialogTheFirstOneFound() throws {
        var c = ready(a)
        let id = try #require(tap(&c))
        #expect(tap(&c) == nil, "one tap at a time")
        #expect(c.checked(id, screen: b, record: record()) == nil)
        #expect(c.note == .changedNothingSent && c.dialog == AgentDialog(screen: b))
        #expect(!c.canAnswer && tap(&c) == nil)
        clock.t += 1; c.refresh()
        #expect(tap(&c) != nil, "not stuck")
    }

    @Test func theNextRequestAfterAnAnswerIsLockedToo() throws {
        var c = ready(a)
        let id = try #require(tap(&c))
        #expect(c.checked(id, screen: a, record: record()) == "1")
        c.finished(id, .sent)
        c.read(b)
        #expect(c.note == .newQuestion && c.pendingKey == nil && !c.canAnswer && tap(&c) == nil)
        clock.t += 1; c.refresh()
        #expect(c.canAnswer)
    }

    @Test func aRequestThatLooksTheSameAlsoWaits() throws {
        var c = ready(a)
        let id = try #require(tap(&c))
        #expect(c.checked(id, screen: a, record: record("blocked", "approve something else")) == nil)
        #expect(c.note == .changedNothingSent && !c.canAnswer)
    }

    // MARK: Results of a tap

    @Test func readFailedAtTheTapSendsNothing() throws {
        var c = ready(a)
        let id = try #require(tap(&c))
        #expect(c.checked(id, screen: nil, record: record()) == nil)
        #expect(c.note == .uncheckedNothingSent && !c.canAnswer && c.pendingKey == nil)
        c.read(a)
        #expect(c.canAnswer, "the next good read brings it back")
    }

    @Test func aFailedPollStopsAnswers() {
        var c = ready(a)
        c.readFailed()
        #expect(!c.canAnswer && tap(&c) == nil)
    }

    @Test(arguments: [AgentSend.Outcome.notSent("no"), .notConnected, .waitingOnChoice])
    func aRefusedKeyCanBeTriedAgain(_ outcome: AgentSend.Outcome) throws {
        var c = ready(a)
        let id = try #require(tap(&c))
        _ = c.checked(id, screen: a, record: record())
        #expect(c.pendingKey == "1" && !c.canAnswer)
        c.finished(id, outcome)
        #expect(c.pendingKey == nil && c.canAnswer && !c.unanswered)
    }

    @Test func anAnsweredCardUnlocksIfTheAgentDoesNotMoveOn() throws {
        var c = ready(a)
        let id = try #require(tap(&c))
        _ = c.checked(id, screen: a, record: record())
        clock.t += 9   // however long the call takes, it stays locked
        #expect(!c.canAnswer)
        c.finished(id, .sent)
        clock.t += 4.9; c.refresh()
        #expect(!c.canAnswer && c.pendingKey == "1")
        clock.t += 0.1; c.refresh()
        #expect(c.canAnswer && c.pendingKey == nil)
    }

    /// The core may still hold the key, so nothing more is offered.
    @Test func noButtonsAfterATimeoutUntilTheAgentStopsWaiting() throws {
        var c = ready(a)
        let id = try #require(tap(&c))
        _ = c.checked(id, screen: a, record: record())
        c.finished(id, .maybeSent)
        #expect(c.unanswered && c.choices.isEmpty && !c.canAnswer)
        clock.t += 60; c.refresh()
        c.read(b)
        clock.t += 60; c.refresh()
        c.restart(); c.read(b)
        clock.t += 60; c.refresh()
        #expect(c.choices.isEmpty && tap(&c) == nil, "not a new dialog, time or a reconnect")
        c.stoppedWaiting()
        c.read(b)
        #expect(!c.canAnswer)
        clock.t += 1; c.refresh()
        #expect(c.canAnswer)
    }

    /// The agent moved on and asked again while the call was still out.
    @Test func aKeyStillOutLocksTheNextRequestToo() throws {
        var c = ready(a)
        let id = try #require(tap(&c))
        _ = c.checked(id, screen: a, record: record())
        c.stoppedWaiting()
        c.read(b)
        clock.t += 5; c.refresh()
        #expect(!c.canAnswer)
        c.finished(id, .maybeSent)
        #expect(c.unanswered && c.choices.isEmpty)
    }

    // MARK: Reconnect, and tap ids

    @Test func aReconnectClearsTheCardAndDropsAnUncheckedTap() throws {
        var c = ready(a)
        let id = try #require(tap(&c))
        c.restart()
        #expect(c.dialog == nil && !c.current && !c.canAnswer)
        #expect(c.checked(id, screen: a, record: record()) == nil, "its key must not go out on the new connection")
        c.read(a)
        #expect(!c.canAnswer)
        clock.t += 1; c.refresh()
        #expect(c.canAnswer)
    }

    /// Answer A, B comes up, then an identical A: what is left of the first tap can't touch the second.
    @Test func anOlderTapCannotUnlockANewerOne() throws {
        var c = ready(a)
        let first = try #require(tap(&c))
        _ = c.checked(first, screen: a, record: record())
        c.finished(first, .sent)          // would unlock at +5
        c.read(b)
        clock.t += 1; c.refresh()
        c.read(a)
        clock.t += 1; c.refresh()
        let second = try #require(tap(&c))
        #expect(second != first)
        clock.t += 3; c.refresh()         // the first one's time is up
        #expect(!c.canAnswer && c.pendingKey == "1")
        c.finished(first, .notSent("late"))
        #expect(c.checked(first, screen: a, record: record()) == nil)
        #expect(!c.canAnswer)
        #expect(c.checked(second, screen: a, record: record()) == "1")
    }

    @Test func nextChangeSaysWhenToRefresh() throws {
        var c = newCard()
        #expect(c.nextChange == nil)
        c.read(a)
        #expect(c.nextChange == clock.t + 1)
        clock.t += 1; c.refresh()
        #expect(c.nextChange == nil)
        let id = try #require(tap(&c))
        _ = c.checked(id, screen: a, record: record())
        #expect(c.nextChange == nil)
        c.finished(id, .sent)
        #expect(c.nextChange == clock.t + 5)
    }
}
