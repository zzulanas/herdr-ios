import Foundation

/// How text typed on the phone may reach a terminal, and what a failed send
/// means. Pure, so every outcome is unit-tested.
///
/// The rule: text for an agent goes only through the core's `terminal.send`,
/// which refuses while a dialog is up. Raw typing plus Enter would accept the
/// dialog's highlighted option, so it is for plain terminals only.
public enum AgentSend {
    public enum Route: Equatable, Sendable {
        /// `terminal.send`: the core pastes, presses Enter, and refuses a blocked agent.
        case agent
        /// Raw bytes plus Enter on the attached stream. Never for an agent.
        case raw
        /// Send nothing and keep the draft.
        case refuse(Outcome)
    }

    public enum Outcome: Equatable, Sendable {
        case sent
        /// The agent is showing a dialog; typing would answer it.
        case waitingOnChoice
        case notConnected
        /// No answer came back, so it may or may not have been typed. Never send again automatically.
        case maybeSent
        /// The core said no; nothing was typed.
        case notSent(String)

        /// Only a confirmed send may clear the draft.
        public var keepsDraft: Bool { self != .sent }
    }

    /// The agent has a dialog up. "error" also needs attention, but the agent
    /// is back at its prompt and takes a message.
    public static func isWaitingOnChoice(_ statusWord: String?) -> Bool { statusWord == "blocked" }

    /// The dialog up may be a permission request, where a typed "no" and Enter runs the command.
    /// Only a question ("answer: …") takes words; anything unknown counts as a permission.
    public static func typedWordsCanApprove(_ record: TerminalRecord?) -> Bool {
        isWaitingOnChoice(record?.statusWord) && record?.statusMessage.hasPrefix("answer:") != true
    }

    /// - Parameters:
    ///   - record: the terminal's record; nil when the app doesn't know it (so it can't be ruled out as an agent).
    ///   - agentProgram: the program is a known agent, even if it hasn't reported a status yet.
    ///   - connected: the app has a live connection to the core.
    ///   - streamLive: the terminal's own stream is attached.
    public static func route(record: TerminalRecord?, agentProgram: Bool, connected: Bool, streamLive: Bool) -> Route {
        guard connected, let record else { return .refuse(.notConnected) }
        if isWaitingOnChoice(record.statusWord) { return .refuse(.waitingOnChoice) }
        if agentProgram || record.statusWord != nil { return .agent }
        return streamLive ? .raw : .refuse(.notConnected)
    }

    /// The bytes to type for `text`: only on the raw route. However short, text
    /// typed at an agent's dialog can answer it ("n" plus Enter accepts "1. Yes").
    public static func typed(_ text: String, via route: Route) -> [UInt8]? {
        route == .raw ? Array(text.utf8) + [0x0d] : nil
    }

    /// What a finished call to the core means (nil = it succeeded).
    public static func outcome(of error: Error?) -> Outcome {
        guard let error else { return .sent }
        guard let e = error as? HerdrError else { return .maybeSent }
        switch e.kind {
        case "blocked": return .waitingOnChoice
        case "not_connected": return .notConnected
        // The request had gone out (or may have) when these happened. "unavailable" is
        // also what the core says when another machine's reply was lost or late.
        case "timeout", "lost", "closed", "unavailable": return .maybeSent
        default: return .notSent(e.localizedDescription)
        }
    }
}
