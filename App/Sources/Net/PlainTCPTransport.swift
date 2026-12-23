#if DEBUG
import Foundation
import Network
import HerdrKit

/// HERDR_DEBUG_PLAIN_TCP=1 (DEBUG builds only): the core's protocol over bare TCP,
/// without SSH, so UI tests can play the core, hang up and go silent. It stands in
/// for SSH only: TCP, the connection rules and everything above are the real ones.
final class PlainTCPTransport: ByteTransport, @unchecked Sendable {
    static var isOn: Bool { ProcessInfo.processInfo.environment["HERDR_DEBUG_PLAIN_TCP"] == "1" }

    private let connection: NWConnection
    private let queue = DispatchQueue(label: "herdr.plain-tcp")
    /// Set before the connection starts, then only touched on `queue`.
    private var waiting: CheckedContinuation<Void, Error>?

    /// The "host key" every box shows here. -hostkey.machine.<id> plain-tcp pins it.
    static let key = "plain-tcp"
    private let checkKey: @Sendable (String) throws -> Void

    init(host: String, port: Int, checkKey: @escaping @Sendable (String) throws -> Void) {
        self.checkKey = checkKey
        connection = NWConnection(host: .init(host), port: .init(rawValue: UInt16(clamping: port)) ?? 22, using: .tcp)
    }

    func start(onBytes: @escaping @Sendable (Data) -> Void, onStderr: @escaping @Sendable (Data) -> Void,
               onClose: @escaping @Sendable (Error?) -> Void) async throws {
        try await withCheckedThrowingContinuation { (ready: CheckedContinuation<Void, Error>) in
            self.waiting = ready
            connection.stateUpdateHandler = { [self] state in
                switch state {
                case .ready:
                    waiting?.resume(); waiting = nil
                    connection.stateUpdateHandler = nil      // it holds us
                case .waiting(let e), .failed(let e):
                    guard let w = waiting else { return }
                    waiting = nil
                    connection.cancel()
                    w.resume(throwing: e == .posix(.ECONNREFUSED) ? ConnectFailure.refused : ConnectFailure.noRoute)
                case .cancelled:
                    waiting?.resume(throwing: HerdrError.lost); waiting = nil
                    connection.stateUpdateHandler = nil
                default: break
                }
            }
            connection.start(queue: queue)
        }
        do { try checkKey(Self.key) } catch { connection.cancel(); throw error }
        read(onBytes, onClose)
    }

    private func read(_ onBytes: @escaping @Sendable (Data) -> Void, _ onClose: @escaping @Sendable (Error?) -> Void) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, done, error in
            if let data, !data.isEmpty { onBytes(data) }
            if done || error != nil { onClose(error) } else { self?.read(onBytes, onClose) }
        }
    }

    func write(_ data: Data) async throws { connection.send(content: data, completion: .idempotent) }
    func close() { connection.cancel() }
}
#endif
