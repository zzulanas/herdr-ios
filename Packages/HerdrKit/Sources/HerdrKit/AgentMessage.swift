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

    /// Longer prompts arrive cut, with "…" at the end (TranscriptScript).
    public static let cutAt = 8000

    /// The parts of a prompt; none when a person typed all of it.
    ///
    /// An agent's words must never pass for the person's. The agent can write any tag, also with the
    /// right id: that is the same for a whole session, so it can be learned. But the real tags are
    /// always outermost. So everything from the first paste with a message to the last closing tag is
    /// the agent's, whatever is in between; only what's before and after is the person's. Their words
    /// between two pastes show as the agent's. When it isn't certain where the last paste ends (no
    /// closing tag, another id, a cut prompt), the rest is all the agent's. Tags inside stay visible.
    public static func parse(_ prompt: String) -> [PromptPart] {
        let s = trimmed(Substring(prompt))
        if let m = message(s) { return [.agent(m)] }
        var from = s.startIndex
        while let open = s.range(of: "<pasted_content", range: from..<s.endIndex) {
            guard let end = s[open.upperBound...].firstIndex(of: ">") else { return [] }
            let inside = s[s.index(after: end)...]
            guard message(trimmed(inside)) != nil else { from = inside.startIndex; continue }

            var theirs = inside, after: Substring = ""
            let wasCut = prompt.hasSuffix("…") && prompt.unicodeScalars.count > cutAt
            if !wasCut, let id = pasteID(s[open.upperBound..<end]),
               let last = inside.range(of: "</pasted_content", options: .backwards) {
                let tag = "</pasted_content id=\"\(id)\">"
                let rest = inside[last.lowerBound...]
                if rest.hasPrefix(tag), !rest.contains("<pasted_content") {
                    theirs = inside[..<last.lowerBound]
                    after = rest.dropFirst(tag.count)
                }
            }
            guard let m = message(trimmed(theirs)) else { return [.agent(AgentMessage(from: shown(""), text: String(s)))] }
            let before = trimmed(s[..<open.lowerBound])
            after = trimmed(after)
            var parts: [PromptPart] = [.agent(m)]
            if !before.isEmpty { parts.insert(.person(String(before)), at: 0) }
            if !after.isEmpty { parts.append(.person(String(after))) }
            return parts
        }
        return []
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
