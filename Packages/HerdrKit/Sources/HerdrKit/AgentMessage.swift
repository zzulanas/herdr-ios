import Foundation

/// A message another agent sent with `hc send`. It reaches the transcript as if typed:
/// `<hc from="t2 docs">Done.</hc>`, sometimes inside `<pasted_content id="…">`.
///
/// Anyone can write such a tag, so it proves nothing: the name is only text to show, never used
/// to look anything up. And whatever comes with a tag in front is never shown as the person's own words.
public struct AgentMessage: Equatable, Sendable {
    public var from: String
    public var text: String
    public init(from: String, text: String) { self.from = from; self.text = text }

    /// The messages in a prompt that starts with a tag; none for what a person typed, also when
    /// there's a tag further on.
    public static func parse(_ prompt: String) -> [AgentMessage] {
        var rest = unwrapped(prompt)
        var out: [AgentMessage] = []
        while let (name, after) = opening(rest) {
            // It ends where the next one starts, or at the last closing tag. That tag is missing
            // when the message was cut; anything after it stays in the message.
            let end = boundary(in: after)
            var body = String(after[..<(end?.close ?? after.endIndex)])
            if end == nil, let r = body.range(of: "</hc>", options: .backwards) { body.removeSubrange(r) }
            out.append(AgentMessage(from: shown(name), text: body.trimmingCharacters(in: .whitespacesAndNewlines)))
            rest = end.map { after[$0.next...] } ?? ""
        }
        return out
    }

    /// Without the wrapper that pasting adds.
    private static func unwrapped(_ prompt: String) -> Substring {
        let s = Substring(prompt.trimmingCharacters(in: .whitespacesAndNewlines))
        guard s.hasPrefix("<pasted_content"), let open = s.firstIndex(of: ">") else { return s }
        var inner = s[s.index(after: open)...].drop(while: \.isWhitespace)
        guard opening(inner) != nil else { return s }
        if let close = inner.range(of: "</pasted_content>", options: .backwards) {
            inner = Substring(inner[..<close.lowerBound] + inner[close.upperBound...])
        }
        return inner
    }

    /// The name in the tag that `s` starts with, and what follows the tag.
    private static func opening(_ s: Substring) -> (name: Substring, after: Substring)? {
        let start = "<hc from=\""
        guard s.hasPrefix(start) else { return nil }
        let value = s.dropFirst(start.count)
        guard let quote = value.firstIndex(of: "\""), let end = value[quote...].firstIndex(of: ">") else { return nil }
        return (value[..<quote], value[value.index(after: end)...])
    }

    /// The first closing tag with another message right behind it.
    private static func boundary(in s: Substring) -> (close: Substring.Index, next: Substring.Index)? {
        var from = s.startIndex
        while let r = s.range(of: "</hc>", range: from..<s.endIndex) {
            let next = s[r.upperBound...].drop(while: \.isWhitespace)
            if opening(next) != nil { return (r.lowerBound, next.startIndex) }
            from = r.upperBound
        }
        return nil
    }

    /// One short line, without characters that hide or reorder text.
    private static func shown(_ name: Substring) -> String {
        let bare = name.unicodeScalars.map { c -> Character in
            switch c.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .unassigned, .surrogate: " "
            default: Character(c)
            }
        }
        let line = String(bare).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if line.isEmpty { return "another agent" }
        return line.count > 40 ? line.prefix(39) + "…" : line
    }
}
