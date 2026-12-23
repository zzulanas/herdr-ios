import Foundation
import Network

/// A second try at an address that gave no answer over TCP, this time through Network framework,
/// which iOS treats differently from the plain sockets the connection uses. It finds out whether
/// anything answers there, for the connection log: it sends nothing and hangs up at once.
public final class AnswerProbe: @unchecked Sendable {
    public static let limit: TimeInterval = 8

    /// Which of an attempt's failures to look into, if any: one that got no answer. A home address
    /// is silent on any other network, so it comes last.
    public static func subject(of failures: [AddressFailure]) -> MachineAddress? {
        let silent = failures.filter { $0.failure == .noAnswer }.map(\.address)
        return silent.first { !AddressKind($0.host).homeOnly } ?? silent.first
    }

    private let connection: NWConnection
    private let limit: TimeInterval
    private let queue = DispatchQueue(label: "herdr.answer-probe")
    private let lock = NSLock()
    private var began: TimeInterval?
    private var waiting: ConnectionLog.Check.Problem?
    private var onEnd: (@Sendable (ConnectionLog.Check) -> Void)?
    private var result: ConnectionLog.Check?

    /// nil: not a valid port.
    public init?(_ address: MachineAddress, limit: TimeInterval = AnswerProbe.limit) {
        guard address.port > 0, let raw = UInt16(exactly: address.port), let port = NWEndpoint.Port(rawValue: raw) else { return nil }
        self.limit = limit
        connection = NWConnection(host: NWEndpoint.Host(address.host), port: port, using: .tcp)
    }

    deinit { connection.cancel() }

    /// Call once. `onEnd` comes once, on another thread, unless `stop()` was first.
    public func start(onEnd: @escaping @Sendable (ConnectionLog.Check) -> Void) {
        let go: Bool = lock.withLock {
            guard result == nil else { return false }
            began = ProcessInfo.processInfo.systemUptime
            self.onEnd = onEnd
            return true
        }
        guard go else { return }
        connection.stateUpdateHandler = { [weak self] in self?.changed($0) }
        connection.start(queue: queue)
        queue.asyncAfter(deadline: .now() + limit) { [weak self] in self?.finish(.noAnswer) }
    }

    /// Hangs up, and returns what was found, or what was known by now.
    public func stop() -> ConnectionLog.Check { end(.stopped).check }

    private func changed(_ state: NWConnection.State) {
        switch state {
        case .ready: finish(.answered)
        case .waiting(let e):
            let p = ConnectionLog.Check.Problem(e)
            lock.withLock { waiting = p }
            // Network framework would go on waiting for a better moment. But this was an answer.
            if e == .posix(.ECONNREFUSED) { finish(.refused) }
        case .failed(let e):
            finish(e == .posix(.ECONNREFUSED) ? .refused : .failed(.init(e)))
        default: break
        }
    }

    private func finish(_ e: ConnectionLog.Check.End) {
        let (check, tell) = end(e)
        tell?(check)
    }

    /// The first end stands, and only that one gets `tell`.
    private func end(_ e: ConnectionLog.Check.End) -> (check: ConnectionLog.Check, tell: (@Sendable (ConnectionLog.Check) -> Void)?) {
        var types: [ConnectionLog.Check.Interface] = []
        for i in connection.currentPath?.availableInterfaces ?? [] {
            let t = ConnectionLog.Check.Interface(i.type)
            if !types.contains(t) { types.append(t) }
        }
        let now = ProcessInfo.processInfo.systemUptime
        defer { connection.cancel() }
        return lock.withLock {
            if let result { return (result, nil) }
            let check = ConnectionLog.Check(end: e, took: began.map { now - $0 } ?? 0, waiting: waiting, interfaces: types)
            result = check
            defer { onEnd = nil }
            return (check, onEnd)
        }
    }
}

extension ConnectionLog.Check.Problem {
    init(_ e: NWError) {
        switch e {
        case .posix(let code): self = .posix(Int(code.rawValue))
        case .dns(let code): self = .dns(Int(code))
        default: self = .other
        }
    }
}

extension ConnectionLog.Check.Interface {
    init(_ t: NWInterface.InterfaceType) {
        switch t {
        case .wifi: self = .wifi
        case .cellular: self = .cellular
        case .wiredEthernet: self = .wired
        case .loopback: self = .loopback
        default: self = .other
        }
    }
}
