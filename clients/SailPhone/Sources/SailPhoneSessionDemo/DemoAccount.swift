import Foundation
import SailAPI
import Synchronization

/// A passkey that asks nothing of the device: the demo's authenticator, which answers a ceremony with bytes the demo's server takes.
/// What the next ceremony does is chosen with ``answer(_:)``.
public final class DemoPasskeys: PasskeyAuthenticator {
    public enum Answer: Sendable {
        case credential, cancel
    }

    private let next = Mutex(Answer.credential)
    private let ceremonies = Mutex(0)

    public init() {}

    public func answer(_ answer: Answer) {
        next.withLock { $0 = answer }
    }

    /// How many ceremonies were asked.
    public var asked: Int {
        ceremonies.withLock { $0 }
    }

    public func register(_: PasskeyRegistrationRequest) async throws(PasskeyFailure) -> PasskeyRegistration {
        ceremonies.withLock { $0 += 1 }
        guard next.withLock({ $0 }) == .credential else { throw .cancelled }
        return PasskeyRegistration(credentialId: Self.bytes, clientDataJSON: Self.bytes, attestationObject: Self.bytes)
    }

    public func assert(_: PasskeyAssertionRequest) async throws(PasskeyFailure) -> PasskeyAssertion {
        ceremonies.withLock { $0 += 1 }
        guard next.withLock({ $0 }) == .credential else { throw .cancelled }
        return PasskeyAssertion(credentialId: Self.bytes, clientDataJSON: Self.bytes, authenticatorData: Self.bytes, signature: Self.bytes, userHandle: nil)
    }

    private static let bytes = Data("demo".utf8)
}

/// A vault that holds sessions in memory only: the demo's, and a test's. One given `refusing` will not forget a session, refusing as
/// a Keychain does, for a frame of a sign-out refused.
public final class MemoryVault: TokenVault {
    private let held = Mutex<[ControlPlane: PasskeySession]>([:])
    private let refusing: VaultFailure?

    public init(refusing: VaultFailure? = nil) {
        self.refusing = refusing
    }

    public func holding(_ session: PasskeySession, at plane: ControlPlane) -> Self {
        held.withLock { $0[plane] = session }
        return self
    }

    public func session(for controlPlane: ControlPlane) throws(VaultFailure) -> PasskeySession? {
        held.withLock { $0[controlPlane] }
    }

    public func keep(_ session: PasskeySession, for controlPlane: ControlPlane) throws(VaultFailure) {
        held.withLock { $0[controlPlane] = session }
    }

    public func forget(_ controlPlane: ControlPlane) throws(VaultFailure) {
        if let refusing { throw refusing }
        held.withLock { $0[controlPlane] = nil }
    }
}
