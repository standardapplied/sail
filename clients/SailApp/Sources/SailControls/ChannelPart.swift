import AppKit
import SailLook

/// A view of a channel its header switches between: its threads, its board, or its Environment.
public enum ChannelPart: CaseIterable, Equatable, Sendable {
    case threads, board, environment

    /// What VoiceOver calls the switch.
    public static let voice = "Channel views"

    public var said: String {
        switch self {
        case .threads: "Threads"
        case .board: "Board"
        case .environment: "Environment"
        }
    }
}
