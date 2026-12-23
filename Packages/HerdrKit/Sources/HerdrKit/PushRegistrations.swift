import Foundation

/// Which boxes have this phone's push token: core id -> the token in its file there. Keyed by
/// core, not by saved machine, whose address may be changed to another box.
public struct PushRegistrations: Equatable, Sendable {
    public private(set) var tokens: [String: String]
    public init(_ tokens: [String: String] = [:]) { self.tokens = tokens }

    public func has(_ token: String, on core: String) -> Bool { tokens[core] == token }
    /// Some token was handed to that box: pushes may come from it.
    public func hasAny(on core: String) -> Bool { tokens[core] != nil }
    public mutating func record(_ token: String, on core: String) { tokens[core] = token }
    /// Before the token is written: if the answer gets lost, the box may have it all the same.
    public mutating func mayHave(on core: String) { if tokens[core] == nil { tokens[core] = "" } }
    public mutating func forget(_ core: String) { tokens[core] = nil }

    /// Another entry of `machines` is the box of `m`, and still wants its pushes.
    public static func shares(_ m: MachineConfig, with machines: [MachineConfig]) -> Bool {
        guard let core = m.lastCore else { return false }
        return machines.contains { $0.id != m.id && $0.coreID == core }
    }

    /// `core` answers for `m` (as saved until now). The core that did before, if pushes from it
    /// go on with no machine left for it here.
    public func leftBehind(by m: MachineConfig, now core: String, machines: [MachineConfig]) -> String? {
        guard let before = m.lastCore, before != core, hasAny(on: before), !Self.shares(m, with: machines) else { return nil }
        return before
    }

    /// The token in a `devices/<id>.json`; nil when there is no file or it can't be used.
    public static func token(inFile file: Data) -> String? {
        (try? JSONValue.parse(file))?["token"].string.flatMap { $0.isEmpty ? nil : $0 }
    }
}
