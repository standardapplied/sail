import SailDesign

/// Where the person is in the app: the one thing the side column chooses and the detail shows.
public enum PhoneDestination: Hashable, Sendable {
    case inbox
    case terminals
    case channel(String)
    case account
    /// A thread, by its id: where a thread chosen in the drawer, or opened from the Inbox, is shown.
    case thread(String)
    /// A new thread written, in the channel named by its id, or in one the person picks first.
    case newThread(channel: String?)

    /// The destinations the side column lists above the channels, in order.
    public static let listed: [PhoneDestination] = [.inbox, .terminals]

    /// Whether its page is a list with what it opens beside it: such a page wants the width the side column would take.
    public var holdsItsOwnList: Bool {
        switch self {
        case .inbox, .terminals: true
        default: false
        }
    }

    /// The words that name it where the app has no channel to name it by: the detail's title.
    public var title: String {
        switch self {
        case .inbox: "Inbox"
        case .terminals: "Terminals"
        case .channel: "Channel"
        case .account: "Account"
        case .thread: "Thread"
        case .newThread: "New thread"
        }
    }

    /// The SF Symbol that draws it, one of the design's own (``Symbol``).
    public var symbol: Symbol {
        switch self {
        case .inbox: .inbox
        case .terminals: .terminals
        case .channel: .hash
        case .account: .person
        case .thread: .hash
        case .newThread: .compose
        }
    }
}
