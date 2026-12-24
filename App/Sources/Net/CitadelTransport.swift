import Foundation
import HerdrKit
import Citadel
import Crypto
import NIOCore
import NIOPosix
import NIOSSH

/// `ByteTransport` over an SSH exec channel (no PTY) running
/// `herdrConnectCommand`, via Citadel.
final class CitadelTransport: ByteTransport, @unchecked Sendable {
    enum Auth {
        case key(Curve25519.Signing.PrivateKey)
        case password(String)
    }

    let host: String, port: Int, user: String
    /// The SSH connection is up (logged in); herdr-core is about to start. Set before `start`.
    var onOpen: (@Sendable () -> Void)?
    /// Is this the machine's host key (an OpenSSH line)? Throwing hangs up before any login.
    private let checkKey: @Sendable (String) throws -> Void
    /// Below Citadel's fixed 10 s for the login (after a lookup: for TCP and login together), so the two can be told apart.
    static let tcpLimit = TimeAmount.seconds(8)
    private let auth: Auth
    /// The address, if it is dialled without a lookup.
    private let direct: DialTarget?
    /// Citadel can't cancel a login, and leaves the socket open when one times out. This closes it.
    private let loop: AttemptLoop
    private let lock = NSLock()
    private var client: SSHClient?
    private var writer: TTYStdinWriter?
    private var task: Task<Void, Never>?
    private var closed = false
    private var onClose: (@Sendable (Error?) -> Void)?

    init(host: String, port: Int, user: String, auth: Auth, checkKey: @escaping @Sendable (String) throws -> Void) {
        self.host = host; self.port = port; self.user = user; self.auth = auth; self.checkKey = checkKey
        direct = (1...65535).contains(port) ? DialTarget.direct(host, port: port) : nil
        loop = AttemptLoop(shared: direct != nil)
    }

    func start(onBytes: @escaping @Sendable (Data) -> Void,
               onStderr: @escaping @Sendable (Data) -> Void,
               onClose: @escaping @Sendable (Error?) -> Void) async throws {
        // The form checks this too; a machine saved by an older version may still have a bad port.
        guard (1...65535).contains(port) else {
            throw ConnectFailure.badPort
        }
        guard loop.enter(toLogIn: true) else { throw HerdrError(code: -1, kind: "closed", message: "Disconnected") }
        defer { loop.leave() }
        let method: SSHAuthenticationMethod = switch auth {
        case .key(let k): .ed25519(username: user, privateKey: k)
        case .password(let p): .passwordBased(username: user, password: p)
        }
        let client: SSHClient
        do {
            let validator = SSHHostKeyValidator.custom(HostKeys.Validator { [loop, checkKey] key in
                loop.lookupDone()
                try checkKey(key)
            })
            if let direct {
                loop.lookupDone()       // there is none
                client = try await SSHDial.connect(to: direct, SSHClientSettings(host: host, port: port, authenticationMethod: { method }, hostKeyValidator: validator),
                                                   tcpLimit: Self.tcpLimit, on: loop)
            } else {
                client = try await SSHClient.connect(
                    host: host, port: port, authenticationMethod: method, hostKeyValidator: validator,
                    reconnect: .never, group: loop.group, connectTimeout: Self.tcpLimit)
            }
        } catch {
            // Only TCP's own limit can strike while a name is still being looked up.
            let unsure = if case .connectTimeout(Self.tcpLimit)? = error as? ChannelError { true } else { false }
            if !unsure || (try? SocketAddress(ipAddress: host, port: port)) != nil { loop.lookupDone() }
            loop.end()
            throw Self.reason(error)
        }
        // Closed meanwhile, and this thread came late: the loop took the connection with it.
        guard loop.loggedIn() else { throw HerdrError(code: -1, kind: "closed", message: "Disconnected") }
        let isClosed: Bool = lock.withLock {
            self.client = client; self.onClose = onClose; return closed
        }
        // The command holds the loop until the channel's last word.
        if isClosed || !loop.enter() { try? await client.close(); loop.end(); throw HerdrError(code: -1, kind: "closed", message: "Disconnected") }

        onOpen?()

        // The exec channel lives in this task; `start` returns once stdin is writable.
        try await withCheckedThrowingContinuation { (ready: CheckedContinuation<Void, Error>) in
            let readyOnce = Once(ready)
            let t = Task.detached { [weak self, loop] in
                defer { loop.leave() }
                var failure: Error?
                do {
                    try await client.withExec(herdrConnectCommand) { inbound, outbound in
                        self?.lock.withLock { self?.writer = outbound }
                        readyOnce.resume(.success(()))
                        for try await out in inbound {
                            switch out {
                            case .stdout(let b): onBytes(Data(b.readableBytesView))
                            case .stderr(let b): onStderr(Data(b.readableBytesView))
                            }
                        }
                    }
                } catch let e as SSHClient.CommandFailed where e.exitCode == 127 {
                    failure = HerdrError(code: -1, kind: "not_installed", message: "herdr-core is not installed on this machine",
                                         hint: "install herdr-core in ~/.local/bin")
                } catch is CancellationError {
                } catch {
                    failure = error
                }
                readyOnce.resume(.failure(failure ?? HerdrError.lost))
                self?.finish(failure)
            }
            lock.withLock { task = t }
        }
    }

    func write(_ data: Data) async throws {
        guard loop.enter() else { throw HerdrError.lost }
        defer { loop.leave() }
        guard let w = lock.withLock({ closed ? nil : writer }) else { throw HerdrError.lost }
        try await w.write(ByteBuffer(bytes: data))
    }

    func close() {
        let (t, c, cb): (Task<Void, Never>?, SSHClient?, (@Sendable (Error?) -> Void)?) = lock.withLock {
            guard !closed else { return (nil, nil, nil) }
            closed = true
            defer { onClose = nil; writer = nil; client = nil }
            return (task, client, onClose)
        }
        t?.cancel()
        shut(c)
        cb?(nil)
    }

    private func finish(_ err: Error?) {
        let (c, cb): (SSHClient?, (@Sendable (Error?) -> Void)?) = lock.withLock {
            guard !closed else { return (nil, nil) }
            closed = true
            defer { onClose = nil; writer = nil; client = nil }
            return (client, onClose)
        }
        shut(c)
        cb?(err)
    }

    /// Closes the connection, then its loop. Without a connection yet, `end` cuts the login short.
    private func shut(_ c: SSHClient?) {
        guard let c else { loop.end(); return }
        Task.detached { [loop] in
            try? await c.close()
            loop.end()
        }
    }

    /// What the error proves about the connection, and no more.
    static func reason(_ error: Error) -> Error {
        if error is WrongHostKey || error is UntrustedHostKey || error is HerdrError || error is ConnectFailure { return error }
        if let e = error as? SSHClientError, case .allAuthenticationOptionsFailed = e { return ConnectFailure.loginRefused }
        // Two timers throw this. Citadel's login timer is only heard once TCP has connected.
        if let e = error as? ChannelError, case .connectTimeout(let limit) = e {
            return limit == tcpLimit ? ConnectFailure.noAnswer : ConnectFailure.tooSlow
        }
        if let e = error as? NIOConnectionError {
            let codes = e.connectionErrors.compactMap { ($0.error as? IOError)?.errnoCode }
            if !codes.isEmpty { return SSHDial.failure(codes) }
            if e.connectionErrors.isEmpty, e.dnsAError != nil || e.dnsAAAAError != nil { return ConnectFailure.unknownHost }
        }
        return HerdrError(code: -1, kind: "ssh", message: "SSH error", hint: String(describing: error))
    }
}

/// One attempt's event loop, shut down exactly once, when nothing can need it any more.
/// `shared`: the attempt dials by itself and shows us its channel, so closing that is enough.
///
/// A loop that is gone never answers, so whatever still waits for it would hang (and NIO
/// traps on it in Debug builds). Hence the count of users. The exception is a login that
/// is under way: ending it is the point, and by then NIO fails it properly.
///
/// Known limit (not when `shared`): closed before its host key has arrived, a connection stays open until Citadel's
/// connect gives up, 10 s at most. Until the key arrives nothing tells us that NIO is done looking
/// up the name. Such a box has been sent no login, and gets none.
final class AttemptLoop: @unchecked Sendable {
    let group: MultiThreadedEventLoopGroup
    private let shared: Bool
    private var channel: Channel?
    private let lock = NSLock()
    private var users = 0
    private var ended = false
    private var shut = false
    /// NIO looks names up on another thread, which reports back to the loop.
    private var lookingUp = false
    private var loggingIn = false

    /// How long a lookup may still run after the attempt has given up. The system gives up sooner.
    private static let lookupLimit: TimeInterval = 90

    init(shared: Bool) {
        self.shared = shared
        group = shared ? .singleton : MultiThreadedEventLoopGroup(numberOfThreads: 1)
    }

    /// The channel to close, before it connects. False: too late, it isn't wanted any more.
    func hold(_ c: Channel) -> Bool {
        lock.withLock {
            guard !shut else { return false }
            channel = c
            return true
        }
    }

    func enter(toLogIn: Bool = false) -> Bool {
        lock.withLock {
            if ended { return false }
            users += 1
            if toLogIn { lookingUp = true; loggingIn = true }
            return true
        }
    }
    func leave() { change { users -= 1 } }
    func lookupDone() { change { lookingUp = false } }
    /// False: too late, the loop is shutting down, and using the connection would wait on it for good.
    func loggedIn() -> Bool {
        lock.withLock {
            lookingUp = false; loggingIn = false
            return !shut
        }
    }

    /// No new users; shuts down as soon as the present ones allow.
    func end() {
        let wait: Bool = lock.withLock { defer { ended = true }; return !ended && lookingUp }
        change {}
        if wait { DispatchQueue.global().asyncAfter(deadline: .now() + Self.lookupLimit) { self.lookupDone() } }
    }

    deinit { if !shut { Self.close(shared ? nil : group, channel) } }

    private static func close(_ group: MultiThreadedEventLoopGroup?, _ channel: Channel?) {
        channel?.close(promise: nil)
        group?.shutdownGracefully(queue: .global()) { _ in }
    }

    private func change(_ edit: () -> Void) {
        let (now, channel): (Bool, Channel?) = lock.withLock {
            edit()
            guard ended, !shut, !lookingUp, users == 0 || loggingIn else { return (false, nil) }
            shut = true
            return (true, self.channel)
        }
        // Never on the loop itself. The moment's delay lets Citadel's own last callbacks through.
        if now { DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { [group = shared ? nil : group] in Self.close(group, channel) } }
    }
}

/// Resumes a continuation at most once.
final class Once<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var cont: CheckedContinuation<Value, Error>?
    init(_ c: CheckedContinuation<Value, Error>) { cont = c }
    func resume(_ r: Result<Value, Error>) {
        let c: CheckedContinuation<Value, Error>? = lock.withLock { defer { cont = nil }; return cont }
        c?.resume(with: r)
    }
}
