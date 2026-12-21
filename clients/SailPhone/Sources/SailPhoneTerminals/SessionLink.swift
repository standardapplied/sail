import SailSurface
import SailTerminal

/// What the Terminals destination holds of one terminal session besides what the screen draws and types into: where its connection
/// stands, and the few things the destination does to it (start, show and park, reconnect, let go, end at the host). A real
/// `TerminalSession` is one; so is the demo's scripted shell, which is what keeps the demo out of production code.
public protocol SessionLink: TerminalLink {
    var phase: SessionPhase { get }
    func start()
    /// Whether the person sees the session now, as the host counts it: parked, it still receives output but asks for the person's
    /// attention anew.
    func setShown(_ shown: Bool)
    /// Skips a reconnect's wait, or leaves a park and tries at once.
    func reconnectNow()
    /// Lets go of the connection, the session living on at its host.
    func detach()
    /// Ends the session at its host.
    func endAtHost() async -> EndOutcome
}

extension TerminalSession: SessionLink {
    public var phase: SessionPhase {
        state.phase
    }

    public func endAtHost() async -> EndOutcome {
        await end()
    }
}
