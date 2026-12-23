import XCTest

/// The blocked agent's card and composer on demo data (HERDR_DEMO=1). Demo keys
/// show up in the chat as "keys: 1", so a test can tell whether one was sent.
/// Screenshots go to $SHOTS_DIR too (pass TEST_RUNNER_SHOTS_DIR to xcodebuild).
final class BlockedCardTests: XCTestCase {
    private var app: XCUIApplication!
    override func setUp() { continueAfterFailure = false }
    /// The app remembers Chat or Terminal; leave Chat for the other suites, also when a test fails halfway.
    override func tearDown() {
        let chat = app.buttons["Chat"].firstMatch
        if chat.exists { chat.tap() }
    }

    private func launch(dialog: String? = nil, draft: String? = nil, appearance: String = "dark", mode: String? = "chat") {
        app = XCUIApplication()
        app.launchEnvironment["HERDR_DEMO"] = "1"
        app.launchEnvironment["HERDR_DEBUG_OPEN"] = "t15"
        if let dialog { app.launchEnvironment["HERDR_DEBUG_DIALOG"] = dialog }
        if let draft { app.launchEnvironment["HERDR_DEBUG_DRAFT"] = draft }
        app.launchArguments += ["-appearance", appearance]
        if let mode { app.launchArguments += ["-agentViewMode", mode] }
        app.launch()
        allowNotifications()
    }

    /// A fresh install asks about notifications, and the card offers nothing while an alert is over the app.
    private static var asked = false
    private func allowNotifications() {
        guard !Self.asked else { return }
        Self.asked = true
        let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Allow"]
        if allow.waitForExistence(timeout: 5) { allow.tap() }
    }

    private func el(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
    private func option(_ n: Int) -> XCUIElement { app.buttons["dialog-option-\(n)"] }
    /// A dialog that has just appeared can't be answered for a second.
    private func answer(_ n: Int) {
        let ready = expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: option(n))
        wait(for: [ready], timeout: 5)
        option(n).tap()
    }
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

    private var typeAnswer: XCUIElement { app.buttons["Type answer"] }

    /// Chat → Terminal → Chat with text in the box: it's all still there.
    func testOpenTerminalFromTheCardKeepsTheDraft() {
        // No mode argument: it would override the choice the app saves.
        let draft = "Use the staging database instead"
        launch(dialog: "question", draft: draft, mode: nil)
        let chat = app.buttons["Chat"].firstMatch, open = app.buttons["Open Terminal"]
        XCTAssertTrue(chat.waitForExistence(timeout: 20))
        if !open.waitForExistence(timeout: 3) { chat.tap() }
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        XCTAssertEqual(el("composer").value as? String, draft)
        open.tap()
        XCTAssertTrue(typeAnswer.waitForExistence(timeout: 5), "Terminal didn't open")
        chat.tap()   // the choice is remembered; leave Chat for the other tests
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        XCTAssertEqual(el("composer").value as? String, draft)
    }

    /// Typed text, and one box for both views; also after leaving the agent and coming back.
    func testTypedDraftIsSharedAndSurvivesLeaving() {
        app = XCUIApplication()
        app.launchEnvironment["HERDR_DEMO"] = "1"
        app.launchEnvironment["HERDR_DEBUG_OPEN"] = "t18"
        app.launch()
        allowNotifications()
        let chat = app.buttons["Chat"].firstMatch, terminal = app.buttons["Terminal"].firstMatch
        XCTAssertTrue(chat.waitForExistence(timeout: 20))
        chat.tap()
        let text = "Half a thought"
        el("composer").tap()
        el("composer").typeText(text)
        terminal.tap()
        // The bar slides down with the keyboard; a tap while it moves misses.
        let prompt = app.buttons["Send prompt"]
        XCTAssertTrue(prompt.waitForExistence(timeout: 5))
        var last = CGRect.null
        for _ in 0..<20 where prompt.frame != last { last = prompt.frame; usleep(300_000) }
        prompt.tap()
        let field = el("terminal-composer")
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertEqual(field.value as? String, text)
        chat.tap()
        XCTAssertTrue(el("composer").waitForExistence(timeout: 5))
        XCTAssertEqual(el("composer").value as? String, text)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS 'nvim'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        XCTAssertTrue(el("composer").waitForExistence(timeout: 5))
        XCTAssertEqual(el("composer").value as? String, text)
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
        answer(1)
        XCTAssertTrue(sentKeys.waitForExistence(timeout: 5), "key not sent")
        XCTAssertEqual(sentKeys.label, "keys: 1")
        XCTAssertEqual(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'keys: '")).count, 1)
        XCTAssertTrue(option(1).waitForNonExistence(timeout: 5), "card still up after the agent moved on")
    }

    private func checkChangedDialog(_ appearance: String) {
        launch(dialog: "changes", appearance: appearance)
        XCTAssertTrue(option(1).waitForExistence(timeout: 20), "no options")
        XCTAssertTrue(el("dialog-detail").label.contains("npm run test"))
        answer(1)
        XCTAssertTrue(el("dialog-note").waitForExistence(timeout: 5), "the card doesn't say it changed")
        XCTAssertTrue(el("dialog-detail").label.contains("rm -rf build dist"), "card not refreshed: \(el("dialog-detail").label)")
        shot("changed-dialog-\(appearance)")
        XCTAssertFalse(sentKeys.waitForExistence(timeout: 3), "a key was sent to a different dialog")
        // Not stuck: the new request can be answered.
        answer(1)
        XCTAssertTrue(sentKeys.waitForExistence(timeout: 5), "can't answer the new dialog")
    }
    func testChangedDialogSendsNothingDark() { checkChangedDialog("dark") }
    func testChangedDialogSendsNothingLight() { checkChangedDialog("light") }

    /// The first tap finds another dialog; the second lands on the same button and must not answer it.
    func testDoubleTapOnAChangedDialogSendsNothing() {
        launch(dialog: "changes")
        XCTAssertTrue(option(1).waitForExistence(timeout: 20), "no options")
        let ready = expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: option(1))
        wait(for: [ready], timeout: 5)
        option(1).doubleTap()
        XCTAssertTrue(el("dialog-note").waitForExistence(timeout: 5), "the card doesn't say it changed")
        XCTAssertFalse(sentKeys.waitForExistence(timeout: 3), "a key was sent")
        XCTAssertTrue(el("dialog-detail").label.contains("rm -rf build dist"))
    }

    func testLongCommandSaysThereIsMore() {
        launch(dialog: "long")
        XCTAssertTrue(option(1).waitForExistence(timeout: 20), "no options")
        XCTAssertTrue(el("detail-more").waitForExistence(timeout: 5), "nothing says the command goes on")
        XCTAssertTrue(el("detail-more").isHittable)
        shot("long-command-dark")
        for _ in 0..<6 where el("detail-more").exists { el("dialog-detail").swipeUp() }
        XCTAssertTrue(el("detail-end").waitForExistence(timeout: 3), "never reaches the end")
        shot("long-command-end-dark")
    }

    func testShortCommandHasNoCue() {
        launch()
        XCTAssertTrue(option(1).waitForExistence(timeout: 20), "no options")
        XCTAssertFalse(el("detail-more").exists || el("detail-end").exists)
    }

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
        answer(1)
        XCTAssertTrue(el("composer-reason").waitForNonExistence(timeout: 5))
        XCTAssertTrue(el("composer").isEnabled)
        XCTAssertEqual(el("composer").value as? String, draft)
    }
    func testComposerDisabledWhileBlockedDark() { checkComposer("dark") }
    func testComposerDisabledWhileBlockedLight() { checkComposer("light") }

    /// Terminal: a blocked agent gets no message box, which would refuse everything, but the keyboard.
    func testTerminalOffersTheKeyboardWhileBlocked() {
        launch(mode: "terminal")
        XCTAssertTrue(typeAnswer.waitForExistence(timeout: 20), "no Type answer button")
        XCTAssertFalse(app.buttons["Reply"].exists)
        shot("terminal-blocked-dark")
        typeAnswer.tap()
        XCTAssertTrue(app.buttons["Hide keyboard"].waitForExistence(timeout: 5), "the keyboard didn't open")
        XCTAssertFalse(app.buttons["Send"].exists, "a message box opened")
        shot("terminal-type-answer-dark")
    }
}
