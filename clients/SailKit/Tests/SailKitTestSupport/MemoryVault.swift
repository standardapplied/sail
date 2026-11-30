import SailAPI
import Synchronization

/// A vault holding sessions by control plane, only those it was given.
public final class MemoryVault: TokenVault {
    private let held = Mutex<[ControlPlane: PasskeySession]>([:])
    private let failure: VaultFailure?

    public init(failing failure: VaultFailure? = nil) {
        self.failure = failure
    }

    public func holding(_ session: PasskeySession, at plane: ControlPlane) -> Self {
        held.withLock { $0[plane] = session }
        return self
    }

    public var sessions: [ControlPlane: PasskeySession] {
        held.withLock { $0 }
    }

    public func session(for controlPlane: ControlPlane) throws(VaultFailure) -> PasskeySession? {
        if let failure { throw failure }
        return held.withLock { $0[controlPlane] }
    }

    public func keep(_ session: PasskeySession, for controlPlane: ControlPlane) throws(VaultFailure) {
        if let failure { throw failure }
        held.withLock { $0[controlPlane] = session }
    }

    public func forget(_ controlPlane: ControlPlane) throws(VaultFailure) {
        if let failure { throw failure }
        held.withLock { $0[controlPlane] = nil }
    }
}
