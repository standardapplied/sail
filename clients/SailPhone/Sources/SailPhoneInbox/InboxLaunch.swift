import SailPanels

/// What the one who composes the app asks the Inbox to open with. The app itself asks nothing.
public struct InboxLaunch: Equatable, Sendable {
    /// The list chosen.
    public var tab: InboxTab
    /// The first row's thread is opened once the rows arrive.
    public var opensFirst: Bool

    public init(tab: InboxTab = .open, opensFirst: Bool = false) {
        self.tab = tab
        self.opensFirst = opensFirst
    }
}
