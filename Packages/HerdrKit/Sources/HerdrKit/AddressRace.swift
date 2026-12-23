import Foundation

/// Which of a machine's addresses to dial, when, and which one to keep: a pure reducer, like
/// `ConnectionMachine`. `RaceTransport` carries out its effects.
///
/// With a pinned key the addresses race, and the first to prove it owns that key wins. That is
/// decided before any login, so the others never see a password. Without one there is nothing to
/// tell the machine by: the addresses are tried one after another.
public struct AddressRace: Sendable {
    public enum Rule: Equatable, Sendable {
        case pinned(String)
        case inOrder
        /// In order too, but the first key ends it: a person has to trust that one before the login goes out.
        case askFirst
    }
    public enum Effect: Equatable, Sendable {
        case dial(Int)
        /// Call `waited()` after `headStart`.
        case wait
        /// Hang up without logging in.
        case close(Int)
        /// This one is logged in and stays.
        case ready(Int)
        /// None of them is left.
        case failed
    }
    /// To an address that showed its host key.
    public enum Answer: Equatable, Sendable {
        case logIn, wrongKey, notTrusted, tooLate
        /// The key it was let in with, again: servers renew the session keys of a running
        /// connection now and then, and show their host key each time.
        case sameAgain
    }

    /// RFC 8305's delay between attempts.
    public static let headStart: TimeInterval = 0.25

    private enum Leg: Equatable { case waiting, dialing, failed, closed, ready }
    private var legs: [Leg]
    private let rule: Rule
    private var oneByOne: Bool { if case .pinned = rule { false } else { true } }
    private var over = false
    /// The keys that were let in, by address.
    private var letIn: [Int: String] = [:]
    /// It showed a key nobody has trusted yet.
    private var asking: Int?
    /// It showed the right key, and is logging in or has.
    public private(set) var winner: Int?

    public init(count: Int, rule: Rule) {
        legs = Array(repeating: .waiting, count: max(1, count))
        self.rule = rule
    }

    /// Addresses nobody knows to be bad, given up only because another one won.
    public var hasOthers: Bool { winner != nil && legs.contains(.closed) }

    public func isDialing(_ i: Int) -> Bool { legs[i] == .dialing }

    public mutating func start() -> [Effect] {
        guard !over, legs[0] == .waiting else { return [] }
        legs[0] = .dialing
        return [.dial(0)] + (!oneByOne && legs.count > 1 ? [.wait] : [])
    }

    public mutating func waited() -> [Effect] { oneByOne || winner != nil ? [] : dialRest() }

    public mutating func showed(_ i: Int, key: String) -> (Answer, [Effect]) {
        if winner == i, let known = letIn[i], legs[i] == .dialing || legs[i] == .ready {
            return (key == known ? .sameAgain : .wrongKey, [])
        }
        guard !over, legs[i] == .dialing, winner == nil else { return (.tooLate, []) }
        if case .pinned(let known) = rule, key != known { return (.wrongKey, []) }     // it fails, as any other
        if rule == .askFirst { asking = i; return (.notTrusted, []) }       // likewise
        winner = i
        letIn[i] = key
        return (.logIn, oneByOne ? [] : closeOthers(than: i))
    }

    public mutating func loggedIn(_ i: Int) -> [Effect] {
        if legs[i] == .ready { return [] }
        // Only the winner was allowed to.
        guard !over, winner == i, legs[i] == .dialing else {
            if legs[i] == .dialing { legs[i] = .closed }
            return [.close(i)]
        }
        legs[i] = .ready
        over = true
        return [.ready(i)]
    }

    public mutating func failed(_ i: Int) -> [Effect] {
        guard !over, legs[i] == .dialing else { return [] }
        legs[i] = .failed
        if asking == i { over = true; return [.failed] }
        if winner == i {
            // That was the machine. The others were let go: dialling them again is a new attempt.
            guard oneByOne else { over = true; return [.failed] }
            winner = nil
        }
        let next = dialRest()
        if next.isEmpty, !legs.contains(.dialing) { over = true; return [.failed] }
        return next
    }

    public mutating func cancel() -> [Effect] {
        guard !over else { return [] }
        over = true
        return closeOthers(than: nil)
    }

    /// The next one, or in a race all of them.
    private mutating func dialRest() -> [Effect] {
        guard !over else { return [] }
        var out: [Effect] = []
        for i in legs.indices where legs[i] == .waiting {
            legs[i] = .dialing
            out.append(.dial(i))
            if oneByOne { break }
        }
        return out
    }

    private mutating func closeOthers(than keep: Int?) -> [Effect] {
        var out: [Effect] = []
        for i in legs.indices where i != keep && (legs[i] == .dialing || legs[i] == .waiting) {
            if legs[i] == .dialing { out.append(.close(i)) }
            legs[i] = .closed
        }
        return out
    }

    /// The order to dial in: the last winner on this kind of network, then as saved. On cellular
    /// home-network addresses come later, but do come: a subnet router can make them reachable.
    /// `unlucky` answered last time and then failed, so it comes last.
    public static func order(_ addresses: [MachineAddress], lastWinner: MachineAddress?, unlucky: MachineAddress?, cellularOnly: Bool) -> [MachineAddress] {
        func rank(_ a: MachineAddress) -> Int {
            a == unlucky ? 3 : a == lastWinner ? 0 : cellularOnly && AddressKind(a.host).homeOnly ? 2 : 1
        }
        return addresses.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
    }
}

/// A connection to whichever of a machine's addresses wins the `AddressRace`.
public final class RaceTransport: ByteTransport, @unchecked Sendable {
    /// Throws unless this address may log in with that host key.
    public typealias KeyCheck = @Sendable (String) throws -> Void

    /// No address got through. `reason` tells why, `failure` for the one it comes from.
    public struct Failed: Error {
        public var all: [AddressFailure]
        public var failure: AddressFailure
        public var reason: Error
    }

    /// What happens to the addresses, by number. `won` comes once per address, not for each key renewal. Any thread.
    public enum Event: Sendable {
        case dialling(Int), won(Int), failed(Int, ConnectFailure)
    }
    /// Set before `start`.
    public var onEvent: (@Sendable (Event) -> Void)?

    public let addresses: [MachineAddress]
    private let headStart: TimeInterval
    private let leg: @Sendable (MachineAddress, @escaping KeyCheck) -> ByteTransport
    private let lock = NSLock()
    private var race: AddressRace
    private var legs: [Int: ByteTransport] = [:]
    private var failures: [(AddressFailure, Error)] = []
    private var keys: [Int: String] = [:]
    private var accepted: Set<Int> = []
    /// Ended before we heard that it was up.
    private var ended: [Int: Error] = [:]
    private var up: Int?
    private var closed = false
    private var starting: CheckedContinuation<Void, Error>?
    private var onBytes: (@Sendable (Data) -> Void)?
    private var onStderr: (@Sendable (Data) -> Void)?
    private var onClose: (@Sendable (Error?) -> Void)?

    /// `leg` makes the transport for one address. It must ask before it logs in.
    public init(_ addresses: [MachineAddress], rule: AddressRace.Rule, headStart: TimeInterval = AddressRace.headStart,
                leg: @escaping @Sendable (MachineAddress, @escaping KeyCheck) -> ByteTransport) {
        self.addresses = addresses; self.headStart = headStart; self.leg = leg
        race = AddressRace(count: addresses.count, rule: rule)
    }

    /// The address that showed the right key (or the first one), and that key.
    public var winner: (address: MachineAddress, key: String)? {
        lock.withLock { race.winner.flatMap { i in keys[i].map { (addresses[i], $0) } } }
    }
    /// There are addresses that weren't given a chance, because another one won.
    public var hasOthers: Bool { lock.withLock { race.hasOthers } }

    public func start(onBytes: @escaping @Sendable (Data) -> Void, onStderr: @escaping @Sendable (Data) -> Void,
                      onClose: @escaping @Sendable (Error?) -> Void) async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            let gone: Bool = lock.withLock {
                if closed { return true }
                (self.onBytes, self.onStderr, self.onClose) = (onBytes, onStderr, onClose)
                starting = c
                return false
            }
            if gone { c.resume(throwing: Self.disconnected) } else { step { $0.start() } }
        }
    }

    public func write(_ data: Data) async throws {
        guard let t = lock.withLock({ up.flatMap { legs[$0] } }) else { throw HerdrError.lost }
        try await t.write(data)
    }

    public func close() {
        let (wait, live): (CheckedContinuation<Void, Error>?, ByteTransport?) = lock.withLock {
            closed = true
            defer { starting = nil }
            return (starting, up.flatMap { legs[$0] })
        }
        step { $0.cancel() }
        live?.close()
        wait?.resume(throwing: Self.disconnected)
    }

    private static let disconnected = HerdrError(code: -1, kind: "closed", message: "Disconnected")

    // MARK: Effects

    private func step(_ change: (inout AddressRace) -> [AddressRace.Effect]) {
        for e in lock.withLock({ change(&race) }) { perform(e) }
    }

    private func perform(_ effect: AddressRace.Effect) {
        switch effect {
        case .dial(let i): dial(i)
        case .wait:
            Task.detached { [weak self, headStart] in
                try? await Task.sleep(for: .seconds(headStart))
                self?.step { $0.waited() }
            }
        case .close(let i):
            // Not there yet: `dial` looks again before it starts.
            lock.withLock { legs.removeValue(forKey: i) }?.close()
        case .ready:
            let c = lock.withLock { defer { starting = nil }; return starting }
            c?.resume()
        case .failed:
            let (c, failed): (CheckedContinuation<Void, Error>?, Failed) = lock.withLock {
                defer { starting = nil }
                let all = failures.map(\.0), f = AddressFailure.telling(all)
                return (starting, Failed(all: all, failure: f, reason: failures.first { $0.0 == f }!.1))
            }
            c?.resume(throwing: failed)
        }
    }

    private func dial(_ i: Int) {
        let t = leg(addresses[i]) { [weak self] key in
            guard let self else { throw Self.disconnected }
            try self.check(key, i)
        }
        let go: Bool = lock.withLock {
            guard race.isDialing(i) else { return false }     // decided meanwhile
            legs[i] = t
            return true
        }
        guard go else { t.close(); return }
        onEvent?(.dialling(i))
        let (bytes, stderr) = lock.withLock { (onBytes, onStderr) }
        Task.detached { [self] in
            do {
                try await t.start(onBytes: { bytes?($0) }, onStderr: { stderr?($0) }, onClose: { [weak self] in self?.closed(i, $0) })
                let early: Error? = lock.withLock {
                    if ended[i] == nil, race.winner == i, race.isDialing(i) { up = i }
                    return ended[i]
                }
                if let early { failed(i, early) } else { step { $0.loggedIn(i) } }
            } catch { failed(i, error) }
        }
    }

    private func check(_ key: String, _ i: Int) throws {
        let (answer, effects, live): (AddressRace.Answer, [AddressRace.Effect], ByteTransport?) = lock.withLock {
            let r = race.showed(i, key: key)
            if r.0 == .logIn { keys[i] = key; accepted.insert(i) }
            return (r.0, r.1, up == i ? legs[i] : nil)
        }
        for e in effects { perform(e) }
        switch answer {
        case .logIn: onEvent?(.won(i))
        case .sameAgain: return
        case .wrongKey:
            live?.close()       // it was let in with another key: don't leave the link hanging
            throw WrongHostKey(shown: key)
        case .notTrusted: throw UntrustedHostKey(shown: key)
        case .tooLate: throw Self.disconnected
        }
    }

    private func failed(_ i: Int, _ error: Error) {
        let counts: Bool = lock.withLock {
            guard race.isDialing(i) else { return false }
            legs[i] = nil
            failures.append((AddressFailure(addresses[i], ConnectFailure(error), wrongKey: (error as? WrongHostKey)?.shown,
                                            keyAccepted: accepted.contains(i)), error))
            return true
        }
        if counts { onEvent?(.failed(i, ConnectFailure(error))) }
        step { $0.failed(i) }
    }

    private func closed(_ i: Int, _ error: Error?) {
        let tell: (@Sendable (Error?) -> Void)? = lock.withLock {
            if up == i { defer { onClose = nil }; return onClose }
            ended[i] = error ?? HerdrError.lost
            return nil
        }
        tell?(error)
    }
}
