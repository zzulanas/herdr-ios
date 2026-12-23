import SwiftUI
import UIKit
import HerdrKit

/// The review cards of the connected machine: its index, kept current, and the
/// cards and pictures, loaded when a screen asks for them.
@MainActor @Observable
final class ReviewStore {
    enum List: Equatable {
        case index(ReviewIndex)
        /// The whole index can't be read, usually because it needs a newer app.
        case unreadable(String)
    }

    /// By core id, so another machine's cards never show up under this one.
    private var lists: [String: List] = [:]
    /// The last read of the index failed, and why.
    private(set) var failure: String?

    /// This phone's answers and unsent comments.
    var replies = ReviewReplies() { didSet { if replies != oldValue { saveReplies() } } }
    /// What `answer.json` was found to hold, whoever wrote it. Nil inside: this version can't read it.
    var answers: [ReviewLoader.Place: ReviewAnswer?] = [:]

    @ObservationIgnored weak var app: AppStore?
    @ObservationIgnored private let loader: ReviewLoader
    @ObservationIgnored private let pictures = NSCache<NSString, UIImage>()
    /// Those still on screen after `pictures` let go of them, so they aren't decoded a second time.
    @ObservationIgnored private let shown = NSMapTable<NSString, UIImage>.strongToWeakObjects()
    @ObservationIgnored private let decoder = PictureDecoder()
    @ObservationIgnored private var decoding: [NSString: Task<UIImage, Error>] = [:]
    /// Cards on a screen, or under one: they keep their files until they are left.
    @ObservationIgnored private var open: Set<ReviewLoader.Place> = []
    @ObservationIgnored private var reading = false
    @ObservationIgnored private var readAgain = false
    /// Counts the reads of the index, and which of them the list is from.
    @ObservationIgnored private var reads = 0
    @ObservationIgnored private var lastRead = 0

    init() {
        var folder = URL.cachesDirectory.appending(path: "reviews")
        #if DEBUG
        // Every demo starts with nothing saved.
        if AppStore.isDemo { folder = URL.temporaryDirectory.appending(path: "reviews-\(UUID().uuidString)") }
        #endif
        loader = ReviewLoader(cache: ReviewCache(root: folder))
        pictures.totalCostLimit = 96 * 1024 * 1024
        loadReplies()
    }

    // MARK: The index

    /// Nil also for a core that doesn't say who it is: its cards could be taken for another's.
    var core: String? { app?.hello.flatMap { $0.coreID.isEmpty ? nil : $0.coreID } }
    var list: List? { core.flatMap { lists[$0] } }
    var index: ReviewIndex? { if case .index(let i) = list { i } else { nil } }
    func entry(_ place: ReviewLoader.Place) -> ReviewIndex.Entry? {
        guard case .index(let i) = lists[place.core] else { return nil }
        return i.cards.first { $0.id == place.card }
    }

    /// The cards listed for a core, as far as this phone knows.
    func ids(_ core: String) -> [String] {
        if case .index(let i) = lists[core] { i.cards.map(\.id) } else { [] }
    }

    /// Reads the index again. Calls during a read end in one more read.
    func refresh() {
        readAgain = true
        guard !reading else { return }
        reading = true
        Task {
            var retried = false
            while readAgain {
                readAgain = false
                if await !read(), !retried {
                    // Home says nothing about a failed read, so don't wait for the next change.
                    retried = true
                    try? await Task.sleep(for: .seconds(3))
                    readAgain = true
                }
            }
            reading = false
        }
    }

    /// False: it failed, though connected.
    func read() async -> Bool {
        guard let app, let core, app.phase == .connected else { return true }
        reads += 1
        let number = reads
        do {
            let doc = try await document(app)
            // A tap reads too: an answer that was overtaken by a newer one says nothing new.
            guard self.core == core, number > lastRead else { return true }
            lastRead = number
            let list: List
            do {
                let index = try ReviewIndex(json: doc)
                list = .index(index)
                let keep = Set(index.cards.map(\.id)).union(open.filter { $0.core == core }.map(\.card))
                Task { await loader.keep(only: keep, core: core) }
            } catch { list = .unreadable(error.localizedDescription) }
            if lists[core] != list { lists[core] = list }
            failure = nil
            return true
        } catch {
            if self.core == core {
                failure = (error as? HerdrError)?.kind == "timeout" ? "There was \(ReviewLoadError.slow)." : error.localizedDescription
            }
            return false
        }
    }

    private func document(_ app: AppStore) async throws -> JSONValue {
        #if DEBUG
        if AppStore.isDemo {
            if let delay = DemoReviews.dropsAfter {
                Task { try? await Task.sleep(for: .seconds(delay)); app.phase = .failed("Lost the connection to my-box") }
            }
            return DemoReviews.index
        }
        #endif
        return try await app.call("doc.get", ["name": .string(ReviewIndex.docName)])["value"]
    }

    // MARK: The connection

    /// Cards of this core can be loaded now.
    func isOnline(_ core: String) -> Bool {
        #if DEBUG
        if AppStore.isDemo, !DemoReviews.reachable { return false }
        #endif
        return app?.phase == .connected && self.core == core
    }

    private func link(_ core: String) -> ReviewLink? {
        guard isOnline(core) else { return nil }
        #if DEBUG
        if AppStore.isDemo { return DemoReviews.link }
        #endif
        return ReviewLink { [weak self] argv in
            guard let self else { throw CancellationError() }
            return try await self.run(argv, core)
        }
    }

    private func run(_ argv: [String], _ core: String) async throws -> ExecResult {
        guard let app, self.core == core else { throw HerdrError.notConnected }
        let result = try await app.exec(argv: argv, cwd: nil, on: nil, timeout: 20, input: nil)
        // The app may have moved to another machine meanwhile.
        guard self.core == core else { throw HerdrError.notConnected }
        return result
    }

    // MARK: Cards

    func card(_ place: ReviewLoader.Place) async throws -> ReviewCard {
        try await loader.card(at: place, link: link(place.core))
    }

    /// False only if the machine says so.
    func isGone(_ place: ReviewLoader.Place) async -> Bool {
        guard let link = self.link(place.core) else { return false }
        return (try? await loader.isThere(place, link: link)) == false
    }

    func opened(_ place: ReviewLoader.Place) { open.insert(place) }

    /// Its screen is closed. A card that was deleted, or left the list, goes from this phone too.
    func left(_ place: ReviewLoader.Place, gone: Bool) {
        open.remove(place)
        var unlisted = false
        if case .index(let index) = lists[place.core] { unlisted = !index.cards.contains { $0.id == place.card } }
        if gone || unlisted {
            answers[place] = nil
            replies.forget(place)
            Task { await loader.forget(place) }
        }
    }

    /// Call once a machine was removed, or another core answers for it: that core's cards and
    /// pictures go from this phone, unless a saved machine still is, or may be, the same box.
    func forget(core: String?) {
        guard let core, app?.machines.contains(where: { $0.lastCore == core }) != true else { return }
        lists[core] = nil
        answers = answers.filter { $0.key.core != core }
        replies.forget(core: core)
        pictures.removeAllObjects()
        Task { await loader.forget(core: core) }
    }

    // MARK: Pictures

    /// How many pixels a picture is decoded to.
    enum Size: Int { case row = 120_000, block = 2_500_000, full = 12_000_000 }

    /// A picture on its way: a small preview, then the real one or a reason.
    struct Picture {
        var image: UIImage?
        var isPreview = false
        var error: ReviewLoadError?
    }

    /// Something for a list row, or nil.
    func rowPicture(_ place: ReviewLoader.Place) async -> UIImage? {
        guard let card = try? await card(place) else { return nil }
        let first = card.blocks.lazy.compactMap { block -> String? in
            switch block {
            case .compare(_, let after, _): after
            case .image(let src, _, _): src
            case .facts, .text: nil
            }
        }.first
        guard let first else { return nil }
        return try? await cached(first, place, .row) { [loader] link in
            guard let data = try await loader.listImage(first, at: place, link: link) else { throw ReviewLoadError.missing }
            return data
        }
    }

    func load(_ name: String, at place: ReviewLoader.Place, _ update: (Picture) -> Void) async {
        var picture = Picture()
        if ready(key(name, place, .block)) == nil, let image = await preview(name, at: place), !Task.isCancelled {
            picture = Picture(image: image, isPreview: true)
            update(picture)
        }
        do {
            update(Picture(image: try await self.picture(name, at: place, size: .block, priority: .picture)))
        } catch {
            guard !Task.isCancelled, !(error is CancellationError) else { return }
            picture.error = error as? ReviewLoadError ?? .failed(error.localizedDescription)
            update(picture)
        }
    }

    /// The small version, if there is one.
    func preview(_ name: String, at place: ReviewLoader.Place) async -> UIImage? {
        guard let small = try? await loader.thumbnail(of: name, at: place, link: link(place.core)) else { return nil }
        return try? await decoder.decode(small, pixels: Size.block.rawValue)
    }

    func picture(_ name: String, at place: ReviewLoader.Place, size: Size, priority: ReviewLoader.Priority) async throws -> UIImage {
        try await cached(name, place, size) { [loader] link in
            try await loader.image(name, at: place, priority: priority, link: link)
        }
    }

    private func key(_ name: String, _ place: ReviewLoader.Place, _ size: Size) -> NSString {
        "\(place.core)/\(place.card)/\(name)/\(size)" as NSString
    }

    private func cached(_ name: String, _ place: ReviewLoader.Place, _ size: Size,
                        _ data: (ReviewLink?) async throws -> Data) async throws -> UIImage {
        let key = self.key(name, place, size)
        if let image = ready(key) { return image }
        let file = try await data(link(place.core))
        // Another view may have asked for the same one meanwhile.
        if let image = ready(key) { return image }
        if let running = decoding[key] { return try await running.value }
        let task = Task { [decoder] in try await decoder.decode(file, pixels: size.rawValue) }
        decoding[key] = task
        defer { decoding[key] = nil }
        let image = try await task.value
        pictures.setObject(image, forKey: key, cost: (image.cgImage?.bytesPerRow ?? 0) * (image.cgImage?.height ?? 0))
        shown.setObject(image, forKey: key)
        return image
    }

    private func ready(_ key: NSString) -> UIImage? { pictures.object(forKey: key) ?? shown.object(forKey: key) }

    /// One picture at a time: shrinking a big GIF or interlaced PNG needs all of it in memory, up to
    /// about 250 MB. `decode` has no `await` in it, so the actor finishes one before the next.
    private actor PictureDecoder {
        func decode(_ data: Data, pixels: Int) throws -> UIImage { UIImage(cgImage: try ReviewImage.decode(data, pixels: pixels)) }
    }

    #if DEBUG
    /// HERDR_DEBUG_OPEN=reviews | review:<fixture>
    func debugRoute(_ target: String) -> Route? {
        if target == "reviews" { return .reviews }
        guard let core, target.hasPrefix("review:") else { return nil }
        return .review(.init(core: core, card: DemoReviews.id(String(target.dropFirst("review:".count)))))
    }
    #endif
}

extension AppStore {
    /// The agent a card came from, if it still has its terminal here.
    func reviewAgent(_ terminal: String?, created: Int, core: String) -> String? {
        guard hello?.coreID == core else { return nil }
        return ReviewAgent.address(terminal, created: created, in: terminals)
    }
}

extension ReviewCard.Kind {
    var title: String {
        switch self {
        case .change: "Change"
        case .report: "Report"
        case .question: "Question"
        }
    }
    var symbol: String {
        switch self {
        case .change: "rectangle.on.rectangle"
        case .report: "chart.bar.doc.horizontal"
        case .question: "questionmark.bubble"
        }
    }
}

extension ReviewLoadError {
    /// Why a picture isn't shown.
    func picture(on machine: String) -> String {
        switch self {
        case .offline: "Not on this phone yet. It loads when \(machine) is connected."
        case .missing, .deleted: "This picture isn't on \(machine) any more."
        case .cut: "This picture is incomplete or damaged, so it isn't shown."
        case .tooBig: "This picture is too big to show."
        case .unreadable(let why), .failed(let why): "Couldn't load this picture: \(why)."
        }
    }
    /// `retry`, if that can help.
    func worthRetrying(_ retry: @escaping @MainActor () -> Void) -> (@MainActor () -> Void)? {
        if isWorthRetrying { return retry }
        return nil
    }
    var isWorthRetrying: Bool {
        switch self {
        case .failed, .cut: true
        case .offline, .deleted, .missing, .tooBig, .unreadable: false
        }
    }
}
