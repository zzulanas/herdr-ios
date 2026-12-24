import Darwin
import Foundation

/// A socket address to dial, from a host's text.
public struct DialTarget: Equatable, Sendable {
    private var storage = sockaddr_storage()
    private var length: socklen_t = 0

    init(_ a: UnsafePointer<sockaddr>, _ length: socklen_t) {
        self.length = min(length, socklen_t(MemoryLayout<sockaddr_storage>.size))
        withUnsafeMutableBytes(of: &storage) { $0.copyMemory(from: UnsafeRawBufferPointer(start: a, count: Int(self.length))) }
    }

    public var family: Int32 { Int32(storage.ss_family) }
    public var isIPv6: Bool { family == AF_INET6 }
    public var ipv4: sockaddr_in? { isIPv6 ? nil : with { a, _ in UnsafeRawPointer(a).loadUnaligned(as: sockaddr_in.self) } }
    public var ipv6: sockaddr_in6? { isIPv6 ? with { a, _ in UnsafeRawPointer(a).loadUnaligned(as: sockaddr_in6.self) } : nil }

    func with<T>(_ body: (UnsafePointer<sockaddr>, socklen_t) -> T) -> T {
        withUnsafePointer(to: storage) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, length) } }
    }

    public static func == (a: DialTarget, b: DialTarget) -> Bool {
        withUnsafeBytes(of: a.storage) { x in withUnsafeBytes(of: b.storage) { y in x.elementsEqual(y) } }
    }

    // MARK: From text

    /// The address itself, if the text is one: no lookup, so nothing can translate it.
    public static func literal(_ host: String, port: Int) -> DialTarget? { resolve(host, port, flags: AI_NUMERICHOST).first }

    /// The system's lookup, without flags, as SwiftNIO does it. On a cellular network without IPv4 it
    /// may answer an IPv4 address with an IPv6 one that leads to the carrier's translator (NAT64).
    /// Blocks: a name can take a while.
    public static func lookUp(_ host: String, port: Int) -> [DialTarget] { resolve(host, port, flags: 0) }

    /// The address to dial without asking the system; nil: use the lookup.
    ///
    /// Only for addresses the carrier's translator can't reach: a tailnet's, which only this phone's own
    /// tunnel leads to, a home network's and this device's. A public IPv4 address needs the translator
    /// where the phone has no IPv4.
    public static func direct(_ host: String, port: Int) -> DialTarget? {
        switch AddressKind(host) {
        case .tailnet, .private, .loopback: literal(host, port: port)      // nil for a name
        case .local, .public, .name: nil
        }
    }

    private static func resolve(_ host: String, _ port: Int, flags: Int32) -> [DialTarget] {
        var hint = addrinfo()
        hint.ai_flags = flags
        hint.ai_socktype = SOCK_STREAM
        hint.ai_protocol = IPPROTO_TCP
        var list: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, String(port), &hint, &list) == 0 else { return [] }
        defer { freeaddrinfo(list) }
        var out: [DialTarget] = [], next = list
        while let i = next?.pointee {
            next = i.ai_next
            if let a = i.ai_addr, i.ai_family == AF_INET || i.ai_family == AF_INET6 { out.append(DialTarget(a, i.ai_addrlen)) }
        }
        return out
    }

    // MARK: For the log

    /// What the lookup makes of a host, in kinds. Blocks, as `lookUp` does. Sends nothing to the host.
    public static func kinds(of host: String, port: Int) -> [ConnectionLog.Found] {
        kinds(literal: literal(host, port: port), lookUp(host, port: port))
    }
    static func kinds(literal: DialTarget?, _ found: [DialTarget]) -> [ConnectionLog.Found] {
        found.map { .init(ipv6: $0.isIPv6, translated: literal?.isIPv6 == false && $0.isIPv6, from: $0.wayOut()) }
    }

    /// The kind of interface a connection there would leave by. Connecting a UDP socket sends
    /// nothing; it only makes the system choose.
    public func wayOut() -> ConnectionLog.Exit? {
        let fd = socket(family, SOCK_DGRAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        guard with({ Darwin.connect(fd, $0, $1) }) == 0 else { return nil }
        return .init(sourceOf: fd)
    }
}

extension ConnectionLog.Exit {
    /// The kind of interface that owns the socket's own address.
    init?(sourceOf fd: Int32) {
        var own = sockaddr_storage(), size = socklen_t(MemoryLayout<sockaddr_storage>.size)
        let rc = withUnsafeMutablePointer(to: &own) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &size) }
        }
        guard rc == 0, let mine = withUnsafePointer(to: own, { p in p.withMemoryRebound(to: sockaddr.self, capacity: 1) { Self.bytes($0) } }) else { return nil }
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return nil }
        defer { freeifaddrs(list) }
        var next = list
        while let i = next?.pointee {
            next = i.ifa_next
            if let a = i.ifa_addr, Self.bytes(a) == mine { self.init(interface: String(cString: i.ifa_name)); return }
        }
        return nil
    }

    private static func bytes(_ a: UnsafePointer<sockaddr>) -> [UInt8]? {
        switch Int32(a.pointee.sa_family) {
        case AF_INET: a.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { p in withUnsafeBytes(of: p.pointee.sin_addr) { Array($0) } }
        case AF_INET6: a.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { p in withUnsafeBytes(of: p.pointee.sin6_addr) { Array($0) } }
        default: nil
        }
    }

    /// Only the kind is kept.
    init(interface name: String) {
        self = name.hasPrefix("utun") || name.hasPrefix("ipsec") ? .tunnel : name.hasPrefix("pdp_ip") ? .cellular
            : name.hasPrefix("en") ? .lan : name.hasPrefix("lo") ? .loopback : .other
    }
}
