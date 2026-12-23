import Foundation
import ImageIO
import Testing
@testable import HerdrKit

/// A machine with a home folder and files, that answers the programs the loader runs.
private final class Box: @unchecked Sendable {
    private let lock = NSLock()
    private var files: [String: Data] = [:]
    private var log: [[String]] = []
    private var running = 0
    private(set) var mostRunning = 0
    /// Changes an answer, or throws instead.
    var tamper: (@Sendable ([String], ExecResult) throws -> ExecResult)?
    var delay: Duration = .zero

    static let home = "/home/dev"
    func put(_ data: Data, _ file: String, card: String) { lock.withLock { files["\(Self.home)/.local/share/herdr/reviews/\(card)/\(file)"] = data } }
    func remove(_ file: String, card: String) { lock.withLock { files["\(Self.home)/.local/share/herdr/reviews/\(card)/\(file)"] = nil } }
    var calls: [[String]] { lock.withLock { log } }
    /// The files read, in order, each once.
    var reads: [String] {
        calls.filter { $0[0] == "dd" }.map { String($0[1].split(separator: "/").last!) }.reduce(into: []) { if $0.last != $1 { $0.append($1) } }
    }

    var link: ReviewLink {
        ReviewLink { [self] argv in
            lock.withLock { log.append(argv); running += 1; mostRunning = max(mostRunning, running) }
            defer { lock.withLock { running -= 1 } }
            try await Task.sleep(for: delay)
            let r = lock.withLock { answer(argv) }
            return try tamper?(argv, r) ?? r
        }
    }

    private func answer(_ argv: [String]) -> ExecResult {
        func done(_ code: Int, _ out: Data = Data()) -> ExecResult { ExecResult(code: code, stdout: out, stderr: Data(), timedOut: false) }
        switch argv[0] {
        case "printenv": return done(0, Data((Self.home + "\n").utf8))
        case "test": return done(files[argv[2]] == nil ? 1 : 0)
        case "dd":
            var o: [String: String] = [:]
            for a in argv.dropFirst() { let p = a.split(separator: "=", maxSplits: 1); o[String(p[0])] = String(p[1]) }
            guard let f = files[o["if"]!] else { return done(1) }
            return done(0, f.dropFirst(Int(o["skip"]!)! * Int(o["bs"]!)!).prefix(Int(o["bs"]!)!))
        default: return done(127)
        }
    }
}

@Suite struct ReviewLoaderTests {
    private static let fixtures = Bundle.module.resourceURL!.appendingPathComponent("Fixtures/reviews")
    private let box = Box()
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("review-tests-\(UUID().uuidString)")
    private let place: ReviewLoader.Place
    private let json: Data, png: Data

    init() throws {
        json = try Data(contentsOf: Self.fixtures.appendingPathComponent("change/card.json"))
        png = try Data(contentsOf: Self.fixtures.appendingPathComponent("change/after.png"))
        place = .init(core: "c0ffee42", card: try ReviewCard(data: json).id)
        box.put(json, "card.json", card: place.card)
        box.put(png, "after.png", card: place.card)
    }

    private func loader(limit: Int = 100 << 20) -> ReviewLoader { ReviewLoader(cache: ReviewCache(root: root, limit: limit)) }

    private func error(_ body: () async throws -> some Any) async -> ReviewLoadError? {
        do { _ = try await body(); return nil } catch { return error as? ReviewLoadError ?? .failed("\(error)") }
    }

    /// A PNG of `size` bytes: the real one with a chunk of filler before its end.
    private func png(of size: Int) -> Data {
        let filler = size - png.count - 12, end = png.count - 12
        var length = UInt32(filler).bigEndian
        return png[..<end] + Data(bytes: &length, count: 4) + Data("teSt".utf8) + Data(count: filler + 4) + png[end...]
    }

    // MARK: Cards

    @Test func aCardIsReadOnceAndThenOpensOffline() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let loader = loader()
        #expect(await error { try await loader.card(at: place, link: nil) } == .offline)
        #expect(try await loader.card(at: place, link: box.link).title == "Checkout totals update instantly")
        let calls = box.calls.count
        _ = try await loader.card(at: place, link: box.link)
        #expect(box.calls.count == calls)
        // Also after a restart, and only for that core.
        #expect(try await self.loader().card(at: place, link: nil).id == place.card)
        #expect(await error { try await loader.card(at: .init(core: "0ddba11", card: place.card), link: nil) } == .offline)
    }

    @Test func pathsAreSingleArguments() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try await loader().card(at: place, link: box.link)
        #expect(box.calls == [["printenv", "HOME"],
                              ["dd", "if=/home/dev/.local/share/herdr/reviews/\(place.card)/card.json", "bs=524288", "skip=0", "count=1"]])
        for id in ["../x", "a b", "", "$(id)"] {
            #expect(await error { try await loader().card(at: .init(core: "c", card: id), link: box.link) } == .unreadable("not a card id"))
        }
        #expect(box.calls.count == 2)
    }

    @Test func cardsThatCantBeShown() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let loader = loader()
        #expect(await error { try await loader.card(at: .init(core: "c", card: "gone"), link: box.link) } == .deleted)
        for (id, text, reason) in [("newer", #"{"v":2}"#, "v: 2 is newer than this version can read (1)"), ("broken", "{", "card.json: not valid JSON")] {
            box.put(Data(text.utf8), "card.json", card: id)
            #expect(await error { try await loader.card(at: .init(core: "c", card: id), link: box.link) } == .unreadable(reason))
        }
        box.put(json, "card.json", card: "another")
        #expect(await error { try await loader.card(at: .init(core: "c", card: "another"), link: box.link) } == .unreadable("id: is another card's"))
        box.put(Data(count: ReviewLimits.cardBytes + 1), "card.json", card: "big")
        #expect(await error { try await loader.card(at: .init(core: "c", card: "big"), link: box.link) } == .tooBig)
        // There, but it can't be opened.
        box.tamper = { argv, r in argv[0] == "dd" ? ExecResult(code: 1, stdout: Data(), stderr: Data(), timedOut: false) : r }
        #expect(await error { try await loader.card(at: place, link: box.link) } == .failed("card.json can't be read there"))
    }

    @Test func aDeletedCardIsForgotten() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let loader = loader()
        _ = try await loader.card(at: place, link: box.link)
        #expect(try await loader.isThere(place, link: box.link))
        box.remove("card.json", card: place.card)
        #expect(try await loader.isThere(place, link: box.link) == false)
        #expect(try await loader.card(at: place, link: nil).id == place.card, "still readable while it's open")
        await loader.forget(place)
        #expect(await error { try await loader.card(at: place, link: nil) } == .offline)
    }

    // MARK: Pictures

    @Test func picturesComeInPieces() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let loader = loader()
        // Up to the limit, and at an exact number of pieces, where one more empty read tells it's the end.
        for (size, reads) in [(ReviewLoader.piece - 1, 1), (ReviewLoader.piece, 2), (3 * ReviewLoader.piece + 5, 4), (ReviewLimits.imageBytes, 5)] {
            let big = png(of: size)
            #expect(big.count == size)
            box.put(big, "big\(size).png", card: place.card)
            let before = box.calls.filter { $0[0] == "dd" }.count
            #expect(try await loader.image("big\(size).png", at: place, link: box.link) == big)
            #expect(box.calls.filter { $0[0] == "dd" }.count - before == reads)
        }
        box.put(png(of: ReviewLimits.imageBytes + 1), "huge.png", card: place.card)
        #expect(await error { try await loader.image("huge.png", at: place, link: box.link) } == .tooBig)
    }

    @Test func aPartNeverPassesForTheWhole() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let loader = loader(), big = png(of: 2 * ReviewLoader.piece + 100)
        box.put(big, "big.png", card: place.card)
        func image() async -> ReviewLoadError? { await error { try await loader.image("big.png", at: place, link: box.link) } }
        // Cut on the machine, in one reply, or by the core.
        box.put(big.dropLast(40), "big.png", card: place.card)
        #expect(await image() == .cut)
        box.put(big, "big.png", card: place.card)
        box.tamper = { argv, r in var r = r; if argv.contains("skip=1") { r.stdout = r.stdout.dropLast(1000) }; return r }
        #expect(await image() == .cut)
        box.tamper = { argv, r in var r = r; if argv.contains("skip=1") { r.truncated = true }; return r }
        #expect(await image() == .cut)
        box.tamper = { argv, r in var r = r; if argv.contains("skip=1") { r.timedOut = true }; return r }
        #expect(await image() == .failed("the machine took too long"))
        box.tamper = { _, _ in throw HerdrError(kind: "timeout", message: "machine.exec timed out after 25 s") }
        #expect(await image() == .failed(ReviewLoadError.slow))
        box.tamper = { argv, r in if argv.contains("skip=1") { throw HerdrError.lost }; return r }
        #expect(await image() == .offline)
        // None of that was kept.
        #expect(await error { try await loader.image("big.png", at: place, link: nil) } == .offline)
        box.tamper = nil
        #expect(await image() == nil)
        #expect(await error { try await loader.image("nope.png", at: place, link: box.link) } == .missing)
    }

    @Test func thumbnails() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let loader = loader()
        #expect(try await loader.thumbnail(of: "after.png", at: place, link: box.link) == nil)
        let calls = box.calls.count
        #expect(try await loader.thumbnail(of: "after.png", at: place, link: box.link) == nil)
        #expect(box.calls.count == calls, "asked twice for a thumbnail that isn't there")
        // For a list, a picture that fits in one piece will do; a bigger one isn't loaded for that.
        #expect(try await loader.listImage("after.png", at: place, link: box.link) == png)
        box.put(png(of: ReviewLoader.piece + 1), "big.png", card: place.card)
        #expect(try await loader.listImage("big.png", at: place, link: box.link) == nil)
        let tried = box.calls.count
        #expect(try await loader.listImage("big.png", at: place, link: box.link) == nil)
        #expect(box.calls.count == tried, "fetched a piece of it again for the same list")
        // Once it was opened, the list has it too.
        _ = try await loader.image("big.png", at: place, link: box.link)
        #expect(try await loader.listImage("big.png", at: place, link: box.link) != nil)
        box.put(png, "thumbs/big2.png.jpg", card: place.card)
        #expect(try await loader.listImage("big2.png", at: place, link: box.link) == png)
        #expect(try await loader.thumbnail(of: "big2.png", at: place, link: nil) == png)
    }

    @Test func oneAtATimeMostUrgentFirst() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let loader = loader(), link = box.link, place = place
        box.delay = .milliseconds(30)
        for n in ["a", "b", "c"] { box.put(png, "\(n).png", card: place.card) }
        box.put(png, "thumbs/t.png.jpg", card: place.card)
        try await withThrowingTaskGroup(of: Void.self) { g in
            g.addTask { _ = try await loader.image("a.png", at: place, link: link) }
            try await Task.sleep(for: .milliseconds(20))
            g.addTask { _ = try await loader.image("b.png", at: place, link: link) }
            // Wanted twice, read once.
            g.addTask { _ = try await loader.image("a.png", at: place, link: link) }
            try await Task.sleep(for: .milliseconds(10))
            g.addTask { _ = try await loader.image("c.png", at: place, priority: .tapped, link: link) }
            g.addTask { _ = try await loader.thumbnail(of: "t.png", at: place, link: link) }
            try await g.waitForAll()
        }
        #expect(box.reads == ["a.png", "t.png.jpg", "c.png", "b.png"])
        #expect(box.mostRunning == 1)
    }

    @Test func leavingStopsTheLoadAndLetsTheNextOneIn() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let loader = loader(), link = box.link, place = place
        box.put(png(of: ReviewLimits.imageBytes), "big.png", card: place.card)
        _ = try await loader.card(at: place, link: link)
        box.delay = .milliseconds(30)
        let first = Task { try await loader.image("big.png", at: place, link: link) }
        try await Task.sleep(for: .milliseconds(10))
        let waiting = Task { try await loader.image("after.png", at: place, link: link) }
        try await Task.sleep(for: .milliseconds(10))
        waiting.cancel(); first.cancel()
        await #expect(throws: CancellationError.self) { try await waiting.value }
        await #expect(throws: (any Error).self) { try await first.value }
        #expect(box.calls.filter { $0[0] == "dd" }.count < 4)
        #expect(try await loader.image("after.png", at: place, link: link) == png)
    }

    // MARK: Cache

    @Test func theCacheDropsTheCardsLeftAloneLongest() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = ReviewCache(root: root, limit: 1000)
        for (i, id) in ["one", "two", "three"].enumerated() {
            cache.store(Data(count: 200), as: "card.json", core: "c", card: id)
            cache.store(Data(count: 100), as: "thumbs/a.png.jpg", core: "c", card: id)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: Double(i) * 10 - 100)],
                                                  ofItemAtPath: root.appendingPathComponent("c/\(id)").path)
        }
        #expect(cache.data("card.json", core: "c", card: "one") != nil)     // looked at again
        cache.store(Data(count: 300), as: "card.json", core: "d", card: "four")
        #expect(cache.data("card.json", core: "c", card: "two") == nil)
        #expect(cache.data("thumbs/a.png.jpg", core: "c", card: "two") == nil)
        for (core, id) in [("c", "one"), ("c", "three"), ("d", "four")] { #expect(cache.data("card.json", core: core, card: id) != nil) }
        // Names that aren't plain never become a path.
        for (core, id) in [("..", "one"), ("", "one"), ("c/d", "one"), ("c", ".."), ("c", "a/b")] {
            cache.store(Data(count: 1), as: "card.json", core: core, card: id)
            #expect(cache.data("card.json", core: core, card: id) == nil)
        }
    }

    @Test func cardsOffTheListAndRemovedMachinesGo() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = ReviewCache(root: root), loader = loader()
        for (core, card) in [("c", "one"), ("c", "two"), ("d", "one")] { cache.store(png, as: "a.png", core: core, card: card) }
        func has(_ core: String, _ card: String) -> Bool { cache.data("a.png", core: core, card: card) != nil }
        await loader.keep(only: ["two", "new"], core: "c")
        #expect(!has("c", "one") && has("c", "two") && has("d", "one"))
        await loader.keep(only: [], core: "..")
        await loader.forget(core: "")
        await loader.forget(core: "..")
        #expect(has("c", "two") && has("d", "one"))
        await loader.forget(core: "c")
        #expect(!has("c", "two") && has("d", "one"))
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("c").path))
    }

    @Test func aDamagedCacheIsReadAgain() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let loader = loader(), cache = ReviewCache(root: root)
        cache.store(Data("{".utf8), as: "card.json", core: place.core, card: place.card)
        cache.store(png.dropLast(5), as: "after.png", core: place.core, card: place.card)
        #expect(try await loader.card(at: place, link: box.link).id == place.card)
        #expect(try await loader.image("after.png", at: place, link: box.link) == png)
    }

    // MARK: Decoding

    private func encoded(_ type: String) throws -> Data {
        let source = try #require(CGImageSourceCreateWithData(png as CFData, nil)), image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let out = NSMutableData(), writer = try #require(CGImageDestinationCreateWithData(out, type as CFString, 1, nil))
        CGImageDestinationAddImage(writer, image, nil)
        #expect(CGImageDestinationFinalize(writer))
        return out as Data
    }

    @Test(arguments: ["public.png", "public.jpeg", "com.compuserve.gif", "public.heic"]) func cutPicturesAreNoticed(type: String) throws {
        let data = try encoded(type)
        #expect(ReviewImage.isWhole(data))
        #expect(try ReviewImage.decode(data, pixels: 20_000).width < 200)
        for kept in [data.count - 1, data.count - 20, data.count / 2, data.count / 10, 12, 3] {
            #expect(!ReviewImage.isWhole(data.prefix(kept)), "\(type) cut to \(kept) of \(data.count)")
        }
        #expect(throws: ReviewLoadError.cut) { try ReviewImage.decode(data.prefix(data.count / 2), pixels: 20_000) }
    }

    @Test func otherDataIsNoPicture() {
        for d in [Data(), Data("<svg/>".utf8), Data(count: 100), Data("RIFF\u{10}\0\0\0WEBPxx".utf8), Data([0xFF, 0xD8, 0xFF]), Data("GIF89a".utf8)] {
            #expect(!ReviewImage.isWhole(d))
        }
        #expect(ReviewImage.isWhole(Data("RIFF".utf8) + Data([8, 0, 0, 0]) + Data("WEBPabcd".utf8)))
    }

    @Test func aPictureTooBigForMemoryIsRefused() throws {
        // A PNG header that claims 60,000 × 60,000 pixels.
        var bomb = png
        let side = withUnsafeBytes(of: UInt32(60_000).bigEndian) { Data($0) }
        bomb.replaceSubrange(16..<24, with: side + side)
        #expect(throws: (any Error).self) { try ReviewImage.decode(bomb, pixels: 1_000_000) }
        let full = try ReviewImage.decode(png, pixels: 10_000_000)
        #expect((full.width, full.height) == (390, 520), "never scaled up")
    }

    // MARK: Home

    private func index(_ states: [String]) throws -> ReviewIndex {
        try ReviewIndex(json: ["v": 1, "cards": .array(states.enumerated().map { i, s in
            ["id": .string("c\(i)"), "title": "T", "kind": "report", "created": 1, "state": .string(s)]
        })])
    }

    @Test func theShelf() throws {
        func shelf(_ s: [String]) throws -> [Int] { let s = ReviewShelf(try index(s)); return [s.rows.count, s.waiting, s.hasMore ? 1 : 0] }
        #expect(ReviewShelf(nil).rows.isEmpty)
        #expect(try shelf([]) == [0, 0, 0])
        #expect(try shelf(["waiting", "waiting", "waiting"]) == [3, 3, 0])
        #expect(try shelf(["waiting", "answered"]) == [1, 1, 1])
        #expect(ReviewShelf(try index(["answered"])).onlyAnswered)
        #expect(!ReviewShelf(try index(["answered", "waiting"])).onlyAnswered)
        #expect(!ReviewShelf(try index([])).onlyAnswered)
        #expect(!ReviewShelf(nil).onlyAnswered)
        #expect(try shelf(["answered", "waiting", "waiting", "waiting", "waiting"]) == [3, 4, 1])
        #expect(ReviewShelf(try index(["answered", "waiting", "waiting"])).rows.map(\.id) == ["c1", "c2"])
    }

    @Test func theAgentOfACard() {
        func record(_ state: String, startedAt: Double?) -> [String: TerminalRecord] {
            ["t1": TerminalRecord(raw: ["address": "t1", "state": .string(state), "created_ms": startedAt.map { .number($0 * 1000) } ?? .null])]
        }
        #expect(ReviewAgent.address("t1", created: 5000, in: record("live", startedAt: 4000)) == "t1")
        #expect(ReviewAgent.address("t1", created: 5000, in: record("live", startedAt: nil)) == "t1")
        #expect(ReviewAgent.address("t1", created: 5000, in: record("finished", startedAt: 4000)) == nil)
        #expect(ReviewAgent.address("t1", created: 5000, in: record("live", startedAt: 9000)) == nil, "a later terminal with the same name")
        #expect(ReviewAgent.address("t2", created: 5000, in: record("live", startedAt: 4000)) == nil)
        #expect(ReviewAgent.address(nil, created: 5000, in: record("live", startedAt: 4000)) == nil)
    }
}
