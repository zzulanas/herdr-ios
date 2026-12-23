import Foundation

/// Where to connect. Persisted in UserDefaults (the key lives in the Keychain).
///
/// The saved list is decoded as a whole, and one that doesn't decode is replaced by an empty
/// one: anything added here must be optional, or people lose their machines on updating.
public struct MachineConfig: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var label: String
    public var host: String
    public var port: Int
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
        self.id = id; self.label = label; self.host = host; self.port = port; self.user = user
        self.usePassword = usePassword; self.coreID = coreID
    }

    /// Same host, port and user: as far as the settings can tell, the same box.
    public func samePlace(as other: MachineConfig) -> Bool {
        (host, port, user) == (other.host, other.port, other.user)
    }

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
