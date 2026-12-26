import SailPanels

/// What the one who composes the app asks the Inbox to open with. The app itself asks nothing.
public struct InboxLaunch: Equatable, Sendable {
    /// The list chosen.
    public var tab: InboxTab
    /// The first row's thread is opened once the rows arrive.
    public var opensFirst: Bool
    /// The first row that settles what it asks has its primary action pressed once the rows arrive.
    public var pressesFirst: Bool
    /// The first row asking leave to post has its words opened to edit first once the rows arrive.
    public var editsFirst: Bool
    /// The first row that answers an agent's ask itself has its first answer pressed once the rows arrive.
    public var answersFirst: Bool

    public init(tab: InboxTab = .open, opensFirst: Bool = false, pressesFirst: Bool = false, editsFirst: Bool = false, answersFirst: Bool = false) {
        self.tab = tab
        self.opensFirst = opensFirst
        self.pressesFirst = pressesFirst
        self.editsFirst = editsFirst
        self.answersFirst = answersFirst
    }
}
