import Foundation

/// Cards and pictures already loaded, by core id and card id: `<root>/<core>/<card>/<file>`.
/// Over the limit, the cards that weren't looked at for the longest go first, whole.
public struct ReviewCache: Sendable {
    let root: URL
    let limit: Int

    public init(root: URL, limit: Int = 100 * 1024 * 1024) { self.root = root; self.limit = limit }

    // Core and card ids name folders, and neither comes from this app.
    private func folder(_ core: String) -> URL? {
        guard (1...100).contains(core.utf8.count), core.utf8.allSatisfy({ ReviewField.isAlphanumeric($0) || $0 == UInt8(ascii: "-") }) else { return nil }
        return root.appendingPathComponent(core)
    }
    private func folder(_ core: String, _ card: String) -> URL? {
        ReviewCard.isID(card) ? folder(core)?.appendingPathComponent(card) : nil
    }

    /// - Parameter file: `card.json`, an image's name from a checked card, or its thumbnail's.
    func data(_ file: String, core: String, card: String) -> Data? {
        guard let folder = folder(core, card), let data = try? Data(contentsOf: folder.appendingPathComponent(file)) else { return nil }
        touch(folder)
        return data
    }

    func store(_ data: Data, as file: String, core: String, card: String) {
        guard let folder = folder(core, card) else { return }
        let url = folder.appendingPathComponent(file)
        // Best effort: without it, the file is only loaded again.
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        #if os(iOS)
        try? data.write(to: url, options: [.atomic, .completeFileProtection])     // pictures can show private work
        #else
        try? data.write(to: url, options: .atomic)
        #endif
        touch(folder)
        trim(keeping: folder)
    }

    func remove(_ file: String, core: String, card: String) {
        guard let folder = folder(core, card) else { return }
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(file))
    }

    func remove(core: String, card: String) {
        guard let folder = folder(core, card) else { return }
        try? FileManager.default.removeItem(at: folder)
    }

    /// Everything from one core.
    func remove(core: String) {
        guard let folder = folder(core) else { return }
        try? FileManager.default.removeItem(at: folder)
    }

    /// Drops the core's cards that aren't among `cards`.
    func keep(only cards: Set<String>, core: String) {
        guard let folder = folder(core) else { return }
        for card in contents(folder) where !cards.contains(card.lastPathComponent) { try? FileManager.default.removeItem(at: card) }
    }

    private func touch(_ folder: URL) {
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: folder.path)
    }

    private func trim(keeping current: URL) {
        var cards: [(url: URL, used: Date, size: Int)] = []
        for core in contents(root) {
            for card in contents(core) {
                let used = (try? card.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                cards.append((card, used, size(of: card)))
            }
        }
        var total = cards.reduce(0) { $0 + $1.size }
        for card in cards.sorted(by: { $0.used < $1.used }) where total > limit && card.url.lastPathComponent != current.lastPathComponent {
            try? FileManager.default.removeItem(at: card.url)
            total -= card.size
        }
    }

    private func contents(_ folder: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
    }

    private func size(of folder: URL) -> Int {
        let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey])
        return (files?.allObjects as? [URL] ?? []).reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) }
    }
}
