import Foundation
import SailAPI
import SailKitTestSupport
import Synchronization

/// A passkey that answers as told, with no sheet: the simulator has no passkey of its own.
final class ScriptedPasskey: PasskeyAuthenticator {
    private let failure = Mutex<PasskeyFailure?>(nil)

    /// What the next ceremonies end in: nil, a passkey made or signed.
    func fail(_ failure: PasskeyFailure?) {
        self.failure.withLock { $0 = failure }
    }

    func register(_: PasskeyRegistrationRequest) throws(PasskeyFailure) -> PasskeyRegistration {
        if let failure = failure.withLock({ $0 }) { throw failure }
        return PasskeyRegistration(credentialId: Data([1, 2, 3]), clientDataJSON: Data("{\"type\":\"webauthn.create\"}".utf8), attestationObject: Data([0xA3, 0x63]))
    }

    func assert(_: PasskeyAssertionRequest) throws(PasskeyFailure) -> PasskeyAssertion {
        if let failure = failure.withLock({ $0 }) { throw failure }
        return PasskeyAssertion(
            credentialId: Data([1, 2, 3]), clientDataJSON: Data("{\"type\":\"webauthn.get\"}".utf8), authenticatorData: Data([5, 6]), signature: Data([7, 8]),
            userHandle: Data("uday".utf8)
        )
    }
}

/// The control planes a drive reaches: the kit's recorded one at `good`, and one at any other
/// address that never answers.
enum Planes {
    static let good = "http://100.84.93.13:7443", down = "http://100.84.93.14:7443"
    static let recorded = ["health", "passkey-login-start", "passkey-login-finish", "passkey-register-start", "whoami", "projects", "workspaces-three", "workspace-sessions-chats"]

    static func connect() throws -> @Sendable (ControlPlane) -> any Transport {
        let answering = RecordedServer(try recorded.map { try Exchange($0) }), silent = RecordedServer([])
        let good = try ControlPlane(address: good)
        return { $0 == good ? answering : silent }
    }
}
