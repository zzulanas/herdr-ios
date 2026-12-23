import Foundation

/// One way to reach a machine.
public struct MachineAddress: Codable, Hashable, Sendable, CustomStringConvertible {
    public var host: String
    public var port: Int
    public init(host: String, port: Int = 22) { self.host = host; self.port = port }
    public var description: String { "\(host):\(port)" }

    /// As typed: `host`, `host:port`, or an IPv6 address, which takes brackets to have a port.
    public init?(_ text: String, defaultPort: Int) {
        var host = text, port = defaultPort
        if text.hasPrefix("[") {
            guard let end = text.firstIndex(of: "]") else { return nil }
            host = String(text[text.index(after: text.startIndex)..<end])
            let rest = text[text.index(after: end)...]
            if !rest.isEmpty {
                guard rest.first == ":", let p = Int(rest.dropFirst()) else { return nil }
                port = p
            }
        } else if let colon = text.firstIndex(of: ":"), text.lastIndex(of: ":") == colon {
            guard let p = Int(text[text.index(after: colon)...]) else { return nil }
            host = String(text[..<colon]); port = p
        }
        guard !host.isEmpty, (1...65535).contains(port), !host.contains(where: { $0.isWhitespace || "/@[]".contains($0) }) else { return nil }
        self.init(host: host, port: port)
    }

    /// What `init(_:defaultPort:)` reads back; the port only if it's another one.
    public func text(besidePort usual: Int) -> String {
        port == usual ? host : host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)"
    }
}

/// Where to connect. Persisted in UserDefaults (the key lives in the Keychain).
///
/// The saved list is decoded as a whole: anything added here must be optional in
/// `init(from:)`, or people can't get at their machines after updating.
public struct MachineConfig: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var label: String
    /// Never empty. Herdr uses whichever answers.
    public private(set) var addresses: [MachineAddress]
    public var user: String
    /// Log in with the password from the Keychain instead of the app's Ed25519 key.
    public var usePassword: Bool
    /// The permanent id of the core that answered there last; nil until it has connected.
    public var coreID: String?
    /// The core that answered at the address before this one, until a core answers here.
    /// Often it's the same box under another name.
    public private(set) var movedFrom: String?

    public init(id: UUID = UUID(), label: String = "", host: String = "", port: Int = 22, user: String = "",
                usePassword: Bool = false, coreID: String? = nil) {
        self.id = id; self.label = label; self.addresses = [MachineAddress(host: host, port: port)]; self.user = user
        self.usePassword = usePassword; self.coreID = coreID
    }

    // MARK: Addresses

    /// The first address.
    public var host: String { get { addresses[0].host } set { addresses[0].host = newValue } }
    public var port: Int { get { addresses[0].port } set { addresses[0].port = newValue } }

    /// The addresses after the first. Repeats and empty ones are dropped.
    public var otherAddresses: [MachineAddress] {
        get { Array(addresses.dropFirst()) }
        set {
            var all = [addresses[0]]
            for a in newValue where !a.host.isEmpty && !all.contains(a) { all.append(a) }
            addresses = all
        }
    }

    /// user@host:port, a line for each address.
    public var places: String { addresses.map { "\(user)@\($0)" }.joined(separator: "\n") }

    /// They have an address in common.
    public func sharesAddress(with other: MachineConfig) -> Bool { addresses.contains(where: other.addresses.contains) }

    /// Same user, and an address in common: as far as the settings can tell, the same box.
    public func samePlace(as other: MachineConfig) -> Bool { user == other.user && sharesAddress(with: other) }

    // MARK: Coding

    private enum Keys: String, CodingKey { case id, label, host, port, user, usePassword, coreID, movedFrom, addresses }

    /// `host` and `port` are what versions with a single address read and write. They count, so
    /// that an address changed by one of those isn't lost.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        id = try c.decode(UUID.self, forKey: .id)
        label = try c.decode(String.self, forKey: .label)
        user = try c.decode(String.self, forKey: .user)
        usePassword = try c.decode(Bool.self, forKey: .usePassword)
        coreID = try c.decodeIfPresent(String.self, forKey: .coreID)
        movedFrom = try c.decodeIfPresent(String.self, forKey: .movedFrom)
        addresses = [MachineAddress(host: try c.decode(String.self, forKey: .host), port: try c.decode(Int.self, forKey: .port))]
        otherAddresses = try c.decodeIfPresent([MachineAddress].self, forKey: .addresses) ?? []
    }

    /// With one address, exactly what versions without `addresses` write.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(id, forKey: .id)
        try c.encode(label, forKey: .label)
        try c.encode(host, forKey: .host)
        try c.encode(port, forKey: .port)
        try c.encode(user, forKey: .user)
        try c.encode(usePassword, forKey: .usePassword)
        try c.encodeIfPresent(coreID, forKey: .coreID)
        try c.encodeIfPresent(movedFrom, forKey: .movedFrom)
        if addresses.count > 1 { try c.encode(addresses, forKey: .addresses) }
    }

    // MARK: Which box

    /// Saved over `old`; what the app knows about the box comes from there, not from the form.
    public mutating func edited(from old: MachineConfig) {
        let same = samePlace(as: old)
        coreID = same ? old.coreID : nil
        movedFrom = same ? old.movedFrom : old.lastCore
    }

    /// This core answers here.
    public mutating func answered(by core: String) { coreID = core; movedFrom = nil }

    /// The last core known to have answered for this machine, if at another address.
    public var lastCore: String? { coreID ?? movedFrom }
}

/// The saved machines. A list that can't be read stays where it is, with a copy put aside:
/// nothing is written over it until there is a machine to save.
public struct MachineList {
    static let key = "machines", unreadableKey = "machines.unreadable"
    private let defaults: UserDefaults
    public private(set) var isUnreadable = false

    public init(_ defaults: UserDefaults) { self.defaults = defaults }

    public mutating func load() -> [MachineConfig] {
        isUnreadable = false
        guard let saved = defaults.object(forKey: Self.key) else { return [] }     // first launch
        if let d = saved as? Data, let list = try? JSONDecoder().decode([MachineConfig].self, from: d) { return list }
        keepCopy(of: saved)
        isUnreadable = true
        return []
    }

    /// Under the first free name: an earlier copy may be somebody's machines too.
    private func keepCopy(of saved: Any) {
        var name = Self.unreadableKey, n = 1
        while let old = defaults.object(forKey: name) {
            if (old as? NSObject)?.isEqual(saved) == true { return }
            n += 1
            name = "\(Self.unreadableKey).\(n)"
        }
        defaults.set(saved, forKey: name)
    }

    /// False: nothing was saved, to keep what couldn't be read.
    @discardableResult public mutating func save(_ machines: [MachineConfig]) -> Bool {
        if isUnreadable, machines.isEmpty { return false }
        guard let d = try? JSONEncoder().encode(machines) else { return false }
        defaults.set(d, forKey: Self.key)
        isUnreadable = false
        return true
    }
}
