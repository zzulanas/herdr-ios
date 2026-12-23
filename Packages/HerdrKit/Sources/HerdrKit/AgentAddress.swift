import Foundation

/// Where a terminal is, as the connected core names it: `t4` on that core itself, `other/t4`
/// on a machine it lists. `other` is that core's own name for the machine, so it means
/// nothing to another core; across machines, use the core id.
public struct AgentAddress: Hashable, Sendable, CustomStringConvertible {
    /// The listed machine; nil = the connected core's own.
    public let machine: String?
    /// The address on that machine.
    public let local: String

    public init(machine: String?, local: String) { self.machine = machine; self.local = local }

    /// Splits at the first "/", as the core does.
    public init(_ address: String) {
        if let i = address.firstIndex(of: "/"), i != address.startIndex {
            self.init(machine: String(address[..<i]), local: String(address[address.index(after: i)...]))
        } else {
            self.init(machine: nil, local: address)
        }
    }

    public var description: String { machine.map { "\($0)/\(local)" } ?? local }

    /// A folder there, shortened with ~. We only learn the connected machine's home, so
    /// another machine's folders stay whole.
    public func shortened(_ path: String, home: String) -> String {
        guard !path.isEmpty else { return machine == nil ? "~" : "" }
        guard machine == nil, home.hasPrefix("/"), home != "/" else { return path }
        if path == home { return "~" }
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }
}
