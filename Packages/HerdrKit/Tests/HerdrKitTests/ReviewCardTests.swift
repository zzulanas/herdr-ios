import Foundation
import Testing
@testable import HerdrKit

/// The same fixtures as Tools/herdr-review/test_herdr_review.py, with the same reasons,
/// so the app and the publisher can't come to disagree about what a card is.
@Suite struct ReviewCardTests {
    private static let folder = Bundle.module.resourceURL!.appendingPathComponent("Fixtures/reviews")

    private func json(_ name: String) throws -> JSONValue {
        try JSONValue.parse(Data(contentsOf: Self.folder.appendingPathComponent(name)))
    }

    /// `base` with the fields in `change` replaced.
    private func merged(_ base: JSONValue, _ change: JSONValue) -> JSONValue {
        .object((base.object ?? [:]).merging(change.object ?? [:]) { $1 })
    }

    private func reason(_ read: () throws -> some Any) -> String? {
        do { _ = try read(); return nil } catch { return (error as? ReviewError)?.reason ?? "\(error)" }
    }

    // MARK: Cards

    @Test(arguments: ["change", "report", "question"]) func mockCards(name: String) throws {
        let data = try Data(contentsOf: Self.folder.appendingPathComponent("\(name)/card.json"))
        let card = try ReviewCard(data: data)
        #expect(card.kind.rawValue == name)
        #expect(card.json == (try JSONValue.parse(data)))
        #expect(!card.images.isEmpty)
        for image in card.images {
            #expect(FileManager.default.fileExists(atPath: Self.folder.appendingPathComponent("\(name)/\(image)").path))
        }
        // Through Codable too.
        let decoded = try JSONDecoder().decode(ReviewCard.self, from: data)
        #expect(decoded == card)
        #expect(try JSONDecoder().decode(ReviewCard.self, from: JSONEncoder().encode(card)) == card)
    }

    @Test func badCardsAreRefusedWithTheReason() throws {
        let file = try json("bad-cards.json")
        let cases = try #require(file["cases"].array), raw = try #require(file["raw"].array)
        #expect(cases.count > 100 && raw.count > 5)
        #expect(throws: Never.self) { try ReviewCard(json: file["base"]) }
        for c in cases {
            #expect(reason { try ReviewCard(json: merged(file["base"], c["change"])) } == c["reason"].string, "\(c["change"].jsonString.prefix(200))")
        }
        for c in raw {
            #expect(reason { try ReviewCard(data: Data((c["text"].string ?? "").utf8)) } == c["reason"].string)
        }
    }

    @Test func oddCardsAreReadTheSameWay() throws {
        let file = try json("odd-cards.json")
        for c in try #require(file["cases"].array) {
            let card = try ReviewCard(json: merged(file["base"], c["change"]))
            #expect(card.json == merged(file["base"], c["reads_as"]), "\(c["why"].string ?? "")")
            // What was read reads the same again.
            #expect(try ReviewCard(json: card.json) == card)
        }
    }

    @Test func badBytesNeverCrash() {
        #expect(reason { try ReviewCard(data: Data([0xFF, 0xFE, 0x00])) } == "card.json: not valid JSON")
        let deep = Data((String(repeating: "[", count: 30_000) + String(repeating: "]", count: 30_000)).utf8)
        #expect(reason { try ReviewCard(data: deep) } == "card.json: not valid JSON")
        #expect(reason { try JSONDecoder().decode(ReviewCard.self, from: Data("[]".utf8)) } == "card.json: must be an object")
    }

    @Test func linksShowTheirHost() throws {
        #expect(ReviewCard.Link.host(of: "https://example.com:8443/a?b#c") == "example.com")
        #expect(ReviewCard.Link.host(of: "https://example.com@example.org/") == nil)
        let card = try ReviewCard(data: Data(contentsOf: Self.folder.appendingPathComponent("change/card.json")))
        #expect(card.links.map(\.host) == ["example.com"])
        #expect(card.links[0].url.host() == "example.com")
        // The host shown is the one that would be opened.
        let file = try json("odd-cards.json")
        for c in try #require(file["cases"].array) {
            for link in try ReviewCard(json: merged(file["base"], c["change"])).links { #expect(link.url.host() == link.host) }
        }
    }

    // MARK: Index

    @Test func badEntriesDontHideTheOthers() throws {
        let file = try json("index.json")
        let index = try ReviewIndex(json: file["index"])
        #expect(index.problems == file["problems"].array?.map { $0.string ?? "" })
        let expected = try #require(file["reads_as"].array)
        #expect(index.cards.map(\.id) == expected.map { $0["id"].string })
        #expect(index.cards.map(\.title) == expected.map { $0["title"].string })
        #expect(index.cards.map(\.kind.rawValue) == expected.map { $0["kind"].string })
        #expect(index.cards.map(\.terminal) == expected.map { $0["terminal"].string })
        #expect(index.cards.map(\.created) == expected.map { $0["created"].int })
        #expect(index.cards.map(\.state.rawValue) == expected.map { $0["state"].string })
        #expect(try JSONDecoder().decode(ReviewIndex.self, from: file["index"].encoded()) == index)
    }

    @Test func unreadableIndexes() throws {
        for c in try #require(try json("index.json")["bad"].array) {
            #expect(reason { try ReviewIndex(json: c["index"]) } == c["reason"].string)
        }
        #expect(try ReviewIndex(json: .null).cards.isEmpty)
    }

    // MARK: Answers

    @Test func answers() throws {
        let file = try json("answers.json")
        for c in try #require(file["good"].array) {
            let answer = try ReviewAnswer(json: c["answer"])
            #expect(answer.json == c["reads_as"])
            #expect(try JSONDecoder().decode(ReviewAnswer.self, from: JSONEncoder().encode(answer)) == answer)
        }
        for c in try #require(file["bad"].array) {
            #expect(reason { try ReviewAnswer(json: c["answer"]) } == c["reason"].string)
        }
        #expect(try ReviewAnswer(verdict: .approve, at: Date(timeIntervalSince1970: 1_798_020_000.9)).at == 1_798_020_000)
        #expect(reason { try ReviewAnswer(verdict: .comment, text: " ") } == "text: a comment needs it")
    }
}
