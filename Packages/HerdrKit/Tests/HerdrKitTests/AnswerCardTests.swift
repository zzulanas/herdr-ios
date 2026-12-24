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

    /// The store's side. `send` and `finish` do what the app does around a key call.
    private final class Store {
        var pending = PendingInput()
        let at = PendingInput.Place(machine: UUID(), address: "t1")
        var status = "blocked"
    }
    private let store = Store()
    private func sync(_ c: inout AnswerCard) { c.keyCall = store.pending.keyCall(at: store.at) }
    private func settle() {
        store.pending.settle(machine: store.at.machine, terminals: ["t1": record(store.status)])
    }
    private func send(_ c: inout AnswerCard, _ key: String = "1", on s: String) -> Int? {
        guard let shown = c.dialog, let tap = tap(&c, key), let k = c.checked(tap, screen: s, record: record()) else { return nil }
        let id = store.pending.beginKey(k, for: shown, at: store.at, now: clock.t)
        sync(&c)
        return id
    }
    private func finish(_ c: inout AnswerCard, _ id: Int, _ outcome: AgentSend.Outcome) {
        store.pending.endKey(id, outcome, at: store.at, now: clock.t)
        settle(); sync(&c)
    }
    private func status(_ c: inout AnswerCard, _ word: String) {
        store.status = word
        settle(); sync(&c)
        if word != "blocked" { c.stoppedWaiting() }
    }
    private func read(_ c: inout AnswerCard, _ s: String) {
        c.read(s)
        if let d = c.dialog { store.pending.showing(d, at: store.at, now: clock.t) }
        sync(&c)
    }
    /// What Chat -> Terminal -> Chat, or a second window, shows: a new card, same store.
    private func anotherCard(_ s: String) -> AnswerCard {
        var c = newCard()
        sync(&c); read(&c, s)
        clock.t += 1; c.refresh()
        return c
    }

    // MARK: The question is seen first

    private func shownCard(_ s: String) -> AnswerCard {
        var c = AnswerCard(waitsToBeShown: true) { [clock] in clock.t }
        c.read(s); c.questionShown(c.showing)
        clock.t += 1; c.refresh()
        return c
    }

    @Test func theSecondStartsWhenTheQuestionIsShown() {
        var c = AnswerCard(waitsToBeShown: true) { [clock] in clock.t }
        c.read(a)
        clock.t += 10; c.refresh()
        #expect(!c.canAnswer && tap(&c) == nil)
        c.questionShown(c.showing)
        #expect(!c.canAnswer)
        clock.t += 1; c.refresh()
        #expect(c.canAnswer)
    }

    @Test func anotherQuestionHasToBeShownToo() {
        var c = shownCard(a)
        #expect(c.canAnswer)
        let old = c.showing
        c.read(b)
        c.questionShown(old)        // the view was still drawing the last one
        clock.t += 10; c.refresh()
        #expect(c.showing != old && !c.canAnswer && tap(&c) == nil)
        c.questionShown(c.showing)
        clock.t += 1; c.refresh()
        #expect(c.canAnswer)
    }

    @Test func theSameQuestionStaysSeen() {
        var c = shownCard(a)
        let n = c.showing
        c.read(a)
        #expect(c.showing == n && c.canAnswer)
    }

    /// Nothing was sent: the note that says so is at the top.
    @Test func aTapThatSendsNothingShowsTheTopAgain() {
        var c = shownCard(a)
        let n = c.showing
        #expect(tap(&c).map { c.checked($0, screen: nil, record: record()) } == .some(nil))
        #expect(c.showing != n)
        c = shownCard(a)
        let m = c.showing
        // It looks the same but asks for something else.
        #expect(tap(&c).map { c.checked($0, screen: a, record: record("blocked", "another")) } == .some(nil))
        clock.t += 10; c.refresh()
        #expect(c.showing != m && !c.canAnswer)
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
        let id = try #require(send(&c, on: a))
        finish(&c, id, .sent)
        read(&c, b)
        #expect(c.note == .newQuestion && c.pendingKey == nil && !c.canAnswer && tap(&c) == nil)
        clock.t += 1; c.refresh()
        #expect(c.canAnswer)
    }

    /// Tap A; a poll shows B; then the tap's own read comes back as A.
    @Test func aDialogChangeDropsATapThatIsStillBeingChecked() throws {
        var c = ready(a)
        let id = try #require(tap(&c))
        c.read(b)
        #expect(c.note == .changedNothingSent && c.pendingKey == nil && !c.canAnswer)
        #expect(c.checked(id, screen: a, record: record()) == nil)
        #expect(c.dialog == AgentDialog(screen: b))
        clock.t += 1; c.refresh()
        #expect(c.canAnswer, "not stuck")
        // Also when A is back before the read is.
        let second = try #require(tap(&c))
        c.read(a); c.read(b)
        #expect(c.checked(second, screen: b, record: record()) == nil)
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
        let id = try #require(send(&c, on: a))
        #expect(c.pendingKey == "1" && !c.canAnswer)
        finish(&c, id, outcome)
        #expect(c.pendingKey == nil && c.canAnswer && !c.unanswered && c.note == nil)
    }

    @Test func anAnswerThatDoesNotShowUnlocksAndSaysSo() throws {
        var c = ready(a)
        let id = try #require(send(&c, on: a))
        clock.t += 9   // however long the call takes, it stays locked
        #expect(!c.canAnswer)
        finish(&c, id, .sent)
        clock.t += 4.9; c.refresh()
        #expect(!c.canAnswer && c.pendingKey == "1" && c.note == nil)
        clock.t += 0.1; c.refresh()
        #expect(c.canAnswer && c.pendingKey == nil && c.note == .answerNotShown)
        #expect(anotherCard(a).note == .answerNotShown)
        #expect(send(&c, on: a) != nil)
        #expect(c.note == nil)
    }

    // MARK: A key outlives the card that sent it

    /// Chat -> Terminal -> Chat while the call is out, on the same dialog.
    @Test func aNewCardCantSendASecondKey() throws {
        var c = ready(a)
        let id = try #require(send(&c, on: a))
        var d = anotherCard(a)
        #expect(!d.canAnswer && d.pendingKey == "1" && tap(&d) == nil)
        clock.t += 60; d.refresh()
        #expect(!d.canAnswer, "for as long as the call takes")
        // The result reaches the new card: confirmed, so it waits for the agent to move on.
        finish(&d, id, .sent)
        #expect(!d.canAnswer)
        clock.t += 5; d.refresh()
        #expect(d.canAnswer && d.note == .answerNotShown)
    }

    /// Two windows check their taps at the same time; only one key goes out.
    @Test func twoCardsSendOneKey() throws {
        var c = ready(a), d = anotherCard(a)
        let dialog = try #require(c.dialog)
        let t1 = try #require(tap(&c)), t2 = try #require(tap(&d))
        let r = record()
        #expect(c.checked(t1, screen: a, record: r) == "1" && d.checked(t2, screen: a, record: r) == "1")
        let first = store.pending.beginKey("1", for: dialog, at: store.at, now: clock.t)
        let second = store.pending.beginKey("1", for: dialog, at: store.at, now: clock.t)
        #expect(first != nil && second == nil)
    }

    /// A is answered at the desk while our key is held; the agent works, then asks B.
    @Test func aKeyStillOutLocksTheNextRequestToo() throws {
        var c = ready(a)
        let id = try #require(send(&c, on: a))
        status(&c, "working")
        status(&c, "blocked")
        var d = anotherCard(b)
        #expect(!d.canAnswer && d.otherKeyOut && d.pendingKey == nil && tap(&d) == nil)
        finish(&d, id, .maybeSent)
        #expect(d.unanswered && d.choices.isEmpty)
        status(&d, "working")
        status(&d, "blocked")
        #expect(anotherCard(b).canAnswer)
    }

    /// Confirmed while B shows: it may have landed on B, so wait for a new look at the screen.
    @Test func aKeyConfirmedUnderAnotherDialogLocksItBriefly() throws {
        var c = ready(a)
        let id = try #require(send(&c, on: a))
        read(&c, b)
        clock.t += 3; c.refresh()
        finish(&c, id, .sent)
        #expect(!c.canAnswer && c.nextChange == clock.t + 1)
        clock.t += 1; c.refresh()
        #expect(c.canAnswer && c.note == .newQuestion)
        read(&c, b)
        #expect(c.keyCall == nil)
    }

    /// The core may still hold the key, so nothing more is offered, on this card or a new one.
    @Test func noButtonsAfterATimeoutUntilTheAgentStopsWaiting() throws {
        var c = ready(a)
        let id = try #require(send(&c, on: a))
        finish(&c, id, .maybeSent)
        #expect(c.unanswered && c.choices.isEmpty && !c.canAnswer)
        clock.t += 60; c.refresh()
        read(&c, b)
        c.restart(); read(&c, b)
        clock.t += 60; c.refresh()
        #expect(c.choices.isEmpty && tap(&c) == nil, "not a new dialog, time or a reconnect")
        var d = anotherCard(b)
        #expect(d.unanswered && d.choices.isEmpty && !d.canAnswer, "nor a new card")
        status(&d, "working")
        status(&d, "blocked")
        read(&d, b)
        #expect(!d.canAnswer)
        clock.t += 1; d.refresh()
        #expect(d.canAnswer)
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

    /// Answer A, B comes up, then an identical A: what is left of the first key can't touch the second.
    @Test func anOlderKeyCannotUnlockANewerOne() throws {
        var c = ready(a)
        let first = try #require(send(&c, on: a))
        finish(&c, first, .sent)          // would unlock at +5
        clock.t += 1
        read(&c, b)
        clock.t += 1; c.refresh()
        read(&c, a)
        clock.t += 1; c.refresh()
        #expect(c.note == .newQuestion)
        let second = try #require(send(&c, on: a))
        #expect(second != first)
        clock.t += 3; c.refresh()         // the first one's time is up
        #expect(!c.canAnswer && c.pendingKey == "1")
        finish(&c, first, .notSent("late"))
        #expect(!c.canAnswer)
        finish(&c, second, .notSent("no"))
        #expect(c.canAnswer)
    }

    // MARK: Options at the card's edge

    @Test func onlyAnOptionThatShowsTakesATap() {
        func ok(_ top: Double, _ height: Double, room: Double = 150) -> Bool {
            AnswerCard.inView(option: top...(top + height), visible: 0...room)
        }
        #expect(ok(0, 44) && ok(50, 44) && ok(106, 44))
        #expect(ok(109, 44) && ok(-3, 44))                                  // nearly
        #expect(!ok(141, 44) && !ok(125, 44) && !ok(-35, 44) && !ok(-10, 44))   // a sliver, most of it, at either edge
        #expect(!ok(150, 44) && !ok(400, 44) && !ok(-44, 44))               // out of sight
        // Its text starts 8 pt inside it, so no line is ever cut, however tall it is.
        #expect(ok(8, 150) && ok(-8, 150) && !ok(9, 150) && !ok(-9, 150))
        #expect(ok(258, 250, room: 500) && !ok(259, 250, room: 500) && !ok(275, 250, room: 500))
        // Taller than the room: it has to fill it, with its end in view.
        #expect(ok(-150, 300) && ok(-142, 300) && ok(-158, 300))
        #expect(!ok(0, 300) && !ok(-75, 300) && !ok(-141, 300) && !ok(-159, 300) && !ok(-200, 300) && !ok(100, 300))
        #expect(ok(0, 150) && ok(-1, 152))
        #expect(!ok(0, 0) && !ok(0, 44, room: 0))
    }

    /// Tap after tap, from a sliver: a tall option shows its top, then all the rest without a gap, and then
    /// it can be answered.
    @Test func aTallOptionIsShownFromItsTopToItsEnd() {
        for height in stride(from: 44.0, through: 1500, by: 7) {
            for room in stride(from: 120.0, through: 500, by: 13) {
                var top = room - 9, read = 0.0, taps = 0       // 9 pt of it show above the lower edge
                #expect(!AnswerCard.inView(option: top...(top + height), visible: 0...room))
                while !AnswerCard.inView(option: top...(top + height), visible: 0...room), taps < 50 {
                    // As scrollTo places it; without a stop its end goes to the lower edge.
                    top = AnswerCard.nextStop(option: top...(top + height), visible: 0...room).map { $0 * (room - height) } ?? room - height
                    #expect(-top <= read, "\(height) in \(room): skips from \(read) to \(-top)")
                    read = max(read, room - top)
                    taps += 1
                }
                #expect(taps < 50 && read >= height - 8, "\(height) in \(room)")
                if height <= room { #expect(taps == 1) }
            }
        }
    }

    @Test func whereATapOnATallOptionScrolls() {
        func stop(_ top: Double, _ height: Double) -> Double? { AnswerCard.nextStop(option: top...(top + height), visible: 0...150) }
        #expect(stop(141, 44) == nil && stop(-20, 150) == nil)
        #expect(stop(141, 250) == 0 && stop(2, 250) == 0)       // its top first
        #expect(stop(0, 250) == 1 && stop(-90, 250) == 1)       // then its end
        #expect(stop(0, 600) == 0.25 && stop(-337.5, 600) == 1)
    }

    @Test func aTapThatScrollsLocksTheOptionsForASecond() {
        var c = ready(a)
        c.optionsMoved()
        #expect(!c.canAnswer && tap(&c) == nil)
        #expect(c.note == nil && c.pendingKey == nil)
        clock.t += 0.9; c.refresh()
        #expect(tap(&c) == nil)
        clock.t += 0.2; c.refresh()
        #expect(tap(&c) != nil)
    }

    @Test func nextChangeSaysWhenToRefresh() throws {
        var c = newCard()
        #expect(c.nextChange == nil)
        c.read(a)
        #expect(c.nextChange == clock.t + 1)
        clock.t += 1; c.refresh()
        #expect(c.nextChange == nil)
        let id = try #require(send(&c, on: a))
        #expect(c.nextChange == nil)
        finish(&c, id, .sent)
        #expect(c.nextChange == clock.t + 5)
        clock.t += 5; c.refresh()
        #expect(c.nextChange == nil)
    }
}
