#if DEBUG
import Foundation
import HerdrKit

/// Demo review cards: the mock cards HerdrKit's tests use, read from this checkout by a
/// simulator build, through a stand-in for the machine. Nothing is bundled.
///
/// HERDR_DEMO_REVIEWS picks what there is: "1" (three cards), "many" (six, one answered), "long" (60), "styles" (a thousand changes of style in each card's text), "ended" (the first card's agent has exited),
/// "answered" (three, all answered), "empty", "newer" (an index for a newer app), "slow", "offline", "unloaded" (offline, nothing
/// saved), or what's wrong with every card: "cut", "missing", "deleted", "unreadable". Unset: no index.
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
            entry["state"] = .string(mock.answered ? "answered" : "waiting")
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
}
#endif
