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
}
