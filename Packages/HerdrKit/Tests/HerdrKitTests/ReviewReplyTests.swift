import Foundation
import Testing
@testable import HerdrKit

@Suite struct ReviewReplyTests {
    private let place = ReviewLoader.Place(core: "c0ffee", card: "totals-a1b2")
    private func reply(_ verdict: ReviewAnswer.Verdict = .approve, _ text: String = "", id: String = "me") throws -> ReviewReply {
        var r = ReviewReplies()
        let begun = try r.begin(verdict, text: text, at: place, now: Date(timeIntervalSince1970: 1_798_012_800), id: id)
        return try #require(begun)
    }
    /// One that is saved.
    private func saved(_ verdict: ReviewAnswer.Verdict = .approve, _ text: String = "") throws -> ReviewReplies {
        var r = ReviewReplies()
        _ = try r.begin(verdict, text: text, at: place, id: "me")
        r.endSaving("me", .saved, at: place)
        return r
    }

    // MARK: One answer

    @Test func aSecondTapDoesNothing() throws {
        var r = ReviewReplies()
        #expect(try r.begin(.approve, at: place, id: "me") != nil)
        #expect(try r.begin(.approve, at: place, id: "two") == nil)
        r.endSaving("me", .saved, at: place)
        #expect(try r.begin(.comment, text: "Wait", at: place) == nil)
        #expect(r.beginTelling(at: place) != nil)
        #expect(r.beginTelling(at: place) == nil)
        r.endTelling("me", .told, at: place)
        #expect(r.beginTelling(at: place) == nil)
        #expect(try r.begin(.approve, at: place) == nil)
        #expect(r[place]?.id == "me")
    }

    @Test func onlyAnAnswerThatSurelyWasNotSavedCanBeReplaced() throws {
        var r = ReviewReplies()
        _ = try r.begin(.approve, at: place, id: "me")
        r.endSaving("me", .unknown, at: place)
        #expect(try r.begin(.comment, text: "No", at: place) == nil)
        #expect(r.beginSavingAgain(at: place)?.id == "me")      // the same answer, so it can't be saved twice
        #expect(r.beginSavingAgain(at: place) == nil)
        r.endSaving("me", .refused("disk full"), at: place)
        #expect(r[place]?.stage == .notSaved("disk full"))
        #expect(try r.begin(.comment, text: "No", at: place, id: "two")?.id == "two")
        r.endSaving("me", .saved, at: place)                    // late news about the first one
        #expect(r[place]?.stage == .saving)
    }

    @Test func aDraftIsKeptUntilItIsSaved() throws {
        var r = ReviewReplies()
        r.setDraft("Wait for Monday", at: place)
        _ = try r.begin(.comment, text: r.draft(at: place), at: place, id: "me")
        r.endSaving("me", .refused("disk full"), at: place)
        #expect(r.draft(at: place) == "Wait for Monday")
        _ = try r.begin(.comment, text: r.draft(at: place), at: place, id: "two")
        r.endSaving("two", .saved, at: place)
        #expect(r.draft(at: place) == "")
    }

    @Test func aCommentNeedsTextThatFits() throws {
        var r = ReviewReplies()
        #expect(throws: ReviewError.self) { try r.begin(.comment, text: " \n", at: place) }
        #expect(throws: ReviewError.self) { try r.begin(.comment, text: String(repeating: "a", count: 4001), at: place) }
        #expect(r[place] == nil)
        #expect(ReviewReplies.problem(with: "") == nil)
        #expect(ReviewReplies.problem(with: String(repeating: "a", count: 4000)) == nil)
        #expect(ReviewReplies.problem(with: String(repeating: "a", count: 4001))?.contains("too long") == true)
    }

    // MARK: Telling the agent

    @Test func whatAFailedMessageMeans() throws {
        func stage(_ kind: String) -> ReviewReply.Stage { ReviewReplies.stage(after: AgentSend.outcome(of: HerdrError(kind: kind, message: "x")), started: nil) }
        #expect(ReviewReplies.stage(after: .sent, started: true) == .told)
        #expect(ReviewReplies.stage(after: .sent, started: false) == .maybeTold)     // perhaps typed into a shell
        #expect(ReviewReplies.stage(after: .sent, started: nil) == .maybeTold)
        #expect(stage("blocked") == .notTold(.waitingOnChoice))
        #expect(stage("not_connected") == .notTold(.offline))
        for kind in ["timeout", "lost", "closed", "unavailable"] { #expect(stage(kind) == .maybeTold) }
        guard case .notTold(.refused) = stage("finished") else { Issue.record("finished"); return }
    }

    @Test func noReplyIsNeverSentAgain() throws {
        var r = try saved()
        _ = r.beginTelling(at: place)
        r.endTelling("me", .maybeTold, at: place)
        #expect(r.beginTelling(at: place) == nil)
        r.resume()
        #expect(r.beginTelling(at: place) == nil)
    }

    @Test func whatWasNotTypedCanBeSentAgain() throws {
        for why in [ReviewReply.Reason.waitingOnChoice, .offline, .interrupted, .refused("x"), .agent(.cannotTell), .agent(.startedLater)] {
            var r = try saved()
            _ = r.beginTelling(at: place)
            r.endTelling("me", .notTold(why), at: place)
            #expect(r.beginTelling(at: place) != nil)
        }
        for why in [ReviewAgent.Doubt.gone, .ended, .noTerminal, .noStatus] {
            var r = try saved()
            _ = r.beginTelling(at: place)
            r.endTelling("me", .notTold(.agent(why)), at: place)
            #expect(r.beginTelling(at: place) == nil)
        }
    }

    @Test func afterALaunchNothingIsCertain() throws {
        func resumed(_ r: ReviewReplies) throws -> ReviewReply.Stage? {
            var r = try JSONDecoder().decode(ReviewReplies.self, from: JSONEncoder().encode(r))
            r.resume()
            return r[place]?.stage
        }
        var r = ReviewReplies()
        _ = try r.begin(.approve, at: place, id: "me")
        #expect(try resumed(r) == .saveUnknown)
        r.endSaving("me", .saved, at: place)
        #expect(try resumed(r) == .notTold(.interrupted))
        _ = r.beginTelling(at: place)
        #expect(try resumed(r) == .maybeTold)
        r.endTelling("me", .told, at: place)
        #expect(try resumed(r) == .told)
    }

    @Test func readingTheMachineSettlesAnUnknownSave() throws {
        var mine = ReviewReplies()
        _ = try mine.begin(.approve, at: place, id: "me")
        mine.endSaving("me", .unknown, at: place)
        var theirs = mine
        mine.found(.nothing, at: place)
        #expect(mine[place]?.stage == .saveUnknown)             // it may still arrive
        mine.found(.answer(nil, from: "me"), at: place)
        #expect(mine[place]?.stage == .notTold(.interrupted))   // telling is the person's choice
        theirs.found(.answer(nil, from: nil), at: place)
        #expect(theirs[place]?.stage == .notFirst)
    }

    @Test func oneCoresAnswersAreForgottenAlone() throws {
        let other = ReviewLoader.Place(core: "c0ffee2", card: place.card)
        var r = ReviewReplies()
        _ = try r.begin(.approve, at: place)
        _ = try r.begin(.approve, at: other)
        r.setDraft("a", at: other)
        r.forget(core: place.core)
        #expect(r[place] == nil && r[other] != nil && r.draft(at: other) == "a")
    }

    @Test func onlyTheNewestAreKept() throws {
        var r = ReviewReplies()
        for i in 0...ReviewReplies.limit {
            _ = try r.begin(.approve, at: .init(core: "c", card: "n\(i)"), now: Date(timeIntervalSince1970: Double(1000 + i)))
        }
        #expect(r[.init(core: "c", card: "n0")] == nil && r[.init(core: "c", card: "n1")] != nil)
        #expect(r[.init(core: "c", card: "n\(ReviewReplies.limit)")] != nil)
    }

    // MARK: The message

    @Test func theMessageIsFixedWordingOnly() throws {
        #expect(try reply().message(card: "totals-a1b2") == "Review: answered with approve. Card totals-a1b2. Read it with herdr-review wait totals-a1b2")
        let comment = try #require(try reply(.comment, "$(touch x)\nrm it `now`").message(card: "totals-a1b2"))
        #expect(comment == "Review: answered with comment. Card totals-a1b2. Read it with herdr-review wait totals-a1b2")
        #expect(comment.utf8.allSatisfy { ReviewField.isAlphanumeric($0) || " .:-".utf8.contains($0) })
        for id in ["", "-a", "A", "a b", "a;b", "a$b", "a\nb", "a/b", "../a", "a'b", "é", String(repeating: "a", count: 101)] {
            #expect(try reply().message(card: id) == nil, "\(id)")
        }
    }

    // MARK: The right agent

    private func record(created: Double? = 1000, pid: Int? = 42, argv: [String] = ["claude"], state: String = "live", status: String? = "idle") -> TerminalRecord {
        var raw: JSONValue = ["address": "t4", "state": .string(state), "foreground": ["argv": .array(argv.map(JSONValue.string))]]
        if let status { raw["status"] = ["state": .string(status), "app": "claude-code"] }
        raw["created_ms"] = created.map { .number($0 * 1000) } ?? .null
        raw["foreground"]["pid"] = pid.map { .number(Double($0)) } ?? .null
        return TerminalRecord(raw: raw)
    }
    private func doubt(_ r: TerminalRecord?, terminal: String? = "t4", isAgent: Bool = true, started: Int? = 1500) -> ReviewAgent.Doubt? {
        ReviewAgent.doubt(terminal: terminal, created: 2000, record: r, isAgent: isAgent, started: started)
    }

    @Test func onlyAProgramOlderThanTheCardIsTold() {
        #expect(doubt(record()) == nil)
        #expect(doubt(record(), started: 2000) == nil)
        #expect(doubt(record(), started: 2001) == .startedLater)
        #expect(doubt(record(), started: nil) == .cannotTell)
        #expect(doubt(record(pid: nil)) == .cannotTell)
        #expect(doubt(record(created: nil)) == .cannotTell)
        #expect(doubt(record(status: nil)) == .noStatus)
        #expect(doubt(record(created: 2050)) == .gone)
        #expect(doubt(record(state: "finished")) == .gone)
        #expect(doubt(nil) == .gone)
        #expect(doubt(record(), isAgent: false) == .ended)
        #expect(doubt(record(argv: ["-zsh"])) == .ended)        // its last status can outlive an agent
        #expect(doubt(record(), terminal: nil) == .noTerminal)
        #expect(doubt(record(), terminal: "other/t4") == .noTerminal)
        #expect(doubt(record(), terminal: "t5") == .gone)
    }

    // MARK: The index

    @Test func onlyThisCardsStateChanges() throws {
        let index: JSONValue = ["v": 1, "later": "kept", "cards": [
            ["id": "a", "title": "A", "kind": "change", "created": 1, "state": "waiting", "extra": [1, 2]],
            ["id": "b", "title": "B", "kind": "change", "created": 1, "state": "waiting"],
            ["odd": true], "odder"]]
        var expected = index
        var cards = try #require(index["cards"].array)
        cards[0]["state"] = "answered"
        expected["cards"] = .array(cards)
        #expect(try ReviewIndex.answered("a", in: index) == expected)
        #expect(try ReviewIndex.answered("a", in: expected) == nil)
        #expect(try ReviewIndex.answered("c", in: index) == nil)
        #expect(try ReviewIndex.answered("a", in: .null) == nil)
        var newer = index
        newer["v"] = 2
        #expect(throws: ReviewError.self) { try ReviewIndex.answered("a", in: newer) }
    }

    // MARK: Replies of the machine

    @Test func whatASaveThatFailedMeans() throws {
        let mine = try reply()
        func result(_ code: Int?, _ out: String = "", timedOut: Bool = false) -> ReviewAnswerBox.Saved {
            ReviewAnswerBox.saved(ExecResult(code: code, stdout: Data(out.utf8), stderr: Data(), timedOut: timedOut), mine)
        }
        #expect(result(0, #"{"k": "saved"}"#) == .saved)
        #expect(result(0, #"{"k": "gone"}"#) == .gone)
        #expect(result(0, #"{"k": "error", "why": "disk full"}"#) == .refused("disk full"))
        #expect(result(0, #"{"k": "there", "answer": ""}"#) == .other(nil))
        for unknown in [result(0), result(1), result(nil), result(0, #"{"k": "saved"}"#, timedOut: true)] { #expect(unknown == .unknown) }
        guard case .refused = result(127) else { Issue.record("127"); return }
        #expect(ReviewAnswerBox.saved(HerdrError(kind: "timeout", message: "x")) == .unknown)
        #expect(ReviewAnswerBox.saved(HerdrError(kind: "lost", message: "x")) == .unknown)
        #expect(ReviewAnswerBox.saved(HerdrError.notConnected) == .refused("not connected"))
    }

    // MARK: On a real disk

    #if os(macOS)
    /// A temporary home folder with one card, and the programs as the machine runs them.
    private final class Home {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("review-\(UUID().uuidString)")
        let card = "totals-a1b2"
        var folder: URL { home.appendingPathComponent(ReviewCard.folder(of: card)) }
        var file: URL { folder.appendingPathComponent("answer.json") }

        init() throws {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("{}".utf8).write(to: folder.appendingPathComponent("card.json"))
        }
        deinit { try? FileManager.default.removeItem(at: home) }

        func run(_ argv: [String], input: Data = Data()) throws -> ExecResult {
            let p = Process(), i = Pipe(), o = Pipe()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            p.arguments = argv
            p.environment = ["HOME": home.path, "PATH": ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin"]
            p.standardInput = i; p.standardOutput = o
            try p.run()
            i.fileHandleForWriting.write(input)
            try i.fileHandleForWriting.close()
            let out = o.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            return ExecResult(code: Int(p.terminationStatus), stdout: out, stderr: Data(), timedOut: false)
        }
        func save(_ r: ReviewReply) throws -> ReviewAnswerBox.Saved {
            ReviewAnswerBox.saved(try run(ReviewAnswerBox.save(card: card), input: ReviewAnswerBox.input(r)), r)
        }
        func files() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() }
    }

    @Test func theFirstAnswerStays() throws {
        let box = try Home()
        #expect(ReviewAnswerBox.found(try box.run(ReviewAnswerBox.read(card: box.card))) == .nothing)
        let first = try reply(.comment, "Wait\nfor “Monday” ✅", id: "one"), second = try reply(id: "two")
        #expect(try box.save(first) == .saved)
        let bytes = try Data(contentsOf: box.file)
        #expect(try box.save(first) == .saved)                  // again, after a lost reply
        #expect(try box.save(second) == .other(first.answer))
        #expect(try Data(contentsOf: box.file) == bytes)
        #expect(try box.files() == ["answer.json", "card.json"])
        #expect(ReviewAnswerBox.found(try box.run(ReviewAnswerBox.read(card: box.card))) == .answer(first.answer, from: "one"))
    }

    @Test func manyAtOnceLeaveOneAnswer() async throws {
        let box = try Home()
        let replies = try (0..<8).map { try reply(.comment, "Answer \($0)", id: "\($0)") }
        let results = try await withThrowingTaskGroup(of: ReviewAnswerBox.Saved.self) { group in
            for r in replies { group.addTask { try box.save(r) } }
            return try await group.reduce(into: []) { $0.append($1) }
        }
        #expect(results.filter { $0 == .saved }.count == 1)
        let kept = try ReviewAnswer(json: JSONValue.parse(Data(contentsOf: box.file)))
        #expect(results.filter { $0 == .other(kept) }.count == 7)
        #expect(try box.files() == ["answer.json", "card.json"])
    }

    @Test func nothingIsSavedOutsideTheCard() throws {
        let box = try Home()
        let r = try reply()
        // A link in place of the answer is not followed, nor replaced.
        let outside = box.home.appendingPathComponent("outside")
        try FileManager.default.createSymbolicLink(at: box.file, withDestinationURL: outside)
        #expect(try box.save(r) == .other(nil))
        #expect(!FileManager.default.fileExists(atPath: outside.path))
        try FileManager.default.removeItem(at: box.folder)
        #expect(try box.save(r) == .gone)
        #expect(ReviewAnswerBox.found(try box.run(ReviewAnswerBox.read(card: box.card))) == .gone)
        #expect(!FileManager.default.fileExists(atPath: box.folder.path))
    }

    @Test func herdrReviewWaitReturnsItAsItIs() throws {
        let tool = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Tools/herdr-review/herdr-review")
        for r in [try reply(), try reply(.comment, "Wait\nfor “Monday” ✅ \\ \"quoted\"")] {
            let box = try Home()
            #expect(try box.save(r) == .saved)
            let waited = try box.run(["python3", tool.path, "wait", box.card, "--timeout", "1"])
            #expect(waited.code == 0)
            #expect(try JSONValue.parse(waited.stdout)
                    == ["verdict": .string(r.verdict.rawValue), "text": .string(r.text), "at": .number(Double(r.at))])
        }
    }

    /// The agent may have quit before the core types the message. "review" and the other words are
    /// programs here, on a disk that may ignore case.
    @Test func inAShellTheMessageRunsNothing() throws {
        let box = try Home()
        let bin = box.home.appendingPathComponent("bin"), ran = box.home.appendingPathComponent("ran")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let messages = try [reply(), reply(.comment, "a")].map { try #require($0.message(card: box.card)) }
        for word in Set(messages.joined(separator: " ").lowercased().split { !$0.isLetter }) {
            let file = bin.appendingPathComponent(String(word))
            try Data("#!/bin/sh\ntouch '\(ran.path)'\n".utf8).write(to: file)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        }
        for shell in [["/bin/zsh", "-f"], ["/bin/bash", "--norc", "--noprofile"]] {
            func run(_ line: String) throws -> Int? {
                try box.run(["PATH=\(bin.path):/usr/bin:/bin"] + shell + ["-c", line]).code
            }
            for message in messages { #expect(try run(message) == 127) }
            #expect(!FileManager.default.fileExists(atPath: ran.path))
            #expect(try run("review") == 0)         // the trap works
            try FileManager.default.removeItem(at: ran)
        }
    }

    @Test func whenAProgramStarted() throws {
        let box = try Home()
        let now = Int(Date().timeIntervalSince1970)
        let mine = try #require(ReviewAgent.startTime(try box.run(ReviewAgent.startTime(of: Int(ProcessInfo.processInfo.processIdentifier)))))
        #expect(mine <= now + 1 && mine > now - 3600 * 12)
        #expect(ReviewAgent.startTime(try box.run(ReviewAgent.startTime(of: 99_999_999))) == nil)
    }
    #endif
}
