import Foundation

/// The blocked card's state: which dialog it shows, and whether a tap may answer it.
/// Pure (the clock is injected), so every path is unit-tested. The view feeds it
/// screen reads and call results, and calls `refresh()` when `nextChange` is due.
///
/// A key sent for the wrong dialog can approve something nobody read. So:
/// - A dialog that has just appeared can't be answered for `settleTime`. Permission
///   dialogs look alike and their buttons sit in the same place, so a tap meant for
///   the last one would land on this one.
/// - A tap is checked against a fresh read of the whole dialog (`AgentDialog.check`).
/// - One tap at a time, locked while its key is on the way.
/// - After a key call with no answer, there are no more buttons (see `unanswered`).
public struct AnswerCard {
    public enum Note: Equatable, Sendable {
        /// Another dialog replaced the one that was here.
        case newQuestion
        /// It changed under a tap; nothing was sent.
        case changedNothingSent
        /// The screen couldn't be read to check a tap; nothing was sent.
        case uncheckedNothingSent
    }

    public static let settleTime: TimeInterval = 1
    /// How long to wait for the agent to move on after a key was typed.
    public static let answeredTime: TimeInterval = 5

    /// What is on screen; nil when there's no dialog the app can read.
    public private(set) var dialog: AgentDialog?
    /// The last read worked on this connection, so `dialog` is what's on screen.
    public private(set) var current = false
    public private(set) var note: Note?
    /// A key was sent and no answer came back. The core may still hold it, for as
    /// long as someone keeps typing at the desk, and will type it into whatever is
    /// showing then. A second key could land behind it on the wrong dialog, so
    /// nothing is offered until the agent stops waiting or the card is new.
    public private(set) var unanswered = false

    private struct Tap {
        enum Stage { case checking, calling, sent(until: TimeInterval) }
        var id: Int, dialog: AgentDialog, key: String, request: String
        var stage = Stage.checking
    }
    private var tap: Tap?
    private var lastID = 0
    private var settlesAt: TimeInterval?
    /// The last dialog shown, kept across a gap (a half-drawn screen, a reconnect).
    private var last: AgentDialog?
    private let clock: () -> TimeInterval

    public init(clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) { self.clock = clock }

    // MARK: What to draw

    /// The options to offer as buttons; those that need typed text aren't.
    public var choices: [AgentDialog.Option] {
        guard let dialog, !unanswered, !dialog.takingText else { return [] }
        return dialog.options.filter { !$0.needsText }
    }

    public var canAnswer: Bool {
        current && !choices.isEmpty && !locked && (settlesAt.map { clock() >= $0 } ?? true)
    }

    /// The option whose answer is on its way, for its spinner.
    public var pendingKey: String? { locked && tap?.dialog == dialog ? tap?.key : nil }

    /// When `refresh()` is next due.
    public var nextChange: TimeInterval? {
        var due = settlesAt
        if case .sent(let until)? = tap?.stage { due = min(due ?? until, until) }
        return due
    }
    public var now: TimeInterval { clock() }

    private var locked: Bool {
        guard let tap else { return false }
        if case .sent(let until) = tap.stage { return clock() < until }
        return true
    }

    // MARK: What happens

    /// A new connection or a resume: what was on screen before is not an offer any more.
    public mutating func restart() {
        dialog = nil; current = false; note = nil; settlesAt = nil
        if case .checking? = tap?.stage { tap = nil }   // its key must not go out on the new connection
    }

    /// The agent isn't waiting any more: whatever comes next is a fresh start.
    public mutating func stoppedWaiting() {
        dialog = nil; note = nil; settlesAt = nil; last = nil; unanswered = false
        if case .calling? = tap?.stage { return }
        tap = nil
    }

    public mutating func readFailed() { current = false }

    public mutating func read(_ screen: String) { show(AgentDialog.read(screen)) }

    private mutating func show(_ d: AgentDialog?) {
        current = true
        guard d != dialog else { return }
        dialog = d
        note = nil
        if let d {
            settlesAt = clock() + Self.settleTime
            if let last, last != d { note = .newQuestion }
            last = d
        }
        // Answered, and the next one is up. While the call is out its key may still be held: stay locked.
        if case .sent? = tap?.stage, tap?.dialog != d { tap = nil }
    }

    /// Clears what has run out, by the clock, so a late call can't unlock anything early.
    public mutating func refresh() {
        if let s = settlesAt, clock() >= s { settlesAt = nil }
        if tap != nil, !locked { tap = nil }
    }

    /// A tap on an option of `shown`. Returns an id for the calls below, or nil if it doesn't count.
    /// - Parameter request: the record's `statusMessage` now.
    public mutating func tapped(_ key: String, on shown: AgentDialog, request: String) -> Int? {
        guard canAnswer, shown == dialog, choices.contains(where: { $0.key == key }) else { return nil }
        lastID += 1
        note = nil
        tap = Tap(id: lastID, dialog: shown, key: key, request: request)
        return lastID
    }

    /// The fresh read for tap `id` (nil: it failed). Returns the key to send, or nil to send nothing.
    /// - Parameter record: the terminal's record after the read.
    public mutating func checked(_ id: Int, screen: String?, record: TerminalRecord?) -> String? {
        guard let t = tap, t.id == id, case .checking = t.stage else { return nil }
        guard let screen else {
            tap = nil; current = false; note = .uncheckedNothingSent
            return nil
        }
        switch AgentDialog.check(tapped: t.key, shown: t.dialog, request: t.request, screen: screen, record: record) {
        case .send(let key):
            tap?.stage = .calling
            return key
        case .changed(let d):
            tap = nil
            show(d)
            // Also when it looks the same but is another request.
            settlesAt = clock() + Self.settleTime
            note = .changedNothingSent
            return nil
        }
    }

    /// The key call for tap `id` ended.
    public mutating func finished(_ id: Int, _ outcome: AgentSend.Outcome) {
        guard let t = tap, t.id == id, case .calling = t.stage else { return }
        switch outcome {
        case .sent:
            // Locked until the agent moves on; if it doesn't, unlock rather than spin forever.
            tap = t.dialog == dialog || dialog == nil ? t : nil
            tap?.stage = .sent(until: clock() + Self.answeredTime)
        case .maybeSent:
            tap = nil; unanswered = true
        case .waitingOnChoice, .notConnected, .notSent:
            tap = nil
        }
    }
}
