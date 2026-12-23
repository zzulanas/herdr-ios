import Foundation
import Testing
@testable import HerdrKit

/// Lookups of addresses and of localhost only; nothing leaves this Mac.
@Suite struct DialTargetTests {
    // MARK: Directly or through the lookup

    /// The carrier's translator can't reach these, so the lookup could only do harm.
    @Test func ownAddressesAreDialledDirectly() {
        for host in ["100.64.0.10", "100.127.255.1", "fd7a:115c:a1e0::42", "127.0.0.1", "::1", "10.0.0.5", "172.16.0.1", "192.168.1.9", "fe80::1", "fd00::1"] {
            #expect(DialTarget.direct(host, port: 22) == DialTarget.literal(host, port: 22) && DialTarget.direct(host, port: 22) != nil, "\(host)")
        }
    }

    /// Without IPv4 the translated address is the only way to a public one. A name needs the lookup anyway.
    @Test func othersGoThroughTheLookup() {
        for host in ["203.0.113.7", "100.63.0.1", "100.128.0.1", "2001:db8::1", "localhost", "box.tail1234.ts.net", "my-box.local", "box.example.com", ""] {
            #expect(DialTarget.direct(host, port: 22) == nil, "\(host)")
        }
    }

    // MARK: Lookup

    @Test func literalsAndNames() throws {
        let four = try #require(DialTarget.literal("127.0.0.1", port: 2222)), six = try #require(DialTarget.literal("::1", port: 22))
        #expect(!four.isIPv6 && four.ipv4?.sin_port == UInt16(2222).bigEndian && four.ipv6 == nil)
        #expect(six.isIPv6 && six.ipv6?.sin6_port == UInt16(22).bigEndian && six.ipv4 == nil)
        #expect(DialTarget.literal("localhost", port: 22) == nil && DialTarget.literal("box.example.com", port: 22) == nil)
        #expect(DialTarget.lookUp("127.0.0.1", port: 2222) == [four])
        #expect(!DialTarget.lookUp("localhost", port: 22).isEmpty)
    }

    @Test func kindsTellATranslatedAddress() throws {
        #expect(DialTarget.kinds(of: "127.0.0.1", port: 22) == [.init(ipv6: false, translated: false, from: .loopback)])
        let four = try #require(DialTarget.literal("127.0.0.1", port: 22)), six = try #require(DialTarget.literal("::1", port: 22))
        #expect(DialTarget.kinds(literal: four, [six]).map(\.translated) == [true])
        #expect(DialTarget.kinds(literal: six, [six]).map(\.translated) == [false])
        #expect(DialTarget.kinds(literal: nil, [six, four]).map(\.translated) == [false, false], "a name has no family")
    }

    @Test func interfaceNamesBecomeKinds() {
        for (name, kind): (String, ConnectionLog.Exit) in [("utun4", .tunnel), ("ipsec0", .tunnel), ("pdp_ip0", .cellular), ("en0", .lan), ("lo0", .loopback), ("awdl0", .other)] {
            #expect(ConnectionLog.Exit(interface: name) == kind)
        }
    }

    // MARK: In the log

    /// On success too: that is what shows whether the lookup was to blame.
    @Test func theLogTellsWhatTheLookupGave() throws {
        var log = ConnectionLog()
        let id = log.begin(.retry, host: "100.64.0.10", port: 22, network: nil)
        log.dialledDirectly(0, from: .tunnel, for: id)
        log.dialledDirectly(0, from: nil, for: id)      // the first word stands
        log.lookedUp(0, [.init(ipv6: true, translated: true, from: .cellular)], for: id)
        log.lookedUp(0, [], for: id)        // the first word stands
        log.end(.connected, for: id, after: 1.2)
        #expect(log.text(header: "", masked: true).hasSuffix("""
              dialled directly: by tunnel
              lookup: IPv4 turned into IPv6 by cellular
              connected in 1.20 s
            """))
        #expect(try JSONDecoder().decode(ConnectionLog.self, from: JSONEncoder().encode(log)) == log)
        let two = log.begin(.retry, [.init(host: "192.168.1.9"), .init(host: "100.64.0.10")], network: nil)
        log.dialledDirectly(1, from: nil, for: two)
        log.dialledDirectly(2, from: .tunnel, for: two)     // no such address
        log.lookedUp(1, [.init(ipv6: false, translated: false, from: .tunnel)], for: two)
        log.lookedUp(0, [.init(ipv6: false, translated: false, from: nil), .init(ipv6: true, translated: false, from: .lan)], for: two)
        #expect(log.text(header: "", masked: true).contains("""
              dialled directly at 100.x.x.x:22: no way out
              lookup at private address:22: IPv4, no way out; IPv6 by Wi-Fi or cable
              lookup at 100.x.x.x:22: IPv4 by tunnel
            """))
    }
}
