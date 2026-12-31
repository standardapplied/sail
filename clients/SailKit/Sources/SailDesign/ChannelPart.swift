/// A view of a channel: its threads, its board, or its setup, which its header switches between (``tabs``); or its Environment, which
/// its setup opens and which stands under the setup's tab.
public enum ChannelPart: CaseIterable, Equatable, Sendable {
    case threads, board, setup, environment

    /// What VoiceOver calls the switch.
    public static let voice = "Channel views"
    /// The views the header switches between, in its order.
    public static let tabs: [ChannelPart] = [.threads, .board, .setup]

    /// The header's tab it stands under.
    public var tab: ChannelPart {
        self == .environment ? .setup : self
    }

    public var said: String {
        switch self {
        case .threads: "Threads"
        case .board: "Board"
        case .setup: "Channel setup"
        case .environment: "Environment"
        }
    }
}
