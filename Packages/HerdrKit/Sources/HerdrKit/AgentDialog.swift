import Foundation

/// The numbered dialog an agent is showing (a permission request or a
/// question), read from its screen text.
///
/// A digit sent for the wrong dialog can approve something nobody meant to
/// approve, so the parser is strict: anything it isn't sure of is nil, and the
/// app points to the terminal instead of offering buttons.
public struct AgentDialog: Equatable, Sendable {
    public struct Option: Equatable, Sendable {
        /// The key that picks it: its number.
        public var key: String
        public var label: String
        /// Description lines under the label.
        public var detail: String
        public init(key: String, label: String, detail: String = "") {
            self.key = key; self.label = label; self.detail = detail
        }
    }

    public var question: String
    /// What is being asked about, such as the command to approve. Keeps its line breaks.
    public var detail: String
    public var options: [Option]
    /// Index in `options` of the one Enter would accept.
    public var highlighted: Int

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
    ///   - request: the record's `statusMessage` when the option was tapped.
    ///   - record: the terminal's record after `screen` was read.
    public static func check(tapped key: String, shown: AgentDialog, request: String,
                             screen: String, record: TerminalRecord?) -> TapCheck {
        let now = AgentSend.isWaitingOnChoice(record?.statusWord) ? AgentDialog(screen: screen) : nil
        guard let now, now == shown, record?.statusMessage == request,
              now.options.contains(where: { $0.key == key }) else { return .changed(now) }
        return .send(key)
    }
}

// MARK: Parsing

extension AgentDialog {
    /// Reads the dialog at the bottom of `screen` (plain text, as `terminal.read` gives it).
    ///
    /// It needs all of: options numbered 1..n in one column, exactly one of them
    /// marked `❯`, a line naming the esc key below them, nothing else under the
    /// options but such hints, and the rule that starts the dialog above them.
    /// A numbered list in prose, a half-drawn screen or a dialog whose top has
    /// scrolled off fails one of these.
    public init?(screen: String) {
        let lines = screen.components(separatedBy: "\n").map(Line.init)

        // The marked option, lowest on the screen.
        guard let marked = lines.lastIndex(where: { $0.option?.marked == true }),
              let column = lines[marked].option?.column else { return nil }
        func option(_ i: Int) -> Line.Option? { lines[i].option.flatMap { $0.column == column ? $0 : nil } }

        // Up to option 1: only this dialog's options and their indented lines in between.
        var first = marked
        while let o = option(first), o.number > 1 {
            var i = first - 1
            while i >= 0, option(i) == nil {
                guard lines[i].isBlank || lines[i].isRule || lines[i].indent > column else { return nil }
                i -= 1
            }
            guard i >= 0, option(i)?.number == o.number - 1 else { return nil }
            first = i
        }
        guard option(first)?.number == 1 else { return nil }

        // Down from option 1, collecting labels and what is indented under them.
        var options: [Option] = [], highlighted: Int?
        var i = first
        var footer: [Line] = []
        while i < lines.count {
            let l = lines[i]
            if let o = option(i), footer.isEmpty {
                guard o.number == options.count + 1, o.number <= 9 else { return nil }
                if o.marked {
                    guard highlighted == nil else { return nil }
                    highlighted = options.count
                }
                // A checkbox option only toggles; answering takes more than one key.
                guard o.text.wholeMatch(of: #/\[[ xX✔✓]?\].*/#) == nil else { return nil }
                options.append(Option(key: String(o.number), label: o.text))
            } else if l.isBlank || l.isRule {
                // Between options, or before the footer.
            } else if l.indent > column, footer.isEmpty, !lines[i - 1].isBlank {
                let old = options[options.count - 1].detail
                options[options.count - 1].detail = old.isEmpty ? l.text : old + " " + l.text
            } else {
                // One paragraph of key hints; anything past it means the dialog isn't what's on top.
                guard footer.isEmpty || !(lines[i - 1].isBlank || lines[i - 1].isRule) else { return nil }
                footer.append(l)
            }
            i += 1
        }
        guard options.count >= 2, let highlighted, Self.isFooter(footer) else { return nil }

        // Above: the question is the paragraph next to the options, the rest down from the rule is the detail.
        guard let top = lines[..<first].lastIndex(where: \.isRule) else { return nil }
        var above = lines[(top + 1)..<first]
        while above.last?.isBlank == true { above.removeLast() }
        let gap = above.lastIndex(where: \.isBlank)
        let question = above[(gap.map { $0 + 1 } ?? above.startIndex)...].map(\.text).joined(separator: " ")
        guard !question.isEmpty else { return nil }
        self.init(question: question, detail: Self.block(gap.map { above[..<$0] } ?? []),
                  options: options, highlighted: highlighted)
    }

    private static func isFooter(_ lines: [Line]) -> Bool {
        !lines.isEmpty && lines.contains { $0.text.firstMatch(of: #/\b[Ee]sc\b/#) != nil }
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
        var isRule: Bool { text.count >= 10 && text.allSatisfy { "─━═╌┄▔".contains($0) } }

        init(_ raw: String) {
            let raw = raw.replacingOccurrences(of: "\u{a0}", with: " ")
            indent = raw.prefix { $0 == " " }.count
            text = raw.trimmingCharacters(in: .whitespaces)
            if let m = text.wholeMatch(of: #/([❯›]\s*)?(\d{1,2})[.)]\s+(\S.*)/#), let n = Int(m.2) {
                option = Option(number: n, column: indent + (m.1?.count ?? 0), marked: m.1 != nil, text: String(m.3))
            }
        }
    }
}
