import Foundation

/// Why a card, or one of its pictures, can't be shown.
public enum ReviewLoadError: Error, Equatable, Sendable {
    /// No connection, and it isn't saved on this phone.
    case offline
    /// The card isn't on its machine any more.
    case deleted
    /// The card is there; this picture isn't.
    case missing
    /// The picture ends too early, or isn't one.
    case cut
    case tooBig
    /// The card isn't in a form this version reads, with the reason.
    case unreadable(String)
    /// Anything else, with what was said about it. Worth another try.
    case failed(String)

    /// Said when a call got no answer in time.
    public static let slow = "no answer in time, the connection may be slow"
}

/// Runs a program on the machine that holds the cards. Always an argument list, never a shell line.
public struct ReviewLink: Sendable {
    public let exec: @Sendable (_ argv: [String]) async throws -> ExecResult
    public init(exec: @escaping @Sendable (_ argv: [String]) async throws -> ExecResult) { self.exec = exec }
}

/// Reads cards and their pictures, from the cache or over the connection.
///
/// The terminal shares that connection and waits behind each reply, so files come one at a
/// time, in pieces of 512 KB: whatever the terminal has to say goes in between.
public actor ReviewLoader {
    static let piece = 512 * 1024

    /// Where a card is.
    public struct Place: Hashable, Sendable {
        public let core: String, card: String
        public init(core: String, card: String) { self.core = core; self.card = card }
    }

    /// What goes first when several files are wanted.
    public enum Priority: Int, Sendable { case card, thumbnail, tapped, picture }

    private let cache: ReviewCache
    /// The home folder on each core's machine.
    private var homes: [String: String] = [:]
    /// Pictures known to have no thumbnail.
    private var plain: Set<String> = []
    /// Pictures a list can't show, so it doesn't fetch a piece of them again each time it appears.
    private var notForLists: Set<String> = []

    public init(cache: ReviewCache) { self.cache = cache }

    // MARK: What the app asks for (link = nil: not connected)

    /// The card, from the cache if it's there: a published card never changes.
    public func card(at place: Place, link: ReviewLink?) async throws -> ReviewCard {
        if let card = cachedCard(place) { return card }
        guard ReviewCard.isID(place.card) else { throw ReviewLoadError.unreadable("not a card id") }
        guard let link else { throw ReviewLoadError.offline }
        return try await inTurn(.card) {
            if let card = cachedCard(place) { return card }
            let data: Data
            do { data = try await read("card.json", at: place, limit: ReviewLimits.cardBytes, link) }
            catch ReviewLoadError.missing { throw ReviewLoadError.deleted }
            let card = try parse(data, place)
            cache.store(data, as: "card.json", core: place.core, card: place.card)
            return card
        }
    }

    /// Whether a card is still on its machine.
    public func isThere(_ place: Place, link: ReviewLink) async throws -> Bool {
        guard ReviewCard.isID(place.card) else { return false }
        return try await exists(try await path("card.json", at: place, link), link)
    }

    /// Drops a card and its pictures from this phone.
    public func forget(_ place: Place) { cache.remove(core: place.core, card: place.card) }

    /// Everything of one core: its machine was removed from the app.
    public func forget(core: String) {
        cache.remove(core: core)
        homes[core] = nil
    }

    /// Drops the core's cards that aren't among `cards` from this phone.
    public func keep(only cards: Set<String>, core: String) { cache.keep(only: cards, core: core) }

    /// The small version of a picture; nil if the card has none, so the picture itself has to do.
    public func thumbnail(of image: String, at place: Place, link: ReviewLink?) async throws -> Data? {
        let file = ReviewCard.thumbnail(of: image), key = "\(place.core)/\(place.card)/\(image)"
        if let data = cachedImage(file, place) { return data }
        guard !plain.contains(key), let link else { return nil }
        return try await inTurn(.thumbnail) {
            if let data = cachedImage(file, place) { return data }
            guard let data = try await small(file, at: place, limit: ReviewLimits.imageBytes, link) else {
                plain.insert(key)
                return nil
            }
            cache.store(data, as: file, core: place.core, card: place.card)
            return data
        }
    }

    /// A picture at full size.
    public func image(_ image: String, at place: Place, priority: Priority = .picture, link: ReviewLink?) async throws -> Data {
        if let data = cachedImage(image, place) { return data }
        guard let link else { throw ReviewLoadError.offline }
        return try await inTurn(priority) {
            if let data = cachedImage(image, place) { return data }
            let data = try await read(image, at: place, limit: ReviewLimits.imageBytes, link)
            guard ReviewImage.isWhole(data) else { throw ReviewLoadError.cut }
            cache.store(data, as: image, core: place.core, card: place.card)
            return data
        }
    }

    /// Something small to show in a list: the thumbnail, or the picture if it fits in one piece.
    /// Nil: there is nothing small.
    public func listImage(_ image: String, at place: Place, link: ReviewLink?) async throws -> Data? {
        if let data = cachedImage(image, place) { return data }
        if let data = try await thumbnail(of: image, at: place, link: link) { return data }
        let key = "\(place.core)/\(place.card)/\(image)"
        guard !notForLists.contains(key), let link else { return nil }
        return try await inTurn(.thumbnail) {
            guard let data = try await small(image, at: place, limit: Self.piece - 1, link) else {
                notForLists.insert(key)
                return nil
            }
            cache.store(data, as: image, core: place.core, card: place.card)
            return data
        }
    }

    // MARK: Cache

    private func cachedCard(_ place: Place) -> ReviewCard? {
        cache.data("card.json", core: place.core, card: place.card).flatMap { try? parse($0, place) }
    }

    private func cachedImage(_ file: String, _ place: Place) -> Data? {
        guard let data = cache.data(file, core: place.core, card: place.card) else { return nil }
        if ReviewImage.isWhole(data) { return data }
        cache.remove(file, core: place.core, card: place.card)
        return nil
    }

    private func parse(_ data: Data, _ place: Place) throws -> ReviewCard {
        do {
            let card = try ReviewCard(data: data)
            guard card.id == place.card else { throw ReviewError(reason: "id: is another card's") }
            return card
        } catch let e as ReviewError { throw ReviewLoadError.unreadable(e.reason) }
    }

    // MARK: Reading over the connection

    private func path(_ file: String, at place: Place, _ link: ReviewLink) async throws -> String {
        // Without a folder of its own the core starts programs wherever it was started itself.
        if homes[place.core] == nil {
            let r = try await run(["printenv", "HOME"], link)
            let home = String(decoding: r.stdout, as: UTF8.self).trimmingCharacters(in: .newlines)
            guard r.code == 0, home.hasPrefix("/") else { throw ReviewLoadError.failed("the machine didn't say where its home folder is") }
            homes[place.core] = home
        }
        return "\(homes[place.core]!)/\(ReviewCard.folder(of: place.card))/\(file)"
    }

    /// The whole file, or why not.
    private func read(_ file: String, at place: Place, limit: Int, _ link: ReviewLink) async throws -> Data {
        if let data = try await pieces(of: file, at: place, limit: limit, link) { return data }
        guard try await exists(try await path(file, at: place, link), link) else { throw ReviewLoadError.missing }
        throw ReviewLoadError.failed("\(file) can't be read there")
    }

    /// The whole file; nil if it can't be opened. Throws rather than return a part of it.
    private func pieces(of file: String, at place: Place, limit: Int, _ link: ReviewLink) async throws -> Data? {
        let path = try await path(file, at: place, link)
        var data = Data()
        for n in 0... {
            try Task.checkCancellation()
            // dd is on every machine and reads one piece without a shell.
            let r = try await run(["dd", "if=\(path)", "bs=\(Self.piece)", "skip=\(n)", "count=1"], link)
            guard r.code == 0 else { return nil }
            data.append(r.stdout)
            if data.count > limit { throw ReviewLoadError.tooBig }
            if r.stdout.count < Self.piece { break }
        }
        return data
    }

    /// The whole picture, or nil if it's bigger than `limit`, damaged or not there.
    private func small(_ file: String, at place: Place, limit: Int, _ link: ReviewLink) async throws -> Data? {
        do { return try await pieces(of: file, at: place, limit: limit, link).flatMap { ReviewImage.isWhole($0) ? $0 : nil } }
        catch ReviewLoadError.tooBig { return nil }
    }

    private func exists(_ path: String, _ link: ReviewLink) async throws -> Bool {
        let code = try await run(["test", "-e", path], link).code
        guard code == 0 || code == 1 else { throw ReviewLoadError.failed("the machine can't look for the card") }
        return code == 0
    }

    private func run(_ argv: [String], _ link: ReviewLink) async throws -> ExecResult {
        do {
            let r = try await link.exec(argv)
            if r.timedOut { throw ReviewLoadError.failed("the machine took too long") }
            if r.truncated { throw ReviewLoadError.cut }
            return r
        } catch let e as HerdrError {
            if Task.isCancelled { throw CancellationError() }
            if ["not_connected", "lost", "closed"].contains(e.kind ?? "") { throw ReviewLoadError.offline }
            throw ReviewLoadError.failed(e.kind == "timeout" ? ReviewLoadError.slow : e.message)
        }
    }

    // MARK: One at a time

    private struct Waiter { let id: Int, priority: Priority, go: CheckedContinuation<Void, Error> }
    private var busy = false
    private var waiters: [Waiter] = []
    private var lastWaiter = 0

    private func inTurn<T: Sendable>(_ priority: Priority, _ body: () async throws -> T) async throws -> T {
        try Task.checkCancellation()
        if busy { try await wait(priority) }
        busy = true
        defer { next() }
        try Task.checkCancellation()
        return try await body()
    }

    private func wait(_ priority: Priority) async throws {
        lastWaiter += 1
        let id = lastWaiter
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (go: CheckedContinuation<Void, Error>) in
                if Task.isCancelled { go.resume(throwing: CancellationError()) }
                else { waiters.append(Waiter(id: id, priority: priority, go: go)) }
            }
        } onCancel: {
            Task { await self.stopWaiting(id) }
        }
    }

    private func stopWaiting(_ id: Int) {
        guard let i = waiters.firstIndex(where: { $0.id == id }) else { return }
        waiters.remove(at: i).go.resume(throwing: CancellationError())
    }

    /// Hands the turn to the first of the most urgent; `busy` stays set, so nobody slips in between.
    private func next() {
        guard let i = waiters.indices.min(by: { (waiters[$0].priority.rawValue, $0) < (waiters[$1].priority.rawValue, $1) }) else { busy = false; return }
        waiters.remove(at: i).go.resume()
    }
}
