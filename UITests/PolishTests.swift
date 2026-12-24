import XCTest

/// Touch sizes, the largest text, VoiceOver labels and what must stay in place, on demo data.
/// Contrast is checked in HerdrKit (PaletteTests).
final class PolishTests: XCTestCase {
    private var app: XCUIApplication!
    override func setUp() { continueAfterFailure = true }
    override func tearDown() { XCUIDevice.shared.orientation = .portrait }

    private func launch(open: String? = nil, _ env: [String: String] = [:], largest: Bool = false, mode: String = "chat") {
        app = XCUIApplication()
        app.launchEnvironment["HERDR_DEMO"] = "1"
        if let open { app.launchEnvironment["HERDR_DEBUG_OPEN"] = open }
        app.launchEnvironment.merge(env) { $1 }
        app.launchArguments += ["-machines", "<5b5d>", "-agentViewMode", mode] + themeArgs
        if largest { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        app.launch()
        allowNotifications()
        sleep(1)
    }

    private func button(_ part: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", part)).firstMatch
    }
    private func field(_ label: String) -> XCUIElement { app.textFields[label].firstMatch }

    private func assertTouchable(_ e: XCUIElement, _ what: String, line: UInt = #line) {
        guard e.waitForExistence(timeout: 10) else { XCTFail("no \(what)", line: line); return }
        XCTAssertGreaterThanOrEqual(e.frame.height, 43.5, "\(what) is \(e.frame.height) pt high", line: line)
    }

    // MARK: Touch

    func testRowsChipsAndButtonsAreBigEnough() {
        launch(["HERDR_DEMO_SUBAGENTS": "1"])
        for name in ["OAuth", "Draft tests", "dotfiles"] { assertTouchable(button(name), name) }
        launch(open: "webapp")
        assertTouchable(button("Flaky e2e"), "a tab")
        launch(open: "t14")
        assertTouchable(button("Worked for"), "'Worked for'")
        assertTouchable(button("Bash, Type-check"), "a step")
    }

    func testReviewsAreBigEnough() {
        launch(["HERDR_DEMO_REVIEWS": "many"])
        assertTouchable(button("Checkout totals"), "a review")
        assertTouchable(app.buttons["All reviews"], "'All reviews'")
        launch(open: "review:change", ["HERDR_DEMO_REVIEWS": "1"])
        for name in ["Approve", "Comment", "review-terminal"] { assertTouchable(app.buttons[name], name) }
        answerAfterSomeoneElse()
        for name in ["Copy your comment", "Show the whole comment", "review-terminal"] { assertTouchable(app.buttons[name].firstMatch, name) }
        // Its edge reacts too, not only the word.
        app.buttons["Copy your comment"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.08)).tap()
        XCTAssertTrue(app.buttons["Copied your comment"].waitForExistence(timeout: 5), "only the word reacts")
        launch(open: "review:change", ["HERDR_DEMO_REVIEWS": "unloaded"])
        assertTouchable(app.buttons["Connect"], "'Connect'")
    }

    /// Someone's long comment was there first, so the bar shows both: the most it ever has to.
    private func answerAfterSomeoneElse(largest: Bool = false) {
        launch(open: "review:change", ["HERDR_DEMO_REVIEWS": "1", "HERDR_DEMO_ANSWER": "elsewhere-long"], largest: largest)
        let comment = app.buttons["Comment"]
        XCTAssertTrue(comment.waitForExistence(timeout: 10)); comment.tap()
        let field = app.descendants(matching: .any).matching(identifier: "review-comment").firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5)); field.tap()
        field.typeText("Ship it" + String(repeating: ", but only after the release notes are done", count: 8))
        app.buttons["review-send"].tap()
        XCTAssertTrue(app.buttons["Copy your comment"].waitForExistence(timeout: 10), "the answer's status isn't shown")
        sleep(1)
    }

    func testSendShowsThatItsSending() {
        launch(open: "t14")
        let field = app.descendants(matching: .any).matching(identifier: "composer").firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10)); field.tap()
        field.typeText("slow-send")
        saveShot(app, "send-ready", in: self)
        app.buttons["Send"].firstMatch.tap()
        saveShot(app, "send-sending", in: self)
        XCTAssertFalse(app.buttons["Send"].firstMatch.isEnabled, "it can be sent twice")
    }

    // MARK: Largest text

    /// Taller than the screen: its text scrolls to the end, and its button stays.
    func testAnswerStatusScrollsOnItsSide() {
        answerAfterSomeoneElse(largest: true)
        saveShot(app, "xxxl-answer", in: self)
        XCUIDevice.shared.orientation = .landscapeLeft; sleep(2)
        let status = app.scrollViews["review-status"], terminal = app.buttons["review-terminal"]
        let window = app.windows.firstMatch.frame, bar = app.navigationBars.firstMatch.frame
        XCTAssertTrue(status.waitForExistence(timeout: 5))
        saveShot(app, "xxxl-land-answer", in: self)
        XCTAssertGreaterThan(status.frame.minY, bar.maxY - 1, "the status is under the bar")
        XCTAssertGreaterThan(status.frame.height, 60, "there's no room left to read it")
        XCTAssertLessThan(terminal.frame.maxY, window.maxY, "the button runs off the bottom")
        XCTAssertTrue(terminal.isHittable, "Terminal can't be tapped")
        let title = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Commented'")).firstMatch
        XCTAssertGreaterThan(title.frame.minY, status.frame.minY - 1, "it doesn't start at its top")
        // The last thing in it is the way to the rest of your own comment.
        let all = app.buttons.matching(NSPredicate(format: "label == 'Show the whole comment'"))
        XCTAssertEqual(all.count, 2)
        let last = all.element(boundBy: 1)
        for _ in 0..<8 where last.frame.maxY > status.frame.maxY + 1 { status.swipeUp(velocity: .slow) }
        XCTAssertLessThanOrEqual(last.frame.maxY, status.frame.maxY + 1, "can't scroll to the end")
        XCTAssertTrue(last.isHittable, "can't scroll to the end")
        saveShot(app, "xxxl-land-answer-end", in: self)
    }

    func testLargestText() {
        launch(largest: true)
        saveShot(app, "xxxl-home", in: self)
        app.swipeUp(); sleep(1)
        saveShot(app, "xxxl-home-scrolled", in: self)
        launch(open: "t14", largest: true)
        saveShot(app, "xxxl-chat", in: self)
        launch(open: "settings", largest: true)
        saveShot(app, "xxxl-settings", in: self)
    }

    func testQuestionCardFitsTheLargestText() {
        launch(open: "t15", largest: true)
        let card = app.descendants(matching: .any).matching(identifier: "dialog-question").firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        saveShot(app, "xxxl-question", in: self)
        XCTAssertGreaterThan(card.frame.minY, app.navigationBars.firstMatch.frame.maxY - 1, "the question is under the bar")
        let last = app.buttons["dialog-option-3"]
        for _ in 0..<8 where !last.isHittable { card.swipeUp(velocity: .slow) }
        XCTAssertTrue(last.isHittable, "can't scroll to the last option")
        saveShot(app, "xxxl-question-end", in: self)
    }

    func testQuestionCardFitsOnItsSide() {
        launch(open: "t15")
        XCUIDevice.shared.orientation = .landscapeLeft; sleep(2)
        let question = app.descendants(matching: .any).matching(identifier: "dialog-question").firstMatch
        XCTAssertTrue(question.waitForExistence(timeout: 10))
        saveShot(app, "land-question", in: self)
        XCTAssertGreaterThan(question.frame.minY, app.navigationBars.firstMatch.frame.maxY - 1, "the question is under the bar")
    }

    /// A thumb on what little shows of an option at the card's edge brings it into view, and answers nothing.
    private func checkSliver(_ n: Int, largest: Bool, onItsSide: Bool, tall: Bool = false, shot: String, line: UInt = #line) {
        launch(open: "t15", largest: largest)
        if onItsSide { XCUIDevice.shared.orientation = .landscapeLeft; sleep(2) }
        func el(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
        let more = el("card-more"), option = app.buttons["dialog-option-\(n)"], origin = app.coordinate(withNormalizedOffset: .zero)
        XCTAssertTrue(more.waitForExistence(timeout: 10), line: line)
        wait(for: [expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: option)], timeout: 10)
        saveShot(app, shot, in: self)
        XCTAssertGreaterThan(el("dialog-question").frame.minY, app.navigationBars.firstMatch.frame.maxY - 1, "the question is under the bar", line: line)
        // The part that scrolls ends where "More below" begins.
        let edge = more.frame.minY, x = app.frame.midX, start = el("dialog-question").frame.minY
        func isSliver() -> Bool { option.frame.minY < edge - 6 && option.frame.maxY > edge + 12 && edge - option.frame.minY < 60 }
        for _ in 0..<30 where !isSliver() {
            let from = origin.withOffset(CGVector(dx: x, dy: edge - 60))
            from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: -45)), withVelocity: .slow, thenHoldForDuration: 0.1)
        }
        XCTAssertTrue(isSliver(), "no sliver to tap: \(option.frame), edge \(edge)", line: line)
        saveShot(app, shot + "-sliver", in: self)
        origin.withOffset(CGVector(dx: x, dy: (option.frame.minY + edge) / 2)).tap()
        sleep(2)
        let sent = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'keys: '"))
        XCTAssertEqual(sent.count, 0, "a sliver was an answer", line: line)
        XCTAssertTrue(option.exists, "the question went", line: line)
        XCTAssertGreaterThan(option.frame.minY, start - 20, "its beginning went by", line: line)
        if tall { XCTAssertTrue(option.frame.height > edge - start + 9 && option.frame.maxY > edge + 9, "it isn't taller than the view: \(option.frame)", line: line) }
        // A tall one shows its end only after more taps, and until then none of them counts.
        for _ in 0..<6 where option.exists && option.frame.maxY > edge + 9 {
            origin.withOffset(CGVector(dx: x, dy: edge - 30)).tap()
            sleep(2)
            XCTAssertEqual(sent.count, 0, "answered before its end was in view", line: line)
        }
        XCTAssertLessThan(option.frame.maxY, edge + 5, "it didn't come into view", line: line)
        saveShot(app, shot + "-tapped", in: self)
        // Now it can be read, so it counts. Near its end: the middle of a tall one can be out of view.
        origin.withOffset(CGVector(dx: x, dy: option.frame.maxY - 20)).tap()
        XCTAssertTrue(sent.firstMatch.waitForExistence(timeout: 10), "it can't be answered at all", line: line)
        XCTAssertEqual(sent.allElementsBoundByIndex.map(\.label), ["keys: \(n)"], line: line)
    }
    func testASliverTakesNoTapOnItsSide() { checkSliver(1, largest: false, onItsSide: true, shot: "land-strip") }
    /// "Yes, and switch to auto mode", without any of its text showing.
    func testASliverTakesNoTapAtTheLargestSize() { checkSliver(3, largest: true, onItsSide: false, shot: "xxxl-strip") }
    func testASliverTakesNoTapAtTheLargestSizeOnItsSide() { checkSliver(1, largest: true, onItsSide: true, shot: "xxxl-land-strip") }
    /// Taller than the part of the card that scrolls.
    func testASliverOfATallOptionTakesNoTap() { checkSliver(2, largest: true, onItsSide: true, tall: true, shot: "xxxl-land-tall") }

    /// A new question starts at its top, and can't be answered while it's out of sight.
    private func checkNewQuestionIsSeen(_ dialog: String, tapping: Bool, largest: Bool, line: UInt = #line) {
        launch(open: "t15", ["HERDR_DEBUG_DIALOG": dialog], largest: largest)
        if !largest { XCUIDevice.shared.orientation = .landscapeLeft; sleep(1) }
        defer { XCUIDevice.shared.orientation = .portrait }
        func el(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
        let question = el("dialog-question"), detail = el("dialog-detail"), first = app.buttons["dialog-option-1"]
        let sent = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'keys: '")).firstMatch
        XCTAssertTrue(question.waitForExistence(timeout: 10), line: line)
        // Down to the options of the first one, until its question is gone from view.
        // By a set distance: a swipe over an option that only just shows is so short that it's a tap.
        let frame = app.frame, bottom = app.descendants(matching: .any).matching(identifier: "card-more").firstMatch.frame.minY
        let from = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: frame.midX, dy: bottom - 30))
        let top = question.frame.minY
        func gone() -> Bool { question.frame.maxY < top + 1 }
        for _ in 0..<6 where !gone() || !first.isHittable {
            from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: -90)), withVelocity: .slow, thenHoldForDuration: 0.1)
        }
        XCTAssertTrue(gone() && first.isHittable, "not scrolled down", line: line)
        if tapping { first.tap() }
        let changed = expectation(for: NSPredicate(format: "label CONTAINS 'rm -rf build dist'"), evaluatedWith: detail)
        wait(for: [changed], timeout: 40)
        XCTAssertTrue(question.isHittable, "the new question is out of sight", line: line)
        // Under the bar it's blurred, and still "hittable".
        XCTAssertGreaterThan(question.frame.minY, app.navigationBars.firstMatch.frame.maxY - 1, "the new question is under the bar", line: line)
        XCTAssertFalse(gone() && first.isHittable && first.isEnabled, "it can be answered unseen", line: line)
        saveShot(app, "new-question-\(largest ? "xxxl" : "land")-\(dialog)", in: self)
        XCTAssertFalse(sent.exists, "a key was sent", line: line)
    }
    func testNewQuestionIsSeenFirstAtTheLargestSize() { checkNewQuestionIsSeen("replaced", tapping: false, largest: true) }
    func testNewQuestionIsSeenFirstOnItsSide() { checkNewQuestionIsSeen("replaced", tapping: false, largest: false) }
    func testQuestionChangedUnderATapIsSeenFirstAtTheLargestSize() { checkNewQuestionIsSeen("changes", tapping: true, largest: true) }
    func testQuestionChangedUnderATapIsSeenFirstOnItsSide() { checkNewQuestionIsSeen("changes", tapping: true, largest: false) }

    // MARK: VoiceOver

    func testConnectFormFieldsHaveNames() {
        launch(open: "settings")
        button("Add machine").tap()
        for name in ["Name", "Host", "Other address", "Port", "User"] { XCTAssertTrue(field(name).waitForExistence(timeout: 5), "no field called \(name)") }
        XCTAssertTrue(app.buttons["Share key"].exists)
        saveShot(app, "form", in: self)
        for _ in 0..<4 where !app.buttons["Save and connect"].isHittable { app.swipeUp() }
        saveShot(app, "form-end", in: self)
    }

    func testTheTerminalHasAName() {
        launch(open: "t14", mode: "terminal")
        XCTAssertTrue(app.descendants(matching: .any)["Terminal"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Terminal actions"].exists)
    }

    // MARK: Space

    func testPageDotsFollowThePane() {
        launch(open: "webapp")
        let dots = app.descendants(matching: .any).matching(identifier: "page-dots").firstMatch
        XCTAssertTrue(dots.waitForExistence(timeout: 10))
        XCTAssertEqual(dots.value as? String, "1 of 2")
        saveShot(app, "space", in: self)
        app.swipeLeft(); sleep(1)
        XCTAssertEqual(dots.value as? String, "2 of 2")
    }

    // MARK: Terminal

    func testScrolledKeysStayClearOfHideKeyboard() {
        launch(open: "t20")
        let show = app.buttons["Show keyboard"]
        XCTAssertTrue(show.waitForExistence(timeout: 10)); show.tap()
        let hide = app.buttons["Hide keyboard"]
        XCTAssertTrue(hide.waitForExistence(timeout: 10)); sleep(1)
        saveShot(app, "keys", in: self)
        app.buttons["Up"].swipeLeft(); sleep(1)
        saveShot(app, "keys-scrolled", in: self)
        hide.tap()
        XCTAssertTrue(show.waitForExistence(timeout: 5), "a key took the tap")
    }

    func testTerminalOnItsSide() {
        launch(open: "t20")
        XCUIDevice.shared.orientation = .landscapeLeft; sleep(2)
        XCTAssertGreaterThan(app.descendants(matching: .any)["Terminal"].frame.minX, 20, "the text runs under the cutout")
        saveShot(app, "land-terminal", in: self)
    }

    // MARK: Home

    func testTheBannerLeavesTheListWhereItWas() {
        launch()
        let row = button("OAuth")
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        let before = row.frame.minY
        app.buttons["Settings"].firstMatch.tap()
        let off = app.buttons["Disconnect"]
        for _ in 0..<4 where !off.isHittable { app.swipeUp() }
        off.tap()
        app.navigationBars.buttons["Done"].tap()
        XCTAssertTrue(app.staticTexts["Disconnected"].waitForExistence(timeout: 5)); sleep(1)
        saveShot(app, "home-disconnected", in: self)
        XCTAssertEqual(row.frame.minY, before, accuracy: 1)
    }

    func testTheBannerLeavesTheReviewsWhereTheyWere() {
        launch(open: "reviews", ["HERDR_DEMO_REVIEWS": "offline"])      // loses the connection by itself after 12 s
        // On iPad the sidebar has the same rows, and its own banner: take the list's, on the right.
        XCTAssertTrue(button("Checkout totals").waitForExistence(timeout: 10))
        func top() -> CGFloat? {
            app.buttons.matching(NSPredicate(format: "label CONTAINS 'Checkout totals'")).allElementsBoundByIndex
                .map(\.frame).max { $0.minX < $1.minX }?.minY
        }
        let before = top()
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Lost the connection'")).firstMatch.exists, "too late to compare")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Lost the connection'")).firstMatch.waitForExistence(timeout: 20))
        sleep(1)
        saveShot(app, "reviews-disconnected", in: self)
        XCTAssertEqual(top() ?? 0, before ?? -1, accuracy: 1)
    }

    func testSpacesWithOneNameAreToldApart() {
        launch(["HERDR_DEMO_TWINS": "1"])
        for _ in 0..<4 where !button("Search · ").isHittable { app.swipeUp() }
        XCTAssertTrue(button("Checkout · ").exists && button("Search · ").exists)
        XCTAssertTrue(button("~/archive/webapp").exists)
        saveShot(app, "twins", in: self)
    }

    // MARK: Chat

    func testAnotherAgentsMessageSaysWhoSentIt() {
        launch(open: "t14", ["HERDR_DEMO_AGENT_MESSAGE": "1"])
        XCTAssertTrue(app.staticTexts["From t30 docs"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '<hc' OR label CONTAINS 'pasted_content'")).firstMatch.exists)
        XCTAssertTrue(app.staticTexts["Whatever the URL says."].exists, "the person's own words are gone")
        saveShot(app, "agent-message", in: self)
    }
}
