#if DEBUG
import Foundation
import HerdrKit

/// Demo review cards: the mock cards HerdrKit's tests use, read from this checkout by a
/// simulator build, through a stand-in for the machine. Nothing is bundled.
///
/// HERDR_DEMO_REVIEWS picks what there is: "1" (three cards), "many" (six, one answered), "long" (60), "styles" (a thousand changes of style in each card's text), "ended" (the first card's agent has exited),
/// "answered" (three, all answered), "empty", "newer" (an index for a newer app), "slow", "offline", "unloaded" (offline, nothing
/// saved), or what's wrong with every card: "cut", "missing", "deleted", "unreadable". Unset: no index.
///
/// HERDR_DEMO_ANSWER picks how answering goes: "elsewhere" (another phone is a moment faster, with a comment), "elsewhere-long" (a comment that turns around at its end), "elsewhere-approved" (with an approval), "dialog" (the core
/// refuses the first message: the agent has a dialog up), "no-reply" (to the message), "save-no-reply" (to the first
/// save, which did work), "later" (another agent runs in the terminal now), "no-status" (the agent reports none), "slow". Unset: it works.
/// HERDR_DEMO_ANSWER_LOG: a file on the Mac that gets a line of JSON for each call to save an answer, answer saved and message typed.
enum DemoReviews {
    private static let mode = ProcessInfo.processInfo.environment["HERDR_DEMO_REVIEWS"] ?? ""
    static let reachable = mode != "unloaded"
    /// Seconds until the connection is lost: "offline" leaves time to open a card first.
    static let dropsAfter: Double? = ["offline": 12, "unloaded": 0.5][mode]
    private static let started = Date()

    private struct Mock { var folder: String, terminal: String, minutesAgo: Int, answered = false, copy = "" }
    private static var mocks: [Mock] {
        let three = [Mock(folder: "change", terminal: "t16", minutesAgo: 12), Mock(folder: "question", terminal: "t4", minutesAgo: 25),
                     Mock(folder: "report", terminal: "t14", minutesAgo: 48)]
        switch mode {
        case "", "empty": return []
        case "many":
            return three + [Mock(folder: "change", terminal: "t18", minutesAgo: 50, copy: "-2"), Mock(folder: "report", terminal: "t18", minutesAgo: 55, copy: "-2"),
                            Mock(folder: "question", terminal: "t18", minutesAgo: 58, answered: true, copy: "-2")]
        case "long": return (0..<60).map { Mock(folder: "report", terminal: "t14", minutesAgo: 10 + $0, copy: "-\($0)") }
        case "ended": return [Mock(folder: "change", terminal: "t17", minutesAgo: 12)]
        case "answered": return three.map { var m = $0; m.answered = true; return m }
        default: return three
        }
    }

    private static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appending(path: "Packages/HerdrKit/Tests/HerdrKitTests/Fixtures/reviews")

    private static func json(_ mock: Mock) -> [String: JSONValue] {
        var card = (try? JSONValue.parse(Data(contentsOf: fixtures.appending(path: "\(mock.folder)/card.json"))))?.object ?? [:]
        card["id"] = .string((card["id"]?.string ?? mock.folder) + mock.copy)
        if mode == "long" { card["title"] = .string("Report\(mock.copy)") }
        card["terminal"] = .string(mock.terminal)
        card["created"] = .number((started.timeIntervalSince1970 - Double(mock.minutesAgo) * 60).rounded())
        if mode == "unreadable" { card["v"] = 2 }
        if mode == "styles" { card["blocks"] = [["type": "text", "md": .string("Styled: " + String(repeating: "*a* ", count: 990))]] }
        return card
    }

    static func id(_ folder: String) -> String { json(Mock(folder: folder, terminal: "", minutesAgo: 0))["id"]?.string ?? folder }

    static var index: JSONValue {
        if mode.isEmpty { return .null }
        return ["v": .number(mode == "newer" ? 2 : 1), "cards": .array(mocks.map { mock in
            var entry = json(mock).filter { ["id", "title", "kind", "terminal", "created"].contains($0.key) }
            entry["state"] = .string(mock.answered || answered.contains(entry["id"]?.string ?? "") ? "answered" : "waiting")
            return .object(entry)
        })]
    }

    static let link = ReviewLink { argv in
        try await Task.sleep(for: .seconds(mode == "slow" ? 10 : 0.05))
        func done(_ code: Int, _ out: Data = Data()) -> ExecResult { ExecResult(code: code, stdout: out, stderr: Data(), timedOut: false) }
        switch argv[0] {
        case "printenv": return done(0, Data("/home/dev\n".utf8))
        case "test": return done(file(argv[2]) == nil ? 1 : 0)
        case "dd":
            var options: [String: String] = [:]
            for a in argv.dropFirst() {
                let parts = a.split(separator: "=", maxSplits: 1).map(String.init)
                options[parts[0]] = parts[1]
            }
            guard let data = file(options["if"] ?? ""), let size = Int(options["bs"] ?? ""), let skip = Int(options["skip"] ?? "") else { return done(1) }
            return done(0, Data(data.dropFirst(size * skip).prefix(size)))
        default: return done(127)
        }
    }

    /// What `/home/dev/.local/share/herdr/reviews/<id>/<name>` holds.
    private static func file(_ path: String) -> Data? {
        let parts = path.split(separator: "/").map(String.init)
        guard path.hasPrefix("/home/dev/.local/share/herdr/reviews/"), parts.count == 8, mode != "deleted",
              let mock = mocks.first(where: { json($0)["id"]?.string == parts[6] }) else { return nil }
        if parts[7] == "card.json" { return try? JSONEncoder().encode(JSONValue.object(json(mock))) }
        if mode == "missing" { return nil }
        let data = try? Data(contentsOf: fixtures.appending(path: "\(mock.folder)/\(parts[7])"))
        return mode == "cut" ? data.map { Data($0.prefix($0.count / 2)) } : data
    }

    // MARK: Answers

    private static let answering = ProcessInfo.processInfo.environment["HERDR_DEMO_ANSWER"] ?? ""
    private static var answered: Set<String> = []
    /// The `answer.json` files, by card.
    private static var saved: [String: Data] = [:]
    private static var calls = 0, messages = 0

    static func markAnswered(_ card: String) { answered.insert(card) }

    /// The machine's side of saving and reading an answer, and of asking when a program started.
    @MainActor static func run(_ argv: [String], input: Data?) async throws -> ExecResult {
        guard argv.count > 4 else {
            try await Task.sleep(for: .milliseconds(100))
            // An hour ago, before any mock card; or a minute from now.
            return printed(String(Int(started.timeIntervalSince1970) + (answering == "later" ? 60 : -3600)))
        }
        let card = argv[4]
        guard let input else { return there(card) ?? json(["k": "none"]) }
        calls += 1
        log("save", String(decoding: input, as: UTF8.self))
        if answering.hasPrefix("elsewhere"), answering != "elsewhere-approved" {
            let long = "Looks good, and thank you for the pictures. " + String(repeating: "The totals are right on the cart page and in the summary. ", count: 8) + "But don't ship it before Monday."
            let text = answering == "elsewhere-long" ? long : "Looks good, but wait for Monday."
            saved[card] = Data(#"{"verdict": "comment", "text": "\#(text)", "at": \#(Int(started.timeIntervalSince1970) - 120)}"#.utf8)
        }
        if answering == "elsewhere-approved" { saved[card] = Data(#"{"verdict": "approve", "text": "", "at": \#(Int(started.timeIntervalSince1970) - 120)}"#.utf8) }
        let earlier = there(card)
        if earlier == nil {
            saved[card] = input
            log("saved", String(decoding: input, as: UTF8.self))
        }
        try await Task.sleep(for: .milliseconds(answering == "slow" ? 3000 : 400))
        if answering == "save-no-reply", calls == 1 { throw HerdrError(kind: "timeout", message: "no answer") }
        return earlier ?? json(["k": "saved"])
    }

    private static func there(_ card: String) -> ExecResult? {
        saved[card].map { json(["k": "there", "answer": .string(String(decoding: $0, as: UTF8.self))]) }
    }
    private static func json(_ value: JSONValue) -> ExecResult { printed(value.jsonString) }
    private static func printed(_ s: String) -> ExecResult { ExecResult(code: 0, stdout: Data(s.utf8), stderr: Data(), timedOut: false) }

    /// `terminal.get`: a demo terminal, with the program in front of it.
    static func terminal(_ address: String, in terminals: [String: TerminalRecord]) throws -> TerminalRecord {
        guard var raw = terminals[address]?.raw else { throw HerdrError(kind: "not_found", message: "no terminal \(address)") }
        raw["foreground"]["pid"] = 4242
        if answering == "no-status" { raw["status"] = .null }
        return TerminalRecord(raw: raw)
    }

    /// Called for each message on its way to an agent; throws if it doesn't arrive.
    @MainActor static func told(_ address: String, _ message: String) async throws {
        messages += 1
        log("typed", message)
        try await Task.sleep(for: .milliseconds(300))
        if answering == "dialog", messages == 1 { throw HerdrError(kind: "blocked", message: "the program is waiting on a dialog") }
        if answering == "no-reply" { throw HerdrError(kind: "timeout", message: "no answer") }
    }

    private static func log(_ what: String, _ text: String) {
        guard let path = ProcessInfo.processInfo.environment["HERDR_DEMO_ANSWER_LOG"] else { return }
        let line = JSONValue.object([what: .string(text)]).jsonString + "\n"
        let old = (try? Data(contentsOf: URL(fileURLWithPath: path))) ?? Data()
        try? (old + Data(line.utf8)).write(to: URL(fileURLWithPath: path))
    }
}
#endif
