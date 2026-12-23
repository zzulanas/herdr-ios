import Foundation

/// What the phone's network looks like right now. `signature` only tells two
/// networks apart (it may hold addresses): never show or log it.
public struct NetworkState: Equatable, Sendable {
    public enum Reason: String, Sendable { case cellularDenied, localNetworkDenied, other }
    public var satisfied: Bool
    /// Why there's no network, when iOS says.
    public var reason: Reason?
    public var wifi: Bool
    public var cellular: Bool
    public var expensive: Bool
    /// A Tailscale-style tunnel is up on this phone.
    public var tunnel: Bool
    public var signature: String

    public init(satisfied: Bool = true, reason: Reason? = nil, wifi: Bool = false, cellular: Bool = false,
                expensive: Bool = false, tunnel: Bool = false, signature: String = "") {
        self.satisfied = satisfied; self.reason = reason; self.wifi = wifi; self.cellular = cellular
        self.expensive = expensive; self.tunnel = tunnel; self.signature = signature
    }
}

/// When to dial, probe, wait and give up: a pure reducer. It touches no sockets
/// and no clock. The store feeds it events with the time and carries out the
/// effects. Every dial and probe has a number; results from older ones are ignored.
public struct ConnectionMachine: Sendable {
    public enum State: Equatable, Sendable {
        /// Not connecting, and not meant to.
        case idle
        case dialing
        case connected
        /// Connected, checking that the link still answers.
        case probing
        /// Between tries; nil = nothing scheduled (in the background).
        case waiting(until: TimeInterval?)
        /// iOS says there's no network. Tries now and then in case it's wrong.
        case offline
        case paused(PauseReason)
        /// Trying again can't help: the login, the host key or herdr-core needs a person.
        case needsUser
        /// Closed in the background; returning to the app dials.
        case suspended
    }

    public enum PauseReason: Equatable, Sendable {
        /// Failed for `giveUpAfter`.
        case gaveUp
        /// This machine never connected: maybe a typo, so don't hammer it.
        case neverConnected
    }

    /// Why a dial happened (shown in the connection log).
    public enum Trigger: String, Codable, Sendable {
        case coldLaunch, user, retry, otherAddress, offlineCheck, networkChange, tunnelAppeared, returnedToApp, linkLost, probeFailed
    }

    public struct Target: Equatable, Sendable {
        /// Tells machines (and edits of one) apart.
        public var id: String
        /// It has connected before, so failures are worth retrying.
        public var known: Bool
        /// It has an address that is only reachable through a Tailscale tunnel.
        public var tailnet: Bool
        public init(id: String, known: Bool, tailnet: Bool = false) { self.id = id; self.known = known; self.tailnet = tailnet }
    }

    public enum TimerID: Hashable, Sendable { case retry, redial, debounce, tunnel, grace }

    public enum Event: Equatable, Sendable {
        case connect(Target, Trigger)
        /// Retry or Reconnect was tapped.
        case retry(Target)
        case disconnect
        /// The network as iOS reports it; repeats are fine.
        case network(NetworkState)
        /// The answer to `.checkTunnel`.
        case tunnel(Bool)
        case foreground
        case background
        /// The other end showed it's there (its host key arrived).
        case dialAnswered(Int)
        case dialSucceeded(Int)
        /// `atLogin`: it hung up between its host key and the login. `elsewhere`: it has other
        /// addresses, which weren't given a chance because this one showed its key first.
        case dialFailed(Int, retryable: Bool, atLogin: Bool = false, elsewhere: Bool = false)
        /// A call got no answer, or typed keys brought nothing back.
        case callTimedOut(Int)
        case linkLost(Int)
        case probeFinished(Int, probe: Int, alive: Bool)
        case timer(TimerID, token: Int)
    }

    public enum Effect: Equatable, Sendable {
        /// Drop whatever is open, then dial.
        case dial(Int, Trigger)
        /// Drop the link, or the dial in progress.
        case closeLink
        case probe(Int, probe: Int)
        case checkTunnel
        /// Replaces a running timer with the same id.
        case startTimer(TimerID, token: Int, after: TimeInterval)
        case cancelTimer(TimerID)
    }

    // MARK: Limits

    public static let backoff: [TimeInterval] = [1, 2, 4, 8, 15]
    static let jitter = 0.2
    static let giveUpAfter: TimeInterval = 180
    static let debounce: TimeInterval = 0.3
    static let minRedialGap: TimeInterval = 2
    static let offlineCheck: TimeInterval = 30
    static let tunnelPoll: TimeInterval = 1
    static let backgroundGrace: TimeInterval = 8
    /// A link that dies sooner counts as another failure, or a box that accepts
    /// and drops us would be dialled in a tight loop.
    static let stableAfter: TimeInterval = 10
    /// Only a link that lasted this long gives the next failures a fresh `giveUpAfter`.
    static let forgivenAfter: TimeInterval = 30
    /// Some servers hang up on a bad login instead of refusing it, and ban whoever keeps trying.
    static let maxLoginDrops = 3

    // MARK: State

    public private(set) var state = State.idle
    /// The current dial (and the link it made). Bumped whenever the old one stops counting.
    public private(set) var generation = 0
    public private(set) var target: Target?
    public private(set) var foreground = true
    private var network: NetworkState?
    private var tunnelUp: Bool?
    /// Index into `backoff`.
    private var attempt = 0
    private var failingSince: TimeInterval?
    private var lastDial = -TimeInterval.infinity
    private var connectedAt: TimeInterval = 0
    private var answered = false
    /// The network changed under a dial that had answered.
    private var movedWhileDialing = false
    private var loginDrops = 0
    /// Dialled at once for the other addresses, since the last fresh start.
    private var triedElsewhere = false
    /// Networks tried since the last fresh start: going back to one of them is nothing new.
    private var tried: Set<String> = []
    private var probe = 0
    private var probeAgain = false
    private var redialTrigger = Trigger.networkChange
    private var timers: [TimerID: Int] = [:]
    private var lastToken = 0
    /// 0..<1, for the backoff's jitter.
    private let random: @Sendable () -> Double

    public init(random: @escaping @Sendable () -> Double = { .random(in: 0..<1) }) { self.random = random }

    /// It's trying on its own, or will.
    public var retrying: Bool {
        switch state {
        case .dialing, .waiting, .offline: target?.known == true
        default: false
        }
    }

    // MARK: Reducer

    public mutating func handle(_ event: Event, at now: TimeInterval) -> [Effect] {
        switch event {
        case .connect(let t, let trigger):
            // Saving a machine and then connecting to it is one wish, not two dials.
            if state == .dialing, t.id == target?.id, now - lastDial < Self.minRedialGap { return [] }
            target = t
            loginDrops = 0
            startOver()
            return dial(trigger, now)

        case .retry(let t):
            if t.id == target?.id {
                if state == .connected || state == .probing { return [] }
                // A dial this young is as fresh as a new one.
                if state == .dialing, now - lastDial < Self.minRedialGap { return [] }
            }
            target = t
            loginDrops = 0
            startOver()
            return dial(.user, now)

        case .disconnect:
            target = nil
            startOver()
            return drop(to: .idle)

        case .network(let n):
            let old = network
            network = n
            let rose = tunnelRose(n.tunnel)
            let changed = old.map { $0.signature != n.signature || $0.satisfied != n.satisfied } ?? !n.satisfied
            return networkMoved(changed: changed, rose: rose, now)

        case .tunnel(let up):
            network?.tunnel = up
            if tunnelRose(up) { return networkMoved(changed: false, rose: true, now) }
            return watchTunnel()

        case .foreground: return cameForward(now)
        case .background: return wentBack()

        case .dialAnswered(let g):
            if g == generation, state == .dialing { answered = true }
            return []

        case .dialSucceeded(let g):
            guard g == generation, state == .dialing else { return [] }
            state = .connected
            connectedAt = now
            loginDrops = 0
            triedElsewhere = false
            target?.known = true
            let moved = movedWhileDialing || timers[.redial] != nil
            return cancel(.retry, .redial, .tunnel) + (moved ? start(.debounce, Self.debounce) : [])

        case .dialFailed(let g, let retryable, let atLogin, let elsewhere):
            guard g == generation, state == .dialing else { return [] }
            // If the network moved meanwhile, that explains it.
            loginDrops = atLogin && !movedWhileDialing ? loginDrops + 1 : 0
            guard retryable, loginDrops < Self.maxLoginDrops else { return drop(to: .needsUser) }
            guard target?.known == true else { return drop(to: .paused(.neverConnected)) }
            guard foreground else { return drop(to: .waiting(until: nil), keep: .grace) }
            if movedWhileDialing, network?.satisfied != false, !givenUp(now) {
                attempt = 0
                let wait = max(0, Self.minRedialGap - (now - lastDial))
                return drop(to: .waiting(until: now + wait)) + redial(.networkChange, now)
            }
            if elsewhere, !triedElsewhere, network?.satisfied != false, !givenUp(now) {
                triedElsewhere = true
                return dial(.otherAddress, now)
            }
            return waitToRetry(now)

        case .callTimedOut(let g):
            guard g == generation, state == .connected, foreground else { return [] }
            return startProbe()

        case .linkLost(let g):
            guard g == generation, state == .connected || state == .probing else { return [] }
            return lost(.linkLost, now)

        case .probeFinished(let g, let p, let alive):
            guard g == generation, p == probe, state == .probing else { return [] }
            guard alive else { return lost(.probeFailed, now) }
            state = .connected
            return probeAgain ? startProbe() : []

        case .timer(let id, let token):
            guard timers[id] == token else { return [] }
            timers[id] = nil
            return fired(id, now)
        }
    }

    private mutating func fired(_ id: TimerID, _ now: TimeInterval) -> [Effect] {
        switch id {
        case .retry:
            if case .waiting = state { return dial(.retry, now) }
            return state == .offline ? dial(.offlineCheck, now) : []
        case .redial:
            // Mid-dial and it answered: that one is getting somewhere.
            if state == .dialing, answered { return [] }
            return dial(redialTrigger, now)
        case .debounce:
            if state == .connected { return startProbe() }
            if state == .probing { probeAgain = true }
            return []
        case .tunnel:
            return [.checkTunnel]
        case .grace:
            return foreground ? [] : drop(to: .suspended)
        }
    }

    // MARK: Network

    private mutating func tunnelRose(_ up: Bool) -> Bool {
        defer { tunnelUp = up }
        return up && tunnelUp == false
    }

    private mutating func networkMoved(changed: Bool, rose: Bool, _ now: TimeInterval) -> [Effect] {
        guard foreground, changed || rose else { return watchTunnel() }
        switch state {
        case .connected, .probing:
            // The link may well survive (a tunnel hides the change): ask before dropping it.
            return timers[.debounce] == nil ? start(.debounce, Self.debounce) : []
        case .dialing, .waiting, .offline, .paused(.gaveUp):
            guard target?.known == true else { return [] }     // a first connect runs its course
            if network?.satisfied == false {
                if state == .offline || state == .paused(.gaveUp) { return [] }
                return goOffline()
            }
            // It's getting somewhere, and a slow login may outlast many changes. Check it once it's up.
            if state == .dialing, answered { movedWhileDialing = true; return [] }
            attempt = 0
            if rose || state == .offline || !tried.contains(network?.signature ?? "") { failingSince = nil }
            return redial(rose ? .tunnelAppeared : .networkChange, now)
        case .idle, .needsUser, .suspended, .paused(.neverConnected):
            return []
        }
    }

    private mutating func goOffline() -> [Effect] {
        drop(to: .offline) + start(.retry, Self.offlineCheck)
    }

    /// While failing on a tailnet address with no tunnel, look for the tunnel every second.
    private mutating func watchTunnel() -> [Effect] {
        guard foreground, target?.tailnet == true, target?.known == true, tunnelUp == false, timers[.tunnel] == nil else { return [] }
        switch state {
        case .dialing, .waiting, .offline, .paused(.gaveUp): return start(.tunnel, Self.tunnelPoll)
        default: return []
        }
    }

    // MARK: App in front, app behind

    private mutating func cameForward(_ now: TimeInterval) -> [Effect] {
        // Also comes after a system alert or Control Center, without a `.background`.
        let returned = !foreground
        foreground = true
        let c = cancel(.grace)
        switch state {
        case .connected, .probing:
            return c + startProbe()     // a new probe: the old one's clock ran while we were asleep
        case .dialing:
            guard returned else { return c }
        case .paused(.neverConnected):
            guard returned else { return c }
        case .waiting, .offline, .paused(.gaveUp), .suspended:
            break
        case .idle, .needsUser:
            return c
        }
        startOver()
        return c + redial(.returnedToApp, now)
    }

    private mutating func wentBack() -> [Effect] {
        foreground = false
        let c = cancel(.retry, .redial, .debounce, .tunnel)
        switch state {
        case .connected, .probing, .dialing:
            return c + start(.grace, Self.backgroundGrace)
        case .waiting, .offline:
            state = .waiting(until: nil)
            return c
        case .idle, .needsUser, .paused, .suspended:
            return c
        }
    }

    // MARK: Steps

    private mutating func startOver() { attempt = 0; failingSince = nil; tried = []; triedElsewhere = false }

    private mutating func dial(_ trigger: Trigger, _ now: TimeInterval) -> [Effect] {
        generation += 1
        state = .dialing
        lastDial = now
        answered = false
        movedWhileDialing = false
        if failingSince == nil { failingSince = now }
        if let network { tried.insert(network.signature) }
        return cancel(.retry, .redial, .debounce) + [.dial(generation, trigger)] + watchTunnel()
    }

    /// Dial now, or as soon as the last dial is `minRedialGap` old.
    private mutating func redial(_ trigger: Trigger, _ now: TimeInterval) -> [Effect] {
        let gap = Self.minRedialGap - (now - lastDial)
        if gap <= 0 { return dial(trigger, now) }
        redialTrigger = trigger
        return (timers[.redial] == nil ? start(.redial, gap) : []) + watchTunnel()
    }

    private func givenUp(_ now: TimeInterval) -> Bool { now - (failingSince ?? now) >= Self.giveUpAfter }

    private mutating func waitToRetry(_ now: TimeInterval) -> [Effect] {
        if givenUp(now) { return drop(to: .paused(.gaveUp), keep: .redial) + watchTunnel() }
        if network?.satisfied == false { return goOffline() }
        let delay = Self.backoff[min(attempt, Self.backoff.count - 1)] * (1 + Self.jitter * (2 * random() - 1))
        attempt += 1
        return drop(to: .waiting(until: now + delay), keep: .redial) + start(.retry, delay) + watchTunnel()
    }

    private mutating func lost(_ trigger: Trigger, _ now: TimeInterval) -> [Effect] {
        guard foreground else { return drop(to: .waiting(until: nil)) }
        if now - connectedAt >= Self.forgivenAfter { failingSince = now; tried = [] }
        guard !givenUp(now), now - connectedAt >= Self.stableAfter else { return waitToRetry(now) }
        attempt = 0
        return network?.satisfied == false ? goOffline() : dial(trigger, now)
    }

    private mutating func startProbe() -> [Effect] {
        state = .probing
        probe += 1
        probeAgain = false
        return [.probe(generation, probe: probe)]
    }

    /// Nothing that is open now counts any more.
    private mutating func drop(to next: State, keep: TimerID? = nil) -> [Effect] {
        generation += 1
        state = next
        return cancel([.retry, .redial, .debounce, .tunnel, .grace].filter { $0 != keep }) + [.closeLink]
    }

    // MARK: Timers

    private mutating func start(_ id: TimerID, _ delay: TimeInterval) -> [Effect] {
        lastToken += 1
        timers[id] = lastToken
        return [.startTimer(id, token: lastToken, after: delay)]
    }

    private mutating func cancel(_ ids: TimerID...) -> [Effect] { cancel(ids) }
    private mutating func cancel(_ ids: [TimerID]) -> [Effect] {
        ids.compactMap { timers.removeValue(forKey: $0) == nil ? nil : .cancelTimer($0) }
    }
}
