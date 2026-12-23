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
        #expect(AgentSend.outcome(of: HerdrError(kind: "timeout", message: "timed out")) == .maybeSent)
        #expect(AgentSend.outcome(of: HerdrError.lost) == .maybeSent)
        #expect(AgentSend.outcome(of: HerdrError(kind: "closed", message: "Disconnected")) == .maybeSent)
        #expect(AgentSend.outcome(of: HerdrError(kind: "unavailable", message: "lost the line to box-b during the call")) == .maybeSent)
        #expect(AgentSend.outcome(of: CancellationError()) == .maybeSent)
        #expect(AgentSend.outcome(of: HerdrError(kind: "finished", message: "t1 has finished", hint: "hc read t1"))
                == .notSent("t1 has finished (hc read t1)"))
        #expect(AgentSend.outcome(of: HerdrError(message: "no kind")) == .notSent("no kind"))
    }

    @Test func onlyAConfirmedSendClearsTheDraft() {
        #expect(!AgentSend.Outcome.sent.keepsDraft)
        for o in [AgentSend.Outcome.waitingOnChoice, .notConnected, .maybeSent, .notSent("x")] { #expect(o.keepsDraft) }
    }
}
