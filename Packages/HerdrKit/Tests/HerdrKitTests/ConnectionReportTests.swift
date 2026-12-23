import Foundation
import Testing
@testable import HerdrKit

@Suite struct ConnectionReportTests {
    @Test func addressKinds() {
        for (host, kind): (String, AddressKind) in [
            ("100.64.0.10", .tailnet), ("100.127.255.1", .tailnet), ("100.128.0.1", .public), ("100.63.0.1", .public), ("box.tail1234.ts.net", .tailnet),
            ("fd7a:115c:a1e0::1", .tailnet), ("10.0.0.5", .private), ("172.16.0.1", .private), ("172.32.0.1", .public), ("192.168.1.9", .private),
            ("fe80::1", .private), ("my-box.local", .local), ("127.0.0.1", .loopback), ("::1", .loopback), ("localhost", .loopback),
            ("192.0.2.10", .public), ("2001:db8::1", .public), ("box.example.com", .name), ("my-box", .name), ("1.2.3", .name),
        ] { #expect(AddressKind(host) == kind, "\(host)") }
    }

    private func say(_ f: ConnectFailure, _ host: String = "box.example.com", _ n: NetworkState? = NetworkState(wifi: true), retrying: Bool = false) -> String {
        FailureMessage(failure: f, name: "my-box", host: host, port: 2222, user: "dev", network: n, retrying: retrying).text
    }

    @Test func wordingFollowsTheFirstThingObserved() {
        let tail = "100.64.0.10", up = NetworkState(cellular: true, tunnel: true), down = NetworkState(cellular: true)
        #expect(say(.noAnswer, tail, NetworkState(satisfied: false, reason: .cellularDenied)) == "Cellular data is off for Herdr. Turn it on in Settings > Cellular.")
        #expect(say(.noAnswer, tail, NetworkState(satisfied: false, reason: .localNetworkDenied))
                == "Herdr isn't allowed on your local network. Turn it on in Settings > Privacy & Security > Local Network.")
        #expect(say(.unknownHost, tail, NetworkState(satisfied: false), retrying: true) == "No internet connection. Herdr will reconnect when it's back.")
        #expect(say(.noAnswer, tail, NetworkState(satisfied: false)) == "No internet connection.")
        #expect(say(.noAnswer, tail, down) == "Tailscale isn't connected on this phone. Open Tailscale and connect.")
        #expect(say(.unknownHost, "box.tail1234.ts.net", down) == "Tailscale isn't connected on this phone. Open Tailscale and connect.")
        #expect(say(.noAnswer, tail, up) == "Tailscale is on, but my-box didn't answer. Check that my-box is awake, or turn Tailscale off and on.")
        #expect(say(.noAnswer, "192.168.1.9", down) == "192.168.1.9 is a home-network address, and this phone is on cellular. Use the machine's Tailscale address.")
        #expect(say(.noAnswer, "192.168.1.9") == "192.168.1.9 didn't answer.")
        #expect(say(.refused) == "my-box is up but refused SSH on port 2222.")
        #expect(say(.tooSlow, retrying: true) == "my-box answered, but the connection is too slow. Still trying.")
        #expect(say(.tooSlow) == "my-box answered, but the connection is too slow.")
        #expect(say(.unknownHost) == "Couldn't look up box.example.com. Check your network, the spelling, and Tailscale if it's a Tailscale name.")
        #expect(say(.droppedAtLogin, retrying: true) == "my-box hung up during the login.")
        #expect(say(.droppedAtLogin) == "my-box hung up during the login. It may be refusing the key or password for dev.")
        #expect(say(.hungUpAtLogin) == "my-box keeps hanging up during the login, so Herdr stopped trying. It may be refusing the key or password for dev. Check them, then tap Retry.")
        #expect(say(.other) == "Couldn't reach my-box.")
        #expect(say(.hostKeyUnknown).contains("hasn't sent your password"))
    }

    /// Something answered, so neither the network nor Tailscale is to blame.
    @Test func anAnswerRulesOutTheNetwork() {
        for f in [ConnectFailure.refused, .tooSlow, .loginRefused, .coreMissing, .coreSilent, .dropped] {
            for n in [NetworkState(satisfied: false), NetworkState(cellular: true)] {
                let s = say(f, "100.64.0.10", n)
                #expect(!s.contains("Tailscale") && !s.contains("internet"), "\(f): \(s)")
            }
        }
    }

    @Test func failuresFromErrors() {
        for (kind, f): (String, ConnectFailure) in [("auth", .loginRefused), ("not_installed", .coreMissing), ("needs_update", .coreOutdated),
                                                   ("timeout", .coreSilent), ("lost", .dropped), ("whatever", .other)] {
            #expect(ConnectFailure(HerdrError(kind: kind, message: "x")) == f)
        }
        #expect(ConnectFailure(ConnectFailure.refused) == .refused)
    }

    // MARK: Log

    @Test func logReadsLikeAnAccount() {
        var log = ConnectionLog()
        let cell = NetworkState(cellular: true, expensive: true, tunnel: true)
        let a = log.begin(.coldLaunch, host: "100.64.0.10", port: 22, network: cell, at: Date(timeIntervalSince1970: 0))
        log.end(.failed(.noAnswer), for: a, after: 8, retryIn: 1)
        let b = log.begin(.tunnelAppeared, host: "100.64.0.10", port: 22, network: cell)
        log.mark(.key, for: b, after: 0.74); log.mark(.hello, for: b, after: 1.61)
        log.end(.connected, for: b, after: 1.7)
        log.end(.abandoned, for: b, after: 9)      // too late: it connected
        let full = log.text(header: "Herdr 1.0", masked: false), copy = log.text(header: "Herdr 1.0", masked: true)
        #expect(full.contains("app opened | cellular | tunnel: yes | expensive\n  100.64.0.10:22 (tailnet)\n  failed after 8.00 s: TCP got no answer, retry in 1.00 s"))
        #expect(full.contains("tunnel appeared") && full.contains("key 0.74 s, hello 1.61 s\n  connected in 1.70 s"))
        #expect(full.range(of: "#2")!.lowerBound < full.range(of: "#1")!.lowerBound)
        #expect(copy.contains("100.x.x.x:22") && !copy.contains("100.64"))
    }

    @Test func aLateNetworkReportIsFilledInOnce() {
        var log = ConnectionLog()
        let id = log.begin(.coldLaunch, host: "127.0.0.1", port: 9, network: nil)
        log.end(.failed(.refused), for: id, after: 0.1)
        log.note(NetworkState(cellular: true), for: id)
        log.note(NetworkState(wifi: true), for: id)
        #expect(log.text(header: "", masked: true).contains("app opened | cellular | tunnel: no"))
    }

    @Test func copyMasksEveryKindOfAddress() {
        var log = ConnectionLog()
        let hosts = ["100.64.0.10", "fd7a:115c:a1e0::42", "box.tail1234.ts.net", "192.168.1.9", "my-box.local", "203.0.113.7", "2001:db8::1", "box.example.com", "my-box"]
        for h in hosts { log.end(.failed(.noAnswer), for: log.begin(.user, host: h, port: 22, network: nil), after: 1) }
        let copy = log.text(header: "", masked: true), full = log.text(header: "", masked: false)
        for h in hosts { #expect(!copy.contains(h), "\(h)"); #expect(full.contains(h)) }
        for part in ["tail1234", "my-box", "example", "113", "db8"] { #expect(!copy.contains(part), "\(part)") }
    }

    @Test func theLogShowsWhichAddressWon() throws {
        var log = ConnectionLog()
        let all = [MachineAddress(host: "192.168.1.9"), .init(host: "my-box.local", port: 2222), .init(host: "100.64.0.10"), .init(host: "box.example.com")]
        let id = log.begin(.coldLaunch, all, network: nil)
        #expect(log.text(header: "", masked: false).contains("192.168.1.9:22 (private): not tried yet"))
        log.dialled(0, for: id, after: 0)
        log.ended(0, .failed(.hostKeyChanged), for: id, after: 0.1)
        log.dialled(1, for: id, after: 0.1); log.dialled(2, for: id, after: 0.1)
        log.ended(2, .won, for: id, after: 0.4)
        log.mark(.key, for: id, after: 0.4); log.end(.connected, for: id, after: 1.7)
        let full = log.text(header: "", masked: false), copy = log.text(header: "", masked: true)
        #expect(full.hasSuffix("""
          192.168.1.9:22 (private): from 0.00 s, host key changed at 0.10 s
          my-box.local:2222 (local): from 0.10 s, closed
          100.64.0.10:22 (tailnet): from 0.10 s, answered first at 0.40 s
          box.example.com:22 (name): not tried
          key 0.40 s
          connected in 1.70 s
        """))
        #expect(copy.contains("private address:22: from") && copy.contains("*.local, other port: from") && copy.contains("100.x.x.x:22: from"))
        for part in ["192.168", "my-box", "2222", "100.64", "example"] { #expect(!copy.contains(part), "\(part)") }
        #expect(try JSONDecoder().decode(ConnectionLog.self, from: JSONEncoder().encode(log)) == log)
    }

    /// For Settings: the address that won doesn't hide what another one showed.
    @Test func anotherKeyBehindAWorkingAddress() {
        var log = ConnectionLog()
        let box = UUID(), all = [MachineAddress(host: "192.168.1.9"), .init(host: "box.example.com"), .init(host: "my-box.local")]
        let id = log.begin(.user, all, network: nil, machine: box)
        log.ended(1, .failed(.hostKeyChanged), for: id, after: 0.3); log.ended(2, .failed(.hostKeyChanged), for: id, after: 0.3)
        log.ended(0, .won, for: id, after: 0.4)
        _ = log.begin(.user, all, network: nil, machine: UUID())
        #expect(log.otherKeys(of: box) == ["box.example.com"], "another machine at a home address is no news")
        _ = log.begin(.retry, all, network: nil, machine: box)
        #expect(log.otherKeys(of: box) == [])
    }

    /// The log an older version left behind.
    @Test func readsAnOlderLog() throws {
        let json = #"{"next":2,"entries":[{"id":1,"date":0,"trigger":"coldLaunch","host":"100.64.0.10","port":22,"steps":[{"step":"key","at":0.5}],"outcome":{"connected":{}},"took":1}]}"#
        let log = try JSONDecoder().decode(ConnectionLog.self, from: Data(json.utf8))
        #expect(log.text(header: "", masked: false).contains("100.64.0.10:22 (tailnet), key 0.50 s\n  connected in 1.00 s"))
    }

    @Test func copyHidesAnUnusualPort() {
        var log = ConnectionLog()
        for p in [22, 2222] { _ = log.begin(.user, host: "box.example.com", port: p, network: nil) }
        let copy = log.text(header: "", masked: true)
        #expect(copy.contains("host name:22") && copy.contains("host name, other port") && !copy.contains("2222"))
        #expect(log.text(header: "", masked: false).contains("box.example.com:2222"))
    }

    @Test func aRemovedMachineTakesItsEntriesAlong() {
        var log = ConnectionLog()
        let a = UUID(), b = UUID()
        _ = log.begin(.user, host: "old.example.com", port: 22, network: nil, machine: a)
        _ = log.begin(.user, host: "new.example.com", port: 22, network: nil, machine: a)     // its address was edited
        _ = log.begin(.user, host: "new.example.com", port: 22, network: nil, machine: b)
        #expect(!log.text(header: "", masked: false).contains(a.uuidString))
        log.forget(machine: a)
        #expect(log.entries.map(\.machine) == [b])
    }

    @Test func keepsTheLastFifty() throws {
        var log = ConnectionLog()
        for _ in 0..<60 { log.end(.failed(.refused), for: log.begin(.retry, host: "127.0.0.1", port: 9, network: nil), after: 0.1) }
        #expect(log.entries.map(\.id) == Array(11...60))
        var again = try JSONDecoder().decode(ConnectionLog.self, from: JSONEncoder().encode(log))
        #expect(again == log)
        #expect(again.begin(.retry, host: "127.0.0.1", port: 9, network: nil) == 61)
    }

    /// Errors and settings full of secrets go in; none come out, on screen, copied or stored.
    @Test func secretsNeverReachTheLog() throws {
        let password = "planted-hunter2", key = "-----BEGIN OPENSSH PRIVATE KEY-----planted-b3BlbnNzaA", user = "planted-user", screen = "planted$ cat secrets"
        var log = ConnectionLog()
        let network = NetworkState(wifi: true, signature: "en0 \(password) \(key)")
        for kind in ["auth", "not_installed", "needs_update", "timeout", "lost", "ssh", nil] {
            let error = HerdrError(kind: kind, message: "login \(user):\(password) failed", hint: "\(key) \(screen)")
            let id = log.begin(.user, host: "\(user)@box.example.com", port: 22, network: network)
            log.mark(.key, for: id, after: 0.1)
            log.end(.failed(ConnectFailure(error)), for: id, after: 1)
        }
        let stored = String(decoding: try JSONEncoder().encode(log), as: UTF8.self)
        for text in [log.text(header: "", masked: false), log.text(header: "", masked: true), stored] {
            #expect(!text.contains("planted") && !text.contains("PRIVATE KEY"))
            #expect(text.contains("22"))
        }
    }
}
