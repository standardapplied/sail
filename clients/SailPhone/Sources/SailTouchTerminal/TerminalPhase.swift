import SailTerminal

/// Where a terminal's connection stands, in what a person reads over its screen.
public enum TerminalPhase: Equatable, Sendable {
    /// Opening: nothing to show yet, or the first connection under way.
    case connecting
    /// Attached: the screen is live.
    case live
    /// The connection dropped and is being made again.
    case reconnecting
    /// The session is over for this client: why, in a sentence.
    case ended(String)
    /// It could not be reached: why, in a sentence, with a way to try again if the owner gives one.
    case failed(String)

    /// What a session's phase says.
    public init(_ phase: SessionPhase) {
        switch phase {
        case .connecting: self = .connecting
        case .attached: self = .live
        case .reconnecting: self = .reconnecting
        case let .parked(reason): self = .failed(Self.sentence(reason))
        case .detached: self = .ended("This terminal was closed on this phone.")
        case let .ended(end): self = .ended(end.said.first ?? "The session ended.")
        }
    }

    /// Whether the screen takes keys: not once the session is over or could not be reached.
    public var takesKeys: Bool {
        switch self {
        case .connecting, .live, .reconnecting: true
        case .ended, .failed: false
        }
    }

    /// The line over the screen; none while it is live.
    public var line: String? {
        switch self {
        case .live: nil
        case .connecting: "Connecting…"
        case .reconnecting: "Connection lost. Reconnecting…"
        case let .ended(reason), let .failed(reason): reason
        }
    }

    /// Whether the line is in the danger tone: something is wrong, not under way.
    public var isWrong: Bool {
        switch self {
        case .ended, .failed: true
        case .connecting, .live, .reconnecting: false
        }
    }

    /// Whether asking again can mend it.
    public var canRetry: Bool {
        switch self {
        case .failed, .ended: true
        case .connecting, .live, .reconnecting: false
        }
    }

    private static func sentence(_ reason: String) -> String {
        guard let first = reason.first else { return "The terminal could not be reached." }
        let said = first.uppercased() + reason.dropFirst()
        return said.hasSuffix(".") ? said : said + "."
    }
}
