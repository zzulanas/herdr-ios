import Foundation
import Testing
@testable import HerdrKit

/// Repeatable random numbers (SplitMix64).
private struct Seeded: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

@Suite struct AddressRaceTests {
    private let pin = AddressRace.Rule.pinned("right")

    @Test func theFirstGetsAHeadStart() {
        var r = AddressRace(count: 3, rule: pin)
        #expect(r.start() == [.dial(0), .wait])
        #expect(r.waited() == [.dial(1), .dial(2)])
        #expect(r.waited() == [])
        var one = AddressRace(count: 1, rule: pin)
        #expect(one.start() == [.dial(0)])
    }

    @Test func aFailureEndsTheHeadStart() {
        var r = AddressRace(count: 3, rule: pin)
        _ = r.start()
        #expect(r.failed(0) == [.dial(1), .dial(2)])
        #expect(r.waited() == [])
        #expect(r.failed(2) == [])
        #expect(r.failed(1) == [.failed])
    }

    @Test func aWinnerWithinTheHeadStartIsAlone() {
        var r = AddressRace(count: 2, rule: pin)
        _ = r.start()
        #expect(r.showed(0, key: "right") == (.logIn, []))
        #expect(r.waited() == [], "the other one isn't dialled any more")
        #expect(r.hasOthers)
        #expect(r.loggedIn(0) == [.ready(0)])
    }

    @Test func theFirstRightKeyWinsAndTheRestIsClosed() {
        var r = AddressRace(count: 3, rule: pin)
        _ = r.start(); _ = r.waited()
        #expect(r.showed(0, key: "wrong") == (.wrongKey, []))
        #expect(r.failed(0) == [])
        #expect(r.showed(2, key: "right") == (.logIn, [.close(1)]))
        #expect(r.showed(1, key: "right") == (.tooLate, []))
        #expect(r.loggedIn(1) == [.close(1)], "a late one is closed, whatever it says")
        #expect(r.loggedIn(2) == [.ready(2)])
        #expect(r.winner == 2)
    }

    /// Servers renew the session keys of a running connection, and show their host key again.
    @Test func aRenewalIsHeldToTheKeyThatWasLetIn() {
        for rule in [pin, .inOrder] {
            var r = AddressRace(count: 2, rule: rule)
            _ = r.start()
            #expect(r.showed(0, key: "right") == (.logIn, []))
            #expect(r.showed(0, key: "right") == (.sameAgain, []), "during the login")
            #expect(r.showed(0, key: "wrong") == (.wrongKey, []))
            _ = r.loggedIn(0)
            for _ in 0..<3 { #expect(r.showed(0, key: "right") == (.sameAgain, [])) }
            #expect(r.showed(0, key: "wrong") == (.wrongKey, []))
            #expect(r.showed(0, key: "right") == (.sameAgain, []), "the wrong one isn't remembered")
            #expect(r.showed(1, key: "right") == (.tooLate, []))
            #expect(r.winner == 0)
        }
    }

    /// A dead winner is a failed attempt. Whether there's more to try is up to the next one.
    @Test func theWinnerFails() {
        var r = AddressRace(count: 2, rule: pin)
        _ = r.start(); _ = r.waited(); _ = r.showed(1, key: "right")
        #expect(r.failed(1) == [.failed])
        #expect(r.hasOthers)
        var none = AddressRace(count: 2, rule: pin)
        _ = none.start(); _ = none.failed(0); _ = none.showed(1, key: "right")
        #expect(none.failed(1) == [.failed])
        #expect(!none.hasOthers, "the other one had already failed")
    }

    @Test func withoutAPinTheyGoOneByOne() {
        var r = AddressRace(count: 3, rule: .inOrder)
        #expect(r.start() == [.dial(0)])
        #expect(r.waited() == [])
        #expect(r.failed(0) == [.dial(1)])
        #expect(r.showed(1, key: "a") == (.logIn, []))
        #expect(r.failed(1) == [.dial(2)], "it refused the login: not our machine, perhaps")
        #expect(r.showed(2, key: "b") == (.logIn, []))
        #expect(r.loggedIn(2) == [.ready(2)])
    }

    @Test func aNewKeyIsAskedAboutFirst() {
        var r = AddressRace(count: 3, rule: .askFirst)
        #expect(r.start() == [.dial(0)])
        #expect(r.waited() == [])
        #expect(r.failed(0) == [.dial(1)])
        #expect(r.showed(1, key: "a") == (.notTrusted, []))
        #expect(r.failed(1) == [.failed], "the next one isn't tried behind the question")
        #expect(r.winner == nil && !r.hasOthers)
    }

    @Test func cancelling() {
        var r = AddressRace(count: 3, rule: pin)
        _ = r.start(); _ = r.failed(0)
        #expect(r.cancel() == [.close(1), .close(2)])
        #expect(r.showed(1, key: "right") == (.tooLate, []))
        #expect(r.failed(1) == [] && r.waited() == [] && r.cancel() == [])
    }

    /// Anything in any order, also from addresses that lost long ago.
    @Test func randomRaces() {
        for seed in 0..<20_000 {
            var rng = Seeded(state: UInt64(seed))
            let n = Int.random(in: 1...4, using: &rng), rule = Bool.random(using: &rng) ? pin : .inOrder
            var r = AddressRace(count: n, rule: rule)
            var dialled: Set<Int> = [], open: Set<Int> = [], mayLogIn: [Int] = [], ends = 0, ready: Int?
            func take(_ effects: [AddressRace.Effect]) {
                for e in effects {
                    switch e {
                    case .dial(let i): #expect(dialled.insert(i).inserted, "dialled twice"); open.insert(i)
                    case .close(let i): open.remove(i); #expect(i != ready, "closed the winner")
                    case .ready(let i): ready = i; ends += 1
                    case .failed: ends += 1
                    case .wait: break
                    }
                }
            }
            take(r.start())
            for _ in 0..<40 {
                let i = Int.random(in: 0..<n, using: &rng)
                switch Int.random(in: 0..<10, using: &rng) {
                case 0...3 where dialled.contains(i) && !mayLogIn.contains(i):
                    let key = Bool.random(using: &rng) ? "right" : "wrong"
                    let (answer, effects) = r.showed(i, key: key)
                    if answer == .logIn {
                        #expect(key == "right" || rule == .inOrder)
                        #expect(open.contains(i))
                        mayLogIn.append(i)
                    }
                    take(effects)
                    if answer != .logIn { open.remove(i); take(r.failed(i)) }       // its transport hangs up
                case 4...5 where mayLogIn.contains(i): take(r.loggedIn(i))
                case 6...7 where dialled.contains(i) && i != ready: open.remove(i); take(r.failed(i))
                case 8: take(r.waited())
                case 9 where seed % 5 == 0: take(r.cancel())
                default: break
                }
                if case .pinned = rule { #expect(mayLogIn.count <= 1, "two got the login") }
                #expect(ends <= 1)
                if let ready { #expect(open == [ready] && r.winner == ready, "a loser is still open") }
            }
            // Whatever is still open fails in the end, and then the race is over.
            take(r.waited())
            for _ in 0..<n { for i in open where i != ready { open.remove(i); take(r.failed(i)) } }
            #expect(ends == 1 || seed % 5 == 0, "seed \(seed) never ended")
        }
    }

    @Test func order() {
        let home = MachineAddress(host: "192.168.1.9"), local = MachineAddress(host: "my-box.local"), tail = MachineAddress(host: "100.64.0.10")
        func order(_ last: MachineAddress? = nil, unlucky: MachineAddress? = nil, cellular: Bool = false) -> [MachineAddress] {
            AddressRace.order([home, tail, local], lastWinner: last, unlucky: unlucky, cellularOnly: cellular)
        }
        #expect(order() == [home, tail, local])
        #expect(order(cellular: true) == [tail, home, local], "later, but not left out")
        #expect(order(local) == [local, home, tail])
        #expect(order(home, cellular: true) == [home, tail, local], "a subnet router")
        #expect(order(home, unlucky: home) == [tail, local, home])
        #expect(order(.init(host: "gone.example.com")) == [home, tail, local])
    }
}

/// An address made of a delay, a key and what happens after.
private final class FakeLeg: ByteTransport, @unchecked Sendable {
    enum End { case works, refusesLogin, noAnswer, hangsUpAtOnce }
    let after: TimeInterval, key: String, end: End, check: RaceTransport.KeyCheck, log: Log
    let lock = NSLock()
    var isClosed = false
    var onClose: (@Sendable (Error?) -> Void)?
    init(_ after: TimeInterval, key: String, end: End, check: @escaping RaceTransport.KeyCheck, log: Log) {
        self.after = after; self.key = key; self.end = end; self.check = check; self.log = log
        log.add(self)
    }

    final class Log: @unchecked Sendable {
        let lock = NSLock()
        private var _legs: [FakeLeg] = [], _passwords: [String] = []
        var legs: [FakeLeg] { lock.withLock { _legs } }
        /// The keys of the boxes that were sent the password.
        var passwords: [String] { lock.withLock { _passwords } }
        func add(_ l: FakeLeg) { lock.withLock { _legs.append(l) } }
        func password(to key: String) { lock.withLock { _passwords.append(key) } }
    }

    func start(onBytes: @escaping @Sendable (Data) -> Void, onStderr: @escaping @Sendable (Data) -> Void,
               onClose: @escaping @Sendable (Error?) -> Void) async throws {
        // Deaf to being closed, like a login Citadel is in the middle of.
        try? await Task.sleep(for: .seconds(after))
        if end == .noAnswer { close(); throw ConnectFailure.noAnswer }
        do { try check(key) } catch { close(); throw error }
        log.password(to: key)
        if end == .refusesLogin { close(); throw ConnectFailure.loginRefused }
        if lock.withLock({ isClosed }) { throw HerdrError.lost }
        if end == .hangsUpAtOnce { close(); onClose(HerdrError.lost); return }
        lock.withLock { self.onClose = onClose }
        onBytes(Data(key.utf8))
    }
    func write(_ data: Data) async throws {}
    func close() {
        let tell: (@Sendable (Error?) -> Void)? = lock.withLock { isClosed = true; defer { onClose = nil }; return onClose }
        tell?(nil)
    }
}

@Suite struct RaceTransportTests {
    private let log = FakeLeg.Log()
    private func race(_ legs: [(TimeInterval, String, FakeLeg.End)], _ rule: AddressRace.Rule = .pinned("right"), headStart: TimeInterval = 0.02) -> RaceTransport {
        RaceTransport(legs.indices.map { MachineAddress(host: "box-\($0)") }, rule: rule, headStart: headStart) { [log] a, check in
            let (after, key, end) = legs[Int(a.host.dropFirst(4))!]
            return FakeLeg(after, key: key, end: end, check: check, log: log)
        }
    }
    private func start(_ r: RaceTransport) async -> Error? {
        do { try await r.start(onBytes: { _ in }, onStderr: { _ in }, onClose: { _ in }); return nil } catch { return error }
    }
    private func openLegs(after t: TimeInterval = 0.3) async -> Int {
        try? await Task.sleep(for: .seconds(t))
        return log.legs.filter { l in !l.lock.withLock { l.isClosed } }.count
    }

    @Test func aDeadFirstAddressCostsOnlyTheHeadStart() async {
        let r = race([(3, "", .noAnswer), (0.01, "right", .works)]), begun = Date()
        #expect(await start(r) == nil)
        #expect(Date().timeIntervalSince(begun) < 1.5)
        #expect(r.winner?.address.host == "box-1" && r.winner?.key == "right" && r.hasOthers)
        r.close()
    }

    @Test func onlyTheWinnerGetsThePassword() async {
        // The slower ones show a key too, the right one as well, after somebody has won.
        let r = race([(0.10, "right", .works), (0.03, "wrong", .works), (0.05, "right", .works), (0.12, "stranger", .works)])
        #expect(await start(r) == nil)
        #expect(await openLegs() == 1)
        #expect(log.passwords == ["right"])
        r.close()
        #expect(await openLegs(after: 0.05) == 0)
    }

    @Test func aRenewalKeepsTheLinkAndAnotherKeyEndsIt() async throws {
        final class Seen: @unchecked Sendable {
            let lock = NSLock(); var won = 0, closed = 0
            func on(_ e: RaceTransport.Event) { if case .won = e { lock.withLock { won += 1 } } }
            func close() { lock.withLock { closed += 1 } }
        }
        let r = race([(0.0, "right", .works), (0.0, "right", .works)], headStart: 1), seen = Seen()
        r.onEvent = { seen.on($0) }
        try await r.start(onBytes: { _ in }, onStderr: { _ in }, onClose: { _ in seen.close() })
        let up = try #require(log.legs.first)
        for _ in 0..<5 { try up.check("right") }
        #expect(seen.won == 1 && seen.closed == 0 && !up.isClosed, "a renewal isn't another win")
        try await r.write(Data())
        #expect(throws: WrongHostKey(shown: "wrong")) { try up.check("wrong") }
        #expect(up.isClosed && seen.closed == 1, "the link must not hang half open")
        #expect(r.winner?.key == "right")
    }

    @Test func aWrongKeyDropsOnlyThatAddress() async {
        let r = race([(0.0, "wrong", .works), (0.05, "right", .works)])
        #expect(await start(r) == nil)
        #expect(r.winner?.address.host == "box-1")
        #expect(log.passwords == ["right"])
        r.close()
    }

    @Test func noAddressMatches() async throws {
        let r = race([(0.0, "wrong", .works), (0.03, "other", .works)])
        let e = try #require(await start(r) as? RaceTransport.Failed)
        #expect(e.failure.failure == .hostKeyChanged && e.failure.wrongKey == "wrong")
        #expect(e.reason as? WrongHostKey == WrongHostKey(shown: "wrong"))
        #expect(log.passwords.isEmpty && !r.hasOthers)
        #expect(await openLegs(after: 0) == 0)
    }

    @Test func withoutAPinNothingRunsSideBySide() async {
        let r = race([(0.05, "", .noAnswer), (0.0, "a", .refusesLogin), (0.0, "b", .works), (0.0, "c", .works)], .inOrder, headStart: 0)
        #expect(await start(r) == nil)
        #expect(r.winner?.key == "b")
        #expect(log.legs.count == 3 && log.passwords == ["a", "b"])
        r.close()
    }

    /// The password goes out only once the key is trusted, and then only to that key.
    @Test func noPasswordBeforeTrust() async throws {
        let r = race([(0.0, "", .noAnswer), (0.0, "a", .works), (0.0, "b", .works)], .askFirst)
        let e = try #require(await start(r) as? RaceTransport.Failed)
        #expect(e.failure.failure == .hostKeyUnknown && e.failure.address.host == "box-1")
        #expect(e.reason as? UntrustedHostKey == UntrustedHostKey(shown: "a"))
        #expect(log.passwords.isEmpty && log.legs.count == 2)
        #expect(await openLegs(after: 0) == 0)
        let trusted = race([(0.0, "b", .works), (0.03, "a", .works)], .pinned("a"))
        #expect(await start(trusted) == nil)
        #expect(log.passwords == ["a"])
        trusted.close()
    }

    @Test func aWinnerThatFailsSaysSo() async throws {
        let refused = race([(0.0, "right", .refusesLogin), (0.0, "right", .works)], headStart: 1)
        let e = try #require(await start(refused) as? RaceTransport.Failed)
        #expect(e.failure.failure == .loginRefused && e.failure.keyAccepted && refused.hasOthers)
        // Up and gone again before anyone could look: not a connection.
        let gone = race([(0.0, "right", .hangsUpAtOnce)])
        #expect(await start(gone) is RaceTransport.Failed)
    }

    @Test func closingMidway() async {
        let r = race([(0.2, "right", .works), (0.2, "right", .works)])
        async let result = start(r)
        try? await Task.sleep(for: .milliseconds(80))
        let begun = Date()
        r.close()
        #expect((await result as? HerdrError)?.kind == "closed")
        #expect(Date().timeIntervalSince(begun) < 0.1, "waits for the addresses")
        #expect(await openLegs() == 0)
        #expect(log.passwords.isEmpty)
        #expect(await start(r) is HerdrError)
    }

    /// Random delays, keys and moments to close, with real threads.
    @Test func manyRandomRaces() async {
        for seed in 0..<300 {
            var rng = Seeded(state: UInt64(seed)), logs: [(TimeInterval, String, FakeLeg.End)] = []
            for _ in 0..<Int.random(in: 1...4, using: &rng) {
                logs.append((.random(in: 0...0.006, using: &rng), Int.random(in: 0..<3, using: &rng) == 0 ? "wrong" : "right",
                             [.works, .works, .refusesLogin, .noAnswer, .hangsUpAtOnce].randomElement(using: &rng)!))
            }
            let legs = logs, mine = FakeLeg.Log()
            let r = RaceTransport(legs.indices.map { MachineAddress(host: "box-\($0)") }, rule: .pinned("right"), headStart: 0.002) { a, check in
                let l = legs[Int(a.host.dropFirst(4))!]
                return FakeLeg(l.0, key: l.1, end: l.2, check: check, log: mine)
            }
            if seed % 3 == 0 {
                let at = TimeInterval.random(in: 0...0.008, using: &rng)
                Task { try? await Task.sleep(for: .seconds(at)); r.close() }
            }
            _ = await start(r)
            #expect(mine.passwords.count <= 1 && !mine.passwords.contains("wrong"), "seed \(seed)")
            r.close()
            try? await Task.sleep(for: .milliseconds(12))
            #expect(mine.legs.allSatisfy { l in l.lock.withLock { l.isClosed } }, "seed \(seed): left open")
        }
    }
}
