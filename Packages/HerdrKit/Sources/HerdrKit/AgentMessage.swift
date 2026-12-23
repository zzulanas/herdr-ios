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

    /// Longer texts are shown cut.
    static let longest = 8000

    /// What to show for a prompt just as the transcript has it; nil when only Claude Code wrote in it.
    /// First who wrote what, then the rest within the person's parts: an agent can write reminder and
    /// command tags too, and those must not reach outside its own part.
    static func prompt(_ raw: String, cut: Bool = false) -> ChatTurn.Prompt? {
        var parts = parse(raw, cut: cut)
        if parts.isEmpty {
            var typed = trimmed(withoutReminders(Substring(raw)))
            // A reminder whose end was cut off.
            if cut, let open = typed.range(of: reminder.open) { typed = trimmed(typed[..<open.lowerBound]) }
            if typed.isEmpty { return cut ? .user("…") : nil }
            if let c = command(typed) { return .command(shortened(c, cut: cut)) }
            return .user(shortened(String(typed), cut: cut))
        }
        // A command with a message pasted into its arguments: their closing tag is in the last part.
        if case .person(let first) = parts[0], let c = command(Substring(first)) {
            parts[0] = .person(c)
            if case .person(let last)? = parts.last, parts.count > 1, last.hasSuffix("</command-args>") {
                let rest = String(trimmed(last.dropLast("</command-args>".count)))
                parts.removeLast()
                if !rest.isEmpty { parts.append(.person(rest)) }
            }
        }
        return .mixed(parts.map { part in
            switch part {
            case .person(let s): .person(shortened(s))
            // The last part when it's cut: nothing after it is sure to be the person's.
            case .agent(let m): .agent(AgentMessage(from: m.from, text: shortened(m.text, cut: cut)))
            }
        })
    }

    /// The parts of a prompt; none when a person typed all of it.
    ///
    /// An agent's words must never pass for the person's. The agent can write any tag, also with the
    /// right id: that is the same for a whole session, so it can be learned. But the real tags are
    /// always outermost. So everything from the first paste with a message to the last closing tag is
    /// the agent's, whatever is in between; only what's before and after is the person's. Their words
    /// between two pastes show as the agent's. When it isn't certain where the last paste ends (no
    /// closing tag, another id, a cut prompt), the rest is all the agent's. Tags inside stay visible.
    /// A message that isn't pasted starts a line with its tag, and nothing says where it ends: it
    /// takes the rest.
    /// `prompt` must be as the transcript has it: taking anything out first could take a real tag.
    static func parse(_ prompt: String, cut: Bool = false) -> [PromptPart] {
        var s = trimmed(Substring(prompt))
        // Reminders before everything else come from Claude Code: no agent's text has begun yet.
        while s.hasPrefix(reminder.open), let end = s.range(of: reminder.close) { s = trimmed(s[end.upperBound...]) }
        if let m = message(s, cut: cut) { return [.agent(m)] }
        var loose = looseMessage(in: s)
        var from = s.startIndex
        while let open = s.range(of: "<pasted_content", range: from..<s.endIndex) {
            if let loose, loose < open.lowerBound { break }
            guard let end = s[open.upperBound...].firstIndex(of: ">") else { break }
            let inside = s[s.index(after: end)...]
            guard message(trimmed(inside), cut: cut) != nil else {
                from = inside.startIndex
                // Something else was pasted, such as a log: what looks like a message in it is part of it.
                if !cut, let id = pasteID(s[open.upperBound..<end]), let close = inside.range(of: "</pasted_content id=\"\(id)\">") {
                    from = close.upperBound
                    loose = looseMessage(in: s[from...])
                }
                continue
            }

            var theirs = inside, after: Substring = ""
            if !cut, let id = pasteID(s[open.upperBound..<end]),
               let last = inside.range(of: "</pasted_content", options: .backwards) {
                let tag = "</pasted_content id=\"\(id)\">"
                let rest = inside[last.lowerBound...]
                if rest.hasPrefix(tag), !rest.contains("<pasted_content"), !hasLooseMessage(inside[..<last.lowerBound], after: tag, id: id) {
                    theirs = inside[..<last.lowerBound]
                    after = rest.dropFirst(tag.count)
                }
            }
            guard let m = message(trimmed(theirs), cut: cut) else { return [.agent(AgentMessage(from: shown(""), text: String(s)))] }
            var parts = persons(s[..<open.lowerBound])
            parts.append(.agent(m))
            if let next = looseMessage(in: after), let m = message(after[next...], cut: cut) {
                parts += persons(after[..<next])
                parts.append(.agent(m))
            } else {
                parts += persons(after)
            }
            return parts
        }
        guard let loose, let m = message(s[loose...], cut: cut) else { return [] }
        var parts = persons(s[..<loose])
        parts.append(.agent(m))
        return parts
    }

    /// A person's part, unless there's nothing in it.
    private static func persons(_ s: Substring) -> [PromptPart] {
        let typed = trimmed(withoutReminders(s))
        return typed.isEmpty ? [] : [.person(String(typed))]
    }

    /// Where the first line that starts with a message's tag has that tag.
    private static func looseMessage(in s: Substring) -> Substring.Index? {
        var from = s.startIndex
        while let tag = s.range(of: "<hc from=", range: from..<s.endIndex) {
            let before = s[..<tag.lowerBound]
            let line = before.lastIndex(where: \.isNewline).map { before[$0...] } ?? before
            if line.allSatisfy(\.isWhitespace) { return tag.lowerBound }
            from = tag.upperBound
        }
        return nil
    }

    /// Whether a message that isn't pasted follows a pasted one in `s`: the last closing tag may be its own then.
    private static func hasLooseMessage(_ s: Substring, after close: String, id: Substring) -> Bool {
        guard let first = s.range(of: close) else { return false }
        let pasted = s[first.upperBound...].replacingOccurrences(of: "<pasted_content id=\"\(id)\">\n<hc ", with: "")
        return looseMessage(in: Substring(pasted)) != nil
    }

    private static let reminder = (open: "<system-reminder>", close: "</system-reminder>")

    /// Without what Claude Code adds for the agent. One that isn't closed stays.
    private static func withoutReminders(_ s: Substring) -> Substring {
        var out = "", rest = s
        while let open = rest.range(of: reminder.open),
              let close = rest.range(of: reminder.close, range: open.upperBound..<rest.endIndex) {
            out += rest[..<open.lowerBound]
            rest = rest[close.upperBound...]
        }
        return Substring(out + rest)
    }

    /// An agent's message without the reminders behind it. The agent that gets it reads those in its text
    /// too, so they stay. Its real closing tag is the last one, but in a cut prompt that may be missing.
    private static func withoutRemindersAfter(_ s: Substring, cut: Bool) -> Substring {
        guard !cut, let end = s.range(of: "</hc>", options: .backwards)?.upperBound else { return s }
        return Substring(String(s[..<end]) + String(withoutReminders(s[end...])))
    }

    /// `/name arguments`, when a person's part starts with a command as Claude Code writes it: its name
    /// first, or a message about it and then the name.
    private static func command(_ s: Substring) -> String? {
        guard s.hasPrefix("<command-name>") || s.hasPrefix("<command-message>") else { return nil }
        func inside(_ tag: String) -> Substring {
            guard let open = s.range(of: "<\(tag)>") else { return "" }
            let rest = s[open.upperBound...]
            return trimmed(rest[..<(rest.range(of: "</\(tag)>")?.lowerBound ?? rest.endIndex)])
        }
        let name = inside("command-name")
        return name.isEmpty ? nil : String(trimmed(Substring("\(name) \(inside("command-args"))")))
    }

    /// `cut`: its end is missing already.
    private static func shortened(_ s: String, cut: Bool = false) -> String {
        if s.count > longest { return s.prefix(longest) + "…" }
        return cut ? s + "…" : s
    }

    /// `ab12` in ` id="ab12"`, and nothing else.
    private static func pasteID(_ attributes: Substring) -> Substring? {
        guard attributes.hasPrefix(" id=\""), attributes.hasSuffix("\""), attributes.count > 6 else { return nil }
        let id = attributes.dropFirst(5).dropLast()
        return id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") } ? id : nil
    }

    /// The message that `s` starts with, to the end of `s`. Its closing tag goes when it's the last
    /// thing there. With a tag that can't be read it's still an agent's, shown as it came.
    private static func message(_ s: Substring, cut: Bool) -> AgentMessage? {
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
            return AgentMessage(from: shown(""), text: String(trimmed(withoutRemindersAfter(s, cut: cut))))
        }
        var body = trimmed(withoutRemindersAfter(tag[tag.index(after: end)...], cut: cut))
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
