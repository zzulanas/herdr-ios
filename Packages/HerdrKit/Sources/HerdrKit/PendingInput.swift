import Foundation

/// What the phone has not finished sending, per machine and terminal: unsent text, and
/// the last key sent to a dialog. The store owns it, so it outlives any screen: switching
/// between Chat and Terminal, leaving the agent, or opening a second window. In memory only.
public struct PendingInput: Equatable {
    /// Addresses such as `t4` repeat across machines, so the machine is part of the key.
    public struct Place: Hashable, Sendable {
        public var machine: UUID?
        public var address: String
        public init(machine: UUID?, address: String) { self.machine = machine; self.address = address }
    }

    /// A key sent to answer a dialog. While it is out, or after its call ended with no
    /// answer, the core may still hold it and type it into whatever is showing then, so
    /// no card offers buttons: a second key could land on a dialog nobody has read.
    ///
    /// It never locks for good. What clears it:
    /// - `out`: only its call ending, which it always does (answer, timeout or lost
    ///   connection). Not the agent moving on: the key may still be on its way to the next dialog.
    /// - `sent` (confirmed): the agent stops waiting, another dialog comes up, or
    ///   `answeredTime` passes. A refused call leaves nothing.
    /// - `unanswered`: the agent stops waiting, or its terminal is gone.
    /// - Any of them: the machine's host, port or user changes, or it is removed (`forget`).
    public struct KeyCall: Equatable, Sendable {
        public enum Stage: Equatable, Sendable { case out, sent(at: TimeInterval), unanswered }
        public let id: Int
        public let key: String
        public let dialog: AgentDialog
        public internal(set) var stage = Stage.out
    }

    /// How long to wait for the agent to move on after a key was typed.
    public static let answeredTime: TimeInterval = 5
    /// How long a confirmed key locks a dialog other than its own: it may have just landed there.
    public static let landingTime: TimeInterval = 1

    private var drafts: [Place: String] = [:]
    private var sending: Set<Place> = []
    private var calls: [Place: KeyCall] = [:]
    private var lastID = 0

    public init() {}

    // MARK: Drafts

    public func draft(at p: Place) -> String? { drafts[p] }
    public mutating func setDraft(_ text: String, at p: Place) { drafts[p] = text }
    public func isSending(at p: Place) -> Bool { sending.contains(p) }
    public mutating func setSending(_ on: Bool, at p: Place) {
        if on { sending.insert(p) } else { sending.remove(p) }
    }

    // MARK: Keys

    public func keyCall(at p: Place) -> KeyCall? { calls[p] }

    /// Starts a key call. Nil (send nothing) while an earlier key still locks `dialog`,
    /// whichever window or card sent it.
    public mutating func beginKey(_ key: String, for dialog: AgentDialog, at p: Place, now: TimeInterval) -> Int? {
        if let c = calls[p], c.locks(dialog, now: now) { return nil }
        lastID += 1
        calls[p] = KeyCall(id: lastID, key: key, dialog: dialog)
        return lastID
    }

    /// Key call `id` ended. Ignored if its machine was forgotten meanwhile.
    public mutating func endKey(_ id: Int, _ outcome: AgentSend.Outcome, at p: Place, now: TimeInterval) {
        guard let c = calls[p], c.id == id, c.stage == .out else { return }
        switch outcome {
        case .sent: calls[p]?.stage = .sent(at: now)
        case .maybeSent: calls[p]?.stage = .unanswered
        case .waitingOnChoice, .notConnected, .notSent: calls[p] = nil
        }
    }

    /// `dialog` is on screen at `p`: a confirmed key for another one has done its work.
    public mutating func showing(_ dialog: AgentDialog, at p: Place, now: TimeInterval) {
        if let c = calls[p], case .sent = c.stage, c.dialog != dialog, !c.locks(dialog, now: now) { calls[p] = nil }
    }

    /// The machine's current terminal table: ended calls are cleared where the agent isn't
    /// waiting any more or the terminal is gone.
    public mutating func settle(machine: UUID?, terminals: [String: TerminalRecord]) {
        for (p, c) in calls where p.machine == machine && c.stage != .out {
            let r = terminals[p.address]
            if r?.isLive != true || !AgentSend.isWaitingOnChoice(r?.statusWord) { calls[p] = nil }
        }
    }

    /// The machine was removed, or its host, port or user changed, so it may be another box
    /// with other agents behind the same addresses.
    public mutating func forget(machine: UUID?) {
        drafts = drafts.filter { $0.key.machine != machine }
        sending = sending.filter { $0.machine != machine }
        calls = calls.filter { $0.key.machine != machine }
    }
}

extension PendingInput.KeyCall {
    /// When a confirmed key stops locking `dialog` (nil: none readable); nil while there's no such time.
    func unlocks(_ dialog: AgentDialog?) -> TimeInterval? {
        guard case .sent(let at) = stage else { return nil }
        return at + (dialog == nil || dialog == self.dialog ? PendingInput.answeredTime : PendingInput.landingTime)
    }
    func locks(_ dialog: AgentDialog?, now: TimeInterval) -> Bool { unlocks(dialog).map { now < $0 } ?? true }
}
