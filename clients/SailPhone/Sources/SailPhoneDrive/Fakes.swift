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

    /// Holds the calls a drive acts in the middle of.
    static let gate = Gate()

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
        let path = request.path.split(separator: "?").first ?? ""
        return path.hasPrefix("/v1/sessions/") || path.hasSuffix("/agents") || path.hasSuffix("/chats") ? chats : recorded
    }

    func send(_ request: HTTPRequest) async throws(SailError) -> HTTPResponse {
        await Planes.gate.pass(request.path.split(separator: "?").first ?? "")
        return try await answers(request).send(request)
    }

    func open(_ request: HTTPRequest) async throws(SailError) -> HTTPStream {
        try await answers(request).open(request)
    }
}

/// Holds every call whose path ends as it was told, until it lets them go: how a drive acts while
/// a request is out, in an order it chooses and by no clock.
final class Gate: Sendable {
    private struct State {
        var suffix: String?
        var held: [CheckedContinuation<Void, Never>] = []
    }

    private let state = Mutex(State())

    /// How many calls it holds now.
    var held: Int {
        state.withLock { $0.held.count }
    }

    func hold(_ suffix: String) {
        state.withLock { $0.suffix = suffix }
    }

    func release() {
        let held = state.withLock { state in
            defer { state = State() }
            return state.held
        }
        held.forEach { $0.resume() }
    }

    func pass(_ path: Substring) async {
        await withCheckedContinuation { (call: CheckedContinuation<Void, Never>) in
            let through = state.withLock { state in
                guard let suffix = state.suffix, path.hasSuffix(suffix) else { return true }
                state.held.append(call)
                return false
            }
            if through { call.resume() }
        }
    }
}
