import Foundation
import Crypto
import NIOCore
import NIOSSH

/// Host keys as SSH shows them. `HostPins` keeps the ones we trust.
enum HostKeys {

    /// `SHA256:<base64>` like ssh-keygen -l.
    static func fingerprint(_ openSSHLine: String) -> String {
        let parts = openSSHLine.split(separator: " ")
        guard parts.count >= 2, let blob = Data(base64Encoded: String(parts[1])) else { return openSSHLine }
        let b64 = Data(SHA256.hash(data: blob)).base64EncodedString()
        return "SHA256:" + b64.replacingOccurrences(of: "=", with: "")
    }

    /// Asks `check` about the key the box proved to own, before anything of the login is sent.
    /// What it throws ends the attempt.
    final class Validator: NIOSSHClientServerAuthenticationDelegate, Sendable {
        private let check: @Sendable (String) throws -> Void
        init(_ check: @escaping @Sendable (String) throws -> Void) { self.check = check }

        func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
            validationCompletePromise.completeWith(Result { try check(String(openSSHPublicKey: hostKey)) })
        }
    }
}
