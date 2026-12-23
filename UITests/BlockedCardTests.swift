import XCTest

/// The blocked agent's card and composer on demo data (HERDR_DEMO=1). Demo keys
/// show up in the chat as "keys: 1", so a test can tell whether one was sent.
/// Screenshots go to $SHOTS_DIR too (pass TEST_RUNNER_SHOTS_DIR to xcodebuild).
final class BlockedCardTests: XCTestCase {
    private var app: XCUIApplication!
    override func setUp() { continueAfterFailure = false }

    private func launch(dialog: String? = nil, draft: String? = nil, appearance: String = "dark", mode: String? = "chat") {
        app = XCUIApplication()
        app.launchEnvironment["HERDR_DEMO"] = "1"
        app.launchEnvironment["HERDR_DEBUG_OPEN"] = "t15"
        if let dialog { app.launchEnvironment["HERDR_DEBUG_DIALOG"] = dialog }
        if let draft { app.launchEnvironment["HERDR_DEBUG_DRAFT"] = draft }
        app.launchArguments += ["-appearance", appearance]
        if let mode { app.launchArguments += ["-agentViewMode", mode] }
        app.launch()
    }

    private func el(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
    private func option(_ n: Int) -> XCUIElement { app.buttons["dialog-option-\(n)"] }
    private var sentKeys: XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'keys: '")).firstMatch
    }

    private func shot(_ name: String) {
        let s = app.screenshot()
        let a = XCTAttachment(screenshot: s); a.name = name; a.lifetime = .keepAlways; add(a)
        if let dir = ProcessInfo.processInfo.environment["SHOTS_DIR"] {
            try? s.pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
        }
    }

    private func checkCommandCard(_ appearance: String) {
        launch(appearance: appearance)
        XCTAssertTrue(option(1).waitForExistence(timeout: 20), "no options")
        XCTAssertEqual(el("dialog-question").label, "Do you want to proceed?")
        XCTAssertTrue(el("dialog-detail").label.contains("npm run test -- --runInBand"), "command not shown: \(el("dialog-detail").label)")
        XCTAssertTrue(option(2).label.contains("always allow access to /home/dev/projects/herdr-ios from this project"))
        XCTAssertTrue(option(3).label.contains("switch to auto mode"))
        XCTAssertTrue(option(4).exists && !option(5).exists)
        XCTAssertLessThan(el("dialog-detail").frame.maxY, option(1).frame.minY, "detail isn't above the buttons")
        shot("blocked-card-\(appearance)")
    }
    func testCardShowsQuestionAndCommandDark() { checkCommandCard("dark") }
    func testCardShowsQuestionAndCommandLight() { checkCommandCard("light") }

    func testQuestionOptionsShowTheirDescriptions() {
        launch(dialog: "question")
        XCTAssertTrue(option(3).waitForExistence(timeout: 20), "no options")
        XCTAssertEqual(el("dialog-question").label, "Where should the app keep the OAuth refresh token?")
        XCTAssertTrue(option(2).label.contains("App group file"))
        XCTAssertTrue(option(2).label.contains("needs its own encryption"))
        // Its number only opens a text field, so it's a pointer to Terminal, not a button.
        XCTAssertFalse(option(4).exists)
        shot("blocked-question-dark")
    }

    func testOpenTerminalFromTheCard() {
        // No mode argument: it would override the choice the app saves.
        launch(dialog: "question", mode: nil)
        let chat = app.buttons["Chat"].firstMatch, open = app.buttons["Open Terminal"]
        XCTAssertTrue(chat.waitForExistence(timeout: 20))
        if !open.waitForExistence(timeout: 3) { chat.tap() }
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        open.tap()
        XCTAssertTrue(app.buttons["Reply"].waitForExistence(timeout: 5), "Terminal didn't open")
        chat.tap()   // the choice is remembered; leave Chat for the other tests
        XCTAssertTrue(open.waitForExistence(timeout: 5))
    }

    func testMultiSelectShowsTextButNoButtons() {
        launch(dialog: "checklist")
        XCTAssertTrue(app.buttons["Open Terminal"].waitForExistence(timeout: 20))
        XCTAssertEqual(el("dialog-question").label, "Which checks should run before a release?")
        XCTAssertTrue(el("dialog-detail").label.contains("Unit tests"))
        XCTAssertFalse(option(1).exists)
        shot("blocked-checklist-dark")
    }

    func testTapSendsTheKeyOnce() {
        launch()
        XCTAssertTrue(option(1).waitForExistence(timeout: 20), "no options")
        option(1).tap()
        XCTAssertTrue(sentKeys.waitForExistence(timeout: 5), "key not sent")
        XCTAssertEqual(sentKeys.label, "keys: 1")
        XCTAssertEqual(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'keys: '")).count, 1)
        XCTAssertTrue(option(1).waitForNonExistence(timeout: 5), "card still up after the agent moved on")
    }

    private func checkChangedDialog(_ appearance: String) {
        launch(dialog: "changes", appearance: appearance)
        XCTAssertTrue(option(1).waitForExistence(timeout: 20), "no options")
        XCTAssertTrue(el("dialog-detail").label.contains("npm run test"))
        option(1).tap()
        XCTAssertTrue(el("dialog-note").waitForExistence(timeout: 5), "the card doesn't say it changed")
        XCTAssertTrue(el("dialog-detail").label.contains("rm -rf build dist"), "card not refreshed: \(el("dialog-detail").label)")
        shot("changed-dialog-\(appearance)")
        XCTAssertFalse(sentKeys.waitForExistence(timeout: 3), "a key was sent to a different dialog")
        // Not stuck: the new request can be answered.
        XCTAssertTrue(option(1).isEnabled)
        option(1).tap()
        XCTAssertTrue(sentKeys.waitForExistence(timeout: 5), "can't answer the new dialog")
    }
    func testChangedDialogSendsNothingDark() { checkChangedDialog("dark") }
    func testChangedDialogSendsNothingLight() { checkChangedDialog("light") }

    func testUnreadableDialogOffersNoButtons() {
        launch(dialog: "unreadable")
        XCTAssertTrue(app.buttons["Open Terminal"].waitForExistence(timeout: 20))
        XCTAssertFalse(option(1).exists)
        XCTAssertEqual(el("dialog-detail").label, "approve Bash: npm run test -- --runInBand")
        shot("blocked-unreadable-dark")
    }

    private func checkComposer(_ appearance: String) {
        let draft = "Use the staging database instead"
        launch(draft: draft, appearance: appearance)
        XCTAssertTrue(option(1).waitForExistence(timeout: 20), "no options")
        XCTAssertTrue(el("composer-reason").exists, "no reason shown")
        XCTAssertFalse(el("composer").isEnabled, "composer enabled while blocked")
        XCTAssertFalse(app.buttons["Send"].isEnabled, "Send enabled while blocked")
        XCTAssertEqual(el("composer").value as? String, draft)
        shot("disabled-composer-\(appearance)")
        // Answered: the draft is still there and can be sent.
        option(1).tap()
        XCTAssertTrue(el("composer-reason").waitForNonExistence(timeout: 5))
        XCTAssertTrue(el("composer").isEnabled)
        XCTAssertEqual(el("composer").value as? String, draft)
    }
    func testComposerDisabledWhileBlockedDark() { checkComposer("dark") }
    func testComposerDisabledWhileBlockedLight() { checkComposer("light") }

    /// Terminal: a reply to a blocked agent isn't typed; the draft stays.
    func testTerminalReplyToBlockedAgentKeepsDraft() {
        launch(mode: "terminal")
        let reply = app.buttons["Reply"]
        XCTAssertTrue(reply.waitForExistence(timeout: 20), "no Reply button")
        reply.tap()
        let field = app.descendants(matching: .any).matching(NSPredicate(format: "placeholderValue BEGINSWITH 'Message '")).firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5), "no compose field")
        field.typeText("no")
        app.buttons["Send"].tap()
        let toast = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'waiting on a choice'")).firstMatch
        XCTAssertTrue(toast.waitForExistence(timeout: 5), "nothing says why it wasn't sent")
        XCTAssertEqual(field.value as? String, "no")
        shot("terminal-reply-refused-dark")
    }
}
