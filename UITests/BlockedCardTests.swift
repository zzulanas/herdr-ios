import XCTest

/// The blocked agent's card and composer on demo data (HERDR_DEMO=1). Demo keys
/// show up in the chat as "keys: 1", so a test can tell whether one was sent.
/// Screenshots go to $SHOTS_DIR too (pass TEST_RUNNER_SHOTS_DIR to xcodebuild).
final class BlockedCardTests: XCTestCase {
    private var app: XCUIApplication!
    override func setUp() { continueAfterFailure = false }
    /// The app remembers Chat or Terminal; leave Chat for the other suites, also when a test fails halfway.
    /// With a launch argument for it nothing was switched, and a tap can wait minutes for a blinking cursor.
    private var remembers = false
    override func tearDown() {
        guard remembers else { return }
        let chat = app.buttons["Chat"].firstMatch
        if chat.exists { chat.tap() }
    }

    private func launch(dialog: String? = nil, draft: String? = nil, appearance: String = "dark", mode: String? = "chat",
                        open: String = "t15", env: [String: String] = [:], args: [String] = []) {
        remembers = mode == nil
        app = XCUIApplication()
        app.launchEnvironment["HERDR_DEMO"] = "1"
        app.launchEnvironment["HERDR_DEBUG_OPEN"] = open
        app.launchEnvironment.merge(env) { $1 }
        if let dialog { app.launchEnvironment["HERDR_DEBUG_DIALOG"] = dialog }
        if let draft { app.launchEnvironment["HERDR_DEBUG_DRAFT"] = draft }
        app.launchArguments += ["-appearance", appearance]
        if let mode { app.launchArguments += ["-agentViewMode", mode] }
        app.launchArguments += args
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

    private var useKeyboard: XCUIElement { app.buttons["Use keyboard"] }

    /// Chat → Terminal → Chat with text in the box: it's all still there.
    func testOpenTerminalFromTheCardKeepsTheDraft() {
        // No mode argument: it would override the choice the app saves.
        let draft = "Use the staging database instead"
        launch(dialog: "question", draft: draft, mode: nil)
        let chat = app.buttons["Chat"].firstMatch, open = app.buttons["Open Terminal"]
        XCTAssertTrue(chat.waitForExistence(timeout: 20))
        if !open.waitForExistence(timeout: 3) { tapSteady(chat) }
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        XCTAssertEqual(el("composer").value as? String, draft)
        tapSteady(open)
        XCTAssertTrue(useKeyboard.waitForExistence(timeout: 5), "Terminal didn't open")
        tapSteady(chat)   // the choice is remembered; leave Chat for the other tests
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        XCTAssertEqual(el("composer").value as? String, draft)
    }

    private func openMessageBox() { tapSteady(app.buttons["Send prompt"]) }

    /// The picker and the bottom bar slide when the view or keyboard changes; a tap while they move misses.
    private func tapSteady(_ e: XCUIElement) {
        XCTAssertTrue(e.waitForExistence(timeout: 20))
        var last = CGRect.null
        for _ in 0..<20 where e.frame != last { last = e.frame; usleep(300_000) }
        e.tap()
    }

    /// Typed text, and one box for both views; also after leaving the agent and coming back.
    func testTypedDraftIsSharedAndSurvivesLeaving() {
        launch(mode: nil, open: "t18")
        let chat = app.buttons["Chat"].firstMatch, terminal = app.buttons["Terminal"].firstMatch
        XCTAssertTrue(chat.waitForExistence(timeout: 20))
        tapSteady(chat)
        let text = "Half a thought"
        el("composer").tap()
        el("composer").typeText(text)
        tapSteady(terminal)
        openMessageBox()
        let field = el("terminal-composer")
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertEqual(field.value as? String, text)
        tapSteady(chat)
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
        XCTAssertTrue(useKeyboard.waitForExistence(timeout: 20), "no Use keyboard button")
        XCTAssertFalse(app.buttons["Reply"].exists)
        XCTAssertEqual(el("keyboard-hint").label, "Press the option's number. Typing 'no' can approve it.")
        XCTAssertLessThan(el("keyboard-hint").frame.height, 22, "more than one line")
        shot("terminal-blocked-dark")
        tapSteady(useKeyboard)
        XCTAssertTrue(app.buttons["Hide keyboard"].waitForExistence(timeout: 5), "the keyboard didn't open")
        XCTAssertFalse(el("terminal-composer").exists, "a message box opened")
        XCTAssertTrue(el("keyboard-hint").exists, "the hint goes away when it matters")
        shot("terminal-use-keyboard-dark")
    }

    private var sentCount: Int { app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'keys: '")).count }

    /// The key's call is slow: a new card for the same dialog must not send a second one.
    func testLeavingTheCardWhileItsKeyIsOutSendsOneKey() {
        launch(mode: nil, env: ["HERDR_DEBUG_KEY_DELAY": "25"])
        let chat = app.buttons["Chat"].firstMatch, terminal = app.buttons["Terminal"].firstMatch
        XCTAssertTrue(chat.waitForExistence(timeout: 20))
        tapSteady(chat)
        XCTAssertTrue(option(1).waitForExistence(timeout: 20), "no options")
        answer(1)
        tapSteady(terminal)
        XCTAssertTrue(useKeyboard.waitForExistence(timeout: 5), "Terminal didn't open")
        tapSteady(chat)
        XCTAssertTrue(option(1).waitForExistence(timeout: 5))
        sleep(3)   // past the new card's own delay
        XCTAssertFalse(option(1).isEnabled, "the new card offers a second key")
        option(1).tap()
        XCTAssertEqual(sentCount, 0, "the call ended too early for this test to mean anything")
        shot("key-still-out-dark")
        XCTAssertTrue(sentKeys.waitForExistence(timeout: 40), "the first key was lost")
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'keys: '")).element(boundBy: 1).waitForExistence(timeout: 4), "two keys sent")
        XCTAssertEqual(sentCount, 1)
    }

    /// The options are drawn by the app's own button style, so this taps where they are, whatever they say.
    private func checkDisabledOptions(_ appearance: String) {
        launch(appearance: appearance, env: ["HERDR_DEBUG_KEY_DELAY": "12"])
        XCTAssertTrue(option(1).waitForExistence(timeout: 20), "no options")
        answer(1)
        XCTAssertFalse(option(3).isEnabled, "a second answer is offered")
        shot("option-waiting-\(appearance)")
        for n in [3, 1] { option(n).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap() }
        XCTAssertFalse(option(3).isEnabled)
        XCTAssertEqual(sentCount, 0, "the call ended too early for this test to mean anything")
        XCTAssertTrue(sentKeys.waitForExistence(timeout: 30), "the answer was lost")
        sleep(14)       // a second key would take as long as the first
        XCTAssertEqual(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'keys: '")).allElementsBoundByIndex.map(\.label), ["keys: 1"])
    }
    func testDisabledOptionsTakeNoTapDark() { checkDisabledOptions("dark") }
    func testDisabledOptionsTakeNoTapLight() { checkDisabledOptions("light") }

    func testAnswerThatDoesNotShowSaysSo() {
        launch(env: ["HERDR_DEBUG_KEY_IGNORED": "1"])
        XCTAssertTrue(option(1).waitForExistence(timeout: 20), "no options")
        answer(1)
        XCTAssertTrue(el("dialog-note").waitForExistence(timeout: 12))
        XCTAssertEqual(el("dialog-note").label, "Your answer hasn't shown up yet.")
        XCTAssertTrue(option(1).isEnabled)
        XCTAssertEqual(sentCount, 1)
        shot("answer-not-shown-dark")
    }

    /// The agent asks something while Terminal's message box is open.
    func testOpenMessageBoxIsDisabledWhenTheAgentBlocks() {
        launch(mode: "terminal", open: "t18")
        openMessageBox()
        let field = el("terminal-composer"), send = app.buttons["terminal-send"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.typeText("ask-first")
        send.tap()
        let cleared = expectation(for: NSPredicate(format: "NOT value CONTAINS 'ask-first'"), evaluatedWith: field)
        wait(for: [cleared], timeout: 5)
        field.typeText("Half a thought")
        XCTAssertTrue(send.isEnabled)
        XCTAssertTrue(el("composer-reason").waitForExistence(timeout: 15), "no reason shown")
        XCTAssertFalse(send.isEnabled, "Send enabled while blocked")
        XCTAssertEqual(field.value as? String, "Half a thought")
        shot("terminal-box-blocked-dark")
    }

    /// The same address on an edited machine may be another agent, so the text goes. With a machine of
    /// its own: one that another test left, with two addresses, stayed the same place after the edit.
    func testEditingTheMachineClearsItsDrafts() {
        let machine = #"[{"id":"00000000-0000-0000-0000-00000000D3A1","label":"my-box","host":"my-box.local","port":22,"user":"dev","usePassword":false}]"#
        launch(mode: nil, open: "t18", args: ["-machines", "<" + machine.utf8.map { String(format: "%02x", $0) }.joined() + ">"])
        let chat = app.buttons["Chat"].firstMatch
        XCTAssertTrue(chat.waitForExistence(timeout: 20))
        tapSteady(chat)
        func open(_ name: String) {
            app.navigationBars.buttons.element(boundBy: 0).tap()
            let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", name)).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 5))
            row.tap()
            XCTAssertTrue(el("composer").waitForExistence(timeout: 5))
        }
        el("composer").tap()
        el("composer").typeText("Half a thought")
        open("Global time slider")
        el("composer").tap()
        el("composer").typeText("edit-machine")
        app.buttons["Send"].tap()
        XCTAssertTrue(app.staticTexts["edit-machine"].waitForExistence(timeout: 5), "not sent")
        open("nvim")
        XCTAssertNotEqual(el("composer").value as? String, "Half a thought")
    }
}
