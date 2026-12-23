import Foundation
import Testing
@testable import HerdrKit

@Suite struct HostPinsTests {
    private let d: UserDefaults
    private let pins: HostPins
    init() { d = UserDefaults(suiteName: "herdr-tests-\(UUID())")!; pins = HostPins(d) }

    private func machine(_ hosts: String...) -> MachineConfig {
        var m = MachineConfig(label: "my-box", host: hosts[0], user: "dev")
        m.otherAddresses = hosts.dropFirst().map { MachineAddress(host: $0) }
        return m
    }

    @Test func takesOverTheOldEntriesAndLeavesThem() {
        d.set("key-a", forKey: "hostkey.my-box.local:22")
        let a = machine("my-box.local"), b = machine("my-box.local"), c = machine("other-box.local")
        pins.adopt([a, b, c])
        #expect([a, b, c].map { pins.pin(of: $0) } == ["key-a", "key-a", nil])
        #expect(d.string(forKey: "hostkey.my-box.local:22") == "key-a", "an older version still needs it")
    }

    /// Two machines that shared an entry have their own now.
    @Test func forgettingOneLeavesTheOther() {
        d.set("key-a", forKey: "hostkey.my-box.local:22")
        let a = machine("my-box.local"), b = machine("my-box.local")
        pins.adopt([a, b])
        pins.forget(a)
        pins.adopt([a, b])      // the next launch
        #expect(pins.pin(of: a) == nil && pins.pin(of: b) == "key-a")
        #expect(pins.save("key-b", for: a, at: a.addresses[0]))
        #expect(pins.pin(of: b) == "key-a")
    }

    @Test func aChangedKeyIsNeverTaken() {
        let a = machine("my-box.local", "100.64.0.10")
        pins.adopt([a])
        #expect(pins.save("key-a", for: a, at: a.addresses[0]))
        #expect(!pins.save("key-b", for: a, at: a.addresses[0]))
        #expect(pins.save("key-a", for: a, at: a.addresses[0]))
        #expect(!pins.save("", for: a, at: a.addresses[0]))
        #expect(pins.pin(of: a) == "key-a")
    }

    /// Whoever goes back to an older version, adds a machine there and returns, keeps that pin.
    @Test func aMachineAddedByAnOlderVersionIsTakenOver() {
        pins.adopt([machine("my-box.local")])
        let late = machine("late.example.com")
        d.set("key-l", forKey: "hostkey.late.example.com:22")
        pins.adopt([late])
        #expect(pins.pin(of: late) == "key-l")
    }

    @Test func editing() {
        let a = machine("my-box.local")
        pins.adopt([a])
        _ = pins.save("key-a", for: a, at: a.addresses[0])
        func edit(_ hosts: String...) -> MachineConfig {
            var m = a; m.host = hosts[0]; m.otherAddresses = hosts.dropFirst().map { MachineAddress(host: $0) }; return m
        }
        let both = edit("100.64.0.10", "my-box.local"), only = edit("100.64.0.10"), known = edit("known.example.com")
        pins.edited(both, from: a)
        #expect(pins.pin(of: both) == "key-a", "the new address has to show it too")
        pins.edited(only, from: both)
        #expect(pins.pin(of: only) == "key-a")
        d.set("key-k", forKey: "hostkey.known.example.com:22")
        pins.edited(known, from: only)
        #expect(pins.pin(of: known) == "key-k", "an address with an old entry is held to it")
        pins.edited(a, from: known)
        #expect(pins.pin(of: a) == "key-a", "back at the first address, whose old-style entry is still there")
    }

    /// An older version finds the pins this one makes, for the address that answered.
    @Test func olderVersionsFindNewPins() {
        let a = machine("my-box.local", "100.64.0.10"), old = "hostkey.\(a.addresses[1])"
        pins.adopt([a])
        #expect(pins.save("key-a", for: a, at: a.addresses[1]))
        #expect(d.string(forKey: old) == "key-a" && d.string(forKey: "hostkey.my-box.local:22") == nil)
        #expect(!pins.save("key-b", for: a, at: a.addresses[1]))
        #expect(d.string(forKey: old) == "key-a")
        pins.forget(a)
        #expect(d.string(forKey: old) == nil && pins.pin(of: a) == nil)
    }

    /// Forgotten while an attempt with the old pin was running: once that has connected, it is pinned again.
    @Test func forgettingDuringAnAttempt() {
        let a = machine("my-box.local")
        pins.adopt([a])
        _ = pins.save("key-a", for: a, at: a.addresses[0])
        pins.forget(a)
        #expect(pins.save("key-a", for: a, at: a.addresses[0]))
        #expect(pins.pin(of: a) == "key-a")
    }

    @Test func removing() {
        d.set("key-a", forKey: "hostkey.my-box.local:22")
        let a = machine("my-box.local")
        pins.adopt([a])
        pins.removed(a)
        #expect(pins.pin(of: a) == nil && d.string(forKey: "hostkey.my-box.local:22") == nil)
    }

    // MARK: What several failures mean

    private func fail(_ host: String, _ f: ConnectFailure, got: Bool = false) -> AddressFailure {
        AddressFailure(.init(host: host), f, wrongKey: f == .hostKeyChanged ? "key-x" : nil, keyAccepted: got)
    }
    private let home = "192.168.1.9", tail = "100.64.0.10"

    @Test func aWrongKeyStopsOnlyWhenNothingElseCanBeTheMachine() {
        // Another machine at the home address, somewhere else: the real one just isn't answering.
        for other in [ConnectFailure.noAnswer, .refused, .tooSlow, .unknownHost, .noRoute] {
            let all = [fail(home, .hostKeyChanged), fail(tail, other)]
            #expect(AddressFailure.telling(all).failure == other)
            #expect(AddressFailure.telling(all).failure.retryable)
            #expect(OtherKeys(all).home == [home] && OtherKeys(all).elsewhere == [] && !OtherKeys(all).machineSeen)
        }
        // No address matches, or one that is the same everywhere shows another key.
        for all in [[fail(home, .hostKeyChanged)], [fail(home, .hostKeyChanged), fail("my-box.local", .hostKeyChanged)],
                    [fail(home, .hostKeyChanged), fail(tail, .hostKeyChanged)], [fail(home, .noAnswer), fail(tail, .hostKeyChanged)]] {
            #expect(AddressFailure.telling(all).failure == .hostKeyChanged)
            #expect(OtherKeys(all) == OtherKeys())
        }
        #expect(AddressFailure.telling([fail(home, .hostKeyChanged), fail(tail, .hostKeyChanged)]).address.host == tail)
    }

    /// One address is the machine: its key hasn't changed, so nothing may offer to forget it.
    @Test func aMatchingAddressRulesOutAChangedKey() {
        for f in [ConnectFailure.loginRefused, .droppedAtLogin, .tooSlow, .other] {
            let all = [fail(tail, .hostKeyChanged), fail(home, f, got: true)]
            #expect(AddressFailure.telling(all).failure == f)
            #expect(AddressFailure.telling(all.reversed()).failure == f)
            #expect(OtherKeys(all).elsewhere == [tail] && OtherKeys(all).home == [] && OtherKeys(all).machineSeen)
        }
    }

    @Test func theMostTellingFailure() {
        #expect(AddressFailure.telling([fail(home, .noAnswer), fail(tail, .noAnswer)]).address.host == tail)
        #expect(AddressFailure.telling([fail(home, .refused), fail(tail, .noAnswer)]).address.host == tail, "maybe another machine's refusal")
        #expect(AddressFailure.telling([fail("a.example.com", .unknownHost), fail(tail, .refused)]).address.host == tail)
        #expect(AddressFailure.telling([fail(home, .loginRefused, got: true), fail(tail, .noAnswer)]).failure == .loginRefused)
        #expect(AddressFailure.telling([fail(tail, .noAnswer), fail("192.0.2.10", .noAnswer)]).address.host == tail)
    }

    @Test func wording() {
        let m = FailureMessage(failure: .noAnswer, name: "my-box", host: tail, port: 22, user: "dev", network: NetworkState(wifi: true),
                               otherKeys: OtherKeys([fail(home, .hostKeyChanged), fail(tail, .noAnswer)]))
        #expect(m.text == "Tailscale isn't connected on this phone. Open Tailscale and connect. Another machine answered at 192.168.1.9, or my-box was reinstalled.")
        // Its own key was seen elsewhere: no reinstall. And a public address isn't just "another machine".
        func refused(_ other: String) -> String {
            FailureMessage(failure: .loginRefused, name: "my-box", host: tail, port: 22, user: "dev",
                           otherKeys: OtherKeys([fail(other, .hostKeyChanged), fail(tail, .loginRefused, got: true)])).text
        }
        #expect(refused(home).hasSuffix(" Another machine answered at 192.168.1.9."))
        #expect(refused("box.example.com").hasSuffix(" The host key at box.example.com isn't my-box's: someone may be intercepting connections there."))
        #expect(!refused(home).contains("reinstalled") && !refused("box.example.com").contains("reinstalled"))
        let near = FailureMessage.changedKey(name: "my-box", host: home, was: "SHA256:a", now: "SHA256:b")
        #expect(near == "Another machine answered at 192.168.1.9: its host key isn't my-box's (expected SHA256:a, got SHA256:b). If my-box was reinstalled, tap Forget host key.")
        let far = FailureMessage.changedKey(name: "my-box", host: tail, was: "SHA256:a", now: "SHA256:b")
        #expect(far == "100.64.0.10's host key changed (was SHA256:a, now SHA256:b). If my-box was reinstalled, tap Forget host key; otherwise someone may be intercepting the connection.")
    }
}
