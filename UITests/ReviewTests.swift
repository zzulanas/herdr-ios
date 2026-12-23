import XCTest

/// Review cards on demo data (HERDR_DEMO_REVIEWS, see DemoReviews): the three mock cards.
/// Loading, checking and caching are unit-tested in HerdrKit.
final class ReviewTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    private func launch(_ reviews: String, open: String? = nil, args: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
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

        app.buttons["Open agent"].tap()
        XCTAssertTrue(app.buttons["Open agent"].waitForNonExistence(timeout: 5), "the agent didn't open")
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.buttons["Open agent"].waitForExistence(timeout: 5), "Back doesn't return to the card")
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
        XCTAssertFalse(app.buttons["Open agent"].exists)
        saveShot(app, "review-question", in: self)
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

    // MARK: Large text

    func testLargeText() {
        let large = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL"]
        var app = launch("many", args: large)
        XCTAssertTrue(app.staticTexts["Needs you"].firstMatch.waitForExistence(timeout: 10))
        app.swipeUp(); sleep(1)
        saveShot(app, "large-reviews-home", in: self)
        app.terminate()
        app = launch("1", open: "review:change", args: large)
        XCTAssertTrue(text(app, "OK to mark the PR ready?").waitForExistence(timeout: 10))
        saveShot(app, "large-review-change", in: self)
        app.swipeUp(); app.swipeUp(); sleep(1)
        saveShot(app, "large-review-change-end", in: self)
    }
}
