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
    public mutating func forget(_ core: String) { tokens[core] = nil }

    /// The token in a `devices/<id>.json`; nil when there is no file or it can't be used.
    public static func token(inFile file: Data) -> String? {
        (try? JSONValue.parse(file))?["token"].string.flatMap { $0.isEmpty ? nil : $0 }
    }
}
