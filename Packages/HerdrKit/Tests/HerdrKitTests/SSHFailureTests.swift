import Testing
@testable import HerdrKit

@Suite struct SSHFailureTests {
    private func say(_ text: String) -> String { HerdrError.ssh(text, host: "box.example.com", port: 2222).errorDescription ?? "" }

    @Test func sshFailuresSayWhatToCheck() {
        // NIO reports every failed lookup this way, a missing network included.
        #expect(say("DNS error: SocketAddressError.UnknownHost: nodename nor servname provided, or not known (error 8) for host box.example.com, port 2222")
                == "Couldn't look up box.example.com (check your network, the spelling, and Tailscale if it's a Tailscale name)")
        #expect(say("Connection errors: [Connection refused (errno: 61)]") == "box.example.com refused the SSH connection (is sshd running on port 2222?)")
        #expect(say("connectTimeout(NIOCore.TimeAmount(nanoseconds: 12000000000))") == "Couldn't reach box.example.com (is Tailscale connected?)")
        #expect(say("Network is unreachable (errno: 51)") == "Couldn't reach box.example.com (check the address and your network)")
        #expect(say("boom") == "SSH to box.example.com failed (boom)")
    }
}
