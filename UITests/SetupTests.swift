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
    private func launch(host: String?, port: Int = closedPort) -> XCUIApplication {
        var json = "[]"
        if let host {
            json = #"[{"id":"00000000-0000-0000-0000-00000000D3A0","label":"my-box","host":"\#(host)","port":\#(port),"user":"dev","usePassword":false}]"#
        }
        let app = XCUIApplication()
        app.launchArguments += ["-machines", "<" + json.utf8.map { String(format: "%02x", $0) }.joined() + ">"] + themeArgs
        app.launch()
        return app
    }

    /// Demo data with Settings open.
    private func launchSettings() -> XCUIApplication {
        let app = XCUIApplication()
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
}

// MARK: Shared by the demo tests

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
    let s = app.screenshot(), name = (env["THEME"].map { $0 + "-" } ?? "") + name
    let a = XCTAttachment(screenshot: s); a.name = name; a.lifetime = .keepAlways; test.add(a)
    if let dir = env["SHOTS_DIR"] {
        try? s.pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
    }
}
