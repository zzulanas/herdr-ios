import Foundation
import Testing
@testable import HerdrKit

/// Plays the store's part with a fake clock: runs timers, records dials and probes.
private struct Rig {
    typealias M = ConnectionMachine
    var m: M
    var now: TimeInterval = 100
    var timers: [M.TimerID: (token: Int, at: TimeInterval)] = [:]
    var dials: [(gen: Int, why: M.Trigger, at: TimeInterval)] = []
    var probes: [(gen: Int, id: Int, at: TimeInterval)] = []
    var closes = 0
    var tunnelChecks = 0
    /// What `.checkTunnel` finds.
    var tunnel = false

    init(random: Double = 0.5) { m = M(random: { random }) }     // 0.5 = no jitter

    mutating func send(_ e: M.Event) {
        for f in m.handle(e, at: now) {
            switch f {
            case .dial(let g, let why): dials.append((g, why, now))
            case .closeLink: closes += 1
            case .probe(let g, let id): probes.append((g, id, now))
            case .checkTunnel: tunnelChecks += 1; send(.tunnel(tunnel))
            case .startTimer(let id, let token, let after): timers[id] = (token, now + after)
            case .cancelTimer(let id): timers[id] = nil
            }
        }
    }

    /// Lets time pass, firing timers in order. `failing` fails every dial the moment it starts.
    mutating func run(_ seconds: TimeInterval, failing: Bool = false) {
        let end = now + seconds
        var failed = dials.count
        while let next = timers.min(by: { $0.value.at < $1.value.at }), next.value.at <= end {
            now = max(now, next.value.at)
            timers[next.key] = nil
            send(.timer(next.key, token: next.value.token))
            if failing, dials.count > failed { failed = dials.count; fail() }
        }
        now = end
    }

    mutating func fail(retryable: Bool = true) { send(.dialFailed(m.generation, retryable: retryable)) }
    mutating func succeed() { send(.dialSucceeded(m.generation)) }
    var last: M.Trigger? { dials.last?.why }

    static let known = M.Target(id: "a", known: true)
    static let tailnet = M.Target(id: "a", known: true, tailnet: true)
    static let new = M.Target(id: "b", known: false)
    static let wifi = NetworkState(wifi: true, signature: "wifi")
    static let cell = NetworkState(cellular: true, expensive: true, signature: "cell")
    static let none = NetworkState(satisfied: false, signature: "none")

    static func dialing(_ t: M.Target = known, on n: NetworkState = wifi) -> Rig {
        var r = Rig(); r.send(.network(n)); r.send(.connect(t, .coldLaunch)); return r
    }
    /// Connected long enough to count as stable.
    static func connected(_ t: M.Target = known, on n: NetworkState = wifi) -> Rig {
        var r = dialing(t, on: n); r.succeed(); r.run(60); return r
    }
}

@Suite struct ConnectionMachineTests {
    // MARK: Several addresses

    /// The address that won died before herdr-core said hello: the others get their chance at once, but only once.
    @Test func aWinnerThatDiesMakesRoomForTheOthers() {
        var r = Rig.dialing()
        r.send(.dialFailed(r.m.generation, retryable: true, elsewhere: true))
        #expect(r.dials.count == 2 && r.last == .otherAddress && r.m.state == .dialing)
        r.send(.dialFailed(r.m.generation, retryable: true, elsewhere: true))
        #expect(r.dials.count == 2 && r.m.state == .waiting(until: 101), "a box that drops everyone isn't hammered")
        r.run(1); r.succeed(); r.run(60)
        r.send(.linkLost(r.m.generation))
        r.send(.dialFailed(r.m.generation, retryable: true, elsewhere: true))
        #expect(r.last == .otherAddress, "a connection in between gives it another go")
    }

    /// Another machine at the home address, the real one silent: tries go on, for the usual 3 minutes.
    @Test func aStrangerAtAHomeAddressDoesntStopTheRetriesNorExtendThem() {
        let silent = AddressFailure(.init(host: "100.64.0.10"), .noAnswer)
        for host in ["192.168.1.9", "my-box.local"] {
            let why = AddressFailure.telling([AddressFailure(.init(host: host), .hostKeyChanged, wrongKey: "x"), silent])
            var r = Rig.dialing()
            r.send(.dialFailed(r.m.generation, retryable: why.failure.retryable))
            #expect(r.m.retrying, "\(host)")
            r.run(170, failing: true)
            #expect(r.m.retrying)
            r.run(30, failing: true)
            #expect(r.m.state == .paused(.gaveUp))
            let dials = r.dials.count
            r.run(600, failing: true)
            #expect(r.dials.count == dials)
        }
        // The same at an address that means one machine everywhere is the full stop.
        for host in ["box.tail1234.ts.net", "192.0.2.10", "box.example.com"] {
            let why = AddressFailure.telling([AddressFailure(.init(host: host), .hostKeyChanged, wrongKey: "x"), silent])
            var r = Rig.dialing()
            r.send(.dialFailed(r.m.generation, retryable: why.failure.retryable))
            #expect(r.m.state == .needsUser, "\(host)")
        }
    }

    @Test func otherAddressesDontHelpEverywhere() {
        var refused = Rig.dialing()
        refused.send(.dialFailed(refused.m.generation, retryable: false, elsewhere: true))
        #expect(refused.m.state == .needsUser && refused.dials.count == 1)
        var new = Rig.dialing(Rig.new)
        new.send(.dialFailed(new.m.generation, retryable: true, elsewhere: true))
        #expect(new.m.state == .paused(.neverConnected) && new.dials.count == 1)
        var offline = Rig.dialing(on: Rig.none)
        offline.send(.dialFailed(offline.m.generation, retryable: true, elsewhere: true))
        #expect(offline.m.state == .offline)
        // Hanging up at the login counts at every address: it's the same box.
        var drops = Rig.dialing()
        for _ in 0..<3 { drops.send(.dialFailed(drops.m.generation, retryable: true, atLogin: true, elsewhere: true)); drops.run(3) }
        #expect(drops.m.state == .needsUser)
    }

    // MARK: Cold launch, backoff, giving up

    @Test func coldLaunchDialsAndRetriesAKnownMachine() {
        var r = Rig.dialing()
        #expect(r.dials.count == 1 && r.last == .coldLaunch && r.m.state == .dialing)
        r.fail()
        #expect(r.m.state == .waiting(until: 101) && r.m.retrying)
        r.run(1)
        #expect(r.dials.count == 2 && r.last == .retry && r.m.state == .dialing)
    }

    @Test func aNewMachineWaitsForRetry() {
        var r = Rig.dialing(Rig.new)
        r.fail()
        #expect(r.m.state == .paused(.neverConnected) && !r.m.retrying)
        r.run(600)
        r.send(.network(Rig.cell))
        r.send(.tunnel(true))
        r.send(.foreground)             // a system alert went away, nobody left
        #expect(r.dials.count == 1)
        r.send(.retry(Rig.new))
        #expect(r.dials.count == 2 && r.last == .user)
        r.fail(); r.run(5)
        r.send(.background); r.send(.foreground)    // off to add the key, and back
        #expect(r.dials.count == 3 && r.last == .returnedToApp)
        r.succeed(); r.run(60)          // now it's known
        r.send(.linkLost(r.m.generation)); r.fail()
        #expect(r.m.retrying)
    }

    @Test func backoffGrowsToFifteenSeconds() {
        var r = Rig.dialing()
        r.fail()
        r.run(50, failing: true)
        let at = r.dials.map(\.at)
        #expect(zip(at.dropFirst(), at).map { $0 - $1 } == [1, 2, 4, 8, 15, 15])
    }

    @Test func jitterStaysWithinAFifth() {
        for (random, wait) in [(0.0, 0.8), (0.999999, 1.2)] {
            var r = Rig(random: random)
            r.send(.connect(Rig.known, .coldLaunch)); r.fail()
            guard case .waiting(let until?) = r.m.state else { Issue.record("not waiting"); return }
            #expect(abs(until - 100 - wait) < 0.001)
        }
    }

    @Test func pausesAfterThreeMinutes() {
        var r = Rig.dialing()
        r.fail(); r.run(170, failing: true)
        #expect(r.m.retrying)
        r.run(30, failing: true)
        #expect(r.m.state == .paused(.gaveUp) && !r.m.retrying)
        let n = r.dials.count
        r.run(3600)
        #expect(r.dials.count == n)
    }

    @Test func aPausedMachineStartsAgain() {
        func paused(_ t: ConnectionMachine.Target = Rig.known) -> Rig {
            var r = Rig.dialing(t); r.fail(); r.run(200, failing: true)
            #expect(r.m.state == .paused(.gaveUp)); return r
        }
        var r = paused(); r.send(.network(Rig.cell)); #expect(r.last == .networkChange && r.m.state == .dialing)
        r.fail(); #expect(r.m.state == .waiting(until: r.now + 1))       // from the top
        r = paused(); r.send(.foreground); #expect(r.last == .returnedToApp && r.m.state == .dialing)
        r = paused(); r.send(.retry(Rig.known)); #expect(r.last == .user && r.m.state == .dialing)
        r = paused(Rig.tailnet); r.tunnel = true; r.run(1.5); #expect(r.last == .tunnelAppeared && r.m.state == .dialing)
    }

    // MARK: What a person has to fix

    @Test func refusedLoginKeyOrCoreIsNeverRetried() {
        var r = Rig.dialing(Rig.tailnet)
        r.fail(retryable: false)
        #expect(r.m.state == .needsUser && !r.m.retrying && r.timers.isEmpty)
        r.run(600)
        r.send(.network(Rig.cell)); r.send(.tunnel(true))
        r.send(.background); r.send(.foreground); r.run(600)
        #expect(r.dials.count == 1)
        r.send(.retry(Rig.tailnet))
        #expect(r.dials.count == 2)
        let kinds = ConnectFailure.allCases.filter { !$0.retryable }
        #expect(Set(kinds) == [.badPort, .hungUpAtLogin, .loginRefused, .hostKeyChanged, .hostKeyUnknown, .noKey, .coreMissing, .coreOutdated])
    }

    /// Servers with a low MaxAuthTries hang up on a bad password instead of refusing it.
    @Test func hangingUpAtTheLoginStopsAfterThree() {
        func drop(_ r: inout Rig) { r.send(.dialFailed(r.m.generation, retryable: true, atLogin: true)) }
        var r = Rig.dialing()
        drop(&r); r.run(1); drop(&r); r.run(2)
        #expect(r.m.state == .dialing)
        drop(&r)
        #expect(r.m.state == .needsUser && r.dials.count == 3)
        r.send(.network(Rig.cell)); r.send(.background); r.send(.foreground); r.run(600)
        #expect(r.dials.count == 3)
        r.send(.retry(Rig.known)); drop(&r)
        #expect(r.m.retrying)                   // asked for: counted afresh
        // In a row only: other failures and changes of network don't add up to a refusal.
        r.run(1); r.fail(); r.run(2); drop(&r); r.run(4); drop(&r)
        #expect(r.m.retrying)
        r = Rig.dialing()
        for i in 0..<5 {
            r.send(.dialAnswered(r.m.generation)); r.run(3)
            r.send(.network(i % 2 == 0 ? Rig.cell : Rig.wifi)); drop(&r)
        }
        #expect(r.m.state == .dialing)
        // Leaving and returning doesn't buy three more tries.
        r = Rig.dialing()
        drop(&r); r.run(1); drop(&r); r.send(.background); r.run(5); r.send(.foreground); drop(&r)
        #expect(r.m.state == .needsUser)
    }

    // MARK: Network changes

    @Test func aPathChangeProbesAHealthyLinkAndKeepsIt() {
        var r = Rig.connected()
        r.send(.network(Rig.cell))
        #expect(r.probes.isEmpty)
        r.run(0.3)
        #expect(r.probes.count == 1 && r.m.state == .probing)
        r.send(.probeFinished(r.m.generation, probe: r.probes[0].id, alive: true))
        #expect(r.m.state == .connected && r.dials.count == 1 && r.closes == 0)
    }

    @Test func aDeadLinkIsRedialledAtOnce() {
        var r = Rig.connected()
        r.send(.network(Rig.cell)); r.run(0.3)
        r.send(.probeFinished(r.m.generation, probe: r.probes[0].id, alive: false))
        #expect(r.m.state == .dialing && r.last == .probeFailed && r.dials[1].at == r.now)
    }

    @Test func theFirstReportAndRepeatsAreNotChanges() {
        var r = Rig(); r.send(.connect(Rig.known, .coldLaunch)); r.succeed()
        for _ in 0..<5 { r.send(.network(Rig.wifi)); r.run(1) }
        #expect(r.probes.isEmpty)
        r = Rig(); r.send(.connect(Rig.known, .coldLaunch)); r.send(.network(Rig.wifi)); r.run(3)
        #expect(r.dials.count == 1)
    }

    @Test func flappingWhileConnectedProbesOnceAtATime() {
        var r = Rig.connected()
        for i in 0..<20 { r.send(.network(i % 2 == 0 ? Rig.cell : Rig.wifi)); r.run(0.05) }   // 1 s of it
        #expect(r.probes.count == 1 && r.m.state == .probing)
        // It moved again during the probe, so an "alive" is checked once more.
        r.run(0.3)
        r.send(.probeFinished(r.m.generation, probe: r.probes[0].id, alive: true))
        #expect(r.probes.count == 2)
        r.send(.probeFinished(r.m.generation, probe: r.probes[1].id, alive: true))
        #expect(r.m.state == .connected && r.dials.count == 1)
    }

    @Test func flappingWhileDiallingDialsAtMostEveryTwoSeconds() {
        var r = Rig.dialing()
        for i in 0..<100 { r.send(.network(i % 2 == 0 ? Rig.cell : Rig.wifi)); r.run(0.1) }   // 10 s of it
        let at = r.dials.map(\.at)
        #expect(zip(at.dropFirst(), at).allSatisfy { $0 - $1 >= 2 - 1e-6 })
        #expect((5...6).contains(r.dials.count))
    }

    @Test func aPathChangeWhileWaitingDialsAfresh() {
        var r = Rig.dialing()
        r.fail(); r.run(10, failing: true)      // deep into the backoff
        r.send(.network(Rig.cell))
        #expect(r.last == .networkChange && r.dials.last?.at == r.now)
        r.fail()
        #expect(r.m.state == .waiting(until: r.now + 1))
    }

    @Test func aLateRedialLeavesADialThatAnsweredAlone() {
        var r = Rig.dialing()
        r.run(0.5); r.send(.network(Rig.cell))
        r.send(.dialAnswered(r.m.generation)); r.run(5)
        #expect(r.dials.count == 1)
        // The network moved under it, so once connected it's checked.
        r = Rig.dialing(); r.run(0.5); r.send(.network(Rig.cell)); r.succeed(); r.run(0.3)
        #expect(r.probes.count == 1)
    }

    /// The review's sequence: a 6 s login on a network that keeps changing connects on the first dial.
    @Test(arguments: [5.0, 3.0]) func aSlowLoginOutlastsNetworkChanges(every: TimeInterval) {
        var r = Rig.dialing()
        var isCell = false, next = every
        for t in 1...6 {
            r.run(1)
            if t == 1 { r.send(.dialAnswered(r.m.generation)) }
            if Double(t) >= next, t < 6 { isCell.toggle(); r.send(.network(isCell ? Rig.cell : Rig.wifi)); next += every }
        }
        r.succeed()
        #expect(r.m.state == .connected && r.dials.count == 1)
        r.run(0.3)
        #expect(r.probes.count == 1)            // it moved: make sure
        r.send(.probeFinished(r.m.generation, probe: r.probes[0].id, alive: true))
        #expect(r.m.state == .connected && r.dials.count == 1 && r.closes == 0)
    }

    @Test func anAnsweredDialWhoseNetworkDiedIsReplacedAtOnce() {
        var r = Rig.dialing()
        r.fail(); r.run(20, failing: true); r.run(15)       // deep into the backoff
        r.send(.dialAnswered(r.m.generation)); r.run(3)
        r.send(.network(Rig.cell)); r.run(5)
        let n = r.dials.count
        r.fail()
        #expect(r.dials.count == n + 1 && r.last == .networkChange && r.dials.last?.at == r.now)
        // Never faster than every 2 s, also when it dies at once.
        r.send(.dialAnswered(r.m.generation)); r.run(0.5); r.send(.network(Rig.wifi)); r.fail()
        #expect(r.dials.count == n + 1)
        r.run(1.5)
        #expect(r.dials.count == n + 2)
        // Up, but dead: the probe finds out.
        r.send(.dialAnswered(r.m.generation)); r.run(1); r.send(.network(Rig.cell)); r.succeed(); r.run(0.3)
        r.send(.probeFinished(r.m.generation, probe: r.probes.last!.id, alive: false))
        #expect(r.m.retrying)
    }

    @Test func changesBetweenTheSameNetworksDontExtendTheLimit() {
        var r = Rig.dialing()
        r.fail()
        for i in 0..<60 { r.run(3.1, failing: true); r.send(.network(i % 2 == 0 ? Rig.cell : Rig.wifi)); if r.m.state == .dialing { r.fail() } }
        r.run(20, failing: true)
        #expect(r.m.state == .paused(.gaveUp))
        // Paused, a change is worth one try, and a new network a fresh start.
        var n = r.dials.count
        r.send(.network(Rig.cell)); r.fail(); r.run(60, failing: true)
        #expect(r.dials.count == n + 1 && r.m.state == .paused(.gaveUp))
        n = r.dials.count
        r.send(.network(NetworkState(wifi: true, signature: "other wifi"))); r.fail()
        #expect(r.m.retrying); r.run(60, failing: true)
        #expect(r.dials.count > n + 3)
    }

    @Test func noNetworkStopsDiallingButChecksNowAndThen() {
        var r = Rig.dialing()
        r.send(.network(Rig.none))
        #expect(r.m.state == .offline && r.closes == 1 && r.m.retrying)
        r.run(29); #expect(r.dials.count == 1)
        r.run(1); #expect(r.dials.count == 2 && r.last == .offlineCheck)
        r.fail(); #expect(r.m.state == .offline)
        r.send(.network(Rig.cell))
        #expect(r.m.state == .offline)          // 2 s haven't passed since the check
        r.run(2)
        #expect(r.m.state == .dialing && r.last == .networkChange)
    }

    @Test func startingWithNoNetworkIsOffline() {
        var r = Rig(); r.send(.connect(Rig.known, .coldLaunch)); r.send(.network(Rig.none))
        #expect(r.m.state == .offline)
        r = Rig.connected(); r.send(.network(Rig.none)); r.run(0.3)
        r.send(.probeFinished(r.m.generation, probe: 1, alive: false))
        #expect(r.m.state == .offline)
    }

    // MARK: Tunnel

    @Test func theTunnelAppearingDialsNow() {
        var r = Rig(); r.send(.tunnel(false)); r.send(.connect(Rig.tailnet, .coldLaunch))
        r.run(5)
        #expect(r.tunnelChecks == 5 && r.dials.count == 1)      // looked for while dialling, too
        r.tunnel = true; r.run(1)
        #expect(r.dials.count == 2 && r.last == .tunnelAppeared)
        r.run(10); #expect(r.tunnelChecks == 6)                 // found: stop looking
    }

    @Test func onlyATailnetAddressLooksForTheTunnel() {
        var r = Rig(); r.send(.tunnel(false)); r.send(.connect(Rig.known, .coldLaunch)); r.fail(); r.run(10)
        #expect(r.tunnelChecks == 0)
        r = Rig(); r.send(.tunnel(false)); r.send(.connect(Rig.tailnet, .coldLaunch)); r.succeed(); r.run(10)
        #expect(r.tunnelChecks == 0)
    }

    /// iOS reports the new path just after we saw the tunnel ourselves: one dial, not two.
    @Test func tunnelAndPathReportTogetherDialOnce() {
        var r = Rig(); r.send(.network(Rig.cell)); r.send(.connect(Rig.tailnet, .coldLaunch)); r.fail(); r.run(0.9)
        r.tunnel = true
        var n = Rig.cell; n.tunnel = true; n.signature = "cell+tun"
        r.run(4); let before = r.dials.count
        r.send(.dialAnswered(r.m.generation)); r.send(.network(n)); r.run(1.9)
        #expect(r.dials.count - before <= 1)
    }

    // MARK: Away and back

    @Test func backWithinTheGraceProbes() {
        var r = Rig.connected()
        r.send(.background); r.run(5)
        #expect(r.m.state == .connected && r.closes == 0)
        r.send(.foreground)
        #expect(r.m.state == .probing && r.probes.count == 1 && r.timers.isEmpty)
    }

    @Test func backAfterTheGraceDials() {
        var r = Rig.connected()
        r.send(.background); r.run(8)
        #expect(r.m.state == .suspended && r.closes == 1)
        r.send(.network(Rig.cell)); r.run(600)
        #expect(r.dials.count == 1)             // nothing in the background
        r.send(.foreground)
        #expect(r.dials.count == 2 && r.last == .returnedToApp)
    }

    @Test func noDiallingInTheBackground() {
        var r = Rig.dialing(); r.fail()
        r.send(.background); r.run(600)
        #expect(r.dials.count == 1 && r.m.state == .waiting(until: nil))
        r = Rig.dialing(); r.send(.background); r.fail(); r.run(600)
        #expect(r.dials.count == 1 && r.m.state == .suspended)
        r = Rig.connected(); r.send(.background); r.send(.linkLost(r.m.generation)); r.run(600)
        #expect(r.dials.count == 1)
        r.send(.foreground); #expect(r.dials.count == 2)
    }

    @Test func resumeDuringARetryStartsFresh() {
        var r = Rig.dialing()
        r.fail(); r.run(10, failing: true); r.run(15)            // one is dialling
        #expect(r.m.state == .dialing)
        let old = r.m.generation
        r.send(.background); r.run(3); r.send(.foreground)
        #expect(r.last == .returnedToApp && r.m.generation > old)
        r.send(.dialSucceeded(old)); #expect(r.m.state == .dialing)
        r.fail(); #expect(r.m.state == .waiting(until: r.now + 1))
        // Only a system alert: the dial goes on.
        r = Rig.dialing(); r.run(3); r.send(.foreground); r.run(3)
        #expect(r.dials.count == 1)
    }

    /// The old probe's clock ran out while iOS had us asleep; that says nothing about the link.
    @Test func aProbeFromBeforeTheBackgroundIsIgnored() {
        var r = Rig.connected()
        r.send(.callTimedOut(r.m.generation)); r.send(.background); r.run(3); r.send(.foreground)
        r.send(.probeFinished(r.m.generation, probe: r.probes[0].id, alive: false))
        #expect(r.m.state == .probing && r.probes.count == 2)
        r.send(.probeFinished(r.m.generation, probe: r.probes[1].id, alive: true))
        #expect(r.m.state == .connected)
    }

    // MARK: Retry, disconnect, stale results

    @Test func retryTappedMidDial() {
        var r = Rig.dialing()
        r.run(1); r.send(.retry(Rig.known))
        #expect(r.dials.count == 1)             // as fresh as a new one
        r.run(3); r.send(.retry(Rig.known))
        #expect(r.dials.count == 2 && r.last == .user)
        r.send(.dialFailed(r.dials[0].gen, retryable: true))
        #expect(r.m.state == .dialing)
        r.succeed(); #expect(r.m.state == .connected)
        r.send(.retry(Rig.known)); #expect(r.dials.count == 2)
    }

    @Test func savingThenConnectingDialsOnce() {
        var r = Rig()
        r.send(.connect(Rig.known, .user)); r.send(.connect(Rig.known, .user))
        #expect(r.dials.count == 1)
        r.send(.connect(Rig.new, .user))        // another machine is another matter
        #expect(r.dials.count == 2)
    }

    @Test func staleGenerationsChangeNothing() {
        var r = Rig.dialing(); let old = r.m.generation
        r.run(3); r.send(.retry(Rig.known))
        for e: ConnectionMachine.Event in [.dialSucceeded(old), .dialFailed(old, retryable: false), .dialAnswered(old), .linkLost(old),
                                           .callTimedOut(old), .probeFinished(old, probe: 0, alive: false), .timer(.retry, token: 0)] {
            r.send(e)
            #expect(r.m.state == .dialing && r.dials.count == 2)
        }
        r.succeed(); r.send(.linkLost(old)); r.send(.callTimedOut(old))
        #expect(r.m.state == .connected)
    }

    @Test func disconnectStopsEverything() {
        for var r in [Rig.dialing(Rig.tailnet), Rig.connected()] {
            let g = r.m.generation
            r.send(.disconnect)
            #expect(r.m.state == .idle && r.timers.isEmpty && r.closes == 1)
            r.send(.dialSucceeded(g)); r.send(.network(Rig.cell)); r.send(.tunnel(true)); r.send(.background); r.send(.foreground); r.run(600)
            #expect(r.m.state == .idle && r.dials.count == 1)
        }
    }

    // MARK: Loss

    @Test func aTimedOutCallProbesAtOnce() {
        var r = Rig.connected()
        r.send(.callTimedOut(r.m.generation)); r.send(.callTimedOut(r.m.generation))
        #expect(r.probes.count == 1 && r.probes[0].at == r.now)
    }

    @Test func aLostLinkIsDialledAtOnce() {
        var r = Rig.connected()
        r.send(.linkLost(r.m.generation))
        #expect(r.last == .linkLost && r.m.state == .dialing)
    }

    /// Accepts us and hangs up, over and over: back off, don't spin.
    @Test func aLinkThatKeepsDyingBacksOff() {
        var r = Rig.dialing()
        var waits: [TimeInterval] = []
        for _ in 0..<4 {
            r.succeed(); r.run(1); r.send(.linkLost(r.m.generation))
            guard case .waiting(let until?) = r.m.state else { Issue.record("not waiting"); return }
            waits.append(until - r.now); r.run(until - r.now)
        }
        #expect(waits.map { $0.rounded() } == [1, 2, 4, 8])
    }

    @Test(arguments: [1.0, 12.0, 29.0]) func aBoxThatKeepsDroppingUsIsLeftAlone(lasting: TimeInterval) {
        var r = Rig.dialing()
        for _ in 0..<400 where r.m.state != .paused(.gaveUp) {
            if r.m.state == .dialing { r.succeed(); r.run(lasting); r.send(.linkLost(r.m.generation)) } else { r.run(1) }
        }
        #expect(r.m.state == .paused(.gaveUp) && r.now - 100 < 240)
    }

    @Test func aLinkThatLastedGetsAFreshLimit() {
        var r = Rig.dialing()
        r.fail(); r.run(150, failing: true); r.run(15)
        r.succeed(); r.run(31); r.send(.linkLost(r.m.generation)); r.fail(); r.run(100, failing: true)
        #expect(r.m.retrying)
    }
}
