import Network
import XCTest

/// First-time setup and connection failures. Never reaches a real machine:
/// demo data, closed ports on 127.0.0.1, `.invalid` hosts, and a listener in
/// this process that accepts and then says nothing.
final class SetupTests: XCTestCase {
    /// A port nothing listens on.
    private static let closedPort = 9

    override func setUp() { continueAfterFailure = false }

    private func shot(_ app: XCUIApplication, _ name: String) { saveShot(app, name, in: self) }

    /// Launches with this saved machine (`-machines <hex>` overrides the stored list for one launch).
    private func launch(host: String?, port: Int = closedPort, env: [String: String] = [:]) -> XCUIApplication {
        var json = "[]"
        if let host {
            json = #"[{"id":"00000000-0000-0000-0000-00000000D3A0","label":"my-box","host":"\#(host)","port":\#(port),"user":"dev","usePassword":false}]"#
        }
        let app = XCUIApplication()
        app.launchArguments += ["-machines", "<" + json.utf8.map { String(format: "%02x", $0) }.joined() + ">"] + themeArgs
        for (k, v) in env { app.launchEnvironment[k] = v }
        app.launch()
        return app
    }

    /// Demo data with Settings open.
    private func launchSettings(env: [String: String] = [:]) -> XCUIApplication {
        let app = XCUIApplication()
        for (k, v) in env { app.launchEnvironment[k] = v }
        app.launchEnvironment["HERDR_DEMO"] = "1"
        app.launchEnvironment["HERDR_DEBUG_OPEN"] = "settings"
        app.launchArguments += ["-machines", "<5b5d>"] + themeArgs   // no saved machines: the demo adds its own
        app.launch()
        allowNotifications()
        return app
    }

    private func field(_ app: XCUIApplication, _ placeholder: String) -> XCUIElement {
        app.textFields.matching(NSPredicate(format: "placeholderValue == %@", placeholder)).firstMatch
    }

    private func replace(_ f: XCUIElement, with text: String) {
        f.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        let old = (f.value as? String) ?? ""
        f.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count) + text)
    }

    private func text(_ app: XCUIApplication, containing s: String) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", s)).firstMatch
    }

    // MARK: Notification setup

    /// The bug: the sheet, and Settings under it, closed themselves within a second.
    func testNotifierSetupStaysOpen() {
        let app = launchSettings()
        let setUp = app.buttons["Set up on my-box…"]
        XCTAssertTrue(setUp.waitForExistence(timeout: 10), "no set-up button")
        setUp.tap()
        sleep(3)
        shot(app, "notifier-setup")
        let install = app.buttons["Install on my-box"]
        XCTAssertTrue(install.exists, "the setup sheet closed itself")
        XCTAssertFalse(install.isEnabled, "Install enabled without a key")
    }

    /// The check fails on demo data (there's no box to ask): it must say so, not "Checking…" for good.
    func testNotifierStatusCheckCanFailAndBeRepeated() {
        let app = launchSettings()
        let again = app.buttons["Check again"]
        XCTAssertTrue(again.waitForExistence(timeout: 10), "no way to check again")
        shot(app, "notifier-check-failed")
        XCTAssertTrue(app.staticTexts["Couldn't check"].exists)
        XCTAssertFalse(app.staticTexts["Checking…"].exists)
        again.tap()
        XCTAssertTrue(app.staticTexts["Couldn't check"].waitForExistence(timeout: 10), "the second check never ended")
    }

    /// The check used to wait for iOS to answer about the permission first.
    func testNotifierStatusCheckDoesNotWaitForThePermission() {
        let app = launchSettings(env: ["HERDR_DEBUG_SLOW_PERMISSION": "60"])
        XCTAssertTrue(app.staticTexts["Couldn't check"].waitForExistence(timeout: 15), "still waiting for the permission")
        XCTAssertTrue(app.buttons["Check again"].exists)
    }

    // MARK: Failed connections

    /// Opens the machine form on the failure screen, then leaves the app and comes back.
    private func leaveFormAndReturn(onReturn: String, typing edit: String? = nil) -> XCUIApplication {
        let app = launch(host: "127.0.0.1", env: ["HERDR_DEBUG_ON_RETURN": onReturn])
        XCTAssertTrue(app.buttons["Edit machine"].waitForExistence(timeout: 15), "no failure screen")
        app.buttons["Edit machine"].tap()
        XCTAssertTrue(field(app, "my-box").waitForExistence(timeout: 5), "no form")
        if let edit { replace(field(app, "my-box"), with: edit) }
        XCUIDevice.shared.press(.home)
        sleep(2)
        app.activate()
        allowNotifications()
        return app
    }

    /// Off to add the key on the box, and back: the reconnect works, and the form gets out of the way.
    func testUntouchedFormClosesWhenTheConnectionComesBack() {
        let app = leaveFormAndReturn(onReturn: "demo")
        XCTAssertTrue(app.staticTexts["Working"].firstMatch.waitForExistence(timeout: 10), "no Home")
        sleep(1)
        shot(app, "form-closed-on-return")
        XCTAssertFalse(app.buttons["Save and connect"].exists, "the form still covers Home")
        XCTAssertTrue(app.buttons["New agent"].isHittable)
    }

    func testEditedFormSurvivesAConnection() {
        let app = leaveFormAndReturn(onReturn: "demo", typing: "renamed-box")
        sleep(2)
        shot(app, "edited-form-kept-on-return")
        XCTAssertTrue(app.buttons["Save and connect"].exists, "the form closed over an edit")
        XCTAssertEqual(field(app, "my-box").value as? String, "renamed-box", "the edit is gone")
    }

    /// Tapping a push brings up its agent, or what stands in the way of it; not the form.
    func testUntouchedFormClosesForAPush() {
        let app = leaveFormAndReturn(onReturn: "t15")
        sleep(2)
        XCTAssertFalse(app.buttons["Save and connect"].exists, "the form is in the way")
        XCTAssertTrue(app.buttons["Edit machine"].isHittable)
    }

    func testEditedFormSurvivesAPush() {
        let app = leaveFormAndReturn(onReturn: "t15", typing: "renamed-box")
        sleep(2)
        XCTAssertEqual(field(app, "my-box").value as? String, "renamed-box", "the edit is gone")
    }


    /// The bug: with a connection that fails at once, the sheet stayed up over the new failure.
    func testSaveAndConnectShowsTheNewFailure() {
        let app = launch(host: "127.0.0.1")
        let edit = app.buttons["Edit machine"]
        XCTAssertTrue(edit.waitForExistence(timeout: 15), "no failure screen")
        XCTAssertTrue(text(app, containing: "my-box is up but refused SSH on port").exists)
        shot(app, "connect-failed")
        for port in ["11", "13"] {   // it must work every time, not once
            edit.tap()
            XCTAssertTrue(field(app, "22").waitForExistence(timeout: 5))
            replace(field(app, "22"), with: port)
            app.buttons["Save and connect"].tap()
            sleep(3)
            shot(app, "connect-failed-again-\(port)")
            XCTAssertFalse(app.buttons["Save and connect"].exists, "the sheet is still up")
            XCTAssertTrue(edit.isHittable, "the failure screen isn't showing")
            XCTAssertTrue(text(app, containing: "port \(port)").exists, "the error doesn't name port \(port)")
        }
    }

    /// The same form opened from Settings, over a live session.
    func testSaveAndConnectFromSettings() {
        let app = launchSettings()
        for port in ["11", "13"] {   // the first save makes the demo session a real one; the second replaces it
            XCTAssertTrue(app.staticTexts["Machines"].waitForExistence(timeout: 10), "Settings isn't open")
            app.buttons.matching(NSPredicate(format: "label CONTAINS 'dev@'")).firstMatch.tap()   // the machine's row
            XCTAssertTrue(field(app, "22").waitForExistence(timeout: 5))
            replace(field(app, "box.example.com or 100.64.0.10"), with: "127.0.0.1")
            replace(field(app, "22"), with: port)
            app.buttons["Save and connect"].tap()
            sleep(3)
            shot(app, "settings-reconnect-\(port)")
            XCTAssertFalse(app.buttons["Save and connect"].exists, "the sheet is still up")
        }
        XCTAssertTrue(app.buttons["Edit machine"].isHittable, "the failure screen isn't showing")
        XCTAssertTrue(text(app, containing: "port 13").exists)
    }

    func testBadPortIsCaughtInTheForm() {
        let app = launch(host: nil)
        let host = field(app, "box.example.com or 100.64.0.10")
        XCTAssertTrue(host.waitForExistence(timeout: 10), "no onboarding")
        host.tap(); host.typeText("127.0.0.1")
        let user = field(app, "username")
        user.tap(); user.typeText("dev")
        for bad in ["70000", "0"] {
            replace(field(app, "22"), with: bad)
            app.swipeUp()
            app.buttons["Connect"].tap()
            sleep(1)
            shot(app, "bad-port-\(bad)")
            XCTAssertTrue(text(app, containing: "1 to 65535").exists, "no port message for \(bad)")
            XCTAssertFalse(app.buttons["Edit machine"].exists, "it tried to connect")
            app.swipeDown()
        }
    }

    func testAnOtherAddressIsSavedAndUsed() {
        let app = launch(host: "127.0.0.1")
        let edit = app.buttons["Edit machine"], other = field(app, "Optional")
        XCTAssertTrue(edit.waitForExistence(timeout: 15), "no failure screen")
        edit.tap()
        XCTAssertTrue(other.waitForExistence(timeout: 5), "no row for it")
        replace(other, with: "127.0.0.1:x")
        app.swipeUp()
        app.buttons["Save and connect"].tap()
        XCTAssertTrue(text(app, containing: "must be a host, or host:port").waitForExistence(timeout: 3))
        app.swipeDown()
        replace(other, with: "127.0.0.1:13")
        shot(app, "form-other-address")
        app.swipeUp()
        app.buttons["Save and connect"].tap()
        sleep(3)
        shot(app, "two-addresses-failed")
        XCTAssertTrue(edit.isHittable, "the failure screen isn't showing")
        XCTAssertTrue(text(app, containing: "dev@127.0.0.1:13").exists)
        XCTAssertTrue(text(app, containing: "127.0.0.1:13 (loopback): from").exists, "it wasn't tried")
        edit.tap()
        XCTAssertTrue(other.waitForExistence(timeout: 5))
        XCTAssertEqual(other.value as? String, "127.0.0.1:13")
    }

    /// Saved machines this version can't read: say so instead of starting over without a word.
    func testUnreadableMachinesAreMentioned() {
        let app = XCUIApplication()
        app.launchArguments += ["-machines", "<" + "not a list".utf8.map { String(format: "%02x", $0) }.joined() + ">"] + themeArgs
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["machines-unreadable"].firstMatch.waitForExistence(timeout: 15))
        shot(app, "machines-unreadable")
    }

    func testUnknownHostIsPlain() {
        let app = launch(host: "my-box.invalid", port: 22)
        XCTAssertTrue(app.buttons["Edit machine"].waitForExistence(timeout: 30), "no failure screen")
        shot(app, "unknown-host")
        XCTAssertTrue(text(app, containing: "Couldn't look up my-box.invalid").exists)
        XCTAssertFalse(text(app, containing: "SocketAddressError").exists, "raw error shown")
    }

    /// "Opening SSH" was ticked before SSH had opened.
    func testOpeningSSHIsNotTickedEarly() throws {
        let listener = try NWListener(using: .loopbackOnly, on: .any)
        let ready = expectation(description: "listening")
        var held: [NWConnection] = []
        listener.newConnectionHandler = { held.append($0); $0.start(queue: .main) }
        listener.stateUpdateHandler = { if case .ready = $0 { ready.fulfill() } }
        listener.start(queue: .main)
        wait(for: [ready], timeout: 5)
        defer { listener.cancel(); held.forEach { $0.cancel() } }

        let app = launch(host: "127.0.0.1", port: Int(listener.port!.rawValue))
        XCTAssertTrue(app.staticTexts["Connecting to my-box"].waitForExistence(timeout: 10))
        sleep(2)
        shot(app, "connecting")
        let step = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Opening SSH'")).firstMatch
        XCTAssertEqual(step.value as? String, "In progress")
    }
}

// MARK: Shared by the demo tests

extension NWParameters {
    /// Listeners in tests are for this Mac only, never the network.
    static var loopbackOnly: NWParameters {
        let p = NWParameters.tcp
        p.requiredInterfaceType = .loopback
        return p
    }
}

/// TEST_RUNNER_THEME=light|dark pins the app's theme for screenshots.
let themeArgs: [String] = ProcessInfo.processInfo.environment["THEME"].map { ["-appearance", $0] } ?? []

/// Answers the notification prompt if it's up.
func allowNotifications() {
    let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Allow"]
    if allow.waitForExistence(timeout: 3) { allow.tap() }
}

/// Attaches a screenshot, and saves it to $SHOTS_DIR when set (prefixed with $THEME).
func saveShot(_ app: XCUIApplication, _ name: String, in test: XCTestCase) {
    let env = ProcessInfo.processInfo.environment
    // On its side the app's own picture comes out cut in half.
    let s = XCUIDevice.shared.orientation.isLandscape ? XCUIScreen.main.screenshot() : app.screenshot(), name = (env["THEME"].map { $0 + "-" } ?? "") + name
    let a = XCTAttachment(screenshot: s); a.name = name; a.lifetime = .keepAlways; test.add(a)
    if let dir = env["SHOTS_DIR"] {
        try? s.pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
    }
}
