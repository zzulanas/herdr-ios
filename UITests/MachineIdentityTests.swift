import XCTest

/// Taps on pushes from several machines, on demo data (HERDR_DEMO_MACHINES=1): my-box is
/// connected and lists other-box's t4 as other/t4; other-box is saved too. Both have a t15:
/// "OAuth" on my-box, "Nightly backup check" on other-box.
final class MachineIdentityTests: XCTestCase {
    private static let my = "c0ffee42deadbeef", other = "0ddba11facade123"
    private var app: XCUIApplication!

    override func setUp() { continueAfterFailure = false }

    private func payload(_ t: String, core: String? = nil, name: String? = nil, card: String? = nil) -> String {
        var o = ["t": t]
        o["core"] = core; o["name"] = name; o["card"] = card
        return String(decoding: try! JSONSerialization.data(withJSONObject: o), as: UTF8.self)
    }

    /// `tap`: a push tapped on returning to the app; `coldTap`: one that launched it.
    private func launch(tap: String? = nil, coldTap: String? = nil, env: [String: String] = [:]) {
        app = XCUIApplication()
        app.launchEnvironment["HERDR_DEMO"] = "1"
        app.launchEnvironment["HERDR_DEMO_MACHINES"] = "1"
        app.launchEnvironment["HERDR_DEBUG_ON_RETURN"] = tap
        app.launchEnvironment["HERDR_DEBUG_TAP"] = coldTap
        app.launchEnvironment.merge(env) { $1 }
        app.launchArguments += ["-machines", "<5b5d>", "-agentViewMode", "chat"] + themeArgs
        app.launch()
        allowNotifications()
    }

    private func leaveAndTap() {
        XCTAssertTrue(app.staticTexts["Working"].firstMatch.waitForExistence(timeout: 10), "no Home")
        XCUIDevice.shared.press(.home)
        sleep(1)
        app.activate()
    }

    private func text(_ s: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", s)).firstMatch
    }
    /// The open agent's title bar, which ends in its address.
    private func isOpen(_ name: String, _ address: String, _ timeout: TimeInterval = 10) -> Bool {
        app.navigationBars.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", name, "· " + address)).firstMatch.waitForExistence(timeout: timeout)
    }
    private var anyAgentOpen: Bool { app.descendants(matching: .any)["composer"].exists }
    /// `moving`: what it shows is gone soon; otherwise the screen gets a second to settle.
    private func shot(_ name: String, moving: Bool = false) {
        if !moving { sleep(1) }
        saveShot(app, name, in: self)
    }

    // MARK: The right agent

    func testTheActiveMachinesAgent() {
        launch(tap: payload("t15", core: Self.my, name: "my-box"))
        leaveAndTap()
        XCTAssertTrue(isOpen("OAuth", "t15"))
    }

    func testAPushFromAnOldNotifierOpensOnTheActiveMachine() {
        launch(tap: payload("t15"))
        leaveAndTap()
        XCTAssertTrue(isOpen("OAuth", "t15"))
    }

    /// The bug: this opened my-box's t15.
    func testAnotherSavedMachinesAgent() {
        launch(tap: payload("t15", core: Self.other, name: "other-box"))
        leaveAndTap()
        XCTAssertTrue(app.staticTexts["Connecting to other-box"].waitForExistence(timeout: 5), "it doesn't say which machine it goes to")
        shot("tap-other-machine-connecting", moving: true)
        XCTAssertTrue(isOpen("Nightly backup check", "t15"))
        shot("tap-other-machine")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.navigationBars["other-box"].waitForExistence(timeout: 5))
    }

    /// my-box lists it, so there's no need to change machines.
    func testAnAgentTheConnectedMachineLists() {
        launch(tap: payload("t4", core: Self.other, name: "other-box"))
        leaveAndTap()
        XCTAssertTrue(isOpen("photo archive", "other/t4"))
        XCTAssertTrue(text("/home/dev/photos").exists, "its folder was shortened with my-box's home")
        shot("tap-listed-machine")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.navigationBars["my-box"].waitForExistence(timeout: 5), "it changed machines")
        XCTAssertTrue(text("On other").waitForExistence(timeout: 5), "Home doesn't say where it runs")
        shot("home-other-machines-agent")
    }

    func testATapThatLaunchesTheApp() {
        launch(coldTap: payload("t15", core: Self.my, name: "my-box"))
        XCTAssertTrue(isOpen("OAuth", "t15"))
    }

    func testATapFromAnotherMachineThatLaunchesTheApp() {
        launch(coldTap: payload("t15", core: Self.other, name: "other-box"))
        XCTAssertTrue(isOpen("Nightly backup check", "t15", 15))
    }

    /// The first tap's agent isn't listed, so the core is asked. Its answer comes just after a second
    /// tap, which iOS delivers before the app is in front: it must not end that one, or open anything.
    func testTheSecondOfTwoQuickTapsWins() {
        launch(coldTap: payload("t99", core: Self.my, name: "my-box"),
               env: ["HERDR_DEBUG_ON_LEAVE": payload("t15", core: Self.my, name: "my-box")])
        leaveAndTap()
        XCTAssertTrue(isOpen("OAuth", "t15"), "the second tap was lost")
        XCTAssertFalse(text("That agent is gone").exists, "the first tap's answer was used")
        sleep(3)
        XCTAssertTrue(isOpen("OAuth", "t15", 1), "something else opened later")
    }

    /// What's on screen after Disconnect is old: connect first, then open.
    func testATapAfterDisconnectConnectsFirst() {
        launch(tap: payload("t15", core: Self.my, name: "my-box"), env: ["HERDR_DEBUG_OPEN": "settings"])
        let disconnect = app.buttons["Disconnect"]
        XCTAssertTrue(disconnect.waitForExistence(timeout: 10), "no Settings")
        disconnect.tap()
        XCTAssertTrue(app.buttons["Reconnect"].waitForExistence(timeout: 5), "still connected")
        XCUIDevice.shared.press(.home)
        sleep(1)
        app.activate()
        XCTAssertTrue(text("Opening SSH to").waitForExistence(timeout: 5), "it didn't connect")
        XCTAssertTrue(isOpen("OAuth", "t15"))
        XCTAssertFalse(text("Opening SSH to").exists, "opened before it was connected")
    }

    // MARK: Pushes about a review

    /// What a push calls the mock card "Checkout totals…" (see refs.json).
    private static let card = "912278e18deeed74"
    private func review(_ core: String, _ name: String, card: String = MachineIdentityTests.card) -> String { payload("t16", core: core, name: name, card: card) }
    private func reviewIsOpen(_ timeout: TimeInterval = 10) -> Bool {
        app.navigationBars["Change"].waitForExistence(timeout: timeout) && app.buttons["Approve"].waitForExistence(timeout: 10)
            && app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Checkout totals'")).firstMatch.exists
    }

    func testAReviewOnTheActiveMachine() {
        launch(tap: review(Self.my, "my-box"), env: ["HERDR_DEMO_REVIEWS": "1", "HERDR_DEBUG_OPEN": "settings"])
        XCTAssertTrue(app.staticTexts["Machines"].waitForExistence(timeout: 10), "no Settings")
        XCUIDevice.shared.press(.home)
        sleep(1)
        app.activate()
        XCTAssertTrue(reviewIsOpen(), "the review didn't open")
        XCTAssertFalse(app.staticTexts["Machines"].exists, "Settings covers it")
        XCTAssertFalse(anyAgentOpen, "the agent opened")
        shot("tap-review")
    }

    func testAReviewOnAnotherMachine() {
        launch(tap: review(Self.other, "other-box"), env: ["HERDR_DEMO_REVIEWS": "1"])
        leaveAndTap()
        XCTAssertTrue(app.staticTexts["Connecting to other-box"].waitForExistence(timeout: 5), "it doesn't say which machine it goes to")
        XCTAssertTrue(reviewIsOpen(), "the review didn't open")
        shot("tap-review-other-machine")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.navigationBars["other-box"].waitForExistence(timeout: 5), "it's not other-box's")
    }

    func testAReviewThatLaunchesTheApp() {
        launch(coldTap: review(Self.other, "other-box"), env: ["HERDR_DEMO_REVIEWS": "1"])
        XCTAssertTrue(reviewIsOpen(15), "the review didn't open")
    }

    func testAReviewThatIsGone() {
        launch(tap: review(Self.my, "my-box"), env: ["HERDR_DEMO_REVIEWS": "deleted"])
        leaveAndTap()
        XCTAssertTrue(text("This review was deleted").waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Approve"].exists, "it can still be answered")
        shot("tap-review-gone")
    }

    func testAReviewThatIsNotListedAnyMore() {
        launch(tap: review(Self.my, "my-box", card: "0123456789abcdef"), env: ["HERDR_DEMO_REVIEWS": "1"])
        leaveAndTap()
        XCTAssertTrue(text("That review is gone").waitForExistence(timeout: 10))
        shot("tap-review-not-listed")
        XCTAssertFalse(app.buttons["Approve"].exists, "another card opened")
        XCTAssertFalse(anyAgentOpen, "the agent opened instead")
    }

    func testAReviewOnAnUnknownMachine() {
        launch(tap: review("f00dfeed", "old-box"), env: ["HERDR_DEMO_REVIEWS": "1"])
        leaveAndTap()
        XCTAssertTrue(text("Can't open that review").waitForExistence(timeout: 5))
        XCTAssertTrue(text("old-box, which isn't one of your machines").exists)
        shot("tap-review-unknown-machine")
        XCTAssertFalse(app.buttons["Approve"].exists, "my-box's card of the same name opened")
    }

    // MARK: Nothing to open

    func testAnUnknownMachine() {
        launch(tap: payload("t15", core: "f00dfeed", name: "old-box"))
        leaveAndTap()
        XCTAssertTrue(text("isn't one of your machines").waitForExistence(timeout: 5))
        XCTAssertTrue(text("old-box").exists)
        shot("tap-unknown-machine")
        XCTAssertFalse(anyAgentOpen)
    }

    func testAMachineThatHasNotConnectedYet() {
        launch(tap: payload("t15", core: "f00dfeed", name: "new-box"), env: ["HERDR_DEMO_MACHINES_NEW": "1"])
        leaveAndTap()
        XCTAssertTrue(text("Connect to that machine once").waitForExistence(timeout: 5))
        shot("tap-not-yet-known-machine")
        XCTAssertFalse(anyAgentOpen)
    }

    /// With Settings open: the message must not end up under it.
    func testAnAgentThatIsGone() {
        launch(tap: payload("t99", core: Self.my, name: "my-box"), env: ["HERDR_DEBUG_OPEN": "settings"])
        XCTAssertTrue(app.staticTexts["Machines"].waitForExistence(timeout: 10), "no Settings")
        XCUIDevice.shared.press(.home)
        sleep(1)
        app.activate()
        XCTAssertTrue(text("That agent is gone").waitForExistence(timeout: 5))
        sleep(1)
        shot("tap-agent-gone")
        XCTAssertFalse(app.staticTexts["Machines"].exists, "Settings covers the message")
        XCTAssertFalse(anyAgentOpen)
    }

    // MARK: The other machine can't be reached

    func testAFailedSwitchOpensNothingLater() {
        launch(tap: payload("t15", core: Self.other, name: "other-box"), env: ["HERDR_DEBUG_OTHER_BOX": "down"])
        leaveAndTap()
        XCTAssertTrue(app.staticTexts["Couldn't connect to other-box"].waitForExistence(timeout: 10))
        shot("tap-other-machine-failed")
        app.buttons["Connect to my-box"].tap()
        XCTAssertTrue(app.navigationBars["my-box"].waitForExistence(timeout: 10), "no way back")
        sleep(3)
        XCTAssertFalse(anyAgentOpen, "the tap opened something on my-box")
    }

    func testARetryStillOpensTheTappedAgent() {
        launch(tap: payload("t15", core: Self.other, name: "other-box"), env: ["HERDR_DEBUG_OTHER_BOX": "down-once"])
        leaveAndTap()
        XCTAssertTrue(app.staticTexts["Couldn't connect to other-box"].waitForExistence(timeout: 10))
        app.buttons["Retry"].tap()
        XCTAssertTrue(isOpen("Nightly backup check", "t15"))
    }

    // MARK: Alerts in the app

    func testAnAgentOnAnotherMachineAlerts() {
        launch(env: ["HERDR_DEBUG_ALERT": "1"])
        let alert = text("Index the photo archive needs you")
        XCTAssertTrue(alert.waitForExistence(timeout: 15), "no alert")
        XCTAssertTrue(alert.label.contains("On other"), alert.label)
        shot("alert-other-machine")
        alert.tap()
        XCTAssertTrue(isOpen("photo archive", "other/t4"))
    }

    // MARK: Settings

    private func openSettings(_ env: [String: String]) {
        launch(env: env.merging(["HERDR_DEBUG_OPEN": "settings"]) { $1 })
        XCTAssertTrue(app.staticTexts["Machines"].waitForExistence(timeout: 10), "no Settings")
    }

    func testAnOlderNotifierCanBeUpdated() {
        openSettings(["HERDR_DEBUG_NOTIFIER": "running\nVERSION = \"2.0.0\"", "HERDR_DEBUG_NOTIFIER_BUNDLED": "VERSION = \"2.1.0\""])
        let update = app.buttons["Update on my-box…"]
        XCTAssertTrue(update.waitForExistence(timeout: 10), "no update offered")
        XCTAssertTrue(app.staticTexts["2.0.0"].exists)
        shot("notifier-update")
        update.tap()
        let confirm = app.buttons["Update"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        shot("notifier-update-confirm")
        confirm.tap()
        XCTAssertTrue(app.staticTexts["2.1.0"].waitForExistence(timeout: 10), "still the old version")
        XCTAssertFalse(update.exists)
        shot("notifier-updated")
    }

    func testAScriptWithoutAVersionIsUnknown() {
        openSettings(["HERDR_DEBUG_NOTIFIER": "running", "HERDR_DEBUG_NOTIFIER_BUNDLED": ""])
        XCTAssertTrue(app.staticTexts["Notifier version"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Unknown"].exists)
        XCTAssertFalse(app.buttons["Update on my-box…"].exists, "the app has nothing newer to offer")
        shot("notifier-version-unknown")
    }

    /// The machine's row in Settings is one button.
    private var otherBoxRow: XCUIElement { app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'other-box'")).firstMatch }

    /// Another core answers at other-box's address, and the old one still has this phone's token.
    func testAnotherBoxAtTheSameAddressSaysTheOldOnesPushesGoOn() {
        openSettings(["HERDR_DEBUG_OTHER_BOX": "replaced"])
        otherBoxRow.swipeLeft()
        app.buttons["Connect"].tap()
        app.navigationBars.buttons["Done"].tap()
        XCTAssertTrue(text("If other-box was a different machine before, that one keeps sending notifications").waitForExistence(timeout: 8), "it didn't say")
        shot("box-replaced")
    }

    /// other-box has this phone's token and isn't connected, so removing it can't stop its pushes.
    func testRemovingAMachineSaysItsPushesGoOn() {
        openSettings([:])
        let row = otherBoxRow
        row.swipeLeft()
        app.buttons["Remove"].tap()
        XCTAssertTrue(app.alerts["Remove other-box?"].waitForExistence(timeout: 5), "it didn't say")
        shot("remove-machine")
        app.alerts.buttons["Cancel"].tap()
        XCTAssertTrue(row.waitForExistence(timeout: 5), "removed anyway")
        row.swipeLeft()
        app.buttons["Remove"].tap()
        app.alerts.buttons["Remove"].tap()
        XCTAssertTrue(row.waitForNonExistence(timeout: 5), "still there")
    }
}
