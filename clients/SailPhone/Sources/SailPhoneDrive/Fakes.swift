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

/// The control planes a drive reaches: the kit's recorded one at `good`, its chats answered by the
/// kit's chat server, and one at any other address that never answers.
enum Planes {
    static let good = "http://100.84.93.13:7443", down = "http://100.84.93.14:7443"
    static let recorded = ["health", "passkey-login-start", "passkey-login-finish", "passkey-register-start", "whoami", "projects", "workspaces-three", "workspace-sessions-chats"]
    /// The chats dock's recorded listing names, each as the server recorded it: one whose turn
    /// failed, one waiting on the person, one with a turn open.
    static let failed = "00000000-0000-7000-8000-000000000017", needsYou = "00000000-0000-7000-8000-000000000019", working = "00000000-0000-7000-8000-000000000020"
    /// The chat whose turn is the person's: the drive writes two thousand messages into it.
    static let long = "00000000-0000-7000-8000-000000000018"

    static func chats() throws -> ChatDesk {
        try ChatDesk("chat-items-listed-error", "chat-items-listed-your-turn", "chat-items-listed-needs-you", "chat-items-listed-working", person: "uday")
    }

    static func connect(chats: ChatDesk) throws -> @Sendable (ControlPlane) -> any Transport {
        let answering = Answering(recorded: RecordedServer(try recorded.map { try Exchange($0) }), chats: chats), silent = RecordedServer([])
        let good = try ControlPlane(address: good)
        return { $0 == good ? answering : silent }
    }
}

/// The recorded control plane, a chat's own calls and reads going to the chat server.
struct Answering: Transport {
    let recorded: RecordedServer
    let chats: ChatDesk

    private func answers(_ request: HTTPRequest) -> any Transport {
        request.path.hasPrefix("/v1/sessions/") ? chats : recorded
    }

    func send(_ request: HTTPRequest) async throws(SailError) -> HTTPResponse {
        try await answers(request).send(request)
    }

    func open(_ request: HTTPRequest) async throws(SailError) -> HTTPStream {
        try await answers(request).open(request)
    }
}
