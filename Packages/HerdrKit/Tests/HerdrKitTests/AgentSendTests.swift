import Foundation
import Testing
@testable import HerdrKit

@Suite struct AgentSendTests {
    private func record(_ word: String?) -> TerminalRecord {
        var o: [String: JSONValue] = ["address": "t1", "state": "live"]
        if let word { o["status"] = ["state": .string(word)] }
        return TerminalRecord(raw: .object(o))
    }

    @Test func onlyPlainTerminalsAreTypedInto() {
        #expect(AgentSend.route(record: record(nil), agentProgram: false, connected: true, streamLive: true) == .raw)
        for word in ["working", "done", "idle", "error", "something-new"] {
            #expect(AgentSend.route(record: record(word), agentProgram: false, connected: true, streamLive: true) == .agent)
        }
        // An agent that hasn't reported a status yet (it may be showing a trust dialog).
        #expect(AgentSend.route(record: record(nil), agentProgram: true, connected: true, streamLive: true) == .agent)
    }

    @Test func blockedAgentIsRefusedBeforeAnythingIsSent() {
        for program in [true, false] {
            for live in [true, false] {
                #expect(AgentSend.route(record: record("blocked"), agentProgram: program, connected: true, streamLive: live)
                        == .refuse(.waitingOnChoice))
            }
        }
    }

    /// Only a question takes words. Unknown counts as a permission.
    @Test(arguments: [("approve Bash: npm test", true), ("approve plan", true), ("", true), ("answer: Which theme? (Light · Dark)", false)])
    func whenTypedWordsCanApprove(_ msg: String, _ expected: Bool) {
        func rec(_ word: String) -> TerminalRecord { TerminalRecord(raw: ["state": "live", "status": ["state": .string(word), "msg": .string(msg)]]) }
        #expect(AgentSend.typedWordsCanApprove(rec("blocked")) == expected)
        #expect(!AgentSend.typedWordsCanApprove(rec("working")) && !AgentSend.typedWordsCanApprove(nil))
    }

    /// Seen live: "no" plus Enter on a Bash permission dialog ran the command.
    @Test(arguments: ["n", "no", "1", "", "no, use the staging database"])
    func nothingIsTypedAtAnAgentHoweverShort(_ text: String) {
        for word in ["blocked", "working", "idle", "error"] {
            let r = AgentSend.route(record: record(word), agentProgram: true, connected: true, streamLive: true)
            #expect(AgentSend.typed(text, via: r) == nil)
        }
        let starting = AgentSend.route(record: record(nil), agentProgram: true, connected: true, streamLive: true)
        #expect(AgentSend.typed(text, via: starting) == nil)
        #expect(AgentSend.typed("ls", via: .raw) == Array("ls\r".utf8))
    }

    @Test func nothingIsSentWithoutAConnectionOrARecord() {
        #expect(AgentSend.route(record: record("idle"), agentProgram: true, connected: false, streamLive: true) == .refuse(.notConnected))
        #expect(AgentSend.route(record: record(nil), agentProgram: false, connected: false, streamLive: true) == .refuse(.notConnected))
        #expect(AgentSend.route(record: record(nil), agentProgram: false, connected: true, streamLive: false) == .refuse(.notConnected))
        #expect(AgentSend.route(record: nil, agentProgram: false, connected: true, streamLive: true) == .refuse(.notConnected))
    }

    @Test func everySendOutcome() {
        #expect(AgentSend.outcome(of: nil) == .sent)
        #expect(AgentSend.outcome(of: HerdrError(kind: "blocked", message: "t1 is blocked")) == .waitingOnChoice)
        #expect(AgentSend.outcome(of: HerdrError.notConnected) == .notConnected)
        #expect(AgentSend.outcome(of: HerdrError(kind: "timeout", message: "timed out")) == .maybeSent)
        #expect(AgentSend.outcome(of: HerdrError.lost) == .maybeSent)
        #expect(AgentSend.outcome(of: HerdrError(kind: "closed", message: "Disconnected")) == .maybeSent)
        #expect(AgentSend.outcome(of: HerdrError(kind: "unavailable", message: "lost the line to box-b during the call")) == .maybeSent)
        #expect(AgentSend.outcome(of: CancellationError()) == .maybeSent)
        #expect(AgentSend.outcome(of: HerdrError(kind: "finished", message: "t1 has finished", hint: "hc read t1"))
                == .notSent("t1 has finished (hc read t1)"))
        #expect(AgentSend.outcome(of: HerdrError(message: "no kind")) == .notSent("no kind"))
    }

    /// A call on a client with no connection never reaches the core, so nothing "may have been sent".
    @Test func aCallWithNoConnectionIsNotConnected() async {
        final class Dead: ByteTransport, @unchecked Sendable {
            func start(onBytes: @escaping @Sendable (Data) -> Void, onStderr: @escaping @Sendable (Data) -> Void,
                       onClose: @escaping @Sendable (Error?) -> Void) async throws {}
            func write(_ data: Data) async throws {}
            func close() {}
        }
        for closed in [false, true] {
            let c = HerdrClient(transport: Dead())
            if closed { c.close() }
            var failure: Error?
            do { _ = try await c.call("terminal.send") } catch { failure = error }
            #expect(AgentSend.outcome(of: failure) == .notConnected)
        }
    }

    @Test func onlyAConfirmedSendClearsTheDraft() {
        #expect(!AgentSend.Outcome.sent.keepsDraft)
        for o in [AgentSend.Outcome.waitingOnChoice, .notConnected, .maybeSent, .notSent("x")] { #expect(o.keepsDraft) }
    }
}
