import Foundation
import Network
import HerdrKit

/// Reports the phone's network as iOS sees it, now and whenever it changes.
/// Only watches: connections don't go through Network.framework.
final class NetworkWatcher: @unchecked Sendable {
    private let monitor = NWPathMonitor()

    func start(_ onChange: @escaping @MainActor (NetworkState) -> Void) {
        monitor.pathUpdateHandler = { path in
            let state = Self.state(path)
            Task { @MainActor in onChange(state) }
        }
        monitor.start(queue: DispatchQueue(label: "herdr.network"))
    }

    private static func state(_ path: NWPath) -> NetworkState {
        var reason: NetworkState.Reason?
        if path.status != .satisfied {
            switch path.unsatisfiedReason {
            case .cellularDenied: reason = .cellularDenied
            case .localNetworkDenied: reason = .localNetworkDenied
            default: reason = .other
            }
        }
        let tunnel = tunnelUp()
        // Two Wi-Fi networks differ only in their gateway.
        let signature = ["\(path.status)", "\(tunnel)"] + path.availableInterfaces.map(\.name).sorted() + path.gateways.map { "\($0)" }.sorted()
        return NetworkState(satisfied: path.status == .satisfied, reason: reason, wifi: path.usesInterfaceType(.wifi),
                            cellular: path.usesInterfaceType(.cellular), expensive: path.isExpensive, tunnel: tunnel,
                            signature: signature.joined(separator: " "))
    }

    /// A `utun` interface with a Tailscale address. The interface matters: some
    /// carriers hand out 100.64.0.0/10 on cellular too. A local call, no traffic.
    static func tunnelUp() -> Bool {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return false }
        defer { freeifaddrs(list) }
        var next = list
        while let i = next?.pointee {
            next = i.ifa_next
            guard let addr = i.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET), i.ifa_flags & UInt32(IFF_UP) != 0,
                  String(cString: i.ifa_name).hasPrefix("utun") else { continue }
            let ip = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            if ip >> 22 == (100 << 2 | 1) { return true }     // 100.64.0.0/10
        }
        return false
    }
}
