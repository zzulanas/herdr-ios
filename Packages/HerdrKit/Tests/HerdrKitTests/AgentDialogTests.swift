import Foundation
import Testing
@testable import HerdrKit

@Suite struct AgentDialogTests {
    private static let rule = String(repeating: "─", count: 60)
    private static let dashes = String(repeating: "╌", count: 60)

    private func permission(_ command: String, options: String = " ❯ 1. Yes\n   2. No", footer: String = " tab to amend · esc to cancel") -> String {
        "⏺ Running it now.\n\n\(Self.rule)\n Bash command\n\n\(Self.dashes)\n \(command)\n\(Self.dashes)\n\n Do you want to proceed?\n\(options)\n\n\(footer)\n"
    }

    private func blocked(_ msg: String = "approve", word: String = "blocked") -> TerminalRecord {
        TerminalRecord(raw: ["address": "t1", "state": "live", "status": ["state": .string(word), "msg": .string(msg)]])
    }

    // MARK: Refusing what isn't surely a dialog

    @Test func plainPermissionParses() {
        #expect(AgentDialog(screen: permission("npm test")) == AgentDialog(
            question: "Do you want to proceed?", detail: "Bash command\n\nnpm test",
            options: [.init(key: "1", label: "Yes"), .init(key: "2", label: "No")], highlighted: 0))
    }

    @Test func numberedListsAreNotDialogs() {
        #expect(AgentDialog(screen: "") == nil)
        #expect(AgentDialog(screen: "⏺ The plan:\n\n  1. Add a table\n  2. Fill it\n\n\(Self.rule)\n❯ \n\(Self.rule)\n  esc to interrupt") == nil)
        // A prompt that starts with a number, in the transcript or still being typed.
        #expect(AgentDialog(screen: "\(Self.rule)\nTasks\n❯ 1. Fix the build\n  2. Ship it\n\n⏺ On it.\n\n\(Self.rule)\n❯ \n\(Self.rule)\n  esc to interrupt") == nil)
        #expect(AgentDialog(screen: "\(Self.rule)\n❯ 1. Fix the build\n\(Self.rule)\n  esc to interrupt") == nil)
    }

    @Test func incompleteOrOddDialogsAreRefused() {
        // Nothing marked, or two marked.
        #expect(AgentDialog(screen: permission("x", options: "   1. Yes\n   2. No")) == nil)
        #expect(AgentDialog(screen: permission("x", options: " ❯ 1. Yes\n ❯ 2. No")) == nil)
        // Numbers that skip, repeat, or don't start at 1; a single option.
        #expect(AgentDialog(screen: permission("x", options: " ❯ 1. Yes\n   3. No")) == nil)
        #expect(AgentDialog(screen: permission("x", options: " ❯ 1. Yes\n   1. No")) == nil)
        #expect(AgentDialog(screen: permission("x", options: " ❯ 2. Yes\n   3. No")) == nil)
        #expect(AgentDialog(screen: permission("x", options: " ❯ 1. Yes")) == nil)
        // No key hint under it, or text that isn't part of a dialog.
        #expect(AgentDialog(screen: permission("x", footer: "")) == nil)
        // The top has scrolled off, so what is being approved can't be shown whole.
        #expect(AgentDialog(screen: permission("x").components(separatedBy: Self.rule)[1]) == nil)
        #expect(AgentDialog(screen: permission("x").replacingOccurrences(of: " Bash command\n\n\(Self.dashes)", with: "")) == nil)
        // Checkboxes: a digit toggles instead of answering.
        #expect(AgentDialog(screen: permission("x", options: " ❯ 1. [ ] A\n   2. [✔] B")) == nil)
    }

    private func options(_ a: String, _ b: String, footer: String = " enter to select · esc to cancel") -> AgentDialog? {
        AgentDialog(screen: permission("x", options: " ❯ 1. \(a)\n   2. \(b)", footer: footer))
    }

    @Test func doubtfulOptionsGetNoButtons() {
        #expect(options("Grid", "List") != nil)
        // A preview drawn beside the options.
        #expect(options("Grid            ┌──────────┐", "List            │ [a] [b]  │") == nil)
        #expect(options("Grid", "List\n      │ [a] [b] │ x") == nil)
        // A checklist, by its glyphs or by its hint.
        #expect(options("◯ Lint", "◉ Tests") == nil)
        #expect(options("Lint", "Tests", footer: " space to toggle · esc to cancel") == nil)
        // Cut short: the whole label can't be read.
        #expect(options("Yes", "Yes, and always allow access to…") == nil)
        #expect(options("Yes, and always allow...", "No") == nil)
    }

    @Test func optionsThatWaitForText() {
        for label in ["Type something else", "Type something.", "Type here to tell Claude what to change", "Tell Claude what to change"] {
            #expect(AgentDialog.Option(key: "3", label: label).needsText, "\(label)")
        }
        for label in ["Tell everyone now", "Yes", "Typed errors only", "Type checks first"] {
            #expect(!AgentDialog.Option(key: "3", label: label).needsText, "\(label)")
        }
    }

    @Test func aShortenedCommandGetsNoButtons() {
        for command in ["cat notes.txt\n … +12 lines (ctrl+e to expand)", "cat notes.txt\n … 12 more lines", "a && b\n +3 lines", "echo a long …"] {
            #expect(AgentDialog(screen: permission(command)) == nil, "\(command)")
            let shown = AgentDialog.read(permission(command))
            #expect(shown?.options.isEmpty == true && shown?.detail.isEmpty == false)
        }
        // Three dots inside a command are ordinary.
        #expect(AgentDialog(screen: permission("git log main...topic")) != nil)
        #expect(AgentDialog(screen: permission("echo 'Loading…' && make")) != nil)
    }

    @Test func aTextOnlyCardNeverTakesItsTitleFromACommand() throws {
        let screen = "\(Self.rule)\n Bash command\n Is it up?\n curl https://example.com/?\n\n Pick one:\n ❯ Go\n   Stop\n\n esc to cancel"
        let d = try #require(AgentDialog.read(screen))
        #expect(d.question.isEmpty && d.options.isEmpty)
        #expect(d.detail.contains("curl https://example.com/?") && d.detail.contains("Pick one:"))
        let dashed = try #require(AgentDialog.read("\(Self.rule)\n Bash command\n\n\(Self.dashes)\n Ask · x\n ok?\n\(Self.dashes)\n\n ❯ Go\n   Stop\n\n esc to cancel"))
        #expect(dashed.question.isEmpty && dashed.detail.contains("ok?"))
    }

    @Test func hiddenCharactersAreWrittenOut() throws {
        let d = try #require(AgentDialog(screen: permission("rm a\u{202E}txt.\u{200B}b", options: " ❯ 1. Yes\u{2066}\n   2. No")))
        #expect(d.detail == "Bash command\n\nrm a\\u{202E}txt.\\u{200B}b")
        #expect(d.options[0].label == "Yes\\u{2066}")
        #expect(AgentDialog.visible("tab\there\u{7}\u{2028}\u{E0041}\u{2800}") == "tab\\u{9}here\\u{7}\\u{2028}\\u{E0041}\\u{2800}")
        // A joiner is left alone only between two emoji.
        for emoji in ["👨‍👩‍👧", "👩🏽‍💻", "❤️‍🔥", "🏳️‍🌈"] { #expect(AgentDialog.visible(emoji) == emoji) }
        #expect(AgentDialog.visible("rm\u{200D} -rf 1\u{200D}2") == "rm\\u{200D} -rf 1\\u{200D}2")
        #expect(AgentDialog.visible("👩\u{200D}x") == "👩\\u{200D}x" && AgentDialog.visible("x\u{200D}👩") == "x\\u{200D}👩")
        #expect(AgentDialog.visible("👩\u{200D}\u{200D}👩") == "👩\\u{200D}\\u{200D}👩" && AgentDialog.visible("👩\u{200D}") == "👩\\u{200D}")
        for plain in ["naïve café 日本語 ✔️ ❯ … — “x”", "a\nb", ""] { #expect(AgentDialog.visible(plain) == plain) }
    }

    /// What is being approved can't pass for the dialog around it.
    @Test func aCommandThatLooksLikeADialogStaysDetail() throws {
        let trick = "echo '\n \(Self.rule)\n Safe?\n ❯ 1. Yes\n   2. No\n\n esc to cancel'"
        let d = try #require(AgentDialog(screen: permission(trick)))
        #expect(d.question == "Do you want to proceed?" && d.options.count == 2)
        #expect(d.detail.contains("echo '") && d.detail.contains("Safe?"))
    }

    // MARK: Real screens (Claude Code 2.1.357, 80 and 45 columns)

    private struct Expected {
        var question: String, detail: [String], options: [(String, String)], highlighted = 0
    }

    private func fixture(_ name: String) throws -> String {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "txt", subdirectory: "Fixtures/dialogs"))
        return try String(contentsOf: url, encoding: .utf8)
    }

    private static let bash = Expected(question: "Do you want to proceed?", detail: ["Bash command", "Run shell command", "touch build.log"], options: [
        ("Yes", ""), ("Yes, and always allow access to /private/tmp/webapp from this project", ""),
        ("Yes, and switch to auto mode · auto mode handles these prompts for you", ""), ("No", ""),
    ])
    private static let plan = Expected(question: "Would you like to proceed?",
        detail: ["Ready to code?", "Context: greet()", "Change: in src/greet.js", "Verify: import greet", "returns Hi, Sam."],
        options: [("Yes, and use auto mode", ""), ("Yes, manually approve edits", ""),
                  ("Tell Claude what to change", "shift+tab to approve with this feedback")])

    private static let dialogs: [String: Expected] = [
        "bash-short": bash,
        "bash-long": Expected(question: bash.question, detail: ["Bash command", "echo alpha bravo", "november oscar papa", "tango > words.txt"], options: bash.options),
        "file-edit": Expected(question: "Do you want to make this edit to greet.js?",
            detail: ["Edit file", "src/greet.js", "2 -  return \"Hello \" + name;", "2 +  return \"Hi there, \" + name;"],
            options: [("Yes", ""), ("Yes, and switch to accept edits (auto-approve file edits and common file commands) for this session (shift+tab)", ""), ("No", "")]),
        "plan": plan,
        "plan-option3": Expected(question: plan.question, detail: plan.detail, options: plan.options, highlighted: 2),
        "question-described": Expected(question: "Which database should we use?", detail: ["Ask · Storage"], options: [
            ("Postgres", "Runs on the box already"), ("SQLite", "One file, no server"),
            ("Redis", "Fast, but keeps data in memory"), ("Type something else", "")]),
        "question-wrapped": Expected(
            question: "How should we roll out the new checkout page, given that the old one still has to work for saved carts?",
            detail: ["Ask · Release"], options: [
                ("Ship it to everyone at once and keep the old page behind a hidden link for one more release", "Simplest, but a mistake reaches every visitor"),
                ("Ship it to one in ten visitors first, then widen the share each day while errors stay low",
                 "Slower, and both pages must work side by side for about two weeks"),
                ("Wait", "Do nothing yet"), ("Type something else", "")]),
        "question-two": Expected(question: "Which accent color?", detail: ["Color", "Font", "Submit"], options: [
            ("Blue", "Calm"), ("Orange", "Loud"), ("Type something else", "")]),
        "question-free-text": Expected(question: "Which theme?", detail: ["Planning: ", "Ask · Theme"], options: [
            ("Light", "Bright"), ("Dark", "Dim"), ("Type something else", "")], highlighted: 2),
    ]

    @Test(arguments: ["bash-short-80", "bash-short-45", "bash-long-80", "bash-long-45", "file-edit-80", "file-edit-45",
                      "plan-80", "plan-45", "plan-option3-80", "question-described-80", "question-described-45",
                      "question-wrapped-80", "question-wrapped-45", "question-two-80", "question-two-45", "question-free-text-80"])
    func readsRealDialogs(_ name: String) throws {
        let want = try #require(Self.dialogs[String(name.dropLast(3))])
        let screen = try fixture(name)
        let d = try #require(AgentDialog(screen: screen))
        #expect(d.question == want.question)
        for part in want.detail { #expect(d.detail.contains(part), "\(part) missing from: \(d.detail)") }
        // Only this dialog: no rules, gutters or transcript from above it.
        #expect(!d.detail.contains("─") && !d.detail.contains("╌") && !d.detail.contains("│") && !d.detail.contains("⏺"))
        #expect(d.options.map(\.key) == (1...want.options.count).map(String.init))
        #expect(d.options.map(\.label) == want.options.map(\.0))
        #expect(d.options.map(\.detail) == want.options.map(\.1))
        #expect(d.highlighted == want.highlighted)
    }

    /// Idle prompts and prose lists aren't dialogs. Checkbox lists and the trust
    /// question are, but no single digit answers them.
    @Test(arguments: ["prose-list-80", "prose-list-45", "idle-prompt-80", "idle-plan-mode-80", "idle-plan-mode-45",
                      "multi-select-80", "multi-select-45", "multi-select-checked-80", "folder-trust-80"])
    func offersNothingForOtherScreens(_ name: String) throws {
        #expect(AgentDialog(screen: try fixture(name)) == nil)
        #expect(AgentDialog.read(try fixture(name))?.options.isEmpty ?? true)
    }

    @Test func otherDialogsStillShowTheirTextWithoutOptions() throws {
        for name in ["multi-select-80", "multi-select-45", "multi-select-checked-80"] {
            let d = try #require(AgentDialog.read(try fixture(name)))
            #expect(d.question == "Which checks should run before a release?" && d.options.isEmpty)
            #expect(d.detail.contains("Ask · Checks") && d.detail.contains("1. [ ] Lint") && d.detail.contains("Submit"))
            #expect(!d.detail.contains("esc to cancel") && !d.detail.contains("⏺"))
        }
        let trust = try #require(AgentDialog.read(try fixture("folder-trust-80")))
        #expect(trust.question == "Trust this folder?" && trust.options.isEmpty)
        #expect(trust.detail.contains("/private/tmp/webapp") && trust.detail.contains("❯ No, exit"))
        for name in ["prose-list-80", "prose-list-45", "idle-prompt-80", "idle-plan-mode-80", "idle-plan-mode-45"] {
            #expect(AgentDialog.read(try fixture(name)) == nil)
        }
    }

    /// The agent's own message keeps naming the first of several questions; it must not stop an answer to the second.
    @Test func aMessageAboutAnotherQuestionDoesNotRefuseTheTap() throws {
        let screen = try fixture("question-two-80")
        let shown = try #require(AgentDialog(screen: screen))
        let stale = "answer: Some earlier question? (A · B)"
        #expect(AgentDialog.check(tapped: "2", shown: shown, request: stale, screen: screen, record: blocked(stale)) == .send("2"))
    }

    @Test func everyFixtureIsCovered() throws {
        let dir = try #require(Bundle.module.url(forResource: "Fixtures/dialogs", withExtension: nil))
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".txt") }.count == 16 + 9)
    }

    /// A dialog cut off anywhere at the top (a long diff on a short screen) offers nothing.
    @Test(arguments: ["bash-long-45", "file-edit-80", "plan-80", "question-wrapped-45"])
    func cutOffDialogsAreRefused(_ name: String) throws {
        let lines = try fixture(name).components(separatedBy: "\n")
        let solid = lines.indices.filter { lines[$0].count >= 20 && lines[$0].allSatisfy { $0 == "─" } }
        let top = try #require(solid.first)
        let firstOption = try #require(lines.lastIndex { $0.contains("❯ 1.") })
        #expect(AgentDialog(screen: lines[top...].joined(separator: "\n")) != nil)
        for cut in (top + 1)...firstOption {
            #expect(AgentDialog(screen: lines[cut...].joined(separator: "\n")) == nil, "cut at line \(cut - top)")
        }
    }

    // MARK: Checking a tap

    @Test func textOptionsAreNeverAnsweredWithADigit() throws {
        let screen = try fixture("question-described-80")
        let shown = try #require(AgentDialog(screen: screen))
        #expect(shown.options.map(\.needsText) == [false, false, false, true] && !shown.takingText)
        #expect(AgentDialog.check(tapped: "1", shown: shown, request: "approve", screen: screen, record: blocked()) == .send("1"))
        #expect(AgentDialog.check(tapped: "4", shown: shown, request: "approve", screen: screen, record: blocked()) == .changed(shown))
        // The cursor is in the text field: a digit would be typed there.
        for name in ["question-free-text-80", "plan-option3-80"] {
            let typing = try fixture(name)
            let d = try #require(AgentDialog(screen: typing))
            #expect(d.takingText)
            #expect(AgentDialog.check(tapped: "1", shown: d, request: "approve", screen: typing, record: blocked()) == .changed(d))
        }
    }

    @Test func tapSendsOnlyWhenTheWholeDialogMatches() throws {
        let screen = permission("npm test")
        let shown = try #require(AgentDialog(screen: screen))
        #expect(AgentDialog.check(tapped: "2", shown: shown, request: "approve", screen: screen, record: blocked()) == .send("2"))
        // Same question and options, another command.
        let other = permission("rm -rf build")
        #expect(AgentDialog.check(tapped: "1", shown: shown, request: "approve", screen: other, record: blocked())
                == .changed(AgentDialog(screen: other)))
        // An option was added or renamed.
        let more = permission("npm test", options: " ❯ 1. Yes\n   2. Yes, and switch to auto mode\n   3. No")
        #expect(AgentDialog.check(tapped: "2", shown: shown, request: "approve", screen: more, record: blocked())
                == .changed(AgentDialog(screen: more)))
        // An option the dialog doesn't have.
        #expect(AgentDialog.check(tapped: "7", shown: shown, request: "approve", screen: screen, record: blocked()) == .changed(shown))
    }

    @Test func tapSendsNothingWhenTheAgentMovedOn() throws {
        let screen = permission("npm test")
        let shown = try #require(AgentDialog(screen: screen))
        #expect(AgentDialog.check(tapped: "1", shown: shown, request: "approve", screen: "❯ ", record: blocked()) == .changed(nil))
        #expect(AgentDialog.check(tapped: "1", shown: shown, request: "approve", screen: screen, record: blocked(word: "working")) == .changed(nil))
        #expect(AgentDialog.check(tapped: "1", shown: shown, request: "approve", screen: screen, record: nil) == .changed(nil))
        // The screen looks the same but the agent reports another request.
        #expect(AgentDialog.check(tapped: "1", shown: shown, request: "approve", screen: screen, record: blocked("approve again")) == .changed(shown))
    }
}
