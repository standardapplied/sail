import SailAPI

/// What a terminal on a runner says of where its connection stands, in one line: the Mac's pane and
/// the phone's screen say the same words. Nothing is said while it is attached, detached on
/// purpose, or closed by the app.
public struct RunnerLine: Equatable, Sendable {
    public static let reconnectNow = "Reconnect now"
    /// What a pane offers where its session ended: the same session asked for again, or a new one in its workspace.
    public static let openAgain = "Open again", openANewOne = "Open a new one"
    public static let restarted = "The runner restarted, which ends every session it held."

    public let said: String
    /// Whether it tells of something wrong, not of something under way.
    public let warns: Bool
    /// Whether asking now can help (``TerminalSession/reconnectNow()``): offered as ``reconnectNow``.
    public let reconnects: Bool

    public init(said: String, warns: Bool, reconnects: Bool) {
        self.said = said
        self.warns = warns
        self.reconnects = reconnects
    }

    public static func connecting(to label: String) -> String {
        "Connecting to \(label) on the runner"
    }

    public static func reconnecting(to label: String?) -> String {
        reconnectingWords(to: label) + "…"
    }

    /// ``reconnecting(to:)`` with no ellipsis, for a card that draws its wait after the words (the Mac's types its dots).
    public static func reconnectingWords(to label: String?) -> String {
        "Reconnecting to \(label ?? "the runner")"
    }

    /// The line for a session in `phase` of the workspace a person reads as `label`.
    public static func of(_ phase: SessionPhase, in label: String) -> RunnerLine? {
        switch phase {
        case .connecting: RunnerLine(said: connecting(to: label), warns: false, reconnects: false)
        case .reconnecting: RunnerLine(said: reconnecting(to: label), warns: false, reconnects: true)
        case let .parked(reason): RunnerLine(said: Said.sentence(reason), warns: true, reconnects: true)
        case .attached, .detached, .ended(.closed): nil
        case .ended(.hostRestarted): RunnerLine(said: restarted, warns: true, reconnects: false)
        case let .ended(.ended(reason)): RunnerLine(said: Said.sentence(reason), warns: true, reconnects: false)
        case let .ended(end): RunnerLine(said: end.said.joined(separator: " "), warns: true, reconnects: false)
        }
    }
}
