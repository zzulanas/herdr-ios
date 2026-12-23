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

    /// herdr-core answered at `address`, which showed this key: pins it if there's no pin. False if
    /// another one is pinned: that takes a `forget`, by a person.
    public func save(_ line: String, for m: MachineConfig, at address: MachineAddress) -> Bool {
        guard !line.isEmpty, pin(of: m) ?? line == line else { return false }
        defaults.set(line, forKey: Self.key(m))
        // For this release: an older version knows only this one, and would take any key without it.
        defaults.set(line, forKey: Self.oldKey(address))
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

/// The first key a machine shows, before anyone has looked at it. Nothing of the login was sent.
public struct UntrustedHostKey: Error, Equatable {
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
        // It's up to a person now, whatever the addresses before it did.
        if let new = all.first(where: { $0.failure == .hostKeyUnknown }) { return new }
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

}

/// Where an attempt met other host keys, when that isn't why it failed.
public struct OtherKeys: Equatable, Sendable {
    /// Home-network addresses: most likely another machine.
    public var home: [String] = []
    /// Addresses that mean the same machine everywhere.
    public var elsewhere: [String] = []
    /// The machine showed its own key at another address, so it wasn't reinstalled.
    public var machineSeen = false

    public init() {}
    public init(_ all: [AddressFailure]) {
        guard AddressFailure.telling(all).failure != .hostKeyChanged else { return }
        for f in all where f.failure == .hostKeyChanged {
            if AddressKind(f.address.host).homeOnly { home.append(f.address.host) } else { elsewhere.append(f.address.host) }
        }
        machineSeen = all.contains(where: \.keyAccepted)
    }
}
