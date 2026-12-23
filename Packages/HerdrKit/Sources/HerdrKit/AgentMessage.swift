import Foundation

/// A message another agent sent with `hc send`. It reaches the transcript as if typed:
/// `<hc from="t2 docs">Done.</hc>`, often pasted: `<pasted_content id="ab12">…</pasted_content id="ab12">`.
///
/// Anyone can write an hc tag, so it proves nothing: the name is only text to show, never used
/// to look anything up.
public struct AgentMessage: Equatable, Sendable {
    public var from: String
    public var text: String
    public init(from: String, text: String) { self.from = from; self.text = text }
}

/// Who wrote what in a prompt that has an agent's message in it.
public enum PromptPart: Equatable, Sendable {
    case person(String), agent(AgentMessage)

    /// The parts of a prompt; none when a person typed all of it.
    ///
    /// An agent's words must never pass for the person's. The agent can write any tag, but it can't
    /// know the id of the paste its message arrives in. So only the closing tag with that id ends its
    /// part, and what follows is the person's. Without such an id everything after an hc tag stays
    /// with the agent. Tags that aren't understood stay visible.
    public static func parse(_ prompt: String) -> [PromptPart] {
        let s = trimmed(Substring(prompt))
        if let m = message(s) { return [.agent(m)] }
        var parts: [PromptPart] = []
        var typed = "", rest = s
        func endTyped() {
            let t = trimmed(Substring(typed))
            if !t.isEmpty { parts.append(.person(String(t))) }
            typed = ""
        }
        while let open = rest.range(of: "<pasted_content") {
            typed += rest[..<open.lowerBound]
            guard let end = rest[open.upperBound...].firstIndex(of: ">") else {
                rest = rest[open.lowerBound...]
                break
            }
            let inside = rest[rest.index(after: end)...]
            let close = pasteID(rest[open.upperBound..<end]).flatMap { inside.range(of: "</pasted_content id=\"\($0)\">") }
            if let m = message(trimmed(inside[..<(close?.lowerBound ?? inside.endIndex)])) {
                endTyped()
                parts.append(.agent(m))
            } else {
                // Something else that was pasted: as it is, without looking for messages in it.
                typed += rest[open.lowerBound..<(close?.upperBound ?? rest.endIndex)]
            }
            rest = close.map { rest[$0.upperBound...] } ?? ""
        }
        typed += rest
        endTyped()
        return parts.contains { if case .agent = $0 { true } else { false } } ? parts : []
    }

    /// `ab12` in ` id="ab12"`, and nothing else.
    private static func pasteID(_ attributes: Substring) -> Substring? {
        guard attributes.hasPrefix(" id=\""), attributes.hasSuffix("\""), attributes.count > 6 else { return nil }
        let id = attributes.dropFirst(5).dropLast()
        return id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") } ? id : nil
    }

    /// The message that `s` starts with, to the end of `s`. Its closing tag goes when it's the last
    /// thing there. With a tag that can't be read it's still an agent's, shown as it came.
    private static func message(_ s: Substring) -> AgentMessage? {
        guard s.hasPrefix("<hc") else { return nil }
        let tag = s.dropFirst(3)
        guard let next = tag.first, next.isWhitespace || next == ">" else { return nil }
        var quoted = false
        let end = tag.firstIndex { c in
            if c == "\"" { quoted.toggle() }
            return c == ">" && !quoted
        }
        guard let end, let from = tag[..<end].range(of: "from=\""), tag[..<from.lowerBound].last?.isWhitespace == true,
              let quote = tag[from.upperBound..<end].firstIndex(of: "\"") else {
            return AgentMessage(from: shown(""), text: String(s))
        }
        var body = trimmed(tag[tag.index(after: end)...])
        if body.hasSuffix("</hc>") { body = trimmed(body.dropLast(5)) }
        return AgentMessage(from: shown(tag[from.upperBound..<quote]), text: String(body))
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

    private static func trimmed(_ s: Substring) -> Substring {
        var t = s.drop(while: \.isWhitespace)
        while t.last?.isWhitespace == true { t.removeLast() }
        return t
    }
}
