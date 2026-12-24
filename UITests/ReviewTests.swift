import XCTest

/// Review cards on demo data (HERDR_DEMO_REVIEWS, see DemoReviews): the three mock cards.
/// Loading, checking and caching are unit-tested in HerdrKit.
final class ReviewTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    private func launch(_ reviews: String, open: String? = nil, args: [String] = [], env: [String: String] = [:]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment.merge(env) { $1 }
        app.launchEnvironment["HERDR_DEMO"] = "1"
        app.launchEnvironment["HERDR_DEMO_REVIEWS"] = reviews
        if let open { app.launchEnvironment["HERDR_DEBUG_OPEN"] = open }
        app.launchArguments += ["-machines", "<5b5d>"] + themeArgs + args
        app.launch()
        allowNotifications()
        return app
    }

    private func text(_ app: XCUIApplication, _ s: String) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", s)).firstMatch
    }
    private func button(_ app: XCUIApplication, _ s: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", s)).firstMatch
    }
    private func compare(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: "compare").firstMatch
    }
    private func value(_ e: XCUIElement) -> String { e.value as? String ?? "" }

    // MARK: Home

    func testHomeListsReviewsUnderNeedsYou() {
        let app = launch("many")
        let row = button(app, "Checkout totals")
        XCTAssertTrue(row.waitForExistence(timeout: 10), "no review on Home")
        sleep(1)
        saveShot(app, "reviews-home", in: self)
        func top(_ s: String) -> CGFloat { app.staticTexts[s].firstMatch.frame.minY }
        XCTAssertLessThan(top("Needs you"), top("To review"), "reviews are above the agents that need you")
        XCTAssertLessThan(top("To review"), top("Working"))
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Question ·' OR label CONTAINS 'Report ·' OR label CONTAINS 'Change ·'")).count, 3)
        app.buttons["All reviews"].tap()
        XCTAssertTrue(app.staticTexts["Answered"].waitForExistence(timeout: 5), "no list of all reviews")
        sleep(1)
        saveShot(app, "reviews-all", in: self)
    }

    func testHomeWithoutReviews() {
        let app = launch("empty")
        XCTAssertTrue(app.staticTexts["Needs you"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["To review"].exists)
        app.swipeUp(); app.swipeUp()
        XCTAssertFalse(app.buttons["All reviews"].exists)
    }

    func testAnsweredReviewsStayReachable() {
        let app = launch("answered")
        XCTAssertTrue(app.staticTexts["Needs you"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["To review"].exists)
        let all = app.buttons["All reviews"]
        for _ in 0..<4 where !(all.exists && all.isHittable) { app.swipeUp() }
        XCTAssertTrue(all.waitForExistence(timeout: 5), "no way to the answered reviews")
        saveShot(app, "reviews-home-answered", in: self)
        all.tap()
        XCTAssertTrue(app.staticTexts["Answered"].waitForExistence(timeout: 5))
        XCTAssertTrue(button(app, "Checkout totals").exists)
    }

    // MARK: A card

    func testChangeCard() {
        let app = launch("1")
        XCTAssertTrue(button(app, "Checkout totals").waitForExistence(timeout: 10))
        button(app, "Checkout totals").tap()
        let slider = compare(app)
        XCTAssertTrue(slider.waitForExistence(timeout: 10), "no slider")
        sleep(1)
        saveShot(app, "review-change", in: self)
        XCTAssertTrue(text(app, "OK to mark the PR ready?").exists)
        XCTAssertTrue(app.buttons["Approve"].exists && app.buttons["Comment"].exists, "no way to answer")
        XCTAssertEqual(value(slider), "50 percent after")
        // Tap to swap, away from the line.
        slider.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.3)).tap()
        XCTAssertEqual(value(slider), "Showing before")
        slider.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.3)).tap()
        XCTAssertEqual(value(slider), "Showing after")
        // Drag the line back to the right: the card must stay open.
        slider.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.5))
            .press(forDuration: 0.05, thenDragTo: slider.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.5)))
        XCTAssertTrue(["24", "25", "26", "27"].contains(String(value(slider).prefix(2))), value(slider))
        saveShot(app, "review-slider", in: self)

        app.buttons["Before and after, full screen"].tap()
        let zoomed = app.images.matching(identifier: "zoomed-picture").firstMatch
        XCTAssertTrue(zoomed.waitForExistence(timeout: 5), "no full screen")
        let width = zoomed.frame.width
        zoomed.doubleTap(); sleep(1)
        XCTAssertGreaterThan(zoomed.frame.width, width * 1.5, "a double tap doesn't zoom")
        saveShot(app, "review-fullscreen", in: self)
        app.buttons["Close"].tap()

        // Scrolling from the picture still works.
        slider.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.7)).press(forDuration: 0.05, thenDragTo: slider.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: -0.6)))
        let link = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Draft PR, opens example.com'")).firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 5) && link.isHittable, "the link isn't in view")
        saveShot(app, "review-change-end", in: self)

        app.buttons["review-terminal"].tap()
        XCTAssertTrue(app.buttons["review-terminal"].waitForNonExistence(timeout: 5), "the agent didn't open")
        app.navigationBars.buttons["BackButton"].firstMatch.tap()        // on iPad the sidebar has a bar with buttons too
        XCTAssertTrue(app.buttons["review-terminal"].waitForExistence(timeout: 5), "Back doesn't return to the card")
    }

    func testReportCard() {
        let app = launch("1", open: "review:report")
        XCTAssertTrue(app.buttons["Compile 11 min, UI tests 7 min, unit tests 2 min, upload 1 min"].waitForExistence(timeout: 10), "no picture with its description")
        sleep(1)
        saveShot(app, "review-report", in: self)
    }

    func testQuestionWhoseAgentIsGone() {
        let app = launch("1", open: "review:question")
        XCTAssertTrue(text(app, "Its terminal isn't there any more").waitForExistence(timeout: 10))
        XCTAssertTrue(button(app, "A: one picture per row").waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["review-terminal"].exists)
        saveShot(app, "review-question", in: self)
    }

    // MARK: Taps on pushes, with a picture over the whole screen

    private func openPictureThenTap(_ push: String, env: [String: String] = [:]) -> XCUIApplication {
        let app = launch("1", open: "review:change", env: env.merging(["HERDR_DEBUG_ON_RETURN": push]) { $1 })
        let full = app.buttons["Before and after, full screen"]
        XCTAssertTrue(full.waitForExistence(timeout: 15), "no picture")
        full.tap()
        XCTAssertTrue(app.buttons["Close"].waitForExistence(timeout: 5), "no full screen")
        XCUIDevice.shared.press(.home)
        sleep(1)
        app.activate()
        return app
    }
    private func isOpen(_ app: XCUIApplication, _ address: String) -> Bool {
        app.navigationBars.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "· " + address))
            .firstMatch.waitForExistence(timeout: 10)
    }
    private func expectNoPicture(_ app: XCUIApplication, _ why: String) {
        XCTAssertTrue(app.buttons["Close"].waitForNonExistence(timeout: 5), why)
        XCTAssertFalse(app.images.matching(identifier: "zoomed-picture").firstMatch.exists, why)
    }

    func testATappedPushClosesTheFullScreenPicture() {
        let app = openPictureThenTap("t14")
        expectNoPicture(app, "the picture covers the agent")
        XCTAssertTrue(isOpen(app, "t14"), "the agent didn't open")
        saveShot(app, "review-push-same-machine", in: self)
    }

    func testChangingMachinesClosesTheFullScreenPicture() {
        let app = openPictureThenTap(#"{"t":"t15","core":"0ddba11facade123","name":"other-box"}"#, env: ["HERDR_DEMO_MACHINES": "1"])
        XCTAssertTrue(app.staticTexts["Connecting to other-box"].waitForExistence(timeout: 5), "it doesn't change machines")
        expectNoPicture(app, "my-box's picture covers other-box")
        XCTAssertTrue(isOpen(app, "t15"), "the agent didn't open")
        XCTAssertTrue(text(app, "Nightly backup check").exists, "it's my-box's t15, not other-box's")
        expectNoPicture(app, "my-box's picture came back")
        saveShot(app, "review-push-other-machine", in: self)
    }

    // MARK: All reviews

    func testALongListOnlyMakesTheRowsInView() {
        let app = launch("long", open: "reviews")
        XCTAssertTrue(button(app, "Report-0,").waitForExistence(timeout: 10), "no list")
        XCTAssertFalse(button(app, "Report-59,").exists, "every row is made, and loads its card, at once")
        saveShot(app, "reviews-long", in: self)
    }

    func testBackFromACardReturnsToAllReviews() {
        let app = launch("many", open: "reviews")
        XCTAssertTrue(app.staticTexts["Answered"].waitForExistence(timeout: 10))
        // On iPad the sidebar has the same rows: take the list's, on the right.
        let rows = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Checkout totals'")).allElementsBoundByIndex
        rows.max { $0.frame.minX < $1.frame.minX }?.tap()
        XCTAssertTrue(compare(app).waitForExistence(timeout: 10), "the card didn't open")
        app.navigationBars.buttons["Reviews"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Answered"].waitForExistence(timeout: 5), "no way back to all reviews")
    }

    func testAnAgentThatHasExited() {
        let app = launch("ended", open: "review:change")
        XCTAssertTrue(app.buttons["review-terminal"].waitForExistence(timeout: 10))
        XCTAssertTrue(text(app, "The agent isn't running any more").exists)
        saveShot(app, "review-agent-ended", in: self)
    }

    /// Each change of style nests one text in another: without a limit, that could overflow the stack.
    func testATextFullOfStyles() {
        let app = launch("styles", open: "review:change")
        XCTAssertTrue(text(app, "Styled: a a a").waitForExistence(timeout: 20), "no text")
        app.swipeUp()
        XCTAssertEqual(app.state, .runningForeground)
        saveShot(app, "review-styles", in: self)
    }

    // MARK: States

    private func expect(_ s: String, reviews: String, open: String = "review:change", shot: String) {
        let app = launch(reviews, open: open)
        XCTAssertTrue(text(app, s).waitForExistence(timeout: 15), "\(reviews): not shown: \(s)")
        saveShot(app, shot, in: self)
    }

    func testLoading() { expect("Loading the review", reviews: "slow", shot: "review-loading") }
    func testDeleted() { expect("This review was deleted", reviews: "deleted", shot: "review-deleted") }
    func testUnreadable() { expect("This version can't show this review", reviews: "unreadable", shot: "review-unreadable") }
    func testNotLoadedOffline() { expect("Not on this phone yet", reviews: "unloaded", shot: "review-not-loaded") }
    func testNoReviews() { expect("No reviews", reviews: "empty", open: "reviews", shot: "reviews-empty") }
    func testIndexForANewerApp() { expect("This version can't read these reviews", reviews: "newer", open: "reviews", shot: "reviews-newer") }

    func testMissingPictures() {
        expect("This picture isn't on my-box any more", reviews: "missing", shot: "review-missing")
        XCTAssertFalse(compare(XCUIApplication()).exists)
    }

    func testCutPicturesAreNotShown() {
        expect("incomplete or damaged", reviews: "cut", shot: "review-cut")
        XCTAssertFalse(compare(XCUIApplication()).exists, "half a picture is shown as if it were whole")
    }

    func testACardOpenedBeforeOpensOffline() {
        let app = launch("offline", open: "review:change")
        XCTAssertTrue(compare(app).waitForExistence(timeout: 10))
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(text(app, "Lost the connection").waitForExistence(timeout: 20))
        button(app, "Checkout totals").tap()
        XCTAssertTrue(compare(app).waitForExistence(timeout: 5), "a saved card doesn't open offline")
        saveShot(app, "review-offline", in: self)
    }

    // MARK: Answering

    /// What reached the machine: each answer saved and message typed, in order.
    private var log: URL { FileManager.default.temporaryDirectory.appendingPathComponent("answers.jsonl") }
    private func reached(_ what: String) -> [String] {
        let lines = ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n")
        return lines.compactMap { (try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: String])?[what] }
    }
    private func launchToAnswer(_ answer: String, reviews: String = "1", open: String = "review:change") -> XCUIApplication {
        try? FileManager.default.removeItem(at: log)
        let app = launch(reviews, open: open, env: ["HERDR_DEMO_ANSWER": answer, "HERDR_DEMO_ANSWER_LOG": log.path])
        XCTAssertTrue(app.buttons["Approve"].waitForExistence(timeout: 10), "no Approve")
        return app
    }
    private func write(_ comment: String, _ app: XCUIApplication) {
        app.buttons["Comment"].tap()
        let field = app.descendants(matching: .any).matching(identifier: "review-comment").firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5), "no comment field")
        field.tap()
        field.typeText(comment)
    }

    func testApprove() {
        let app = launchToAnswer("")
        saveShot(app, "answer-buttons", in: self)
        // A tap on the bar reached a picture that had scrolled under it, and was lost.
        XCTAssertLessThanOrEqual(app.scrollViews.firstMatch.frame.maxY, app.buttons["Approve"].frame.minY, "the card runs under the bar")
        let shown = value(compare(app))
        XCTAssertFalse(shown.isEmpty, "no picture under test")
        app.buttons["Approve"].tap()
        XCTAssertTrue(text(app, "The agent has been told").waitForExistence(timeout: 10))
        XCTAssertEqual(value(compare(app)), shown, "the tap also swapped the picture")
        XCTAssertFalse(app.buttons["Approve"].exists)
        saveShot(app, "answer-approved", in: self)
        XCTAssertEqual(reached("saved").count, 1)
        XCTAssertTrue(reached("saved").first?.contains("\"approve\"") == true)
        XCTAssertEqual(reached("typed").count, 1)
        XCTAssertTrue(reached("typed").first?.hasPrefix("Review: answered with approve. Card ") == true, "\(reached("typed"))")
        app.navigationBars.buttons["BackButton"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["To review"].waitForExistence(timeout: 5))
        XCTAssertFalse(button(app, "Checkout totals").exists, "an answered card still waits on Home")
    }

    func testADoubleTapAnswersOnce() {
        let app = launchToAnswer("slow")
        app.buttons["Approve"].doubleTap()
        XCTAssertTrue(button(app, "Saving").waitForExistence(timeout: 2), "the tap shows nothing")
        saveShot(app, "answer-saving", in: self)
        XCTAssertTrue(text(app, "The agent has been told").waitForExistence(timeout: 15))
        sleep(1)
        XCTAssertEqual(reached("save").count, 1, "the second tap was sent too")
        XCTAssertEqual(reached("saved").count, 1)
        XCTAssertEqual(reached("typed").count, 1)
    }

    func testComment() {
        let app = launchToAnswer("")
        write("Wait for Monday, \"please\".", app)
        saveShot(app, "answer-comment", in: self)
        app.buttons["review-send"].tap()
        XCTAssertTrue(text(app, "The agent has been told").waitForExistence(timeout: 10))
        XCTAssertTrue(text(app, "to read your comment").exists)
        saveShot(app, "answer-commented", in: self)
        XCTAssertEqual(reached("typed").count, 1)
        XCTAssertTrue(reached("typed").first?.hasPrefix("Review: answered with comment. Card ") == true, "\(reached("typed"))")
        XCTAssertFalse(reached("typed").first?.contains("Monday") == true, "the comment was typed into the terminal")
        XCTAssertTrue(reached("saved").first?.contains("Wait for Monday, ") == true)
    }

    func testAnsweredElsewhereFirst() {
        let app = launchToAnswer("elsewhere")
        write("Ship it", app)
        app.buttons["review-send"].tap()
        XCTAssertTrue(text(app, "so your comment wasn't saved or sent").waitForExistence(timeout: 10))
        // Theirs under its label, then yours under its own: "Ship it" must not look like the answer that counts.
        let inOrder = ["Commented", "The saved comment:", "Looks good, but wait for Monday.", "Your comment, not saved:", "Ship it"].map { text(app, $0) }
        for e in inOrder { XCTAssertTrue(e.exists, "\(e) isn't shown") }
        let tops = inOrder.map(\.frame.minY)
        XCTAssertEqual(tops, tops.sorted(), "a text is under the wrong label")
        saveShot(app, "answer-elsewhere", in: self)
        XCTAssertFalse(app.buttons["Show the whole comment"].exists, "nothing is cut")
        app.buttons["Copy your comment"].tap()
        XCTAssertTrue(app.buttons["Copied your comment"].waitForExistence(timeout: 5))
        XCTAssertEqual(reached("saved"), [])
        XCTAssertEqual(reached("typed"), [])
    }

    func testApprovedButTheyCommentedFirst() {
        let app = launchToAnswer("elsewhere")
        app.buttons["Approve"].tap()
        XCTAssertTrue(text(app, "so your approval wasn't saved or sent").waitForExistence(timeout: 10))
        XCTAssertTrue(text(app, "Looks good, but wait for Monday.").exists, "their comment isn't shown")
        XCTAssertTrue(text(app, "Commented").exists)
        XCTAssertFalse(text(app, "Your comment").exists)
        saveShot(app, "answer-elsewhere-commented", in: self)
        XCTAssertEqual(reached("typed"), [])
    }

    /// It begins with "Looks good" and ends with "don't ship it".
    func testALongCommentOpensWhole() {
        let app = launchToAnswer("elsewhere-long")
        app.buttons["Approve"].tap()
        let all = app.buttons["Show the whole comment"]
        XCTAssertTrue(all.waitForExistence(timeout: 10), "it's cut, and there is no way to the rest")
        saveShot(app, "answer-elsewhere-long", in: self)
        let cut = text(app, "Looks good, and thank you").frame.height
        XCTAssertGreaterThan(cut, 145, "it was squeezed to fewer than eight lines")
        all.tap()
        let whole = app.staticTexts["whole-comment"]
        XCTAssertTrue(whole.waitForExistence(timeout: 5), "it didn't open")
        sleep(1)
        XCTAssertTrue(whole.label.hasSuffix("But don't ship it before Monday."))
        XCTAssertGreaterThan(whole.frame.height, cut + 40, "it's cut here too")
        XCTAssertLessThan(whole.frame.maxY, app.windows.firstMatch.frame.maxY, "its end isn't in view")
        saveShot(app, "answer-whole-comment", in: self)
        app.buttons["Done"].tap()
        XCTAssertTrue(whole.waitForNonExistence(timeout: 5))
        XCTAssertTrue(text(app, "Another answer was there first").exists)
    }

    private static let longComment = "Ship it" + String(repeating: ", but only after the release notes are done", count: 8)

    /// A label holds the whole text however little of it is drawn, so this looks at heights.
    func testTwoLongCommentsKeepTheirLines() {
        let app = launchToAnswer("elsewhere-long")
        write(Self.longComment, app)
        app.buttons["review-send"].tap()
        XCTAssertTrue(text(app, "Your comment, not saved:").waitForExistence(timeout: 10))
        sleep(1)
        saveShot(app, "answer-two-long-comments", in: self)
        for s in ["Looks good, and thank you", "Ship it, but only"] {
            XCTAssertGreaterThan(text(app, s).frame.height, 90, "\(s) was squeezed to fewer than five lines")
        }
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label == 'Show the whole comment'")).count, 2)
    }

    func testTheyApprovedButYouCommented() {
        let app = launchToAnswer("elsewhere-approved")
        write("Ship it on Monday", app)
        app.buttons["review-send"].tap()
        XCTAssertTrue(text(app, "so your comment wasn't saved or sent").waitForExistence(timeout: 10))
        XCTAssertTrue(text(app, "Approved").exists)
        XCTAssertTrue(text(app, "Your comment, not saved:").exists && text(app, "Ship it on Monday").exists, "your comment is lost")
        XCTAssertFalse(text(app, "The saved comment:").exists, "they wrote none")
        saveShot(app, "answer-elsewhere-approved", in: self)
        XCTAssertEqual(reached("saved"), [])
        XCTAssertEqual(reached("typed"), [])
    }

    func testBothApproved() {
        let app = launchToAnswer("elsewhere-approved")
        app.buttons["Approve"].tap()
        XCTAssertTrue(text(app, "so your approval wasn't saved or sent").waitForExistence(timeout: 10))
        XCTAssertTrue(text(app, "Approved").exists)
        XCTAssertFalse(text(app, "comment:").exists || text(app, "not saved:").exists, "there is no comment to show")
        saveShot(app, "answer-both-approved", in: self)
        XCTAssertEqual(reached("saved"), [])
        XCTAssertEqual(reached("typed"), [])
    }

    func testTheAgentIsGone() {
        let app = launchToAnswer("", open: "review:question")
        XCTAssertTrue(text(app, "so your answer is only saved").exists)
        app.buttons["Approve"].tap()
        XCTAssertTrue(text(app, "the agent hasn't been told yet").waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Tell the agent"].exists)
        saveShot(app, "answer-agent-gone", in: self)
        XCTAssertEqual(reached("saved").count, 1)
        XCTAssertEqual(reached("typed"), [])
    }

    func testAnotherAgentInTheSameTerminal() {
        let app = launchToAnswer("later")
        app.buttons["Approve"].tap()
        XCTAssertTrue(text(app, "it may be another agent").waitForExistence(timeout: 10))
        saveShot(app, "answer-another-agent", in: self)
        XCTAssertEqual(reached("typed"), [])
    }

    func testAnAgentWithoutAStatusIsNotTold() {
        let app = launchToAnswer("no-status")
        app.buttons["Approve"].tap()
        XCTAssertTrue(text(app, "a message could answer one").waitForExistence(timeout: 10))
        saveShot(app, "answer-no-status", in: self)
        XCTAssertEqual(reached("saved").count, 1)
        XCTAssertEqual(reached("typed"), [])
    }

    func testTheAgentIsOnADialog() {
        let app = launchToAnswer("dialog")
        app.buttons["Approve"].tap()
        XCTAssertTrue(text(app, "waiting on a choice").waitForExistence(timeout: 10))
        saveShot(app, "answer-dialog", in: self)
        sleep(3)
        XCTAssertEqual(reached("typed").count, 1, "sent again by itself")
        app.buttons["Tell the agent"].tap()
        XCTAssertTrue(text(app, "The agent has been told").waitForExistence(timeout: 10))
        XCTAssertEqual(reached("typed").count, 2)
        XCTAssertEqual(reached("saved").count, 1)
    }

    func testNoReplyToTheMessage() {
        let app = launchToAnswer("no-reply")
        app.buttons["Approve"].tap()
        XCTAssertTrue(text(app, "may or may not have been told").waitForExistence(timeout: 10))
        saveShot(app, "answer-no-reply", in: self)
        XCTAssertFalse(app.buttons["Tell the agent"].exists || app.buttons["Try again"].exists)
        sleep(3)
        XCTAssertEqual(reached("typed").count, 1)
    }

    func testNoReplyToTheSave() {
        let app = launchToAnswer("save-no-reply")
        app.buttons["Approve"].tap()
        XCTAssertTrue(text(app, "This may not be saved").waitForExistence(timeout: 10))
        saveShot(app, "answer-save-no-reply", in: self)
        XCTAssertEqual(reached("typed"), [])
        app.buttons["Try again"].tap()
        XCTAssertTrue(text(app, "The agent has been told").waitForExistence(timeout: 10))
        XCTAssertEqual(reached("saved").count, 1)
        XCTAssertEqual(reached("typed").count, 1)
    }

    func testOfflineKeepsTheComment() {
        let app = launchToAnswer("", reviews: "offline")
        write("Wait", app)
        XCTAssertTrue(text(app, "Your comment is kept").waitForExistence(timeout: 20))
        XCTAssertFalse(app.buttons["review-send"].isEnabled)
        saveShot(app, "answer-offline", in: self)
        app.buttons["Close comment"].tap()
        XCTAssertTrue(app.buttons["Approve"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Approve"].isEnabled)
        app.buttons["Comment"].tap()
        let field = app.descendants(matching: .any).matching(identifier: "review-comment").firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertEqual(value(field), "Wait")
        XCTAssertEqual(reached("saved"), [])
    }

    // MARK: Large text

    func testLargeText() {
        let large = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        var app = launch("many", args: large)
        XCTAssertTrue(app.staticTexts["Needs you"].firstMatch.waitForExistence(timeout: 10))
        app.swipeUp(); sleep(1)
        saveShot(app, "large-reviews-home", in: self)
        app.terminate()
        app = launch("1", open: "review:change", args: large)
        XCTAssertTrue(text(app, "OK to mark the PR ready?").waitForExistence(timeout: 10))
        saveShot(app, "large-review-change", in: self)
        app.buttons["Approve"].tap()
        XCTAssertTrue(text(app, "The agent has been told").waitForExistence(timeout: 10))
        saveShot(app, "large-answer-approved", in: self)
        app.swipeUp(); app.swipeUp(); sleep(1)
        saveShot(app, "large-review-change-end", in: self)
        app.terminate()
        app = launch("many", open: "reviews", args: large)
        XCTAssertTrue(app.staticTexts["To review"].waitForExistence(timeout: 10))
        sleep(1)
        saveShot(app, "large-reviews-all", in: self)
        app.terminate()
        app = launch("missing", open: "review:change", args: large)
        XCTAssertTrue(text(app, "This picture isn't on my-box any more").waitForExistence(timeout: 10))
        app.swipeUp(); sleep(1)
        saveShot(app, "large-review-missing", in: self)
    }

    /// What became of an answer is read on the phone only, so it has to fit at any text size.
    private func expectLarge(_ answer: String, _ expected: String, _ shot: String, open: String = "review:change", comment: String? = nil,
                             also: [String] = [], lines: Int = 1, button: String? = nil, line: UInt = #line) {
        try? FileManager.default.removeItem(at: log)
        let app = launch("1", open: open, args: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"],
                         env: ["HERDR_DEMO_ANSWER": answer, "HERDR_DEMO_ANSWER_LOG": log.path])
        XCTAssertTrue(app.buttons["Approve"].waitForExistence(timeout: 10), "no Approve", line: line)
        if let comment { write(comment, app); app.buttons["review-send"].tap() } else { app.buttons["Approve"].tap() }
        XCTAssertTrue(text(app, expected).waitForExistence(timeout: 10), "\(expected) isn't shown", line: line)
        sleep(1)
        saveShot(app, "large-answer-\(shot)", in: self)
        let status = app.scrollViews["review-status"].frame, bar = app.navigationBars.firstMatch.frame
        for s in [expected] + also {
            let part = text(app, s).frame
            XCTAssertGreaterThan(part.minY, bar.maxY, "\(s) runs off the top", line: line)
            XCTAssertLessThan(part.maxY, status.maxY + 1, "\(s) runs off the bottom", line: line)
            if also.contains(s) { XCTAssertGreaterThan(part.height, CGFloat(lines) * 30, "\(s) was squeezed", line: line) }
        }
        if let button { XCTAssertTrue(app.buttons[button].isHittable, "\(button) can't be tapped", line: line) }
        app.terminate()
    }

    func testLargeTextWhenTheAgentWasNotTold() {
        expectLarge("", "the agent hasn't been told yet", "agent-gone", open: "review:question")
        expectLarge("later", "it may be another agent", "another-agent", button: "Tell the agent")
        expectLarge("no-status", "a message could answer one", "no-status")
        expectLarge("dialog", "waiting on a choice", "dialog", button: "Tell the agent")
    }

    func testLargeTextWhenAnAnswerIsUnsure() {
        expectLarge("elsewhere", "Another answer was there first", "elsewhere", comment: "Ship it, but only after the release notes are done.",
                    also: ["Looks good, but wait for Monday.", "Your comment, not saved:", "Ship it, but only"], button: "review-terminal")
        expectLarge("elsewhere-long", "Another answer was there first", "elsewhere-long", also: ["Looks good, and thank you"], lines: 3, button: "Show the whole comment")
        expectLarge("elsewhere-long", "Another answer was there first", "two-long-comments", comment: Self.longComment,
                    also: ["Looks good, and thank you", "Ship it, but only"], lines: 2, button: "review-terminal")
        expectLarge("no-reply", "may or may not have been told", "no-reply")
        expectLarge("save-no-reply", "This may not be saved", "save-no-reply", button: "Try again")
        expectLarge("", "to read your comment", "commented", comment: "Wait for Monday")
    }
}
