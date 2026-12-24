import XCTest

/// Text that iOS would write in its own greys and red: placeholders, Form headers, footers and
/// values, destructive buttons. The app gives them its own colours (PaletteTests has the pairs);
/// this measures that the colours arrive, on what they really sit on, glass too.
final class ReadableTests: XCTestCase {
    private var app: XCUIApplication!
    override func setUp() { continueAfterFailure = true }

    private func launch(open: String, _ env: [String: String] = [:], mode: String = "chat") {
        app = XCUIApplication()
        app.launchEnvironment["HERDR_DEMO"] = "1"
        app.launchEnvironment["HERDR_DEBUG_OPEN"] = open
        app.launchEnvironment.merge(env) { $1 }
        app.launchArguments += ["-machines", "<5b5d>", "-agentViewMode", mode] + themeArgs
        app.launch()
        allowNotifications()
        sleep(1)
    }

    private func el(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
    private func text(_ start: String) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", start)).firstMatch
    }

    /// Scrolls until all of it is clear of the bars, then measures.
    private func check(_ e: XCUIElement, _ what: String, end: Bool = false, line: UInt = #line) {
        let screen = app.frame
        for _ in 0..<8 where !e.exists || e.frame.maxY > screen.maxY - 60 {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7)).press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)))
            usleep(700_000)
        }
        assertReadable(app, e, what, end: end, line: line)
    }

    func testMessagePlaceholders() {
        launch(open: "t14")
        XCTAssertTrue(el("composer").waitForExistence(timeout: 10))
        assertReadable(app, el("composer"), "Chat: the message field")
        saveShot(app, "placeholder-chat", in: self)
        launch(open: "t14", mode: "terminal")
        let message = app.buttons["Send prompt"].firstMatch
        XCTAssertTrue(message.waitForExistence(timeout: 10)); message.tap()
        XCTAssertTrue(el("terminal-composer").waitForExistence(timeout: 5)); sleep(1)
        assertReadable(app, el("terminal-composer"), "terminal: the message field", cursor: true)
        saveShot(app, "placeholder-terminal", in: self)
        launch(open: "review:change", ["HERDR_DEMO_REVIEWS": "1"])
        let comment = app.buttons["Comment"]
        XCTAssertTrue(comment.waitForExistence(timeout: 10)); comment.tap()
        XCTAssertTrue(el("review-comment").waitForExistence(timeout: 5)); sleep(1)
        assertReadable(app, el("review-comment"), "review: the comment field", cursor: true)
        saveShot(app, "placeholder-comment", in: self)
    }

    func testFormPlaceholders() {
        launch(open: "settings")
        app.buttons.matching(NSPredicate(format: "label CONTAINS 'Add machine'")).firstMatch.tap()
        XCTAssertTrue(app.textFields["Name"].waitForExistence(timeout: 5)); sleep(1)
        app.switches["Use a password"].coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        XCTAssertTrue(app.secureTextFields["Password"].waitForExistence(timeout: 5)); sleep(1)
        for name in ["Name", "Host", "Other address", "User"] { assertReadable(app, app.textFields[name], "connect form: \(name)") }
        assertReadable(app, app.secureTextFields["Password"], "connect form: Password")
        saveShot(app, "placeholder-form", in: self)

        launch(open: "new")
        check(el("Task, optional"), "New agent: the task")
        saveShot(app, "placeholder-task", in: self)
        app.buttons["New space in a folder"].tap(); sleep(1)
        check(app.textFields["Folder"], "New agent: the folder")
        saveShot(app, "placeholder-folder", in: self)
    }

    func testSettings() {
        launch(open: "settings")
        XCTAssertTrue(app.buttons["Disconnect"].waitForExistence(timeout: 10)); sleep(1)
        assertReadable(app, text("Machines"), "header: Machines")
        assertReadable(app, app.buttons["Disconnect"], "Disconnect")
        saveShot(app, "settings-top", in: self)
        check(text("Notifications"), "header: Notifications")
        check(text("my-box sends the notifications"), "footer: Notifications")
        check(text("Appearance"), "header: Appearance")
        check(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Theme'")).firstMatch, "Theme: its value", end: true)
        saveShot(app, "settings-middle", in: self)
        check(text("Mods"), "header: Mods")
        check(app.secureTextFields.firstMatch, "the Linear key")
        check(text("Mods run on this phone"), "footer: Mods")
        check(text("About"), "header: About")
        check(app.cells.containing(NSPredicate(format: "label BEGINSWITH 'Herdr for iOS'")).firstMatch, "About: a value", end: true)
        saveShot(app, "settings-end", in: self)
    }

    func testEmptySpace() {
        launch(open: "home")
        let empty = app.buttons.matching(NSPredicate(format: "label BEGINSWITH '~'")).firstMatch
        XCTAssertTrue(empty.waitForExistence(timeout: 10))
        for _ in 0..<4 where !empty.isHittable { app.swipeUp() }
        empty.tap(); sleep(2)
        assertReadable(app, text("Start an agent or a shell here"), "an empty space's hint")
        saveShot(app, "empty-space", in: self)
    }

    func testNotifierSetup() {
        launch(open: "settings")
        let setUp = app.buttons["Set up on my-box…"]
        XCTAssertTrue(setUp.waitForExistence(timeout: 10))
        for _ in 0..<4 where !setUp.isHittable { app.swipeUp() }
        setUp.tap()
        XCTAssertTrue(app.textFields["Key ID"].waitForExistence(timeout: 5)); sleep(1)
        assertReadable(app, text("APNs key"), "header: APNs key")
        assertReadable(app, app.textFields["Key ID"], "Key ID")
        assertReadable(app, app.textFields["Team ID"], "Team ID")
        assertReadable(app, text("Create one at"), "footer: where to get a key")
        assertReadable(app, text("Copies herdr-notify"), "footer: what it installs")
        saveShot(app, "notifier-setup-text", in: self)
    }
}

/// Measures the text of `e` in a picture and wants 4.5:1. It sees one colour, the strongest: where a
/// row has a dark title and a pale value, `end` measures only its right third. A field being typed in has
/// a cursor, stronger than its placeholder: `cursor` leaves out the edge where that stands.
func assertReadable(_ app: XCUIApplication, _ e: XCUIElement, _ what: String, end: Bool = false, cursor: Bool = false, line: UInt = #line) {
    guard e.waitForExistence(timeout: 5) else { XCTFail("no \(what)", line: line); return }
    let screen = app.frame
    var box = e.frame.intersection(screen)
    if end { box = box.divided(atDistance: box.width / 3, from: .maxXEdge).slice }
    if cursor { box = box.divided(atDistance: 8, from: .minXEdge).remainder }
    guard box.width > 4, box.height > 4, let cg = app.screenshot().image.cgImage else { XCTFail("\(what) isn't on screen", line: line); return }
    let scale = CGFloat(cg.width) / screen.width
    let r = CGRect(x: box.minX * scale, y: box.minY * scale, width: box.width * scale, height: box.height * scale).integral
    guard let part = cg.cropping(to: r),
          let c = CGContext(data: nil, width: part.width, height: part.height, bitsPerComponent: 8, bytesPerRow: part.width * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    else { XCTFail("no picture of \(what)", line: line); return }
    c.draw(part, in: CGRect(x: 0, y: 0, width: part.width, height: part.height))
    let px = c.data!.bindMemory(to: UInt8.self, capacity: part.width * part.height * 4)
    func luminance(_ rgb: UInt32) -> Double {
        func linear(_ v: UInt32) -> Double { let x = Double(v & 255) / 255; return x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(rgb >> 16) + 0.7152 * linear(rgb >> 8) + 0.0722 * linear(rgb)
    }
    func ratio(_ a: UInt32, _ b: UInt32) -> Double {
        let x = luminance(a), y = luminance(b)
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }
    var count: [UInt32: Int] = [:]
    for i in 0..<part.width * part.height { count[UInt32(px[i * 4]) << 16 | UInt32(px[i * 4 + 1]) << 8 | UInt32(px[i * 4 + 2]), default: 0] += 1 }
    let under = count.max { $0.value < $1.value }!.key
    // The ink: the strongest colour there's a stroke's worth of. Smoothed edges only come weaker.
    let ink = count.filter { $0.value >= 6 }.keys.max { ratio($0, under) < ratio($1, under) } ?? under
    let got = ratio(ink, under)
    print(String(format: "READABLE %.2f %@: #%06x on #%06x", got, what, ink, under))
    XCTAssertGreaterThanOrEqual(got, 4.5, "\(what) is \(String(format: "%.2f", got)):1", line: line)
}
