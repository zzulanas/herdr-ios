import Foundation
import Network
import Testing
@testable import HerdrKit

/// Loopback only.
@Suite struct AnswerProbeTests {
    /// A listener on 127.0.0.1 that counts what it hears.
    private final class Listener: @unchecked Sendable {
        let listener: NWListener
        let queue = DispatchQueue(label: "probe-tests")
        private var bytes = 0, connections = 0, hungUp = 0
        var port: Int { Int(listener.port!.rawValue) }
        var heard: (bytes: Int, connections: Int, hungUp: Int) { queue.sync { (bytes, connections, hungUp) } }

        init() async throws {
            let p = NWParameters.tcp
            p.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
            listener = try NWListener(using: p)
            listener.newConnectionHandler = { [weak self] c in
                guard let self else { return }
                self.connections += 1
                c.start(queue: self.queue)
                c.receive(minimumIncompleteLength: 1, maximumLength: 100) { data, _, _, _ in
                    self.bytes += data?.count ?? 0
                    self.hungUp += 1
                    c.cancel()
                }
            }
            await withCheckedContinuation { (ready: CheckedContinuation<Void, Never>) in
                listener.stateUpdateHandler = { [listener] s in
                    guard case .ready = s else { return }
                    listener.stateUpdateHandler = nil
                    ready.resume()
                }
                listener.start(queue: queue)
            }
        }
    }

    private func run(_ port: Int) async throws -> ConnectionLog.Check {
        let probe = try #require(AnswerProbe(MachineAddress(host: "127.0.0.1", port: port), limit: 5))
        defer { _ = probe.stop() }      // it must outlive the wait
        return await withCheckedContinuation { c in probe.start { c.resume(returning: $0) } }
    }

    @Test(.timeLimit(.minutes(1))) func anAnswerIsHeardAndNothingIsSent() async throws {
        let l = try await Listener()
        defer { l.listener.cancel() }
        let check = try await run(l.port)
        #expect(check.end == .answered && check.took < 5 && check.interfaces == [.loopback], "\(check)")
        for _ in 0..<100 where l.heard.hungUp == 0 { try await Task.sleep(for: .milliseconds(20)) }
        let heard = l.heard
        #expect(heard.bytes == 0 && heard.connections == 1 && heard.hungUp == 1, "\(heard)")
    }

    @Test(.timeLimit(.minutes(1))) func aRefusalIsAnAnswerToo() async throws {
        let l = try await Listener()
        let port = l.port
        await withCheckedContinuation { (gone: CheckedContinuation<Void, Never>) in
            l.listener.stateUpdateHandler = { if case .cancelled = $0 { gone.resume() } }
            l.listener.cancel()
        }
        #expect(try await run(port).end == .refused)
    }

    @Test func stoppedBeforeItBegan() throws {
        let probe = try #require(AnswerProbe(MachineAddress(host: "127.0.0.1", port: 9)))
        #expect(probe.stop() == ConnectionLog.Check(end: .stopped, took: 0))
        probe.start { _ in Issue.record("it ran after all") }
    }

    /// The result may be on its way to the main thread when the next attempt stops the probe.
    @Test(.timeLimit(.minutes(1))) func stoppingLateKeepsTheResult() async throws {
        let l = try await Listener()
        defer { l.listener.cancel() }
        let probe = try #require(AnswerProbe(MachineAddress(host: "127.0.0.1", port: l.port), limit: 5))
        let check = await withCheckedContinuation { c in probe.start { c.resume(returning: $0) } }
        #expect(probe.stop() == check && check.end == .answered)
    }

    @Test func badPorts() {
        for p in [0, -1, 70000] { #expect(AnswerProbe(MachineAddress(host: "127.0.0.1", port: p)) == nil) }
    }

    @Test func onlySilenceIsLookedInto() {
        let home = MachineAddress(host: "192.168.1.9"), tail = MachineAddress(host: "100.64.0.10")
        #expect(AnswerProbe.subject(of: [.init(home, .noAnswer), .init(tail, .noAnswer)]) == tail, "a home address is silent elsewhere")
        #expect(AnswerProbe.subject(of: [.init(home, .noAnswer), .init(tail, .refused)]) == home)
        for f in ConnectFailure.allCases where f != .noAnswer { #expect(AnswerProbe.subject(of: [.init(tail, f)]) == nil) }
        #expect(AnswerProbe.subject(of: []) == nil)
    }

    // MARK: In the log

    @Test func theLogTellsWhatItFound() throws {
        var log = ConnectionLog()
        let id = log.begin(.retry, host: "100.64.0.10", port: 22, network: nil)
        log.end(.failed(.noAnswer), for: id, after: 8, retryIn: 1)
        log.checked(.init(end: .noAnswer, took: 8, waiting: .posix(50), interfaces: [.other, .cellular]), 0, for: id)
        log.checked(.init(end: .answered, took: 9), 0, for: id)        // too late
        #expect(log.text(header: "", masked: false).hasSuffix("""
            TCP got no answer, retry in 1.00 s
              Network framework: no answer in 8.00 s | path: other (VPN), cellular | last waiting error: error 50 (network down)
            """))
        #expect(try JSONDecoder().decode(ConnectionLog.self, from: JSONEncoder().encode(log)) == log)
        for (end, words): (ConnectionLog.Check.End, String) in [
            (.answered, "answered after 0.14 s"), (.refused, "TCP refused after 0.14 s"), (.stopped, "no answer yet when stopped after 0.14 s"),
            (.failed(.dns(-65554)), "failed after 0.14 s, DNS error -65554"), (.failed(.posix(999)), "failed after 0.14 s, error 999"),
        ] {
            let n = log.begin(.retry, host: "100.64.0.10", port: 22, network: nil)
            log.checked(.init(end: end, took: 0.14), 0, for: n)
            #expect(log.text(header: "", masked: false).contains("Network framework: \(words) | path not known"), "\(words)")
        }
    }

    @Test func withSeveralAddressesItSaysWhich() {
        var log = ConnectionLog()
        let id = log.begin(.retry, [.init(host: "192.168.1.9"), .init(host: "100.64.0.10")], network: nil)
        log.checked(.init(end: .answered, took: 0.2, interfaces: [.other]), 5, for: id)        // no such address
        #expect(!log.text(header: "", masked: false).contains("Network framework"))
        log.checked(.init(end: .answered, took: 0.2, interfaces: [.other]), 1, for: id)
        #expect(log.text(header: "", masked: false).contains("Network framework at 100.64.0.10:22 (tailnet): answered after 0.20 s | path: other (VPN)"))
        let copy = log.text(header: "", masked: true)
        #expect(copy.contains("Network framework at 100.x.x.x:22: answered") && !copy.contains("100.64"))
    }
}
