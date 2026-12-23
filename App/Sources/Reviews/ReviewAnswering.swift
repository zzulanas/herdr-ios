import SwiftUI
import UIKit
import HerdrKit

/// Answering a card: save it beside the card, mark the card answered, then tell its agent once.
/// What may follow what is in `ReviewReplies`; here are the calls.
extension ReviewStore {
    private static let key = "reviews.replies"

    func loadReplies() {
        #if DEBUG
        if AppStore.isDemo { return }
        #endif
        guard let data = UserDefaults.standard.data(forKey: Self.key),
              var saved = try? JSONDecoder().decode(ReviewReplies.self, from: data) else { return }
        saved.resume()
        replies = saved
    }

    func saveReplies() {
        #if DEBUG
        if AppStore.isDemo { return }
        #endif
        if let data = try? JSONEncoder().encode(replies) { UserDefaults.standard.set(data, forKey: Self.key) }
    }

    func isAnswered(_ place: ReviewLoader.Place) -> Bool { answers[place] != nil || entry(place)?.state == .answered }

    // MARK: What the person taps

    /// Does nothing offline, if the card is answered, or if an answer is on its way.
    func answer(_ card: ReviewCard, at place: ReviewLoader.Place, _ verdict: ReviewAnswer.Verdict) {
        guard isOnline(place.core), !isAnswered(place) else { return }
        let text = verdict == .comment ? replies.draft(at: place) : ""
        // The buttons are off for a comment that can't be saved.
        guard let reply = try? replies.begin(verdict, text: text, at: place) else { return }
        finishing { await self.save(reply, card, place) }
    }

    func saveAgain(_ card: ReviewCard, at place: ReviewLoader.Place) {
        guard isOnline(place.core), let reply = replies.beginSavingAgain(at: place) else { return }
        finishing { await self.save(reply, card, place) }
    }

    /// Tells the agent about a saved answer, if it surely wasn't told yet.
    func tell(_ card: ReviewCard, at place: ReviewLoader.Place) {
        guard isOnline(place.core), let reply = replies.beginTelling(at: place) else { return }
        finishing { await self.deliver(reply, card, place) }
    }

    /// Reads the answer that is on the machine, if any. Only reads and repairs the list; tells nobody.
    func readAnswer(_ place: ReviewLoader.Place) async {
        guard isOnline(place.core), ReviewCard.isID(place.card),
              let result = try? await onMachine(ReviewAnswerBox.read(card: place.card), input: nil) else { return }
        let found = ReviewAnswerBox.found(result)
        guard case .answer(let answer, _) = found else { return }
        answers[place] = .some(answer)
        replies.found(found, at: place)
        // The one who answered may have been cut off before this.
        if entry(place)?.state == .waiting { await markAnswered(place) }
    }

    // MARK: Steps

    /// Leaving the app doesn't stop an answer halfway, as long as iOS allows.
    private func finishing(_ work: @escaping @MainActor () async -> Void) {
        var id = UIBackgroundTaskIdentifier.invalid
        func end() {
            if id != .invalid { UIApplication.shared.endBackgroundTask(id) }
            id = .invalid
        }
        id = UIApplication.shared.beginBackgroundTask(withName: "herdr.review-answer") { MainActor.assumeIsolated { end() } }
        Task { await work(); end() }
    }

    private func save(_ reply: ReviewReply, _ card: ReviewCard, _ place: ReviewLoader.Place) async {
        let result: ReviewAnswerBox.Saved
        if ReviewCard.isID(place.card) {
            do { result = ReviewAnswerBox.saved(try await onMachine(ReviewAnswerBox.save(card: place.card), input: ReviewAnswerBox.input(reply)), reply) }
            catch { result = ReviewAnswerBox.saved(error) }
        } else { result = .refused("not a card id") }
        switch result {
        case .saved: answers[place] = .some(reply.answer)
        case .other(let answer): answers[place] = .some(answer)
        case .gone, .refused, .unknown: break
        }
        replies.endSaving(reply.id, result, at: place)
        guard answers[place] != nil else { return }
        await markAnswered(place)
        if result == .saved, let reply = replies.beginTelling(at: place) { await deliver(reply, card, place) }
    }

    /// Best effort: the answer is saved, and whoever opens the card next repairs the list.
    private func markAnswered(_ place: ReviewLoader.Place) async {
        #if DEBUG
        if AppStore.isDemo { DemoReviews.markAnswered(place.card); refresh(); return }
        #endif
        for attempt in 0..<5 {
            guard let app, isOnline(place.core) else { return }
            do {
                let doc = try await app.docGet(ReviewIndex.docName)
                guard isOnline(place.core), let changed = try ReviewIndex.answered(place.card, in: doc.value) else { break }
                try await app.docSet(ReviewIndex.docName, value: changed, version: doc.version)
                break
            } catch let e as HerdrError where e.kind == "conflict" {
                try? await Task.sleep(for: .milliseconds(Int.random(in: 20...80) * (attempt + 1)))
            } catch { break }
        }
        refresh()
    }

    private func deliver(_ reply: ReviewReply, _ card: ReviewCard, _ place: ReviewLoader.Place) async {
        let stage = await told(reply, card, place)
        replies.endTelling(reply.id, stage, at: place)
    }

    private func told(_ reply: ReviewReply, _ card: ReviewCard, _ place: ReviewLoader.Place) async -> ReviewReply.Stage {
        guard let app, isOnline(place.core) else { return .notTold(.offline) }
        guard let address = card.terminal, !address.contains("/") else { return .notTold(.agent(.noTerminal)) }
        let record: TerminalRecord
        do { record = try await terminal(address) } catch {
            if (error as? HerdrError)?.kind == "not_found" { return .notTold(.agent(.gone)) }
            return .notTold(isOnline(place.core) ? .agent(.cannotTell) : .offline)
        }
        var started: Int?
        if let pid = ReviewAgent.pid(record), let result = try? await onMachine(ReviewAgent.startTime(of: pid), input: nil) {
            started = ReviewAgent.startTime(result)
        }
        // From here to the send there is no wait, so the app can't move to another machine in between.
        guard isOnline(place.core) else { return .notTold(.offline) }
        let program = ProgramGuess.key(statusApp: record.statusApp, argv: record.argv)
        if let doubt = ReviewAgent.doubt(terminal: address, created: card.created, record: record,
                                         isAgent: ProgramCatalog.info(program)?.isAgent ?? false, started: started) {
            return .notTold(.agent(doubt))
        }
        if AgentSend.isWaitingOnChoice(record.statusWord) { return .notTold(.waitingOnChoice) }
        guard let message = reply.message(card: card.id) else { return .notTold(.refused("not a card id")) }
        do {
            let started = try await type(message, to: address, app)
            return ReviewReplies.stage(after: .sent, started: started)
        } catch { return ReviewReplies.stage(after: AgentSend.outcome(of: error), started: nil) }
    }

    // MARK: Calls

    private func onMachine(_ argv: [String], input: Data?) async throws -> ExecResult {
        guard let app else { throw HerdrError.notConnected }
        #if DEBUG
        if AppStore.isDemo { return try await DemoReviews.run(argv, input: input) }
        #endif
        return try await app.exec(argv: argv, cwd: nil, on: nil, timeout: 20, input: input)
    }

    /// Read from the core: what the app knows may be a moment old.
    private func terminal(_ address: String) async throws -> TerminalRecord {
        guard let app else { throw HerdrError.notConnected }
        #if DEBUG
        if AppStore.isDemo { return try DemoReviews.terminal(address, in: app.terminals) }
        #endif
        return TerminalRecord(raw: try await app.call("terminal.get", ["terminal": .string(address)]))
    }

    private func type(_ message: String, to address: String, _ app: AppStore) async throws -> Bool? {
        #if DEBUG
        if AppStore.isDemo { try await DemoReviews.told(address, message) }
        #endif
        return try await app.send(address, text: message, timeout: 75)
    }
}
