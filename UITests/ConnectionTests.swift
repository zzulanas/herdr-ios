import Network
import XCTest

/// Retrying, noticing a dead link, and coming back to the app. Never reaches a
/// real machine: closed ports and listeners on 127.0.0.1, and 192.0.2.10, an
/// address reserved for documentation that nothing answers on.
///
/// Where a test needs a connection to succeed, `FakeCore` below plays herdr-core
/// over plain TCP (HERDR_DEBUG_PLAIN_TCP, DEBUG builds): there's no SSH in those.
final class ConnectionTests: XCTestCase {
    private static let id = "00000000-0000-0000-0000-00000000D3A0"

    override func setUp() { continueAfterFailure = false }

    private func shot(_ app: XCUIApplication, _ name: String) { saveShot(app, name, in: self) }

    /// `known`: the machine has connected before. `ssh`: the real transport. `other`: the port of a
    /// second address on 127.0.0.1. `pin`: its host key; plain TCP always shows "plain-tcp".
    private func launch(host: String = "127.0.0.1", port: Int, known: Bool = true, ssh: Bool = false,
                        other: Int? = nil, pin: String? = nil, id: String = ConnectionTests.id,
                        oldPin: String? = nil) -> XCUIApplication {
        let more = other.map { #","addresses":[{"host":"\#(host)","port":\#(port)},{"host":"127.0.0.1","port":\#($0)}]"# } ?? ""
        let json = #"[{"id":"\#(id)","label":"my-box","host":"\#(host)","port":\#(port),"user":"dev","usePassword":false\#(more)}]"#
        let app = XCUIApplication()
        app.launchArguments += ["-machines", "<" + json.utf8.map { String(format: "%02x", $0) }.joined() + ">",
                                "-connectionLog", "<7b7d>",      // start with an empty log
                                "-agentViewMode", "chat", "-reached." + id, known ? "\(host):\(port)" : "never"] + themeArgs
        if let oldPin { app.launchArguments += ["-hostkey.\(host):\(port)", oldPin] }
        if let pin { app.launchArguments += ["-hostkey.machine." + id, pin] }
        if !ssh { app.launchEnvironment["HERDR_DEBUG_PLAIN_TCP"] = "1" }
        app.launch()
        return app
    }

    private func text(_ app: XCUIApplication, containing s: String) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", s)).firstMatch
    }
    private func home(_ app: XCUIApplication) -> XCUIElement { app.buttons["New agent"] }
    private func log(_ app: XCUIApplication) -> String { app.staticTexts["connection-log"].firstMatch.label }

    /// Leaves the app for a while.
    private func away(_ app: XCUIApplication, seconds: UInt32) {
        XCUIDevice.shared.press(.home)
        sleep(seconds)
        app.activate()
    }

    // MARK: Retrying

    func testColdLaunchRetriesUntilThePortOpens() throws {
        let core = try FakeCore()       // a port of its own, closed for now
        let app = launch(port: core.port)
        XCTAssertTrue(text(app, containing: "my-box is up but refused SSH on port \(core.port).").waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["retry-status"].firstMatch.waitForExistence(timeout: 5), "doesn't say it will retry")
        sleep(3)
        shot(app, "refused-retrying")
        XCTAssertTrue(app.buttons["Edit machine"].isHittable, "the failure screen gave way to a retry")
        XCTAssertTrue(log(app).contains("automatic retry"), log(app))
        XCTAssertEqual(log(app).components(separatedBy: "tunnel:").count, log(app).components(separatedBy: "\n#").count, "an entry has no network")
        try core.open()
        defer { core.shut() }
        XCTAssertTrue(home(app).waitForExistence(timeout: 20), "it didn't connect by itself")
        sleep(1)
        shot(app, "recovered")
    }

    /// The same with the real SSH transport, as far as it goes without a server: it must dial again.
    func testRealSSHDialsAgainAfterARefusal() throws {
        let core = try FakeCore()
        let app = launch(port: core.port, ssh: true)
        XCTAssertTrue(text(app, containing: "refused SSH on port \(core.port).").waitForExistence(timeout: 30))
        try core.open()
        defer { core.shut() }
        XCTAssertTrue(core.wait(connections: 1, timeout: 40), "no second dial")
        XCTAssertTrue(core.heard("SSH-2.0"), "that wasn't SSH")
    }

    func testANewMachineIsNotRetried() throws {
        let core = try FakeCore()
        let app = launch(port: core.port, known: false)
        XCTAssertTrue(app.buttons["Retry"].waitForExistence(timeout: 10))
        try core.open()
        defer { core.shut() }
        sleep(6)
        XCTAssertEqual(core.connections, 0, "it retried a machine that never connected")
        XCTAssertFalse(app.staticTexts["retry-status"].exists)
        app.buttons["Retry"].tap()
        XCTAssertTrue(home(app).waitForExistence(timeout: 10))
    }

    // MARK: What the failure says

    func testSilentAddressGivesUpAfterEightSeconds() {
        let app = launch(host: "192.0.2.10", port: 22, ssh: true)
        XCTAssertTrue(text(app, containing: "192.0.2.10 didn't answer.").waitForExistence(timeout: 20))
        sleep(1)
        shot(app, "silent-address")
        XCTAssertTrue(log(app).contains("failed after 8."), log(app))
        XCTAssertTrue(log(app).contains("TCP got no answer"), log(app))
    }

    /// TCP connects, then nothing: that's "answered", not "didn't answer".
    func testAnsweredButTooSlow() throws {
        let core = try FakeCore()
        core.mute = true
        try core.open()
        defer { core.shut() }
        let app = launch(port: core.port, ssh: true)
        XCTAssertTrue(text(app, containing: "my-box answered, but the connection is too slow. Still trying.").waitForExistence(timeout: 20))
        sleep(1)
        shot(app, "too-slow")
        XCTAssertTrue(log(app).contains("SSH login timed out"), log(app))
    }

    func testLogIsInSettingsAndCopies() throws {
        let core = try FakeCore()
        try core.open()
        defer { core.shut() }
        let app = launch(port: core.port)
        XCTAssertTrue(home(app).waitForExistence(timeout: 15))
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'my-box, '")).firstMatch.tap()
        let row = app.buttons["Connection log"]
        XCTAssertTrue(row.waitForExistence(timeout: 15), "no log in Settings")
        row.tap()
        XCTAssertTrue(app.staticTexts["connection-log"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(log(app).contains("app opened") && log(app).contains("connected in"), log(app))
        app.buttons["Copy"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Copied"].firstMatch.waitForExistence(timeout: 2))
        sleep(1)
        shot(app, "log-in-settings")
    }

    // MARK: Several addresses

    private func openLog(_ app: XCUIApplication) -> String {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'my-box, '")).firstMatch.tap()
        let row = app.buttons["Connection log"]
        XCTAssertTrue(row.waitForExistence(timeout: 15), "no log in Settings")
        row.tap()
        XCTAssertTrue(app.staticTexts["connection-log"].firstMatch.waitForExistence(timeout: 5))
        return log(app)
    }

    /// The first address is silent, as a home address is on another network.
    func testTheAddressThatAnswersIsUsed() throws {
        let core = try FakeCore()
        try core.open()
        defer { core.shut() }
        let app = launch(host: "192.0.2.10", port: 22, other: core.port, pin: "plain-tcp")
        XCTAssertTrue(home(app).waitForExistence(timeout: 7), "it waited for the silent address")
        let text = openLog(app)
        shot(app, "log-two-addresses")
        XCTAssertTrue(text.contains("192.0.2.10:22 (public): from") && text.contains("closed"), text)
        XCTAssertTrue(text.contains("127.0.0.1:\(core.port) (loopback): from") && text.contains("answered first"), text)
    }

    /// Both show another key: the usual stop, no retry, and only then the way to forget it.
    func testAChangedKeyStops() throws {
        let a = try FakeCore(), b = try FakeCore()
        try a.open(); try b.open()
        defer { a.shut(); b.shut() }
        let app = launch(port: a.port, other: b.port, pin: "another-key")
        XCTAssertTrue(app.buttons["Forget host key"].waitForExistence(timeout: 10), "no way out")
        XCTAssertTrue(text(app, containing: "host key changed").exists)
        shot(app, "host-key-changed")
        assertReadable(app, app.buttons["Forget host key"], "Forget host key")
        sleep(4)
        XCTAssertFalse(app.staticTexts["retry-status"].exists, "it goes on trying")
        XCTAssertFalse(home(app).exists)
        XCTAssertTrue(a.connections > 0 && b.connections > 0, "an address was left out")
        XCTAssertTrue(a.silent && b.silent, "it spoke to a box with the wrong key")
    }

    /// The machine shows its own key and then fails otherwise: forgetting it would only do harm.
    func testNoForgettingWhenTheKeyWasRight() throws {
        let core = try FakeCore()
        core.mute = true
        try core.open()
        defer { core.shut() }
        let app = launch(port: core.port, pin: "plain-tcp")
        XCTAssertTrue(text(app, containing: "didn't reply").waitForExistence(timeout: 40), "no failure")
        app.buttons["Edit machine"].tap()
        XCTAssertTrue(app.buttons["Save and connect"].waitForExistence(timeout: 5))
        app.swipeUp()
        XCTAssertFalse(app.buttons["form-forget-host-key"].exists)
    }

    /// After a reinstall Edit machine has the way out. The pin comes from an older version's entry,
    /// for a machine of its own: one given as a launch argument couldn't be forgotten.
    func testForgettingAHostKeyInEditMachine() throws {
        let core = try FakeCore()
        try core.open()
        defer { core.shut() }
        let app = launch(port: core.port, id: UUID().uuidString, oldPin: "another-key")
        XCTAssertTrue(app.buttons["Edit machine"].waitForExistence(timeout: 15), "it took a changed key")
        XCTAssertTrue(core.silent)
        app.buttons["Edit machine"].tap()
        let forget = app.buttons["form-forget-host-key"]
        XCTAssertTrue(forget.waitForExistence(timeout: 5), "no way out")
        for _ in 0..<3 where !forget.isHittable { app.swipeUp() }
        shot(app, "form-host-key")
        assertReadable(app, forget, "Forget host key in the form")
        forget.tap()
        XCTAssertTrue(text(app, containing: "someone may be intercepting").waitForExistence(timeout: 5), "no warning")
        XCTAssertTrue(core.silent)
        app.buttons["Forget"].firstMatch.tap()
        XCTAssertTrue(text(app, containing: "Host key forgotten").waitForExistence(timeout: 5))
        app.swipeUp()
        app.buttons["Save and connect"].tap()
        XCTAssertTrue(home(app).waitForExistence(timeout: 15), "it didn't connect")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'my-box, '")).firstMatch.tap()
        XCTAssertTrue(app.buttons["Connection log"].waitForExistence(timeout: 15), "no Settings")
        XCTAssertFalse(app.buttons["Forget host key"].exists, "offered while the machine shows this very key")
    }

    /// iOS offers to save a typed password some seconds after the form closes, or not at all if it
    /// knows that password. The sheet slides over the app and swallows a tap made meanwhile.
    /// Waits up to `seconds` for it and puts it away. True when there was one.
    @discardableResult
    private func putAwaySavePassword(_ app: XCUIApplication, within seconds: TimeInterval) -> Bool {
        // It has been seen in the app's own tree; other iOS versions may show it from SpringBoard.
        let places = [app, XCUIApplication(bundleIdentifier: "com.apple.springboard")].map { $0.buttons["Not Now"] }
        let end = Date().addingTimeInterval(seconds)
        repeat {
            if let notNow = places.first(where: \.exists) {
                sleep(1)        // still sliding in
                notNow.tap()
                XCTAssertTrue(notNow.waitForNonExistence(timeout: 5), "Save Password? stays")
                sleep(1)
                print("SAVE-PASSWORD sheet put away")
                return true
            }
            usleep(200_000)
        } while Date() < end
        print("SAVE-PASSWORD no sheet within \(seconds) s")
        return false
    }

    /// With a password, a machine's first key is a question, and nothing is sent before the answer.
    func testAPasswordWaitsForTrust() throws {
        let stranger = try FakeCore(), core = try FakeCore()       // closed for now
        let app = launch(port: stranger.port, known: false, other: core.port, pin: "")
        XCTAssertTrue(app.buttons["Edit machine"].waitForExistence(timeout: 15), "no failure screen")
        try stranger.open(); try core.open()
        defer { stranger.shut(); core.shut() }
        app.buttons["Edit machine"].tap()
        let toggle = app.switches["Use a password"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        let password = app.secureTextFields.firstMatch
        XCTAssertTrue(password.waitForExistence(timeout: 3))
        password.tap(); password.typeText("not-real-" + UUID().uuidString.prefix(8))      // new each time, so iOS always asks
        app.swipeUp()
        app.buttons["Save and connect"].tap()
        let trust = app.buttons["Trust"]
        XCTAssertTrue(trust.waitForExistence(timeout: 10), "it didn't ask")
        XCTAssertTrue(app.staticTexts["new-host-key"].exists)
        shot(app, "trust-new-key")
        let offered = putAwaySavePassword(app, within: 15)
        sleep(3)
        XCTAssertTrue(stranger.silent && core.silent, "it logged in before the answer")
        XCTAssertFalse(app.staticTexts["retry-status"].exists)
        let dials = core.connections
        app.buttons["Try the other address"].tap()
        XCTAssertTrue(core.wait(connections: dials + 1, timeout: 5), "the tap was lost, or the other address wasn't tried")
        sleep(3)
        XCTAssertTrue(trust.waitForExistence(timeout: 10), "it didn't ask about the other one")
        XCTAssertTrue(stranger.silent && core.silent)
        putAwaySavePassword(app, within: offered ? 2 : 10)
        XCTAssertTrue(trust.isHittable, "something covers Trust")
        trust.tap()
        XCTAssertTrue(home(app).waitForExistence(timeout: 10), "Trust didn't connect")
        XCTAssertTrue(stranger.silent, "it went back to the first address")
    }

    // MARK: Away and back

    func testBackSoonKeepsTheLink() throws {
        let core = try FakeCore()
        try core.open()
        defer { core.shut() }
        let app = launch(port: core.port)
        XCTAssertTrue(home(app).waitForExistence(timeout: 15))
        away(app, seconds: 2)
        XCTAssertTrue(core.wait(calls: "server.status", timeout: 5), "it didn't check the link")
        sleep(6)        // longer than a probe may take
        XCTAssertEqual(core.connections, 1, "it dropped a healthy link")
    }

    func testBackLaterReconnects() throws {
        let core = try FakeCore()
        try core.open()
        defer { core.shut() }
        let app = launch(port: core.port)
        XCTAssertTrue(home(app).waitForExistence(timeout: 15))
        away(app, seconds: 12)
        XCTAssertTrue(core.wait(connections: 2, timeout: 5), "it didn't reconnect")
        XCTAssertTrue(home(app).waitForExistence(timeout: 5))
    }

    /// The link died without a word while we were away: noticed in seconds, not after 45.
    func testADeadLinkIsReplacedWithinSeconds() throws {
        let core = try FakeCore()
        try core.open()
        defer { core.shut() }
        let app = launch(port: core.port)
        XCTAssertTrue(home(app).waitForExistence(timeout: 15))
        core.freeze()
        let back = Date()
        away(app, seconds: 2)
        XCTAssertTrue(core.wait(connections: 2, timeout: 30), "still trusting a dead link")
        XCTAssertLessThan(Date().timeIntervalSince(back), 30)      // the old rule took 45 s of silence
        XCTAssertTrue(home(app).waitForExistence(timeout: 5))
    }

    // MARK: Terminals

    /// An attach that got no answer used to stay an error until tapped.
    func testATerminalReattachesAfterATimeout() throws {
        let core = try FakeCore()
        core.ignoredAttaches = 1
        try core.open()
        defer { core.shut() }
        let app = launch(port: core.port)
        let row = text(app, containing: "tail -f app.log")
        XCTAssertTrue(row.waitForExistence(timeout: 15), "no terminal on Home")
        row.tap()
        XCTAssertTrue(core.wait(calls: "terminal.attach", timeout: 15), "the terminal didn't open")
        XCTAssertTrue(text(app, containing: "Reattaching").waitForExistence(timeout: 14))
        shot(app, "reattaching")
        XCTAssertTrue(core.wait(calls: "terminal.attach", count: 2, timeout: 12), "it didn't try again")
        XCTAssertEqual(core.connections, 1, "the link was fine")
        sleep(1)
        XCTAssertFalse(text(app, containing: "Reattaching").exists)
    }
}

// MARK: Nothing is sent twice

extension ConnectionTests {
    private func open(_ app: XCUIApplication, agent: String) {
        let row = text(app, containing: agent)
        XCTAssertTrue(row.waitForExistence(timeout: 15), "no agent on Home")
        row.tap()
    }

    /// The link dies with a key on its way: it may have been typed, so it must not go out again.
    /// The next connection shows what became of it, which is what unlocks the card.
    func testAKeyIsNotResentAfterReconnecting() throws {
        let core = try FakeCore()
        core.status = "blocked"
        core.unanswered = ["terminal.keys"]
        try core.open()
        defer { core.shut() }
        let app = launch(port: core.port)
        open(app, agent: "Fix the login test")
        let yes = app.buttons["dialog-option-1"]
        XCTAssertTrue(yes.waitForExistence(timeout: 15), "no card")
        wait(for: [expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: yes)], timeout: 10)
        yes.tap()
        XCTAssertTrue(core.wait(calls: "terminal.keys", timeout: 5), "the key never went out")

        core.status = "working"         // it had landed
        core.hangUp()
        XCTAssertTrue(core.wait(connections: 2, timeout: 10), "no reconnect")
        XCTAssertTrue(core.wait(calls: "doc.get", count: 2, timeout: 5))
        sleep(5)
        XCTAssertEqual(core.count("terminal.keys"), 1, "the key went out again")

        core.status = "blocked"         // the agent's next question
        core.hangUp()
        XCTAssertTrue(core.wait(connections: 3, timeout: 15), "no second reconnect")
        XCTAssertTrue(yes.waitForExistence(timeout: 10), "no second card")
        wait(for: [expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: yes)], timeout: 10)
        XCTAssertEqual(core.count("terminal.keys"), 1)
    }

    func testAMessageIsNotResentAfterReconnecting() throws {
        let core = try FakeCore()
        core.status = "idle"
        core.unanswered = ["terminal.send"]
        try core.open()
        defer { core.shut() }
        let app = launch(port: core.port)
        open(app, agent: "Fix the login test")
        let composer = app.descendants(matching: .any).matching(identifier: "composer").firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout: 15), "no composer")
        composer.tap()
        composer.typeText("Run the tests")
        app.buttons["Send"].firstMatch.tap()
        XCTAssertTrue(core.wait(calls: "terminal.send", timeout: 5), "the message never went out")
        core.hangUp()
        XCTAssertTrue(core.wait(connections: 2, timeout: 10), "no reconnect")
        XCTAssertTrue(core.wait(calls: "doc.get", count: 2, timeout: 5))
        sleep(5)
        XCTAssertEqual(core.count("terminal.send"), 1, "the message went out again")
        XCTAssertEqual(composer.value as? String, "Run the tests", "the text is gone, and nobody knows whether it arrived")
    }
}

/// herdr-core as far as the app needs it to connect, over plain TCP.
private final class FakeCore: @unchecked Sendable {
    let port: Int
    /// Accepts and then says nothing at all.
    var mute = false
    /// How many `terminal.attach` calls get no reply.
    var ignoredAttaches = 0

    /// Calls that are taken and never answered.
    var unanswered: Set<String> = []
    /// The agent's status word.
    var status = "working"

    private final class Peer {
        let c: NWConnection
        var buffer = Data()
        var framed = false
        var frozen = false
        init(_ c: NWConnection) { self.c = c }
    }
    private let queue = DispatchQueue(label: "fake-core")
    private var listener: NWListener?
    private var peers: [Peer] = []
    private var calls: [String: Int] = [:]
    private var received = Data()

    /// Finds a free port and leaves it closed.
    init() throws {
        let l = try NWListener(using: .loopbackOnly, on: .any)
        l.newConnectionHandler = { $0.cancel() }
        try Self.start(l, on: queue)
        port = Int(l.port!.rawValue)
        let gone = DispatchSemaphore(value: 0)
        l.stateUpdateHandler = { if case .cancelled = $0 { gone.signal() } }
        l.cancel()
        _ = gone.wait(timeout: .now() + 5)
    }

    func open() throws {
        let p = NWParameters.loopbackOnly
        p.allowLocalEndpointReuse = true
        let l = try NWListener(using: p, on: NWEndpoint.Port(rawValue: UInt16(port))!)
        l.newConnectionHandler = { [weak self] c in
            guard let self else { return }
            let peer = Peer(c)
            self.peers.append(peer)
            c.start(queue: self.queue)
            self.read(peer)
        }
        try Self.start(l, on: queue)
        listener = l
    }

    func shut() {
        queue.sync { listener?.cancel(); peers.forEach { $0.c.cancel() } }
    }

    /// The connections open now stay open and never speak again. New ones work.
    func freeze() { queue.sync { peers.forEach { $0.frozen = true } } }

    /// Drops every connection; new ones are welcome.
    func hangUp() { queue.sync { peers.forEach { $0.c.cancel() } } }

    func count(_ method: String) -> Int { queue.sync { calls[method, default: 0] } }
    /// Nobody has sent a byte.
    var silent: Bool { queue.sync { received.isEmpty } }
    var connections: Int { queue.sync { peers.count } }
    func heard(_ s: String) -> Bool { until(20) { self.received.range(of: Data(s.utf8)) != nil } }
    func wait(connections n: Int, timeout: TimeInterval) -> Bool { until(timeout) { self.peers.count >= n } }
    func wait(calls method: String, count: Int = 1, timeout: TimeInterval) -> Bool { until(timeout) { self.calls[method, default: 0] >= count } }

    private func until(_ timeout: TimeInterval, _ done: @escaping () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if queue.sync(execute: done) { return true }
            usleep(50_000)
        }
        return false
    }

    private static func start(_ l: NWListener, on queue: DispatchQueue) throws {
        let ready = DispatchSemaphore(value: 0)
        l.stateUpdateHandler = { s in
            switch s { case .ready, .failed: ready.signal(); default: break }
        }
        l.start(queue: queue)
        guard ready.wait(timeout: .now() + 5) == .success, case .ready = l.state else { throw NSError(domain: "FakeCore: can't listen", code: 1) }
    }

    // MARK: Protocol: a hello line, then `channel u32 | kind u8 | length u32 | payload` (little-endian)

    private func read(_ p: Peer) {
        p.c.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, done, error in
            guard let self else { return }
            if let data { self.received.append(data); p.buffer.append(data); if !self.mute { self.parse(p) } }
            if done || error != nil { p.c.cancel() } else { self.read(p) }
        }
    }

    private func parse(_ p: Peer) {
        if !p.framed {
            guard let nl = p.buffer.firstIndex(of: 0x0a) else { return }
            p.buffer = Data(p.buffer[p.buffer.index(after: nl)...])
            p.framed = true
            let methods = ["terminal.run", "terminal.list", "terminal.kill", "terminal.label", "terminal.attach",
                           "terminal.keep", "doc.get", "doc.set", "events.subscribe", "machine.exec"]
            let hello: [String: Any] = ["jsonrpc": "2.0", "id": 0, "result": ["core": ["id": "demo", "name": "my-box"], "framed": true,
                                                                            "generation": 1, "version": "0.1.14", "methods": methods] as [String: Any]]
            if !p.frozen { p.c.send(content: json(hello) + [0x0a], completion: .idempotent) }
        }
        while p.buffer.count >= 9 {
            let b = [UInt8](p.buffer.prefix(9))
            let length = Int(b[5]) | Int(b[6]) << 8 | Int(b[7]) << 16 | Int(b[8]) << 24
            guard p.buffer.count >= 9 + length else { return }
            let payload = Data(p.buffer.dropFirst(9).prefix(length))
            p.buffer = Data(p.buffer.dropFirst(9 + length))
            guard b[0..<4].allSatisfy({ $0 == 0 }), let call = try? JSONSerialization.jsonObject(with: payload) as? [String: Any],
                  let id = call["id"], let method = call["method"] as? String else { continue }
            calls[method, default: 0] += 1
            if p.frozen || unanswered.contains(method) { continue }
            answer(p, id, method)
        }
    }

    private func answer(_ p: Peer, _ id: Any, _ method: String) {
        let shell: [String: Any] = ["address": "t2", "state": "live", "title": "tail -f app.log", "cwd": "/home/dev/app", "cols": 80, "rows": 24]
        let agent: [String: Any] = ["address": "t1", "state": "live", "title": "Fix the login test", "cwd": "/home/dev/app", "cols": 80, "rows": 24,
                                    "status": ["state": status, "app": "claude-code"]]
        let result: [String: Any]
        switch method {
        case "events.subscribe": result = ["seq": 1, "channel": 1, "terminals": [agent, shell]]
        case "doc.get": result = ["value": ["spaces": [Any]()], "version": 1]
        case "machine.exec": result = ["code": 1, "stdout": "", "stderr": ""]
        case "terminal.read": result = ["text": status == "blocked" ? Self.dialog : "❯ \n"]
        case "terminal.attach":
            if ignoredAttaches > 0 { ignoredAttaches -= 1; return }
            result = ["channel": 7, "terminal": shell]
        default: result = [:]
        }
        let payload = json(["jsonrpc": "2.0", "id": id, "result": result])
        var f = Data([0, 0, 0, 0, 0])
        withUnsafeBytes(of: UInt32(payload.count).littleEndian) { f.append(contentsOf: $0) }
        p.c.send(content: f + payload, completion: .idempotent)
    }

    private static let dialog = """
        ⏺ Bash(npm test)
          ⎿  Waiting…

        \(String(repeating: "─", count: 80))
         Bash command
         Run the test suite

        \(String(repeating: "╌", count: 80))
         npm test
        \(String(repeating: "╌", count: 80))

         Do you want to proceed?
         ❯ 1. Yes
           2. Yes, and always allow access to /home/dev/app from this project
           3. No

         tab to amend · esc to cancel
        """

    private func json(_ o: Any) -> Data { (try? JSONSerialization.data(withJSONObject: o)) ?? Data() }
}
