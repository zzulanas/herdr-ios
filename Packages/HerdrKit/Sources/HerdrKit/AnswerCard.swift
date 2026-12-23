import Foundation

/// The blocked card's state: which dialog it shows, and whether a tap may answer it.
/// Pure (the clock is injected), so every path is unit-tested. The view feeds it
/// screen reads and call results, and calls `refresh()` when `nextChange` is due.
///
/// A key sent for the wrong dialog can approve something nobody read. So:
/// - A dialog that has just appeared can't be answered for `settleTime`. Permission
///   dialogs look alike and their buttons sit in the same place, so a tap meant for
///   the last one would land on this one.
/// - Nor before its question has been in view: the card can be scrolled down to the last one's
///   options. `settleTime` starts when the view has drawn it from the top (`questionShown`).
/// - An option takes a tap only when it can be read (`inView`), not a sliver of it at the card's edge.
/// - A tap is checked against a fresh read of the whole dialog (`AgentDialog.check`).
/// - One tap at a time, and none while a key from any card locks this one (`keyCall`).
public struct AnswerCard {
    public enum Note: Equatable, Sendable {
        /// Another dialog replaced the one that was here.
        case newQuestion
        /// It changed under a tap; nothing was sent.
        case changedNothingSent
        /// The screen couldn't be read to check a tap; nothing was sent.
        case uncheckedNothingSent
        /// A key was typed a while ago, but its dialog is still up.
        case answerNotShown
    }

    public static let settleTime: TimeInterval = 1

    /// What is on screen; nil when there's no dialog the app can read.
    public private(set) var dialog: AgentDialog?
    /// Goes up whenever there is something new to see first. The view starts at its top for each.
    public private(set) var showing = 0
    /// The last `showing` that the view drew; nil when no view reports it.
    private var seen: Int?
    /// The last read worked on this connection, so `dialog` is what's on screen.
    public private(set) var current = false
    private var ownNote: Note?
    /// The last key sent to this terminal, by this card or an earlier one. The store keeps it
    /// (`PendingInput`, which says what clears it); set it before every use of the card.
    public var keyCall: PendingInput.KeyCall?

    /// A tap being checked. Once checked, it is the store's `keyCall`.
    private struct Tap { var id: Int, dialog: AgentDialog, key: String, request: String }
    private var tap: Tap?
    private var lastID = 0
    private var settlesAt: TimeInterval?
    /// Only so that `refresh()` changes the value, and the view draws again.
    private var refreshed: TimeInterval = 0
    /// The last dialog shown, kept across a gap (a half-drawn screen, a reconnect).
    private var last: AgentDialog?
    private let clock: () -> TimeInterval

    /// - Parameter waitsToBeShown: nothing can be answered before `questionShown`.
    public init(waitsToBeShown: Bool = false, clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.clock = clock
        seen = waitsToBeShown ? -1 : nil
    }

    // MARK: What to draw

    public var note: Note? {
        if let ownNote { return ownNote }
        // Buttons are back after `answeredTime`, but another tap should be a decision.
        guard let c = keyCall, case .sent = c.stage, c.dialog == dialog, !c.locks(dialog, now: clock()) else { return nil }
        return .answerNotShown
    }

    /// A key was sent and no answer came back, so there are no buttons.
    public var unanswered: Bool { keyCall?.stage == .unanswered }
    /// A key for another dialog is still on its way.
    public var otherKeyOut: Bool { keyCall.map { $0.stage == .out && $0.dialog != dialog } ?? false }

    /// The options to offer as buttons; those that need typed text aren't.
    public var choices: [AgentDialog.Option] {
        guard let dialog, !unanswered, !dialog.takingText else { return [] }
        return dialog.options.filter { !$0.needsText }
    }

    public var canAnswer: Bool {
        current && !choices.isEmpty && !locked && (seen == nil || seen == showing) && (settlesAt.map { clock() >= $0 } ?? true)
    }

    /// The option whose answer is on its way, for its spinner.
    public var pendingKey: String? {
        if let tap { return tap.key }
        guard let c = keyCall, c.stage != .unanswered, c.dialog == dialog, c.locks(dialog, now: clock()) else { return nil }
        return c.key
    }

    /// When `refresh()` is next due.
    public var nextChange: TimeInterval? {
        let unlocks = keyCall?.unlocks(dialog).flatMap { $0 > clock() ? $0 : nil }
        return [settlesAt, unlocks].compactMap { $0 }.min()
    }
    public var now: TimeInterval { clock() }

    private var locked: Bool { tap != nil || keyCall?.locks(dialog, now: clock()) == true }

    // MARK: What happens

    /// A new connection or a resume: what was on screen before is not an offer any more.
    public mutating func restart() {
        if dialog != nil { showing += 1 }
        dialog = nil; current = false; ownNote = nil; settlesAt = nil
        tap = nil   // its key must not go out on the new connection
    }

    /// The agent isn't waiting any more: whatever comes next is a fresh start.
    public mutating func stoppedWaiting() {
        if dialog != nil { showing += 1 }
        dialog = nil; ownNote = nil; settlesAt = nil; last = nil; tap = nil
    }

    /// The view has drawn `n` (`showing` then) from its top, question first.
    public mutating func questionShown(_ n: Int) {
        guard n == showing, seen != nil else { return }
        seen = n
        if dialog != nil { settlesAt = clock() + Self.settleTime }
    }

    /// Whether an option shows well enough for a tap on it to count: all of it, but for its empty edge.
    /// One that is taller than the part of the card that scrolls (large text) has to fill that instead,
    /// down to its end.
    /// - Parameters:
    ///   - option: from its top to its bottom, in points.
    ///   - visible: what shows, on the same scale.
    public static func inView(option: ClosedRange<Double>, visible: ClosedRange<Double>) -> Bool {
        let height = option.upperBound - option.lowerBound, room = visible.upperBound - visible.lowerBound
        guard height > 0, room > 0 else { return false }
        let shows = min(option.upperBound, visible.upperBound) - max(option.lowerBound, visible.lowerBound)
        let needed = min(height, room), edge = min(needed * 0.1, 8)     // 8: above and below its text
        return shows >= needed - edge && option.upperBound - visible.upperBound <= edge
    }

    /// Where a tap that doesn't count scrolls to, as the share of an option's height that is put at the same
    /// share of the view: 0 its top, 1 its end. Nil: it fits, so just far enough to show it.
    /// One that is too tall goes to its top first, then on by less than a view: nothing goes by unread.
    public static func nextStop(option: ClosedRange<Double>, visible: ClosedRange<Double>) -> Double? {
        let height = option.upperBound - option.lowerBound, room = visible.upperBound - visible.lowerBound
        guard room > 0, height > room else { return nil }
        let above = visible.lowerBound - option.lowerBound      // what's hidden of its beginning
        guard above > -1 else { return 0 }
        return min(1, (max(0, above) + room * 0.75) / (height - room))
    }

    /// A tap moved the options instead of answering, so another one may be under the finger now.
    public mutating func optionsMoved() {
        if dialog != nil { settlesAt = clock() + Self.settleTime }
    }

    public mutating func readFailed() { current = false }

    public mutating func read(_ screen: String) { show(AgentDialog.read(screen)) }

    private mutating func show(_ d: AgentDialog?) {
        current = true
        guard d != dialog else { return }
        dialog = d
        showing += 1
        ownNote = nil
        if let d {
            settlesAt = clock() + Self.settleTime
            if let last, last != d { ownNote = .newQuestion }
            last = d
        }
        // It changed under a tap that is still being checked: that tap was for what was there before.
        if tap != nil { tap = nil; ownNote = .changedNothingSent }
    }

    /// Clears what has run out, by the clock, so a late call can't unlock anything early.
    public mutating func refresh() {
        if let s = settlesAt, clock() >= s { settlesAt = nil }
        refreshed = clock()
    }

    /// A tap on an option of `shown`. Returns an id for the calls below, or nil if it doesn't count.
    /// - Parameter request: the record's `statusMessage` now.
    public mutating func tapped(_ key: String, on shown: AgentDialog, request: String) -> Int? {
        guard canAnswer, shown == dialog, choices.contains(where: { $0.key == key }) else { return nil }
        lastID += 1
        ownNote = nil
        tap = Tap(id: lastID, dialog: shown, key: key, request: request)
        return lastID
    }

    /// The fresh read for tap `id` (nil: it failed). Returns the key to send, or nil to send nothing.
    /// The caller starts the key call at once (`PendingInput.beginKey`), which is what locks the card then.
    /// - Parameter record: the terminal's record after the read.
    public mutating func checked(_ id: Int, screen: String?, record: TerminalRecord?) -> String? {
        guard let t = tap, t.id == id else { return nil }
        tap = nil
        guard let screen else {
            current = false; ownNote = .uncheckedNothingSent
            showing += 1    // the note is at the top
            return nil
        }
        switch AgentDialog.check(tapped: t.key, shown: t.dialog, request: t.request, screen: screen, record: record) {
        case .send(let key):
            return key
        case .changed(let d):
            let before = showing
            show(d)
            // Also when it looks the same but is another request.
            if showing == before { showing += 1 }
            settlesAt = clock() + Self.settleTime
            ownNote = .changedNothingSent
            return nil
        }
    }
}
