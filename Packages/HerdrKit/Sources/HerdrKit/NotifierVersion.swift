import Foundation

/// The version of a `herdr-notify.py`, read from its text. Never by running it: scripts from
/// before 2.0.0 ignore `--version` and start a second notifier.
public struct NotifierVersion: Comparable, Sendable, CustomStringConvertible {
    public let parts: [Int]
    public var description: String { parts.map(String.init).joined(separator: ".") }

    /// The line `VERSION = "2.0.0"`, alone or somewhere in the script. Nil: it has none.
    public init?(script: String) {
        for line in script.split(whereSeparator: \.isNewline) {
            guard let m = line.wholeMatch(of: #/VERSION\s*=\s*["']([0-9]+(?:\.[0-9]+)*)["']\s*(?:#.*)?/#) else { continue }
            let p = m.1.split(separator: ".").compactMap { Int($0) }
            guard p.count == m.1.split(separator: ".").count else { return nil }
            parts = p
            return
        }
        return nil
    }

    public static func < (a: Self, b: Self) -> Bool {
        let n = max(a.parts.count, b.parts.count)
        func padded(_ v: Self) -> [Int] { v.parts + Array(repeating: 0, count: n - v.parts.count) }
        return padded(a).lexicographicallyPrecedes(padded(b))
    }
    public static func == (a: Self, b: Self) -> Bool { !(a < b) && !(b < a) }

    /// Whether to offer `bundled` for a box that has `installed` (nil: a script without a
    /// version, so older than any with one). A bundled script without one is never offered.
    public static func offersUpdate(installed: Self?, bundled: Self?) -> Bool {
        guard let bundled else { return false }
        return installed.map { $0 < bundled } ?? true
    }
}
