import Foundation

/// Home's agent sections (Needs you, Working, Done, Idle).
///
/// A sub-agent sits under its parent unless it is more urgent than the row it
/// would sit under: then it gets its own row in its own section, so a waiting or
/// working one is never filed under "Idle". Every agent appears exactly once.
public enum HomeGrouping {
    public struct Agent: Equatable, Sendable {
        public var id: String
        public var parent: String?
        public var attention: Attention
        public init(id: String, parent: String? = nil, attention: Attention) {
            self.id = id; self.parent = parent; self.attention = attention
        }
    }

    public struct Row: Equatable, Sendable {
        public var id: String
        /// Drawn under the row above it, as part of that agent's family.
        public var nested: Bool
        /// The listed parent of a sub-agent that has its own row, to name it there.
        public var parent: String?
        public init(id: String, nested: Bool = false, parent: String? = nil) {
            self.id = id; self.nested = nested; self.parent = parent
        }
    }

    public struct Section: Equatable, Sendable {
        /// .blocked, .working, .done or .idle.
        public var attention: Attention
        public var rows: [Row]
        /// Rows in this state themselves; nested ones in another state don't count.
        /// For .blocked that is every agent that needs you.
        public var count: Int
        public init(attention: Attention, rows: [Row], count: Int) {
            self.attention = attention; self.rows = rows; self.count = count
        }
    }

    /// Sections top to bottom, most urgent first. (`Attention`'s own order puts
    /// done above working; a sub-agent that finished under a working parent is
    /// that parent's business, so it stays nested.)
    public static let order: [Attention] = [.blocked, .working, .done, .idle]

    /// Non-empty sections; rows keep the order of `agents`.
    public static func sections(_ agents: [Agent]) -> [Section] {
        let listed = Set(agents.map(\.id))
        var children: [String: [Agent]] = [:]
        for a in agents { if let p = a.parent, listed.contains(p) { children[p, default: []].append(a) } }

        var placed: Set<String> = []
        var families: [String: [Row]] = [:]     // by the family's first row
        /// Places `head` with everyone who nests under it; more urgent descendants start their own family.
        func place(_ head: Agent, parent: String?) {
            guard placed.insert(head.id).inserted else { return }
            var rows = [Row(id: head.id, parent: parent)]
            var own: [Agent] = []
            var stack = Array((children[head.id] ?? []).reversed())
            while let a = stack.popLast() {
                if urgency(a.attention) > urgency(head.attention) { own.append(a); continue }
                guard placed.insert(a.id).inserted else { continue }
                rows.append(Row(id: a.id, nested: true))
                stack.append(contentsOf: (children[a.id] ?? []).reversed())
            }
            families[head.id] = rows
            for a in own { place(a, parent: a.parent) }
        }
        for a in agents where a.parent.map({ !listed.contains($0) }) ?? true { place(a, parent: nil) }
        // Only a parent loop leaves anyone over.
        for a in agents { place(a, parent: nil) }

        let state = Dictionary(agents.map { ($0.id, section($0.attention)) }, uniquingKeysWith: { a, _ in a })
        return order.compactMap { att in
            let rows = agents.filter { section($0.attention) == att }.flatMap { families.removeValue(forKey: $0.id) ?? [] }
            guard !rows.isEmpty else { return nil }
            return Section(attention: att, rows: rows, count: rows.lazy.filter { state[$0.id] == att }.count)
        }
    }

    private static func section(_ a: Attention) -> Attention { a == .none ? .idle : a }
    private static func urgency(_ a: Attention) -> Int { order.count - (order.firstIndex(of: section(a)) ?? order.count) }
}
