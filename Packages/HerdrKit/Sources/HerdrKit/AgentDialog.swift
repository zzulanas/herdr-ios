import Foundation

/// The numbered dialog an agent is showing (a permission request or a
/// question), read from its screen text.
///
/// A digit sent for the wrong dialog can approve something nobody meant to
/// approve, so `init?(screen:)` is strict: anything it isn't sure of is nil.
/// `read(_:)` then falls back to the question and detail with no options, and
/// the app points to the terminal instead of offering buttons.
public struct AgentDialog: Hashable, Sendable {
    public struct Option: Hashable, Sendable {
        /// The key that picks it: its number.
        public var key: String
        public var label: String
        /// Description lines under the label. The screen doesn't mark where a wrapped
        /// label ends, so this is a guess from line lengths; label + detail is all of it.
        public var detail: String
        /// Its number only moves the cursor there and waits for typed text, so it
        /// can't be answered with a key.
        public var needsText: Bool { label.contains(#/^(Type something|Type here to|Tell Claude)\b/#) }
        public init(key: String, label: String, detail: String = "") {
            self.key = key; self.label = label; self.detail = detail
        }
    }

    /// Empty when the dialog has no line that is surely its question.
    public var question: String
    /// What is being asked about, such as the command to approve. Keeps its line breaks.
    public var detail: String
    /// Empty when no single digit is known to answer it.
    public var options: [Option]
    /// Index in `options` of the one Enter would accept.
    public var highlighted: Int

    /// The cursor is in an option's text field, where a digit may be typed as text.
    public var takingText: Bool { options.indices.contains(highlighted) && options[highlighted].needsText }

    public init(question: String, detail: String, options: [Option], highlighted: Int) {
        self.question = question; self.detail = detail; self.options = options; self.highlighted = highlighted
    }
}

extension AgentDialog {
    /// What a tap on an option may do, given the screen as it is now.
    public enum TapCheck: Equatable, Sendable {
        /// The same dialog is still up: send this key.
        case send(String)
        /// Something else is showing (nil: no dialog the app can read). Send nothing.
        case changed(AgentDialog?)
    }

    /// Compares the whole dialog, not just the options: two permission requests
    /// in a row often differ only in the command.
    /// - Parameters:
    ///   - request: the record's `statusMessage` when the option was tapped. Only compared with
    ///     itself, to catch a new request that looks the same: it can lag the screen (it keeps
    ///     naming the first of several questions), so it proves nothing about what is showing.
    ///   - record: the terminal's record after `screen` was read.
    public static func check(tapped key: String, shown: AgentDialog, request: String,
                             screen: String, record: TerminalRecord?) -> TapCheck {
        let now = AgentSend.isWaitingOnChoice(record?.statusWord) ? read(screen) : nil
        guard let now, now == shown, record?.statusMessage == request,
              !now.takingText, now.options.contains(where: { $0.key == key && !$0.needsText }) else { return .changed(now) }
        return .send(key)
    }
}

// MARK: Parsing

extension AgentDialog {
    /// Reads the dialog at the bottom of `screen` (plain text, as `terminal.read` gives it).
    ///
    /// The layout, from real captures (Tests/.../Fixtures/dialogs):
    ///
    ///     ──────────────  starts the dialog
    ///      Bash command
    ///     ╌╌╌╌╌╌╌╌╌╌╌╌╌╌  encloses a command, diff or plan
    ///      touch build.log
    ///     ╌╌╌╌╌╌╌╌╌╌╌╌╌╌
    ///      Do you want to proceed?
    ///      ❯ 1. Yes
    ///        2. No
    ///
    ///      esc to cancel
    ///
    /// Everything has to be there: options numbered 1..n in one column, exactly
    /// one marked, only a key hint under them, and the whole block above. A
    /// numbered list in prose, a half-drawn screen, or a dialog whose top has
    /// scrolled off is nil. So are checkbox lists, where a digit only toggles, and
    /// anything shortened with "…": nobody can approve what they can't see.
    public init?(screen: String) {
        let lines = screen.components(separatedBy: "\n").map(Line.init)
        guard let marked = lines.lastIndex(where: { $0.option?.marked == true }),
              let column = lines[marked].option?.column else { return nil }
        func option(_ i: Int) -> Line.Option? { lines[i].option.flatMap { $0.column == column ? $0 : nil } }

        // Up from the marked option to option 1, over descriptions only.
        var first = marked
        while let o = option(first), o.number > 1 {
            var i = first - 1
            while i >= 0, option(i) == nil {
                guard !lines[i].isRule, lines[i].isBlank || lines[i].indent > column else { return nil }
                i -= 1
            }
            guard i >= 0, option(i)?.number == o.number - 1 else { return nil }
            first = i
        }
        guard option(first)?.number == 1,
              let top = Self.top(of: lines, above: first) else { return nil }
        let width = lines[top].text.count

        // Down from option 1 to the end of the screen.
        var options: [Option] = [], highlighted: Int?
        var footer: [Line] = []
        for i in first..<lines.count {
            let l = lines[i]
            if l.isBlank { continue }
            if l.isRule { return nil }
            if let o = option(i), footer.isEmpty {
                guard o.number == options.count + 1, o.number <= 9,
                      !o.text.contains(#/^\[[ xX✔✓]?\]/#) else { return nil }
                if o.marked {
                    guard highlighted == nil else { return nil }
                    highlighted = options.count
                }
                options.append(Option(key: String(o.number), label: o.text))
            } else if l.indent > column, footer.isEmpty, !lines[i - 1].isBlank {
                let n = options.count - 1
                if !options[n].detail.isEmpty {
                    options[n].detail += " " + l.text
                } else if lines[i - 1].wrapped(into: l, width: width) {
                    options[n].label += " " + l.text
                } else {
                    options[n].detail = l.text
                }
            } else {
                // One paragraph of key hints; anything past it means the dialog isn't what's on top.
                guard footer.isEmpty || !lines[i - 1].isBlank else { return nil }
                footer.append(l)
            }
        }
        guard options.count >= 2, let highlighted, Self.isFooter(footer),
              !footer.contains(where: { $0.text.lowercased().contains("toggle") }),
              !options.contains(where: { Self.isDoubtful($0.label) || Self.isDoubtful($0.detail) }) else { return nil }

        // The question is the paragraph next to the options; the rest is the detail.
        var above = lines[(top + 1)..<first]
        while above.last?.isBlank == true { above.removeLast() }
        let start = above.lastIndex { $0.isBlank || $0.isRule }.map { $0 + 1 } ?? above.startIndex
        let question = above[start...].map(\.text).joined(separator: " ")
        guard !question.isEmpty else { return nil }
        // Every dialog says what it's about. If this one doesn't, the rest is off the screen.
        let detail = Self.detail(above[..<start])
        guard !detail.isEmpty, !Self.isShortened(detail) else { return nil }
        self.init(question: question, detail: detail, options: options, highlighted: highlighted)
    }

    /// What to show for `screen`: the dialog, or failing that its text without options.
    public static func read(_ screen: String) -> AgentDialog? {
        AgentDialog(screen: screen) ?? textOnly(screen)
    }

    /// A dialog that can't be answered with one digit (checkboxes, unnumbered
    /// options, anything unexpected): the question, and all the rest as detail.
    private static func textOnly(_ screen: String) -> AgentDialog? {
        var lines = screen.components(separatedBy: "\n").map(Line.init)
        while lines.last?.isBlank == true { lines.removeLast() }
        guard let gap = lines.lastIndex(where: \.isBlank),
              isFooter(Array(lines[(gap + 1)...])),
              let marked = lines[..<gap].lastIndex(where: { $0.text.hasPrefix("❯") || $0.text.hasPrefix("›") }),
              let top = top(of: lines, above: marked), top + 1 < gap else { return nil }
        let q = questionLines(lines, in: (top + 1)..<gap)
        let around = q.map { [lines[(top + 1)..<$0.lowerBound], lines[$0.upperBound..<gap]] } ?? [lines[(top + 1)..<gap]]
        return AgentDialog(question: q.map { lines[$0].map(\.text).joined(separator: " ") } ?? "",
                           detail: around.map(detail).filter { !$0.isEmpty }.joined(separator: "\n\n"),
                           options: [], highlighted: 0)
    }

    /// Where a text-only dialog says its question, in the two places seen to hold one and
    /// never a command: its heading, or the paragraph under an "Ask …" heading. Else nil.
    private static func questionLines(_ lines: [Line], in body: Range<Int>) -> Range<Int>? {
        guard let heading = lines[body].firstIndex(where: { !$0.isBlank }) else { return nil }
        func paragraph(from i: Int) -> Range<Int> {
            i..<(lines[i..<body.upperBound].firstIndex { $0.isBlank || $0.isRule } ?? body.upperBound)
        }
        let first = paragraph(from: heading)
        if first.count == 1, lines[heading].text.hasSuffix("?") { return first }
        guard let ask = lines[body].firstIndex(where: { $0.text.contains(#/^Ask( ·|  )/#) }), !lines[body.lowerBound..<ask].contains(where: \.isRule),
              let next = lines[(ask + 1)..<body.upperBound].firstIndex(where: { !$0.isBlank }) else { return nil }
        // The options may follow with no blank line between.
        let end = lines[paragraph(from: next)].firstIndex { $0.text.hasSuffix("?") }
        return end.map { next..<($0 + 1) }
    }

    /// An option that is cut short, a checkbox, or has a preview drawn beside it.
    private static func isDoubtful(_ s: String) -> Bool {
        s.hasSuffix("…") || s.hasSuffix("...") || s.contains(#/^[☐☑☒◯◉○●]/#)
            || s.unicodeScalars.contains { (0x2500...0x259F).contains($0.value) }
    }

    /// Part of the text was left out: "… +12 lines", "(ctrl+e to expand)", or a line ending in "…".
    private static func isShortened(_ s: String) -> Bool {
        s.contains(#/…\s*\+?\d|\+\d+ (more )?lines?\b|\bto expand\)|…\s*(\n|$)/#)
    }

    /// `s` with characters that are invisible, or that reorder the text around them, written
    /// out as `\u{202E}`, so a command reads as it will run. Emoji presentation is left alone,
    /// and so is a joiner between two emoji (one family, not three people).
    public static func visible(_ s: String) -> String {
        guard s.unicodeScalars.contains(where: isHidden) else { return s }
        let u = Array(s.unicodeScalars)
        return u.indices.map { i in
            isHidden(u[i]) && !joinsEmoji(u, at: i) ? "\\u{" + String(u[i].value, radix: 16, uppercase: true) + "}" : String(u[i])
        }.joined()
    }

    private static func joinsEmoji(_ u: [Unicode.Scalar], at i: Int) -> Bool {
        guard u[i].value == 0x200D, i + 1 < u.count, u[i + 1].properties.isEmoji, !u[i + 1].isASCII else { return false }
        // The emoji before it may carry a skin tone (an emoji itself) or a presentation mark.
        var before = i - 1
        if before > 0, u[before].value == 0xFE0F { before -= 1 }
        return before >= 0 && u[before].properties.isEmoji && !u[before].isASCII
    }

    private static func isHidden(_ u: Unicode.Scalar) -> Bool {
        if u.isASCII { return u.value < 0x20 && u != "\n" || u.value == 0x7F }
        if u.value == 0xFE0E || u.value == 0xFE0F { return false }
        if u.value == 0x2800 || u.properties.isDefaultIgnorableCodePoint { return true }
        switch u.properties.generalCategory {
        case .control, .format, .lineSeparator, .paragraphSeparator: return true
        default: return false
        }
    }

    private static func isFooter(_ lines: [Line]) -> Bool {
        lines.map(\.text).joined(separator: " ").lowercased().contains("esc to cancel")
    }

    private static func detail(_ lines: ArraySlice<Line>) -> String {
        lines.split(whereSeparator: \.isRule).map(block).filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    /// The `─` line that starts the dialog, or nil if it isn't on the screen.
    private static func top(of lines: [Line], above first: Int) -> Int? {
        guard var top = lines[..<first].lastIndex(where: \.isSolidRule) else { return nil }
        // A plan has a second one between the plan and its options: carry on past the plan.
        if let before = lines[..<top].lastIndex(where: { !$0.isBlank }), lines[before].isDashedRule {
            guard let outer = lines[..<before].lastIndex(where: \.isSolidRule) else { return nil }
            top = outer
        }
        // An unpaired dashed line: part of what is being approved is off the screen.
        guard lines[top..<first].filter(\.isDashedRule).count.isMultiple(of: 2) else { return nil }
        return top
    }

    /// Lines without their shared indent and outer blank lines.
    private static func block(_ lines: ArraySlice<Line>) -> String {
        let indent = lines.lazy.filter { !$0.isBlank }.map(\.indent).min() ?? 0
        return lines.map { $0.isBlank ? "" : String(repeating: " ", count: $0.indent - indent) + $0.text }
            .joined(separator: "\n").trimmingCharacters(in: .newlines)
    }

    private struct Line {
        struct Option { var number: Int, column: Int, marked: Bool, text: String }
        var indent: Int
        var text: String
        var option: Option?
        var isBlank: Bool { text.isEmpty }
        /// Rules start in the first column; anything a command or plan prints is indented.
        var isSolidRule: Bool { indent == 0 && text.count >= 20 && text.allSatisfy { $0 == "─" } }
        var isDashedRule: Bool { indent == 0 && text.count >= 20 && text.allSatisfy { $0 == "╌" } }
        var isRule: Bool { isSolidRule || isDashedRule }

        init(_ raw: String) {
            var raw = visible(raw).replacingOccurrences(of: "\u{a0}", with: " ")
            // The gutter beside a wrapped command or question.
            if let bar = raw.firstIndex(where: { $0 != " " }), raw[bar] == "│" { raw.replaceSubrange(bar...bar, with: " ") }
            indent = raw.prefix { $0 == " " }.count
            text = raw.trimmingCharacters(in: .whitespaces)
            if let m = text.wholeMatch(of: #/([❯›]\s*)?(\d{1,2})[.)]\s+(\S.*)/#), let n = Int(m.2) {
                option = Option(number: n, column: indent + (m.1?.count ?? 0), marked: m.1 != nil, text: String(m.3))
            }
        }

        /// Whether `next` is this line carried on: its first word didn't fit (dialogs keep a 2-column margin).
        func wrapped(into next: Line, width: Int) -> Bool {
            indent + text.count + 1 + next.text.prefix { $0 != " " }.count > width - 2
        }
    }
}
