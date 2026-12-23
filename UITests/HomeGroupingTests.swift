import XCTest

/// Home's sections on demo data with extra sub-agents (HERDR_DEMO_SUBAGENTS=1).
/// The rules themselves are unit-tested in HerdrKit.
final class HomeGroupingTests: XCTestCase {
    func testBusySubAgentsGetTheirOwnRows() {
        let app = XCUIApplication()
        app.launchEnvironment["HERDR_DEMO"] = "1"
        app.launchEnvironment["HERDR_DEMO_SUBAGENTS"] = "1"
        app.launchArguments += themeArgs
        app.launch()
        allowNotifications()
        XCTAssertTrue(app.staticTexts["Idle"].firstMatch.waitForExistence(timeout: 10), "no Home")
        sleep(1)
        saveShot(app, "home", in: self)

        func top(_ header: String) -> CGFloat { app.staticTexts[header].firstMatch.frame.minY }
        func row(_ name: String) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "label CONTAINS %@", name)).firstMatch
        }
        let waiting = row("Check plugins"), working = row("Read changelogs")
        XCTAssertTrue(waiting.frame.minY > top("Needs you") && waiting.frame.minY < top("Working"), "the waiting sub-agent isn't under Needs you")
        XCTAssertTrue(working.frame.minY > top("Working") && working.frame.minY < top("Idle"), "the working sub-agent isn't under Working")
        XCTAssertTrue(waiting.label.contains("Sub-agent of nvim"), "the parent isn't named: \(waiting.label)")
        // OAuth and Check plugins; not OAuth's own two sub-agents.
        let bar = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'my-box, '")).firstMatch
        XCTAssertEqual(bar.label, "my-box, 10 agents, 2 need you")

        XCTAssertTrue(row("release notes").exists, "the agent in no space isn't listed by status")

        app.swipeUp(); sleep(1)
        saveShot(app, "home-scrolled", in: self)
        let others = app.staticTexts["Other terminals"].firstMatch
        XCTAssertTrue(others.exists)
        let again = app.buttons.matching(NSPredicate(format: "label CONTAINS 'release notes'")).allElementsBoundByIndex
        XCTAssertFalse(again.contains { $0.frame.minY > others.frame.minY }, "an agent in no space is listed again under Other terminals")
    }
}
