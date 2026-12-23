import Foundation

/// An agent, or a review card, someone asked to see: a tapped push, or an alert in the app. `t4` exists on every
/// machine, so it carries the core it was said by, and waits until that core can be reached.
public struct PendingOpen: Equatable, Sendable {
    /// The id of the core that `address` is from. Nil: a notifier before 2.0.0 sent it.
    public let core: String?
    /// What that core calls itself, to show.
    public let name: String?
    public let address: String
    /// The `ReviewCard.ref` of the card to show instead of the agent; `address` may be empty then.
    public let card: String?

    public init(core: String?, name: String? = nil, address: String, card: String? = nil) {
        self.core = core.flatMap { $0.isEmpty ? nil : $0 }
        self.name = name.flatMap { $0.isEmpty ? nil : $0 }
        self.address = address
        self.card = card
    }

    /// From a push's `userInfo`: `"herdr": {"t": address, "core": core id, "name": machine name}`,
    /// with `"card": ReviewCard.ref` if it's about a review. A card that can't be looked up, for want of a
    /// core or a proper hash, leaves its agent to open.
    public init?(push userInfo: [AnyHashable: Any]) {
        guard let h = userInfo["herdr"] as? [String: Any] else { return nil }
        let core = (h["core"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let card = core == nil ? nil : (h["card"] as? String).flatMap { ReviewCard.isRef($0) ? $0 : nil }
        let t = h["t"] as? String ?? ""
        guard !t.isEmpty || card != nil else { return nil }
        self.init(core: core, name: h["name"] as? String, address: t, card: card)
    }

    /// What the app knows when it decides.
    public struct Situation: Equatable, Sendable {
        public var machines: [MachineConfig]
        public var active: UUID?
        /// The core whose terminals the app holds, also while it is reconnecting. Nil: none yet.
        public var core: String?
        public var connected: Bool
        /// Disconnected by hand and not connected since: what the app holds is old.
        public var stopped: Bool
        /// The addresses it lists.
        public var terminals: Set<String>
        /// The machines that core has added: core id -> its name for them. Nil: not asked yet.
        public var listed: [String: String]?
        /// The ids of the review cards the app has listed for that core.
        public var cards: [String]

        public init(machines: [MachineConfig], active: UUID?, core: String?, connected: Bool,
                    stopped: Bool = false, terminals: Set<String>, listed: [String: String]? = nil, cards: [String] = []) {
            self.machines = machines; self.active = active; self.core = core; self.connected = connected
            self.stopped = stopped; self.terminals = terminals; self.listed = listed; self.cards = cards
        }
    }

    public enum Step: Equatable, Sendable {
        /// Show this address on the active machine.
        case open(String)
        /// Show this review card, by its id; it is the active machine's.
        case review(core: String, card: String)
        /// The right core is connected, but the app's list of its cards doesn't have this one.
        case missingCard(core: String)
        /// Nothing can be said before the active machine is connected.
        case wait
        /// Ask the connected core which machines it has added, then decide again.
        case askForMachines
        /// It's on another saved machine: connect to that one, then decide again.
        case connect(UUID)
        /// The right core is connected and doesn't list this address.
        case missing(String)
        /// No saved machine is known to be this core. `unsure`: some haven't connected since
        /// the app began to remember core ids, so it may be one of those.
        case unknownMachine(unsure: Bool)
        /// The connected core doesn't say who it is.
        case unidentified
    }

    /// Someone chose this machine while the tap waited: it's still what they want there.
    public func survives(choosing m: MachineConfig) -> Bool { core != nil && core == m.coreID }

    /// Never answers with an address on a core other than the one it was said by.
    public func next(_ s: Situation) -> Step {
        var s = s
        if s.stopped, !s.connected { s.core = nil; s.terminals = [] }
        guard let core else { return s.core == nil ? .wait : .open(address) }
        if let card, s.core == core {
            if let id = s.cards.first(where: { ReviewCard.ref($0) == card }) { return .review(core: core, card: id) }
            return s.connected ? .missingCard(core: core) : .wait
        }
        if s.core == core {
            if s.terminals.contains(address) { return .open(address) }
            return s.connected ? .missing(address) : .wait
        }
        var there: String?     // where the connected core has it, if it does
        // An address that already names a machine can't be reached through a second one, and
        // cards are only read from the machine they are on.
        if card == nil, s.connected, AgentAddress(address).machine == nil {
            guard let listed = s.listed else { return .askForMachines }
            there = listed[core].map { AgentAddress(machine: $0, local: address).description }
            if let there, s.terminals.contains(there) { return .open(there) }
        }
        let known = s.machines.filter { $0.coreID == core }
        if let m = known.first(where: { $0.id == s.active }) ?? known.first {
            if m.id != s.active { return .connect(m.id) }
            // Another core that answers here has its id saved before `connected`; one without an id can't.
            return s.connected && s.core == "" ? .unidentified : .wait
        }
        if let there { return .missing(there) }
        return s.connected ? .unknownMachine(unsure: s.machines.contains { $0.coreID == nil }) : .wait
    }

    /// What the core's answer to `terminal.get` for a `missing` address means.
    public enum Lookup: Equatable, Sendable { case there, gone, unreachable, noAnswer }
    public static func lookup(_ error: Error?) -> Lookup {
        guard let error else { return .there }
        switch (error as? HerdrError)?.kind {
        case "not_found": return .gone
        case "lost", "closed", "timeout", "not_connected": return .noAnswer
        default: return .unreachable
        }
    }
}

/// The tap being followed, and the one question asked for it. A new tap or a new question makes
/// every earlier question's answer worthless, however late it comes.
public struct TapInHand: Sendable {
    public private(set) var tap: PendingOpen?
    private var question = 0
    public init() {}

    public mutating func take(_ tap: PendingOpen?) { self.tap = tap; question += 1 }
    /// Keep the number; the answer counts only while `awaits` it.
    public mutating func ask() -> Int { question += 1; return question }
    public mutating func stopAsking() { question += 1 }
    public func awaits(_ number: Int) -> Bool { tap != nil && number == question }
}

extension HerdrClient {
    /// `machine.list`'s reply: core id -> this core's name for it.
    public static func listedMachines(_ reply: JSONValue) -> [String: String] {
        var out: [String: String] = [:]
        for m in reply["machines"].array ?? [] {
            if let id = m["id"].string, let name = m["name"].string, !id.isEmpty, !name.isEmpty { out[id] = name }
        }
        return out
    }
}
