import Foundation
import Testing
@testable import HerdrKit

@Suite struct MachineAddressTests {
    /// As every version before 0.2 has it, with the decoder Swift generates.
    private struct OldMachine: Codable, Equatable {
        var id: UUID; var label: String; var host: String; var port: Int; var user: String; var usePassword: Bool
    }
    /// The same with `coreID`, before there were several addresses.
    private struct OldMachineWithCore: Codable, Equatable {
        var id: UUID; var label: String; var host: String; var port: Int; var user: String; var usePassword: Bool
        var coreID: String?; var movedFrom: String?
    }

    /// Exactly what those versions saved.
    private let plain = #"[{"id":"00000000-0000-0000-0000-00000000D3A0","label":"my-box","host":"my-box.local","port":22,"user":"dev","usePassword":false},{"user":"dev","port":2222,"host":"100.64.0.10","usePassword":true,"label":"other-box","id":"00000000-0000-0000-0000-00000000D3A1"}]"#
    private let withCore = #"[{"id":"00000000-0000-0000-0000-00000000D3A0","label":"my-box","host":"my-box.local","port":22,"user":"dev","usePassword":false,"coreID":"c0ffee42deadbeef"},{"id":"00000000-0000-0000-0000-00000000D3A1","label":"other-box","host":"100.64.0.10","port":2222,"user":"dev","usePassword":true,"movedFrom":"0ddba11facade123"}]"#

    private let two: MachineConfig = {
        var m = MachineConfig(label: "my-box", host: "192.168.1.9", port: 2222, user: "dev", coreID: "c0ffee")
        m.otherAddresses = [MachineAddress(host: "100.64.0.10")]
        return m
    }()

    private func defaults() -> UserDefaults {
        let name = "herdr-tests-\(UUID())"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    @Test func readsWhatOlderVersionsSaved() throws {
        for json in [plain, withCore] {
            let ms = try JSONDecoder().decode([MachineConfig].self, from: Data(json.utf8))
            #expect(ms.map(\.addresses) == [[.init(host: "my-box.local", port: 22)], [.init(host: "100.64.0.10", port: 2222)]])
            #expect(ms.map(\.usePassword) == [false, true])
        }
        let ms = try JSONDecoder().decode([MachineConfig].self, from: Data(withCore.utf8))
        #expect(ms.map(\.lastCore) == ["c0ffee42deadbeef", "0ddba11facade123"])
        #expect(ms[0].coreID != nil && ms[1].movedFrom != nil)
    }

    @Test func olderVersionsReadWhatThisOneSaves() throws {
        let data = try JSONEncoder().encode([two])
        let old = try JSONDecoder().decode([OldMachine].self, from: data)
        #expect(old == [OldMachine(id: two.id, label: "my-box", host: "192.168.1.9", port: 2222, user: "dev", usePassword: false)])
        #expect(try JSONDecoder().decode([OldMachineWithCore].self, from: data)[0].coreID == "c0ffee")
        #expect(try JSONDecoder().decode([MachineConfig].self, from: data) == [two])
    }

    /// With one address the JSON is the older versions' to the last key.
    @Test func oneAddressAddsNothing() throws {
        func object(_ d: Data) throws -> NSArray { try #require(JSONSerialization.jsonObject(with: d) as? NSArray) }
        for json in [plain, withCore] {
            let data = Data(json.utf8)
            #expect(try object(JSONEncoder().encode(JSONDecoder().decode([MachineConfig].self, from: data))) == object(data))
        }
    }

    /// An older version edits the host and keeps only what it knows; or a later one leaves `addresses` alone.
    @Test func theFirstAddressIsHostAndPort() throws {
        let json = #"{"id":"00000000-0000-0000-0000-00000000D3A0","label":"a","host":"new.example.com","port":22,"user":"dev","usePassword":false,"addresses":[{"host":"old.example.com","port":22},{"host":"100.64.0.10","port":22}]}"#
        let m = try JSONDecoder().decode(MachineConfig.self, from: Data(json.utf8))
        #expect(m.addresses.map(\.host) == ["new.example.com", "old.example.com", "100.64.0.10"])
    }

    @Test func neverEmptyAndNoRepeats() throws {
        var m = two
        m.otherAddresses = [m.addresses[0], .init(host: ""), .init(host: "a.example.com"), .init(host: "a.example.com")]
        #expect(m.addresses.map(\.host) == ["192.168.1.9", "a.example.com"])
        m.otherAddresses = []
        #expect(m.addresses.count == 1)
        let json = #"{"id":"00000000-0000-0000-0000-00000000D3A0","label":"a","host":"a","port":22,"user":"dev","usePassword":false,"addresses":[]}"#
        #expect(try JSONDecoder().decode(MachineConfig.self, from: Data(json.utf8)).addresses.count == 1)
    }

    /// One address in common keeps the session and the core; none means maybe another box.
    @Test func editing() {
        func edit(_ change: (inout MachineConfig) -> Void) -> MachineConfig {
            var m = two; m.coreID = "stale, from the form"; change(&m); m.edited(from: two); return m
        }
        #expect(edit { $0.host = "10.0.0.5" }.coreID == "c0ffee")
        #expect(edit { $0.otherAddresses = [] }.coreID == "c0ffee")
        #expect(edit { $0.host = "100.64.0.10"; $0.port = 22; $0.otherAddresses = [] }.coreID == "c0ffee", "the second became the only one")
        let moved = edit { $0.host = "10.0.0.5"; $0.otherAddresses = [] }
        #expect(moved.coreID == nil && moved.movedFrom == "c0ffee")
        #expect(edit { $0.user = "x" }.coreID == nil)
        #expect(edit { $0.port = 23; $0.otherAddresses = [] }.coreID == nil)
    }

    @Test func typedAddresses() {
        for (text, host, port): (String, String, Int) in [
            ("100.64.0.10", "100.64.0.10", 2222), ("box.example.com:22", "box.example.com", 22), ("fd7a:115c:a1e0::1", "fd7a:115c:a1e0::1", 2222),
            ("[2001:db8::1]:22", "2001:db8::1", 22), ("[2001:db8::1]", "2001:db8::1", 2222),
        ] {
            let a = MachineAddress(text, defaultPort: 2222)
            #expect(a == MachineAddress(host: host, port: port), "\(text)")
            #expect(a.flatMap { MachineAddress($0.text(besidePort: 2222), defaultPort: 2222) } == a, "\(text)")
        }
        for bad in ["", ":22", "box:", "box:ssh", "box:0", "box:70000", "[::1", "[::1]22", "dev@box", "ssh://box", "my box"] {
            #expect(MachineAddress(bad, defaultPort: 22) == nil, "\(bad)")
        }
    }

    // MARK: The saved list

    /// #expect can't hold a call that changes something.
    private func load(_ list: inout MachineList) -> [MachineConfig] { list.load() }
    private func save(_ list: inout MachineList, _ ms: [MachineConfig]) -> Bool { list.save(ms) }

    @Test func aListThatCantBeReadIsLeftAlone() throws {
        for bad in ["not json", #"[{"id":"00000000-0000-0000-0000-00000000D3A0","label":"my-box"}]"#,
                    plain.replacingOccurrences(of: #""port":22,"#, with: #""port":"twenty-two","#)] {
            let d = defaults(), data = Data(bad.utf8)
            d.set(data, forKey: "machines")
            var list = MachineList(d)
            #expect(load(&list).isEmpty)
            #expect(list.isUnreadable)
            #expect(!save(&list, []))                                     // what the app does right after loading
            #expect(d.data(forKey: "machines") == data)
            var again = MachineList(d)
            #expect(load(&again).isEmpty, "the next launch")
            #expect(again.isUnreadable)
            // A machine set up from scratch is saved; the old list is still there to be rescued.
            #expect(save(&again, [two]))
            #expect(load(&again) == [two])
            #expect(d.data(forKey: "machines.unreadable") == data)
        }
    }

    @Test func everyUnreadableListIsKept() {
        let d = defaults(), first = Data("first".utf8), second = Data("second".utf8)
        for data in [first, first, second, second, first] {
            d.set(data, forKey: "machines")
            var list = MachineList(d)
            #expect(load(&list).isEmpty)
        }
        #expect(d.data(forKey: "machines.unreadable") == first)
        #expect(d.data(forKey: "machines.unreadable.2") == second)
        #expect(d.object(forKey: "machines.unreadable.3") == nil)
    }

    @Test func removingTheLastMachineSavesTheEmptyList() {
        let d = defaults()
        var list = MachineList(d)
        #expect(load(&list).isEmpty)
        #expect(!list.isUnreadable)
        #expect(save(&list, [two]))
        #expect(save(&list, []))
        #expect(load(&list).isEmpty)
        #expect(!list.isUnreadable)
    }
}
