import Foundation

/// The host key each machine showed first, as OpenSSH lines in UserDefaults. A machine has one,
/// whatever address it answers at.
///
/// Older versions kept one per host and port. Those entries stay for one release, for anyone who
/// goes back, and are read once per machine.
public struct HostPins {
    private let defaults: UserDefaults
    public init(_ defaults: UserDefaults) { self.defaults = defaults }

    private static func key(_ m: MachineConfig) -> String { "hostkey.machine." + m.id.uuidString }
    private static func oldKey(_ a: MachineAddress) -> String { "hostkey.\(a)" }

    /// nil: none yet, or forgotten.
    public func pin(of m: MachineConfig) -> String? {
        defaults.string(forKey: Self.key(m)).flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Takes over the old entries. Machines that have been through this keep what they have, so
    /// a forgotten key doesn't come back; one added by an older version meanwhile is new to it.
    public func adopt(_ machines: [MachineConfig]) {
        for m in machines where defaults.object(forKey: Self.key(m)) == nil {
            let old = m.addresses.lazy.compactMap { defaults.string(forKey: Self.oldKey($0)) }.first
            defaults.set(old ?? "", forKey: Self.key(m))      // empty: looked, found none
        }
    }

    /// Pins the first key. False if another one is pinned: that takes a `forget`, by a person.
    public func save(_ line: String, for m: MachineConfig) -> Bool {
        if let known = pin(of: m) { return known == line }
        guard !line.isEmpty else { return false }
        defaults.set(line, forKey: Self.key(m))
        return true
    }

    /// The next key it shows will be pinned.
    public func forget(_ m: MachineConfig) {
        forgetOld(m)
        defaults.set("", forKey: Self.key(m))
    }

    /// `m` is saved over `old`. With no address in common it may be another box, with a key of its own.
    public func edited(_ m: MachineConfig, from old: MachineConfig) {
        guard !m.sharesAddress(with: old) else { return }
        defaults.removeObject(forKey: Self.key(m))
        adopt([m])
    }

    public func removed(_ m: MachineConfig) {
        forgetOld(m)
        defaults.removeObject(forKey: Self.key(m))
    }

    private func forgetOld(_ m: MachineConfig) {
        for a in m.addresses { defaults.removeObject(forKey: Self.oldKey(a)) }
    }
}

/// The key a box proved to own isn't the machine's. Nothing of the login was sent.
public struct WrongHostKey: Error, Equatable {
    public var shown: String
    public init(shown: String) { self.shown = shown }
}

/// How one address failed in an attempt that got nowhere.
public struct AddressFailure: Equatable, Sendable {
    public var address: MachineAddress
    public var failure: ConnectFailure
    /// The key it showed, if it wasn't the machine's.
    public var wrongKey: String?
    /// It showed the machine's key (or the first one ever seen), so this is the machine speaking.
    public var keyAccepted: Bool

    public init(_ address: MachineAddress, _ failure: ConnectFailure, wrongKey: String? = nil, keyAccepted: Bool = false) {
        self.address = address; self.failure = failure; self.wrongKey = wrongKey; self.keyAccepted = keyAccepted
    }

    /// Which of them says why the machine can't be reached. Not empty.
    ///
    /// A wrong key at a home-network address proves little: every network has its own 192.168.1.9.
    /// So it only counts as a changed key when no other address could still be the machine.
    public static func telling(_ all: [AddressFailure]) -> AddressFailure {
        func anyNetworks(_ f: AddressFailure) -> Bool { AddressKind(f.address.host).homeOnly }
        // The machine itself. Whatever keys other addresses showed, its own hasn't changed.
        if let reached = all.first(where: \.keyAccepted) { return reached }
        let wrong = all.filter { $0.failure == .hostKeyChanged }, rest = all.filter { $0.failure != .hostKeyChanged }
        if let w = wrong.first(where: { !anyNetworks($0) }) ?? (rest.isEmpty ? wrong.first : nil) { return w }
        // A refusal at a home address may be another machine's too: the others know better.
        func rank(_ f: AddressFailure) -> Int { (anyNetworks(f) ? 100 : 0) + (progress.firstIndex(of: f.failure) ?? 50) }
        return rest.min { rank($0) < rank($1) }!
    }
    /// The one that got furthest first.
    private static let progress: [ConnectFailure] = [.tooSlow, .refused, .dropped, .noAnswer, .noRoute, .unknownHost, .other, .badPort]

    /// Home-network addresses where something else answered, when that isn't the reason itself.
    public static func strangers(_ all: [AddressFailure]) -> [String] {
        telling(all).failure == .hostKeyChanged ? [] : all.filter { $0.failure == .hostKeyChanged }.map(\.address.host)
    }
}
