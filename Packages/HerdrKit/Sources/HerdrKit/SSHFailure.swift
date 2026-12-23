import Foundation

extension HerdrError {
    /// An SSH failure in words a person can act on, from the error's text.
    public static func ssh(_ text: String, host: String, port: Int) -> HerdrError {
        func unreachable(_ message: String, _ hint: String) -> HerdrError {
            HerdrError(code: -1, kind: "unreachable", message: message, hint: hint)
        }
        // Every failed name lookup looks like this, also with no network at all.
        if text.contains("UnknownHost") {
            return unreachable("Couldn't look up \(host)", "check your network, the spelling, and Tailscale if it's a Tailscale name")
        }
        if text.contains("connectTimeout") || text.contains("timeout") || text.contains("Timeout") {
            return unreachable("Couldn't reach \(host)", "is Tailscale connected?")
        }
        if text.contains("connectionRefused") || text.contains("Connection refused") {
            return unreachable("\(host) refused the SSH connection", "is sshd running on port \(port)?")
        }
        if text.contains("NIOConnectionError") || text.contains("unreachable") || text.contains("resolve") {
            return unreachable("Couldn't reach \(host)", "check the address and your network")
        }
        return HerdrError(code: -1, kind: "ssh", message: "SSH to \(host) failed", hint: text)
    }
}
