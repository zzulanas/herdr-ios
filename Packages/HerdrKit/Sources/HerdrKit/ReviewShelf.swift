import Foundation

/// What Home says about reviews: the newest few that wait for an answer, and whether there is more.
public struct ReviewShelf: Equatable, Sendable {
    public let rows: [ReviewIndex.Entry]
    /// All that wait, shown or not.
    public let waiting: Int
    /// Some cards aren't among `rows`: more that wait, or answered ones.
    public let hasMore: Bool
    /// Nothing waits, but there are answered cards to look back at.
    public var onlyAnswered: Bool { rows.isEmpty && hasMore }

    public init(_ index: ReviewIndex?, limit: Int = 3) {
        let cards = index?.cards ?? []
        let all = cards.filter { $0.state == .waiting }
        rows = Array(all.prefix(limit))
        waiting = all.count
        hasMore = cards.count > rows.count
    }
}

/// The agent that published a card, if it still has its terminal.
public enum ReviewAgent {
    /// - Parameter created: when the card was. A terminal that started later only has the same name:
    ///   names start over when a core loses its state.
    public static func address(_ terminal: String?, created: Int, in terminals: [String: TerminalRecord]) -> String? {
        guard let terminal, let record = terminals[terminal], record.isLive else { return nil }
        if let started = record.raw["created_ms"].double, started / 1000 > Double(created) + 60 { return nil }
        return terminal
    }

    /// Why an answer isn't typed into a card's terminal.
    public enum Doubt: String, Codable, Sendable {
        /// The card names no terminal of its own core.
        case noTerminal
        /// The terminal is gone, or it's a later one with the same name.
        case gone
        /// Its terminal is there, with a shell or another program in it.
        case ended
        /// What runs there now started after the card was published.
        case startedLater
        /// It doesn't report a status, so neither the app nor the core can see a dialog that a message would answer.
        case noStatus
        /// Something needed to check it is missing.
        case cannotTell
    }

    /// Nil: the program in front of the card's terminal was already running when the card was
    /// published there, so it's the same process. That doesn't show whether its conversation
    /// was cleared or changed since, nor that this program, and not one behind it, published the card.
    /// - Parameters:
    ///   - record: the terminal now, read from the core just before.
    ///   - isAgent: the program in front is an agent.
    ///   - started: when that program (`foreground.pid`) started, by the machine's clock; nil if unknown.
    public static func doubt(terminal: String?, created: Int, record: TerminalRecord?, isAgent: Bool, started: Int?) -> Doubt? {
        guard let terminal, !terminal.contains("/") else { return .noTerminal }
        guard let record, record.address == terminal, record.isLive else { return .gone }
        guard let opened = record.raw["created_ms"].double else { return .cannotTell }
        if opened / 1000 > Double(created) + 1 { return .gone }
        guard pid(record) != nil else { return .cannotTell }
        if !isAgent || Programs.identify(app: nil, argv: record.argv).isShell { return .ended }
        guard let started, started > 0 else { return .cannotTell }
        if started > created { return .startedLater }
        return record.statusWord == nil ? .noStatus : nil
    }

    /// The program in front.
    public static func pid(_ record: TerminalRecord) -> Int? { record.raw["foreground"]["pid"].int.flatMap { $0 > 0 ? $0 : nil } }

    /// Prints when a program started, in seconds since 1970; 0 if it isn't running or `ps` can't say.
    public static func startTime(of pid: Int) -> [String] { ["python3", "-c", startScript, String(pid)] }
    public static func startTime(_ result: ExecResult) -> Int? {
        guard result.code == 0, !result.timedOut else { return nil }
        return Int(String(decoding: result.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0 > 0 ? $0 : nil }
    }

    static let startScript = #"""
    import os, subprocess, sys, time
    try:
        said = subprocess.run(['ps', '-o', 'lstart=', '-p', sys.argv[1]], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                              env=dict(os.environ, LC_ALL='C'), timeout=10).stdout.decode().strip()
        print(int(time.mktime(time.strptime(said))) if said else 0)
    except Exception:
        print(0)
    """#
}
