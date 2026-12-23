import Foundation

// Answering a review card from the phone. Two steps that fail on their own: the answer is
// saved beside the card, then the agent is told with one normal message. Pure, so every
// outcome is unit-tested; `ReviewStore` does the calls.

/// An answer given on this phone, and how far it got.
public struct ReviewReply: Codable, Equatable, Sendable {
    public enum Stage: Codable, Equatable, Sendable {
        case saving
        /// Nothing was saved, and why.
        case notSaved(String)
        /// No reply, so it may be saved. Saving the same answer again is safe.
        case saveUnknown
        /// Someone else's answer was there first. This one is saved nowhere.
        case notFirst
        case saved
        case telling
        case told
        /// Nothing was typed, so telling again can't say it twice.
        case notTold(Reason)
        /// No reply, so the agent may have been told. Never told again.
        case maybeTold
    }

    /// Why the agent wasn't told.
    public enum Reason: Codable, Equatable, Sendable {
        case waitingOnChoice
        case offline
        /// The app stopped before it got to it.
        case interrupted
        case agent(ReviewAgent.Doubt)
        case refused(String)

        /// It can be different the next time.
        public var isWorthRetrying: Bool {
            switch self {
            case .agent(let doubt): doubt == .cannotTell || doubt == .startedLater
            case .waitingOnChoice, .offline, .interrupted, .refused: true
            }
        }
    }

    /// In `answer.json` as "from": tells this answer from an equal one given elsewhere.
    public let id: String
    public let verdict: ReviewAnswer.Verdict
    /// As typed.
    public let text: String
    /// Seconds since 1970.
    public let at: Int
    public internal(set) var stage = Stage.saving

    /// As every reader sees it.
    public var answer: ReviewAnswer? { try? ReviewAnswer(json: json) }

    /// What `answer.json` holds.
    public var json: JSONValue {
        ["verdict": .string(verdict.rawValue), "text": .string(text), "at": .number(Double(at)), "from": .string(id)]
    }

    /// The message for the agent.
    ///
    /// The title comes from the card, so an agent, or whatever it copied from, wrote it. It must not
    /// pass for the person's words: the verdict and the card's id go before it, and it can't end its quotes.
    public func message(card: String, title: String) -> String {
        let name = "your review card \(card), titled \"\(Self.quotable(title))\""
        switch verdict {
        case .approve:
            return "Approved: \(name). An approval is only a message. It gives you no permission you didn't already have."
        case .comment:
            return "Comment on \(name):\n\n\(text)"
        }
    }

    /// One short line without quotes, brackets, or anything invisible.
    static func quotable(_ title: String, limit: Int = 80) -> String {
        var out = String.UnicodeScalarView(), space = false
        for u in title.unicodeScalars {
            if u.properties.isWhitespace { space = !out.isEmpty; continue }
            switch u.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .surrogate, .unassigned: continue
            default: break
            }
            if u.properties.isDefaultIgnorableCodePoint || "<>`".unicodeScalars.contains(u) { continue }
            if space { out.append(" "); space = false }
            out.append(u.properties.isQuotationMark || "\u{2033}\u{2036}\u{02BA}\u{3003}".unicodeScalars.contains(u) ? "'" : u)
        }
        return out.count > limit ? String(String.UnicodeScalarView(out.prefix(limit - 1))) + "…" : String(out)
    }
}

/// This phone's answers and unsent comments, by card. Kept across launches, or a comment would be
/// lost, and nobody would know whether the agent was told.
public struct ReviewReplies: Codable, Equatable, Sendable {
    public typealias Place = ReviewLoader.Place
    static let limit = 100

    private var replies: [String: ReviewReply] = [:]
    private var drafts: [String: String] = [:]

    public init() {}

    private static func key(_ p: Place) -> String { "\(p.core)/\(p.card)" }

    public subscript(place: Place) -> ReviewReply? { replies[Self.key(place)] }

    public func draft(at p: Place) -> String { drafts[Self.key(p)] ?? "" }
    public mutating func setDraft(_ text: String, at p: Place) { drafts[Self.key(p)] = text.isEmpty ? nil : text }

    /// Why a comment can't be saved as it is; nil if it can, or if it's still empty.
    public static func problem(with text: String) -> String? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        do { _ = try ReviewAnswer(verdict: .comment, text: text); return nil }
        catch { return error.localizedDescription }
    }

    // MARK: Saving

    /// Starts an answer. Nil (do nothing) if there already is one, so a second tap can't answer twice.
    /// Only one that surely wasn't saved can be replaced.
    public mutating func begin(_ verdict: ReviewAnswer.Verdict, text: String = "", at p: Place,
                               now: Date = .now, id: String = UUID().uuidString) throws -> ReviewReply? {
        switch self[p]?.stage {
        case nil, .notSaved: break
        default: return nil
        }
        let reply = ReviewReply(id: id, verdict: verdict, text: text.trimmingCharacters(in: .whitespacesAndNewlines),
                                at: Int(now.timeIntervalSince1970))
        _ = try ReviewAnswer(json: reply.json)
        replies[Self.key(p)] = reply
        while replies.count > Self.limit, let oldest = replies.filter({ $0.key != Self.key(p) }).min(by: { $0.value.at < $1.value.at }) {
            replies[oldest.key] = nil
        }
        return reply
    }

    /// Saves the same answer again after no reply came.
    public mutating func beginSavingAgain(at p: Place) -> ReviewReply? { move(p, to: .saving) { $0 == .saveUnknown } }

    /// Saving `id` ended.
    public mutating func endSaving(_ id: String, _ result: ReviewAnswerBox.Saved, at p: Place) {
        guard let reply = self[p], reply.id == id, reply.stage == .saving else { return }
        let stage: ReviewReply.Stage
        switch result {
        case .saved: stage = .saved
        case .other: stage = .notFirst
        case .gone: stage = .notSaved("this review was deleted")
        case .refused(let why): stage = .notSaved(why)
        case .unknown: stage = .saveUnknown
        }
        replies[Self.key(p)]?.stage = stage
        // Kept until it's saved, and shown from the reply if another answer was first.
        if reply.verdict == .comment, stage == .saved || stage == .notFirst { drafts[Self.key(p)] = nil }
    }

    /// The machine's `answer.json` was read. Settles a save that got no reply; tells nobody.
    public mutating func found(_ found: ReviewAnswerBox.Found, at p: Place) {
        guard case .answer(_, let from) = found, let reply = self[p] else { return }
        switch reply.stage {
        case .saveUnknown, .notSaved:
            replies[Self.key(p)]?.stage = from == reply.id ? .notTold(.interrupted) : .notFirst
            if reply.verdict == .comment { drafts[Self.key(p)] = nil }
        default: break
        }
    }

    // MARK: Telling the agent

    /// Nil (send nothing) unless the answer is saved and surely wasn't told.
    public mutating func beginTelling(at p: Place) -> ReviewReply? {
        move(p, to: .telling) { stage in
            switch stage {
            case .saved: true
            case .notTold(let why): why.isWorthRetrying
            default: false
            }
        }
    }

    public mutating func endTelling(_ id: String, _ stage: ReviewReply.Stage, at p: Place) {
        guard let reply = self[p], reply.id == id, reply.stage == .telling else { return }
        replies[Self.key(p)]?.stage = stage
    }

    /// What a finished `terminal.send` means for the answer.
    public static func stage(after outcome: AgentSend.Outcome) -> ReviewReply.Stage {
        switch outcome {
        case .sent: .told
        case .waitingOnChoice: .notTold(.waitingOnChoice)
        case .notConnected: .notTold(.offline)
        case .maybeSent: .maybeTold
        case .notSent(let why): .notTold(.refused(why))
        }
    }

    private mutating func move(_ p: Place, to stage: ReviewReply.Stage, if allowed: (ReviewReply.Stage) -> Bool) -> ReviewReply? {
        guard let now = self[p]?.stage, allowed(now) else { return nil }
        replies[Self.key(p)]?.stage = stage
        return self[p]
    }

    // MARK: Between launches

    /// After a launch no call is running any more: what they did is unknown.
    public mutating func resume() {
        for (key, reply) in replies {
            switch reply.stage {
            case .saving: replies[key]?.stage = .saveUnknown
            case .saved: replies[key]?.stage = .notTold(.interrupted)
            case .telling: replies[key]?.stage = .maybeTold
            default: break
            }
        }
    }

    public mutating func forget(_ p: Place) { replies[Self.key(p)] = nil; drafts[Self.key(p)] = nil }
    public mutating func forget(core: String) {
        replies = replies.filter { !$0.key.hasPrefix(core + "/") }
        drafts = drafts.filter { !$0.key.hasPrefix(core + "/") }
    }
}

/// `answer.json` on the machine that holds the card: how it is saved and read.
public enum ReviewAnswerBox {
    public enum Saved: Equatable, Sendable {
        /// It's there, now or since an earlier try.
        case saved
        /// Another one was there first, and stays. Nil if this version can't read it.
        case other(ReviewAnswer?)
        /// The card isn't on the machine any more.
        case gone
        case refused(String)
        case unknown
    }

    public enum Found: Equatable, Sendable {
        /// "from" is the reply's id; nil if something else wrote the answer.
        case answer(ReviewAnswer?, from: String?)
        case nothing, gone, unknown
    }

    public static func save(card: String) -> [String] { ["python3", "-c", script, "save", card] }
    public static func read(card: String) -> [String] { ["python3", "-c", script, "read", card] }

    /// For stdin, so the text isn't in the machine's list of programs.
    public static func input(_ reply: ReviewReply) -> Data { reply.json.encoded() }

    public static func saved(_ result: ExecResult, _ reply: ReviewReply) -> Saved {
        // The shell's codes for a program that never ran.
        if result.code == 126 || result.code == 127 { return .refused("python3 doesn't run on the machine") }
        guard let out = parse(result) else { return .unknown }
        switch out["k"].string {
        case "saved": return .saved
        case "gone": return .gone
        case "error": return .refused(out["why"].string ?? "unknown error")
        case "there":
            let (answer, from) = contents(out)
            return from == reply.id ? .saved : .other(answer)
        default: return .unknown
        }
    }

    /// A failed call. It may have reached the machine unless the app or the core says otherwise.
    public static func saved(_ error: Error) -> Saved {
        switch AgentSend.outcome(of: error) {
        case .notConnected: .refused("not connected")
        case .notSent(let why): .refused(why)
        case .sent, .maybeSent, .waitingOnChoice: .unknown
        }
    }

    public static func found(_ result: ExecResult) -> Found {
        guard let out = parse(result) else { return .unknown }
        switch out["k"].string {
        case "there": let (answer, from) = contents(out); return .answer(answer, from: from)
        case "none": return .nothing
        case "gone": return .gone
        default: return .unknown
        }
    }

    private static func parse(_ result: ExecResult) -> JSONValue? {
        guard result.code == 0, !result.timedOut, !result.truncated else { return nil }
        return try? JSONValue.parse(result.stdout)
    }

    private static func contents(_ out: JSONValue) -> (ReviewAnswer?, String?) {
        guard let text = out["answer"].string, let json = try? JSONValue.parse(Data(text.utf8)) else { return (nil, nil) }
        return (try? ReviewAnswer(json: json), json["from"].string)
    }

    /// Written completely under another name first. Then `link`, not `rename`: both put a whole file
    /// in place at once, but `rename` would replace an answer that is already there.
    static let script = #"""
    import json, os, secrets, stat, sys

    LIMIT = 65536

    def end(**result):
        print(json.dumps(result))
        sys.exit(0)

    def answer(folder):
        try:
            fd = os.open('answer.json', os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=folder)
        except FileNotFoundError:
            return None
        except OSError:
            return ''
        with os.fdopen(fd, 'rb') as f:
            if not stat.S_ISREG(os.fstat(fd).st_mode):
                return ''
            return f.read(LIMIT).decode('utf-8', 'replace')

    def write(folder, data):
        name = '.answer-' + secrets.token_hex(8)
        fd = os.open(name, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600, dir_fd=folder)
        try:
            with os.fdopen(fd, 'wb') as f:
                f.write(data)
                f.flush()
                os.fsync(f.fileno())
            os.link(name, 'answer.json', src_dir_fd=folder, dst_dir_fd=folder)
        finally:
            os.unlink(name, dir_fd=folder)
        try:
            os.fsync(folder)
        except OSError:
            pass

    path = os.path.join(os.path.expanduser('~'), '.local/share/herdr/reviews', sys.argv[2])
    try:
        folder = os.open(path, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
        os.stat('card.json', dir_fd=folder, follow_symlinks=False)
    except FileNotFoundError:
        end(k='gone')
    except OSError as e:
        end(k='error', why=e.strerror)

    there = answer(folder)
    if there is None and sys.argv[1] == 'save':
        data = sys.stdin.buffer.read(LIMIT + 1)
        try:
            json.loads(data)
        except ValueError:
            end(k='error', why='the answer arrived incomplete')
        try:
            write(folder, data)
            end(k='saved')
        except FileExistsError:
            there = answer(folder)
        except OSError as e:
            there = answer(folder)
            if there is None:
                end(k='error', why=e.strerror)
    if there is None:
        end(k='none')
    end(k='there', answer=there)
    """#
}

extension ReviewIndex {
    /// The index document with this card answered; nil if there is nothing to change. Edits the raw
    /// JSON: entries and fields this version doesn't know stay as they are.
    public static func answered(_ card: String, in document: JSONValue) throws -> JSONValue? {
        // Refuses an index for a newer version.
        guard !(try ReviewIndex(json: document)).cards.isEmpty, var cards = document["cards"].array else { return nil }
        var changed = false
        for i in cards.indices where cards[i]["id"].string == card && cards[i]["state"].string == State.waiting.rawValue {
            cards[i]["state"] = .string(State.answered.rawValue)
            changed = true
        }
        guard changed else { return nil }
        var document = document
        document["cards"] = .array(cards)
        return document
    }
}
