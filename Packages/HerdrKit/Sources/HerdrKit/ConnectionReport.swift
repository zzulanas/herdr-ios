import Foundation

/// How far away an address is, as far as its text tells.
public enum AddressKind: String, Codable, Sendable {
    case tailnet, `private`, local, loopback, `public`, name

    public init(_ host: String) {
        let h = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]. "))
        if h == "localhost" || h == "::1" { self = .loopback; return }
        let parts = h.split(separator: ".", omittingEmptySubsequences: false).map { UInt8($0) }
        if parts.count == 4, let a = parts[0], let b = parts[1], parts[2] != nil, parts[3] != nil {
            switch (a, b) {
            case (127, _): self = .loopback
            case (100, 64...127): self = .tailnet
            case (10, _), (192, 168), (172, 16...31), (169, 254): self = .private
            default: self = .public
            }
            return
        }
        if h.contains(":") {
            if h.hasPrefix("fd7a:115c:a1e0:") { self = .tailnet }
            else if h.hasPrefix("fe80:") || h.hasPrefix("fc") || h.hasPrefix("fd") { self = .private }
            else { self = .public }
            return
        }
        if h.hasSuffix(".ts.net") { self = .tailnet }
        else if h.hasSuffix(".local") { self = .local }
        else { self = .name }
    }

    /// Means another machine on another network.
    public var homeOnly: Bool { self == .private || self == .local }
}

/// Why a connection attempt ended. A closed list on purpose: the log keeps
/// these words, so no text from an error or the remote can end up in it.
public enum ConnectFailure: String, Codable, Error, Sendable, CaseIterable {
    case badPort, unknownHost, refused
    /// TCP got no answer in time.
    case noAnswer
    case noRoute
    /// TCP connected, but the SSH login ran out of time.
    case tooSlow
    /// It hung up between its host key and the login.
    case droppedAtLogin
    /// ...again and again, so Herdr stopped.
    case hungUpAtLogin
    case loginRefused, hostKeyChanged, noKey
    /// A first host key, which someone has to trust before the password is sent.
    case hostKeyUnknown
    case coreMissing, coreOutdated
    /// SSH is up; herdr-core didn't reply.
    case coreSilent
    /// The connection dropped before it was ready.
    case dropped
    case other

    /// Trying again by itself could work.
    public var retryable: Bool {
        switch self {
        case .badPort, .hungUpAtLogin, .loginRefused, .hostKeyChanged, .hostKeyUnknown, .noKey, .coreMissing, .coreOutdated: false
        default: true
        }
    }

    /// Nothing at the address was heard from.
    var silent: Bool { [.unknownHost, .noAnswer, .noRoute, .other].contains(self) }

    /// From what `HerdrClient.connect` and its calls throw.
    public init(_ error: Error) {
        if let f = error as? ConnectFailure { self = f; return }
        if error is WrongHostKey { self = .hostKeyChanged; return }
        if error is UntrustedHostKey { self = .hostKeyUnknown; return }
        switch (error as? HerdrError)?.kind {
        case "auth": self = .loginRefused
        case "not_installed": self = .coreMissing
        case "needs_update": self = .coreOutdated
        case "timeout": self = .coreSilent
        case "lost", "closed", "not_connected", "parse_error": self = .dropped
        default: self = .other
        }
    }
}

/// The sentence for a failed connection. Says only what was observed.
public struct FailureMessage: Sendable {
    public var failure: ConnectFailure
    /// The machine's name, as the person calls it.
    public var name: String
    public var host: String
    public var port: Int
    public var user: String
    public var network: NetworkState?
    /// Herdr goes on trying by itself.
    public var retrying: Bool
    /// The failure's own explanation, for the ones that carry detail (a changed host key, a core version).
    public var detail: String?
    public var otherKeys: OtherKeys

    public init(failure: ConnectFailure, name: String, host: String, port: Int, user: String,
                network: NetworkState? = nil, retrying: Bool = false, detail: String? = nil, otherKeys: OtherKeys = OtherKeys()) {
        self.failure = failure; self.name = name; self.host = host; self.port = port; self.user = user
        self.network = network; self.retrying = retrying; self.detail = detail; self.otherKeys = otherKeys
    }

    public var text: String {
        var s = reason
        if !otherKeys.home.isEmpty {
            s += " Another machine answered at \(otherKeys.home.joined(separator: " and "))" + (otherKeys.machineSeen ? "." : ", or \(name) was reinstalled.")
        }
        if !otherKeys.elsewhere.isEmpty {
            s += " The host key at \(otherKeys.elsewhere.joined(separator: " and ")) isn't \(name)'s: someone may be intercepting connections there."
        }
        return s
    }

    /// For `detail`, with the fingerprints.
    public static func changedKey(name: String, host: String, was: String, now: String) -> String {
        let forget = "If \(name) was reinstalled, tap Forget host key"
        return AddressKind(host).homeOnly
            ? "Another machine answered at \(host): its host key isn't \(name)'s (expected \(was), got \(now)). \(forget)."
            : "\(host)'s host key changed (was \(was), now \(now)). \(forget); otherwise someone may be intercepting the connection."
    }

    private var reason: String {
        if failure.silent, let s = networkText { return s }
        switch failure {
        case .badPort: return "Port \(port) isn't a valid port. Use a number from 1 to 65535."
        case .unknownHost: return "Couldn't look up \(host). Check your network, the spelling, and Tailscale if it's a Tailscale name."
        case .refused: return "\(name) is up but refused SSH on port \(port)."
        case .tooSlow: return "\(name) answered, but the connection is too slow." + (retrying ? " Still trying." : "")
        case .noAnswer: return "\(host) didn't answer."
        case .droppedAtLogin:
            return "\(name) hung up during the login." + (retrying ? "" : " It may be refusing the key or password for \(user).")
        case .hungUpAtLogin:
            return "\(name) keeps hanging up during the login, so Herdr stopped trying. It may be refusing the key or password for \(user). Check them, then tap Retry."
        case .loginRefused:
            return "\(name) didn't accept the login for \(user). Add this app's public key to ~/.ssh/authorized_keys, or use a password."
        case .coreMissing: return "herdr-core isn't installed on \(name). Install it in ~/.local/bin."
        case .coreSilent: return "SSH works, but herdr-core on \(name) didn't reply."
        case .dropped: return "The connection to \(name) dropped."
        case .hostKeyUnknown:
            return "Herdr hasn't connected to \(name) before, so it hasn't sent your password. Check that the fingerprint is the one \(name) shows, then tap Trust."
        case .hostKeyChanged, .coreOutdated, .noKey: return detail ?? "Couldn't connect to \(name)."
        case .noRoute, .other: return "Couldn't reach \(name)."
        }
    }

    /// Only for failures where nothing answered: otherwise the network did its job.
    private var networkText: String? {
        guard let n = network else { return nil }
        if !n.satisfied {
            switch n.reason {
            case .cellularDenied: return "Cellular data is off for Herdr. Turn it on in Settings > Cellular."
            case .localNetworkDenied:
                return "Herdr isn't allowed on your local network. Turn it on in Settings > Privacy & Security > Local Network."
            default: return "No internet connection." + (retrying ? " Herdr will reconnect when it's back." : "")
            }
        }
        switch AddressKind(host) {
        case .tailnet where !n.tunnel:
            return "Tailscale isn't connected on this phone. Open Tailscale and connect."
        case .tailnet where failure == .noAnswer:
            return "Tailscale is on, but \(name) didn't answer. Check that \(name) is awake, or turn Tailscale off and on."
        case .private, .local:
            guard n.cellular, !n.wifi else { return nil }
            return "\(host) is a home-network address, and this phone is on cellular. Use the machine's Tailscale address."
        default: return nil
        }
    }
}

/// The last connection attempts, to find out why one failed. Structured, with
/// no free text: no passwords, keys, user names, terminal text or remote output.
public struct ConnectionLog: Codable, Equatable, Sendable {
    public enum Step: String, Codable, Sendable { case key, login, hello, ready }

    public struct Entry: Codable, Equatable, Sendable, Identifiable {
        public var id: Int
        public var date: Date
        public var trigger: ConnectionMachine.Trigger
        /// Whose attempt it was, to forget it with the machine. Never shown.
        public var machine: UUID?
        public var host: String
        public var port: Int
        /// Every address of the attempt, if there are several, in the order they are tried.
        public var routes: [Route]?
        /// nil: iOS hadn't said yet.
        public var network: Network?
        public var steps: [Mark] = []
        public var outcome: Outcome?
        /// Seconds from the start to the outcome.
        public var took: TimeInterval?
        public var retryIn: TimeInterval?
        /// After no answer: what a second try through Network framework got.
        public var check: Check?
        /// By address, as the lookups came back.
        public var lookups: [Lookup]?
        /// The addresses that were dialled without the lookup.
        public var directs: [Direct]?
    }
    /// An address dialled as it is, and where a connection to it leaves the phone at that moment.
    /// nil: there is no way. So a missing tunnel differs from a silent one.
    public struct Direct: Codable, Equatable, Sendable {
        public var route: Int
        public var from: Exit?
    }
    /// What the system's lookup made of one address, in its order.
    public struct Lookup: Codable, Equatable, Sendable {
        public var route: Int
        public var found: [Found]
    }
    public struct Found: Codable, Equatable, Sendable {
        public var ipv6: Bool
        /// An IPv4 address went in and this came out: it leads to the carrier's translator.
        public var translated: Bool
        /// Where a connection to it would leave the phone. nil: there is no way.
        public var from: Exit?
    }
    /// The kind of interface a socket's own address belongs to.
    public enum Exit: String, Codable, Sendable { case tunnel, cellular, lan, loopback, other }
    /// What an `AnswerProbe` found. Numbers and kinds only.
    public struct Check: Codable, Equatable, Sendable {
        public enum End: Codable, Equatable, Sendable {
            case answered, refused, noAnswer
            /// The next attempt began, or the app was left.
            case stopped
            case failed(Problem)
        }
        /// An error by its number: its text could name an address.
        public enum Problem: Codable, Equatable, Sendable { case posix(Int), dns(Int), other }
        /// The kind of an interface, never its name. iOS calls a VPN's `other`.
        public enum Interface: String, Codable, Sendable { case wifi, cellular, wired, loopback, other }
        public var end: End
        public var took: TimeInterval
        /// The last reason Network framework gave for still waiting.
        public var waiting: Problem?
        /// What its path could use, the preferred one first.
        public var interfaces: [Interface]
        /// The address's number in the attempt.
        public var route = 0

        public init(end: End, took: TimeInterval, waiting: Problem? = nil, interfaces: [Interface] = []) {
            self.end = end; self.took = took; self.waiting = waiting; self.interfaces = interfaces
        }
    }
    /// One of several addresses in an attempt.
    public struct Route: Codable, Equatable, Sendable {
        public enum End: Codable, Equatable, Sendable {
            /// It showed the machine's key, so the attempt went on there.
            case won
            case failed(ConnectFailure)
        }
        public var host: String
        public var port: Int
        /// Seconds from the attempt's start; nil: not dialled.
        public var from: TimeInterval?
        public var end: End?
        public var at: TimeInterval?
    }
    public struct Network: Codable, Equatable, Sendable {
        public var satisfied, wifi, cellular, expensive, tunnel: Bool
        public init(_ n: NetworkState) {
            satisfied = n.satisfied; wifi = n.wifi; cellular = n.cellular; expensive = n.expensive; tunnel = n.tunnel
        }
    }
    public struct Mark: Codable, Equatable, Sendable { public var step: Step; public var at: TimeInterval }
    public enum Outcome: Codable, Equatable, Sendable {
        case connected
        case failed(ConnectFailure)
        /// A newer attempt, a disconnect or the background ended it.
        case abandoned
    }

    public static let limit = 50
    public private(set) var entries: [Entry] = []
    private var next = 1

    public init() {}

    /// Starts an entry and returns its number.
    public mutating func begin(_ trigger: ConnectionMachine.Trigger, host: String, port: Int, network: NetworkState?,
                               machine: UUID? = nil, at date: Date = Date()) -> Int {
        begin(trigger, [MachineAddress(host: host, port: port)], network: network, machine: machine, at: date)
    }

    /// `addresses` in the order they'll be tried; not empty.
    public mutating func begin(_ trigger: ConnectionMachine.Trigger, _ addresses: [MachineAddress], network: NetworkState?,
                               machine: UUID? = nil, at date: Date = Date()) -> Int {
        // "user@host" typed as the host: the user name stays out.
        let routes = addresses.map { Route(host: $0.host.split(separator: "@").last.map(String.init) ?? $0.host, port: $0.port) }
        entries.append(Entry(id: next, date: date, trigger: trigger, machine: machine, host: routes[0].host, port: routes[0].port,
                             routes: routes.count > 1 ? routes : nil, network: network.map(Network.init)))
        if entries.count > Self.limit { entries.removeFirst(entries.count - Self.limit) }
        next += 1
        return next - 1
    }

    /// On a cold launch iOS describes the network just after the first dial. An entry keeps the first word it gets.
    public mutating func note(_ network: NetworkState, for id: Int) {
        edit(id) { if $0.network == nil { $0.network = Network(network) } }
    }

    public mutating func mark(_ step: Step, for id: Int, after: TimeInterval) {
        edit(id) { if $0.outcome == nil { $0.steps.append(Mark(step: step, at: after)) } }
    }

    /// The attempt dials its address number `route`.
    public mutating func dialled(_ route: Int, for id: Int, after: TimeInterval) {
        edit(id) { if $0.outcome == nil, $0.routes?.indices.contains(route) == true { $0.routes?[route].from = after } }
    }

    public mutating func ended(_ route: Int, _ end: Route.End, for id: Int, after: TimeInterval) {
        edit(id) {
            // A first key that turned out no good is a failure after all.
            guard let r = $0.routes, r.indices.contains(route), r[route].end == nil || r[route].end == .won else { return }
            $0.routes?[route].end = end
            $0.routes?[route].at = after
        }
    }

    /// The first outcome stands.
    public mutating func end(_ outcome: Outcome, for id: Int, after: TimeInterval, retryIn: TimeInterval? = nil) {
        edit(id) { if $0.outcome == nil { $0.outcome = outcome; $0.took = after; $0.retryIn = retryIn } }
    }

    /// Comes after the outcome. `route`: the address's number in the attempt.
    public mutating func checked(_ check: Check, _ route: Int, for id: Int) {
        edit(id) {
            guard $0.check == nil, route == 0 || $0.routes?.indices.contains(route) == true else { return }
            $0.check = check
            $0.check?.route = route
        }
    }

    public mutating func dialledDirectly(_ route: Int, from: Exit?, for id: Int) {
        edit(id) {
            guard route == 0 || $0.routes?.indices.contains(route) == true, $0.directs?.contains(where: { $0.route == route }) != true else { return }
            $0.directs = ($0.directs ?? []) + [Direct(route: route, from: from)]
        }
    }

    public mutating func lookedUp(_ route: Int, _ found: [Found], for id: Int) {
        edit(id) {
            guard route == 0 || $0.routes?.indices.contains(route) == true, $0.lookups?.contains(where: { $0.route == route }) != true else { return }
            $0.lookups = ($0.lookups ?? []) + [Lookup(route: route, found: found)]
        }
    }

    /// Addresses that mean the same machine everywhere, but showed another host key in its latest attempt.
    public func otherKeys(of machine: UUID) -> [String] {
        (entries.last { $0.machine == machine }?.routes ?? [])
            .filter { $0.end == .failed(.hostKeyChanged) && !AddressKind($0.host).homeOnly }.map(\.host)
    }

    /// A removed machine's addresses go with it.
    public mutating func forget(machine: UUID) { entries.removeAll { $0.machine == machine } }

    private mutating func edit(_ id: Int, _ change: (inout Entry) -> Void) {
        if let i = entries.lastIndex(where: { $0.id == id }) { change(&entries[i]) }
    }

    /// Newest first. `masked` for copying: the text may end up in a public issue.
    public func text(header: String, masked: Bool) -> String {
        ([header] + entries.reversed().map { $0.text(masked: masked) }).joined(separator: "\n")
    }

    /// The kind of address, without the address.
    static func mask(_ host: String) -> String {
        switch AddressKind(host) {
        case .tailnet: host.lowercased().hasSuffix(".ts.net") ? "*.ts.net" : host.contains(":") ? "fd7a:…" : "100.x.x.x"
        case .private: "private address"
        case .local: "*.local"
        case .loopback: "loopback"
        case .public: "public address"
        case .name: "host name"
        }
    }
}

extension ConnectionLog.Entry {
    public func text(masked: Bool) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "MM-dd HH:mm:ss"
        func at(_ route: Int) -> String {       // with a single address there's nothing to tell apart
            guard let routes, routes.indices.contains(route) else { return "" }
            return " at " + Self.place(routes[route].host, routes[route].port, masked: masked)
        }
        var line = "#\(id) \(f.string(from: date)) \(trigger.words)"
        if let n = network {
            let kind = !n.satisfied ? "no network" : n.wifi && n.cellular ? "Wi-Fi + cellular" : n.wifi ? "Wi-Fi" : n.cellular ? "cellular" : "other network"
            line += " | \(kind) | tunnel: \(n.tunnel ? "yes" : "no")" + (n.expensive ? " | expensive" : "")
        }
        let marks = steps.map { "\($0.step.rawValue) \(Self.seconds($0.at))" }
        if let routes {
            for r in routes { line += "\n  " + Self.place(r.host, r.port, masked: masked) + ": " + Self.fate(of: r, decided: outcome != nil || routes.contains { $0.end == .won }) }
            if !marks.isEmpty { line += "\n  " + marks.joined(separator: ", ") }
        } else {
            line += "\n  " + ([Self.place(host, port, masked: masked)] + marks).joined(separator: ", ")
        }
        for d in (directs ?? []).sorted(by: { $0.route < $1.route }) {
            line += "\n  dialled directly" + at(d.route) + ": " + (d.from.map { "by \($0.words)" } ?? "no way out")
        }
        for l in (lookups ?? []).sorted(by: { $0.route < $1.route }) {
            line += "\n  lookup" + at(l.route) + ": " + (l.found.isEmpty ? "nothing" : l.found.map(\.words).joined(separator: "; "))
        }
        switch outcome {
        case .connected: line += "\n  connected in \(Self.seconds(took ?? 0))"
        case .failed(let why):
            line += "\n  failed after \(Self.seconds(took ?? 0)): \(why.words)"
            if let retryIn { line += ", retry in \(Self.seconds(retryIn))" }
        case .abandoned: line += "\n  dropped after \(Self.seconds(took ?? 0))"
        case nil: line += "\n  in progress"
        }
        if let check {
            line += "\n  Network framework" + at(check.route) + ": " + check.words(Self.seconds(check.took))
        }
        return line
    }

    private static func place(_ host: String, _ port: Int, masked: Bool) -> String {
        masked ? ConnectionLog.mask(host) + (port == 22 ? ":22" : ", other port") : "\(host):\(port) (\(AddressKind(host).rawValue))"
    }

    /// `decided`: another address won, or the attempt is over.
    private static func fate(of r: ConnectionLog.Route, decided: Bool) -> String {
        guard let from = r.from else { return decided ? "not tried" : "not tried yet" }
        let begun = "from \(seconds(from))"
        switch r.end {
        case .won: return "\(begun), answered first at \(seconds(r.at ?? 0))"
        case .failed(let why): return "\(begun), \(why.words) at \(seconds(r.at ?? 0))"
        case nil: return begun + (decided ? ", closed" : "")
        }
    }

    private static func seconds(_ t: TimeInterval) -> String {
        String(format: t < 10 ? "%.2f s" : "%.0f s", locale: Locale(identifier: "en_US_POSIX"), t)
    }
}

extension ConnectionLog.Check {
    func words(_ took: String) -> String {
        let path = interfaces.isEmpty ? "path not known" : "path: " + interfaces.map(\.words).joined(separator: ", ")
        let result = switch end {
        case .answered: "answered after \(took)"
        case .refused: "TCP refused after \(took)"
        case .noAnswer: "no answer in \(took)"
        case .stopped: "no answer yet when stopped after \(took)"
        case .failed(let p): "failed after \(took), \(p.words)"
        }
        return result + " | " + path + (waiting.map { " | last waiting error: \($0.words)" } ?? "")
    }
}

extension ConnectionLog.Found {
    var words: String {
        (translated ? "IPv4 turned into IPv6" : ipv6 ? "IPv6" : "IPv4") + (from.map { " by \($0.words)" } ?? ", no way out")
    }
}

extension ConnectionLog.Exit {
    var words: String {
        switch self {
        case .tunnel: "tunnel"
        case .cellular: "cellular"
        case .lan: "Wi-Fi or cable"
        case .loopback: "loopback"
        case .other: "another interface"
        }
    }
}

extension ConnectionLog.Check.Problem {
    var words: String {
        switch self {
        case .posix(let n):
            let name: String? = switch Int32(truncatingIfNeeded: n) {
            case EPERM: "not permitted"
            case ENETDOWN: "network down"
            case ENETUNREACH: "network unreachable"
            case ECONNABORTED: "connection aborted"
            case ECONNRESET: "connection reset"
            case ETIMEDOUT: "timed out"
            case ECONNREFUSED: "refused"
            case EHOSTDOWN: "host down"
            case EHOSTUNREACH: "no route to host"
            default: nil
            }
            return "error \(n)" + (name.map { " (\($0))" } ?? "")
        case .dns(let n): return "DNS error \(n)"
        case .other: return "another error"
        }
    }
}

extension ConnectionLog.Check.Interface {
    var words: String {
        switch self {
        case .wifi: "Wi-Fi"
        case .cellular: "cellular"
        case .wired: "wired"
        case .loopback: "loopback"
        case .other: "other (VPN)"
        }
    }
}

extension ConnectionMachine.Trigger {
    public var words: String {
        switch self {
        case .coldLaunch: "app opened"
        case .user: "asked to connect"
        case .retry: "automatic retry"
        case .otherAddress: "trying another address"
        case .offlineCheck: "check while offline"
        case .networkChange: "network changed"
        case .tunnelAppeared: "tunnel appeared"
        case .returnedToApp: "returned to app"
        case .linkLost: "connection lost"
        case .probeFailed: "link stopped answering"
        }
    }
}

extension ConnectFailure {
    /// For the log.
    public var words: String {
        switch self {
        case .badPort: "bad port"
        case .unknownHost: "host not found"
        case .refused: "TCP refused"
        case .noAnswer: "TCP got no answer"
        case .noRoute: "no route"
        case .tooSlow: "answered, SSH login timed out"
        case .droppedAtLogin, .hungUpAtLogin: "hung up during login"
        case .loginRefused: "login refused"
        case .hostKeyChanged: "host key changed"
        case .hostKeyUnknown: "new host key, not trusted yet"
        case .noKey: "app key unavailable"
        case .coreMissing: "herdr-core not installed"
        case .coreOutdated: "herdr-core version mismatch"
        case .coreSilent: "herdr-core didn't reply"
        case .dropped: "dropped while connecting"
        case .other: "other SSH error"
        }
    }
}
