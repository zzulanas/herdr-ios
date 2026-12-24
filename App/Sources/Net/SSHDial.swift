import Foundation
import HerdrKit
import Citadel
import NIOCore
import NIOPosix
import NIOSSH

/// SSH to an address that must not go through the system's lookup (`DialTarget.direct`). Citadel
/// can't dial one, so this opens the TCP connection itself and lets Citadel log in over it.
enum SSHDial {
    /// The box hung up during the login, without a word.
    struct HungUp: Error {}

    /// `loop` closes the connection, whenever it ends: also if this throws.
    static func connect(to target: DialTarget, _ settings: SSHClientSettings, tcpLimit: TimeAmount, on loop: AttemptLoop) async throws -> SSHClient {
        guard let address = target.ipv4.map({ SocketAddress($0) }) ?? target.ipv6.map({ SocketAddress($0) }) else { throw ConnectFailure.noRoute }
        let channel: Channel
        do {
            channel = try await ClientBootstrap(group: loop.group)
                .connectTimeout(tcpLimit)
                // The box speaks first. Nothing is read until SSH is there to hear it.
                .channelOption(ChannelOptions.autoRead, value: false)
                .channelOption(ChannelOptions.socket(SocketOptionLevel(SOL_SOCKET), SO_REUSEADDR), value: 1)
                .channelOption(ChannelOptions.socket(SocketOptionLevel(IPPROTO_TCP), TCP_NODELAY), value: 1)
                .channelInitializer { channel in
                    loop.hold(channel) ? channel.eventLoop.makeSucceededVoidFuture() : channel.eventLoop.makeFailedFuture(ChannelError.ioOnClosedChannel)
                }
                .connect(to: address).get()
        } catch let e as IOError {
            // Here and not in `reason`: during a login the same error means something else.
            throw failure([e.errnoCode])
        }
        return try await logIn(over: channel, settings)
    }

    /// Why TCP failed, from the system's error codes.
    static func failure(_ codes: [CInt]) -> ConnectFailure {
        codes.contains(ECONNREFUSED) ? .refused : codes.contains(ETIMEDOUT) ? .noAnswer : .noRoute
    }

    /// Citadel's `connect(on:)` adds its handlers wherever it happens to run, and NIO wants that on
    /// the channel's event loop. So it runs there.
    private static func logIn(over channel: Channel, _ settings: SSHClientSettings) async throws -> SSHClient {
        let login = Task(executorPreference: LoopExecutor(channel.eventLoop)) {
            LoggedIn(client: try await SSHClient.connect(on: channel, settings: settings))
        }
        readOnceReady(channel)
        return try await withCheckedThrowingContinuation { (c: CheckedContinuation<SSHClient, Error>) in
            let once = Once(c)
            Task { once.resume(await login.result.map(\.client)) }
            // Citadel would only notice this when its login timer ends.
            channel.closeFuture.whenComplete { _ in
                // A reason of its own (a refused login, a wrong key) comes at the same moment and says more.
                channel.eventLoop.scheduleTask(in: .milliseconds(200)) { once.resume(.failure(HungUp())) }
            }
        }
    }

    private struct LoggedIn: @unchecked Sendable { let client: SSHClient }

    private static func readOnceReady(_ channel: Channel) {
        channel.pipeline.containsHandler(type: NIOSSHHandler.self).whenComplete { result in
            if case .success = result {
                channel.setOption(ChannelOptions.autoRead, value: true).whenFailure { _ in }      // closed meanwhile
            } else if channel.isActive {
                channel.eventLoop.scheduleTask(in: .milliseconds(2)) { readOnceReady(channel) }
            }
        }
    }
}

/// Runs a task's steps on an event loop.
private final class LoopExecutor: TaskExecutor {
    private let loop: EventLoop
    init(_ loop: EventLoop) { self.loop = loop }

    func enqueue(_ job: consuming ExecutorJob) {
        let job = UnownedJob(job)
        loop.execute { [self] in job.runSynchronously(on: asUnownedTaskExecutor()) }
    }
}
