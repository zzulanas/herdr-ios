import Foundation
import Testing
@testable import HerdrKit

@Suite struct AgentDialogTests {
    private static let rule = String(repeating: "─", count: 60)

    private func permission(_ command: String, options: String = " ❯ 1. Yes\n   2. No", footer: String = " Esc to cancel · Tab to amend") -> String {
        "⏺ Running it now.\n\n\(Self.rule)\n Bash command\n\n   \(command)\n   Run it\n\n Do you want to proceed?\n\(options)\n\n\(footer)\n"
    }

    private func blocked(_ msg: String = "approve", word: String = "blocked") -> TerminalRecord {
        TerminalRecord(raw: ["address": "t1", "state": "live", "status": ["state": .string(word), "msg": .string(msg)]])
    }

    // MARK: Refusing what isn't surely a dialog

    @Test func plainPermissionParses() {
        #expect(AgentDialog(screen: permission("npm test")) == AgentDialog(
            question: "Do you want to proceed?", detail: "Bash command\n\n  npm test\n  Run it",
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
        // Checkboxes: a digit toggles instead of answering.
        #expect(AgentDialog(screen: permission("x", options: " ❯ 1. [ ] A\n   2. [✔] B")) == nil)
    }

    // MARK: Checking a tap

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
