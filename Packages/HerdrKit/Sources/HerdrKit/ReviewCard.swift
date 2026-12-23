import CryptoKit
import Foundation

// Review cards: a short visual summary of finished work that an agent publishes
// with Tools/herdr-review and the phone shows. A card is untrusted input, so the
// only way to make one is to read and check its JSON.
//
// Tools/herdr-review has the same rules in Python, down to the wording of each
// reason. Change both together: the fixtures in Tests/…/Fixtures/reviews hold
// them to it.

/// Why a card, index entry or answer was refused, such as
/// `blocks[2].src: must be a plain file name …`.
public struct ReviewError: Error, Equatable, LocalizedError {
    public let reason: String
    public var errorDescription: String? { reason }
}

public struct ReviewCard: Equatable, Sendable {
    public enum Kind: String, Sendable { case change, report, question }

    public enum Block: Equatable, Sendable {
        case compare(before: String, after: String, caption: String?)
        case image(src: String, alt: String?, caption: String?)
        case facts([Fact])
        /// Markdown, not looked into here: whoever draws it must not load images from it,
        /// and may open only the links `Link.host(of:)` accepts.
        case text(String)
    }

    public struct Fact: Equatable, Sendable {
        public let label: String, value: String
    }

    public struct Link: Equatable, Sendable {
        public let title: String
        public let url: URL
        /// Shown beside the title, so it's clear where the link goes.
        public let host: String
    }

    public static let version = 1

    /// What a push calls a card: its id has words of its title in it, which a push may have to
    /// leave out. The notifier makes the same hash (`card_ref`).
    public static func ref(_ id: String) -> String {
        SHA256.hash(data: Data(id.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }
    static func isRef(_ s: String) -> Bool {
        s.utf8.count == 16 && s.utf8.allSatisfy { (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) || (UInt8(ascii: "a")...UInt8(ascii: "f")).contains($0) }
    }

    /// An id becomes a folder name, so nothing but a-z, 0-9 and "-".
    public static func isID(_ s: String) -> Bool {
        (1...100).contains(s.utf8.count) && !s.hasPrefix("-") && s.utf8.allSatisfy {
            ReviewField.isAlphanumeric($0) && !(UInt8(ascii: "A")...UInt8(ascii: "Z")).contains($0) || $0 == UInt8(ascii: "-")
        }
    }

    public let id: String
    public let title: String
    public let summary: String
    public let kind: Kind
    /// Without the types this version doesn't know.
    public let blocks: [Block]
    public let links: [Link]
    /// The one decision the agent needs. Always there on a question.
    public let ask: String?
    /// The terminal it was published from, on the machine that holds the card.
    public let terminal: String?
    /// Seconds since 1970.
    public let created: Int

    /// Reads the bytes of a `card.json`.
    public init(data: Data) throws {
        guard data.count <= ReviewLimits.cardBytes else {
            throw ReviewError(reason: "card.json: too big (\(data.count) bytes, limit \(ReviewLimits.cardBytes))")
        }
        guard let json = try? JSONValue.parse(data) else { throw ReviewError(reason: "card.json: not valid JSON") }
        try self.init(json: json)
    }

    public init(json: JSONValue) throws {
        let card = ReviewField(json, "")
        guard json.object != nil else { throw ReviewError(reason: "card.json: must be an object") }
        try card["v"].checkVersion()
        id = try card["id"].id()
        title = try card["title"].text(max: ReviewLimits.title, lines: 1)
        summary = try card["summary"].text(max: ReviewLimits.summary, lines: ReviewLimits.summaryLines)
        kind = try card["kind"].kind()
        blocks = try card["blocks"].list(max: ReviewLimits.blocks).compactMap { try $0.block() }
        links = try card["links"].list(max: ReviewLimits.links).map { try $0.link() }
        ask = try card["ask"].optionalText(max: ReviewLimits.ask, lines: nil)
        terminal = try card["terminal"].terminal()
        created = try card["created"].time()
        if kind == .question, ask == nil { throw card["ask"].error("a question card needs it") }
        if images.count > ReviewLimits.images {
            throw card["blocks"].error("too many images (\(images.count), limit \(ReviewLimits.images))")
        }
    }

    /// The image files it uses, each once, in order.
    public var images: [String] {
        var seen = Set<String>()
        return blocks.flatMap { block -> [String] in
            switch block {
            case .compare(let before, let after, _): [before, after]
            case .image(let src, _, _): [src]
            case .facts, .text: []
            }
        }.filter { seen.insert($0).inserted }
    }

    /// Its folder, from the home folder of the machine that holds it.
    public var folder: String { Self.folder(of: id) }
    public static func folder(of id: String) -> String { ".local/share/herdr/reviews/" + id }

    /// Where the small version of an image is, inside `folder`. Small images, and
    /// machines without a tool to shrink them, have none: load the original.
    public static func thumbnail(of image: String) -> String { "thumbs/\(image).jpg" }

    public var json: JSONValue {
        var o: [String: JSONValue] = [
            "v": .number(Double(Self.version)), "id": .string(id), "title": .string(title), "summary": .string(summary),
            "kind": .string(kind.rawValue), "blocks": .array(blocks.map(\.json)), "created": .number(Double(created)),
            "links": .array(links.map { ["title": .string($0.title), "url": .string($0.url.absoluteString)] }),
        ]
        o["ask"] = ask.map(JSONValue.string)
        o["terminal"] = terminal.map(JSONValue.string)
        return .object(o)
    }
}

extension ReviewCard.Block {
    fileprivate var json: JSONValue {
        var o: [String: JSONValue]
        switch self {
        case .compare(let before, let after, let caption):
            o = ["type": "compare", "before": .string(before), "after": .string(after)]
            o["caption"] = caption.map(JSONValue.string)
        case .image(let src, let alt, let caption):
            o = ["type": "image", "src": .string(src)]
            o["alt"] = alt.map(JSONValue.string)
            o["caption"] = caption.map(JSONValue.string)
        case .facts(let facts):
            o = ["type": "facts", "items": .array(facts.map { [.string($0.label), .string($0.value)] })]
        case .text(let md):
            o = ["type": "text", "md": .string(md)]
        }
        return .object(o)
    }
}

extension ReviewCard.Link {
    /// The host of a link that may be opened, or nil. Plain https only: no login,
    /// no characters that need escaping and one "#" at most (`URL` would rewrite them), nothing that makes the host look like another.
    public static func host(of url: String) -> String? {
        let punctuation = Set("-._~:/?#@!$&'()*+,;=%".utf8)
        guard url.utf8.count <= ReviewLimits.url, url.hasPrefix("https://"),
              url.utf8.allSatisfy({ ReviewField.isAlphanumeric($0) || punctuation.contains($0) }),
              url.utf8.count(where: { $0 == UInt8(ascii: "#") }) <= 1,
              url.split(separator: "%", omittingEmptySubsequences: false).dropFirst().allSatisfy({
                  $0.count >= 2 && $0.prefix(2).allSatisfy(\.isHexDigit)
              }) else { return nil }
        let authority = url.dropFirst("https://".count).prefix { !"/?#".contains($0) }
        let parts = authority.split(separator: ":", omittingEmptySubsequences: false)
        guard let host = parts.first, parts.count <= 2,
              parts.count == 1 || (1...5).contains(parts[1].count) && parts[1].allSatisfy({ ("0"..."9").contains($0) }),
              host.split(separator: ".", omittingEmptySubsequences: false).allSatisfy({ label in
                  !label.isEmpty && label.utf8.allSatisfy { ReviewField.isAlphanumeric($0) || $0 == UInt8(ascii: "-") }
              }) else { return nil }
        return String(host)
    }
}

/// The `herdr-reviews` document: which cards there are, newest first.
///
/// It can be read but not written back: `cards` leaves out what this version can't
/// read. To change the document, edit its raw JSON, as `Layout` does.
public struct ReviewIndex: Equatable, Sendable {
    public static let docName = "herdr-reviews"

    public enum State: String, Sendable { case waiting, answered }

    public struct Entry: Equatable, Identifiable, Sendable {
        public let id: String
        public let title: String
        public let kind: ReviewCard.Kind
        public let terminal: String?
        /// Seconds since 1970.
        public let created: Int
        public let state: State
    }

    public let cards: [Entry]
    /// Why entries were left out, one line each.
    public let problems: [String]

    /// Null, a document never written, is an empty index.
    public init(json: JSONValue) throws {
        guard !json.isNull else { cards = []; problems = []; return }
        guard json.object != nil else { throw ReviewError(reason: "index: must be an object") }
        let index = ReviewField(json, "")
        try index["v"].checkVersion()
        guard json["cards"].array != nil else { throw index["cards"].error("must be a list") }
        var cards: [Entry] = [], problems: [String] = [], seen = Set<String>()
        for field in try index["cards"].list(max: .max) {
            do {
                let entry = try field.entry()
                guard seen.insert(entry.id).inserted else { throw field["id"].error("listed twice") }
                cards.append(entry)
            } catch let error as ReviewError {
                problems.append(error.reason)
            }
        }
        self.cards = cards
        self.problems = problems
    }
}

/// `answer.json`, saved in the card's folder.
public struct ReviewAnswer: Equatable, Sendable {
    public enum Verdict: String, Codable, Sendable { case approve, comment }

    public let verdict: Verdict
    /// Empty if nothing was written. A comment always has text.
    public let text: String
    /// Seconds since 1970.
    public let at: Int

    public init(verdict: Verdict, text: String = "", at: Date = .now) throws {
        try self.init(json: ["verdict": .string(verdict.rawValue), "text": .string(text),
                             "at": .number(at.timeIntervalSince1970.rounded(.down))])
    }

    public init(json: JSONValue) throws {
        guard json.object != nil else { throw ReviewError(reason: "answer.json: must be an object") }
        let answer = ReviewField(json, "")
        guard let verdict = Verdict(rawValue: try answer["verdict"].string()) else {
            throw answer["verdict"].error("must be approve or comment")
        }
        self.verdict = verdict
        text = try answer["text"].optionalText(max: ReviewLimits.answer, lines: nil) ?? ""
        at = try answer["at"].time()
        if verdict == .comment, text.isEmpty { throw answer["text"].error("a comment needs it") }
    }

    public var json: JSONValue {
        ["verdict": .string(verdict.rawValue), "text": .string(text), "at": .number(Double(at))]
    }
}

// Through JSONValue, so decoding runs the same checks with the same reasons.
extension ReviewCard: Codable {
    public init(from decoder: any Decoder) throws { try self.init(json: JSONValue(from: decoder)) }
    public func encode(to encoder: any Encoder) throws { try json.encode(to: encoder) }
}
extension ReviewIndex: Decodable {
    public init(from decoder: any Decoder) throws { try self.init(json: JSONValue(from: decoder)) }
}
extension ReviewAnswer: Codable {
    public init(from decoder: any Decoder) throws { try self.init(json: JSONValue(from: decoder)) }
    public func encode(to encoder: any Encoder) throws { try json.encode(to: encoder) }
}

/// The same numbers as in Tools/herdr-review. Text is counted in Unicode scalars, as Python does.
public enum ReviewLimits {
    public static let cardBytes = 64 * 1024
    public static let imageBytes = 2 * 1024 * 1024
    public static let totalImageBytes = 10 * 1024 * 1024
    public static let images = 12
    public static let blocks = 30
    public static let facts = 20
    public static let links = 10
    static let title = 120, summary = 400, summaryLines = 4, ask = 300, caption = 200
    static let markdown = 4000, factLabel = 60, factValue = 200, linkTitle = 100, url = 1000, answer = 4000
}

/// One value in a card, and where it is, for the reason if it's refused.
struct ReviewField {
    let value: JSONValue, path: String
    init(_ value: JSONValue, _ path: String) { self.value = value; self.path = path }

    subscript(key: String) -> ReviewField { ReviewField(value[key], path.isEmpty ? key : "\(path).\(key)") }

    func error(_ why: String) -> ReviewError { ReviewError(reason: "\(path): \(why)") }

    static func isAlphanumeric(_ c: UInt8) -> Bool {
        switch c {
        case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "0")...UInt8(ascii: "9"): true
        default: false
        }
    }

    // MARK: Plain values

    func string() throws -> String {
        guard !value.isNull else { throw error("missing") }
        guard let s = value.string else { throw error("must be text") }
        return s
    }

    /// Text to show, with invisible and reordering characters written out.
    func text(max: Int, lines: Int?) throws -> String {
        let s = AgentDialog.visible(try string())
        if Self.isBlank(s) { throw error("is empty") }
        let count = s.unicodeScalars.count
        if count > max { throw error("too long (\(count) characters, limit \(max))") }
        let lineCount = s.unicodeScalars.count { $0 == "\n" } + 1
        if let lines, lineCount > lines {
            throw error(lines == 1 ? "must be one line" : "too many lines (\(lineCount), limit \(lines))")
        }
        return s
    }

    /// Nil when it's left out or blank.
    func optionalText(max: Int, lines: Int?) throws -> String? {
        if value.isNull { return nil }
        if Self.isBlank(AgentDialog.visible(try string())) { return nil }
        return try text(max: max, lines: lines)
    }

    private static func isBlank(_ s: String) -> Bool {
        s.unicodeScalars.allSatisfy { $0 == "\n" || $0.properties.generalCategory == .spaceSeparator }
    }

    /// The items; none when it's left out.
    func list(max: Int) throws -> [ReviewField] {
        if value.isNull { return [] }
        guard let items = value.array else { throw error("must be a list") }
        if items.count > max { throw error("too many (\(items.count), limit \(max))") }
        return items.enumerated().map { ReviewField($1, "\(path)[\($0)]") }
    }

    private func whole() -> Int? {
        guard let n = value.double, n.rounded() == n, abs(n) <= 1e15 else { return nil }
        return Int(n)
    }

    func checkVersion() throws {
        guard !value.isNull else { throw error("missing") }
        guard let v = whole(), v >= ReviewCard.version else { throw error("must be \(ReviewCard.version)") }
        if v > ReviewCard.version { throw error("\(v) is newer than this version can read (\(ReviewCard.version))") }
    }

    func time() throws -> Int {
        guard !value.isNull else { throw error("missing") }
        guard let t = whole(), (1...253_402_300_799).contains(t) else { throw error("must be a time in whole seconds since 1970") }
        return t
    }

    // MARK: Parts of a card

    func id() throws -> String {
        let s = try string()
        guard ReviewCard.isID(s) else { throw error("not a card id") }
        return s
    }

    func kind() throws -> ReviewCard.Kind {
        guard let kind = ReviewCard.Kind(rawValue: try string()) else { throw error("must be change, report or question") }
        return kind
    }

    func terminal() throws -> String? {
        if value.isNull { return nil }
        let s = try string()
        guard (1...64).contains(s.utf8.count), s.utf8.allSatisfy({ Self.isAlphanumeric($0) || "._/-".utf8.contains($0) }) else {
            throw error("not a terminal address")
        }
        return s
    }

    /// A file in the card's own folder: no path, nothing hidden, an image by its name.
    private func image() throws -> String {
        let s = try string()
        let types = ["png", "jpg", "jpeg", "gif", "webp", "heic"]
        guard let dot = s.utf8.lastIndex(of: UInt8(ascii: ".")), s.utf8.count <= 100, !s.hasPrefix("."), !s.hasPrefix("-"),
              s.utf8.allSatisfy({ Self.isAlphanumeric($0) || "._-".utf8.contains($0) }),
              types.contains(s[s.index(after: dot)...].lowercased()) else {
            throw error("must be a plain file name like after.png (letters, digits, . _ - and one of: \(types.joined(separator: ", ")))")
        }
        return s
    }

    /// Nil for a type this version doesn't know.
    func block() throws -> ReviewCard.Block? {
        guard value.object != nil else { throw error("must be an object") }
        func caption() throws -> String? { try self["caption"].optionalText(max: ReviewLimits.caption, lines: 1) }
        switch try self["type"].string() {
        case "compare":
            return .compare(before: try self["before"].image(), after: try self["after"].image(), caption: try caption())
        case "image":
            return .image(src: try self["src"].image(), alt: try self["alt"].optionalText(max: ReviewLimits.caption, lines: 1), caption: try caption())
        case "facts":
            let items = try self["items"].list(max: ReviewLimits.facts)
            if items.isEmpty { throw self["items"].error("is empty") }
            return .facts(try items.map { item in
                guard let pair = item.value.array, pair.count == 2 else { throw item.error("must be a pair: [label, value]") }
                return .init(label: try ReviewField(pair[0], item.path + "[0]").text(max: ReviewLimits.factLabel, lines: 1),
                             value: try ReviewField(pair[1], item.path + "[1]").text(max: ReviewLimits.factValue, lines: 1))
            })
        case "text":
            return .text(try self["md"].text(max: ReviewLimits.markdown, lines: nil))
        default:
            return nil
        }
    }

    func link() throws -> ReviewCard.Link {
        guard value.object != nil else { throw error("must be an object") }
        let title = try self["title"].text(max: ReviewLimits.linkTitle, lines: 1)
        let address = try self["url"].string()
        guard let host = ReviewCard.Link.host(of: address), let url = URL(string: address) else {
            throw self["url"].error("must be a plain https:// link of at most \(ReviewLimits.url) characters")
        }
        return .init(title: title, url: url, host: host)
    }

    func entry() throws -> ReviewIndex.Entry {
        guard value.object != nil else { throw error("must be an object") }
        let id = try self["id"].id()
        let title = try self["title"].text(max: ReviewLimits.title, lines: 1)
        let kind = try self["kind"].kind()
        let terminal = try self["terminal"].terminal()
        let created = try self["created"].time()
        guard let state = ReviewIndex.State(rawValue: try self["state"].string()) else { throw self["state"].error("must be waiting or answered") }
        return .init(id: id, title: title, kind: kind, terminal: terminal, created: created, state: state)
    }
}
