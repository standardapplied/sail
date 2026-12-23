/// What the one who composes the app asks the channels' screens to open with. The app itself asks nothing.
public struct ChannelsLaunch: Equatable, Sendable {
    /// Home starts at the end of its list.
    public var homeScrolled: Bool
    /// A thread opens with its people's sheet up.
    public var members: Bool
    /// A thread opens with this text in its composer, focused.
    public var draft: String?
    /// A channel's page opens with its Earlier threads shown.
    public var earlierOpen: Bool

    public init(homeScrolled: Bool = false, members: Bool = false, draft: String? = nil, earlierOpen: Bool = false) {
        self.homeScrolled = homeScrolled
        self.members = members
        self.draft = draft
        self.earlierOpen = earlierOpen
    }
}
