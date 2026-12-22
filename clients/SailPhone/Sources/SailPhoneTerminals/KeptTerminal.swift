import SailSurface

/// A terminal session this app holds attached: the one link the screen draws and types into, whichever view shows it, kept so that
/// coming back to it is at once, with its screen and history as they were.
@MainActor
public final class KeptTerminal {
    public let id: String
    public let thread: String
    public let session: String
    public let link: any SessionLink
    /// Whether the session's screen shows yet (``FirstShowGate``): kept with the session, so a screen that comes back to a session
    /// already shown covers nothing, whichever views drew it meanwhile.
    public let firstShow: FirstShowGate

    init(id: String, thread: String, session: String, link: any SessionLink) {
        self.id = id
        self.thread = thread
        self.session = session
        self.link = link
        firstShow = FirstShowGate(outputs: { [weak link] in link?.outputs ?? 0 })
    }
}

/// Where a session the person asked for stands before its link is held: being reached, or why it could not be.
public enum TerminalOpening: Equatable, Sendable {
    case connecting
    case failed(String)
    /// Its link is held: the session's own connection says the rest.
    case held
}

/// What closing a terminal came to.
public enum CloseResult: Equatable, Sendable {
    case closed
    /// The host did not confirm the session ended: why, and that it may still run, in the Mac's words.
    case unconfirmed(String)
}
