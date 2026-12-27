/// What the one who composes the app asks the channels' screens to open with. The app itself asks nothing.
public struct ChannelsLaunch: Equatable, Sendable {
    /// Home starts at the end of its list.
    public var homeScrolled: Bool
    /// Home starts with every section folded, kept for that showing alone.
    public var homeFolded = false
    /// A channel's page or a thread opens with People and agents up.
    public var members: Bool
    /// People and agents opens at its large height.
    public var membersLarge: Bool
    /// People and agents opens on the first page its foot offers: Add people from a channel, Add agents from a thread.
    public var membersAdding: Bool
    /// A thread opens with this text in its composer, focused.
    public var draft: String?
    /// A channel's page opens with its Earlier threads shown.
    public var earlierOpen: Bool
    /// A thread opens with "In this thread" up, at its medium height or at its large one.
    public var activity: Activity?
    /// A new thread opens with a chip's sheet up: `channel` or `agent`.
    public var newThreadChoosing: String?
    /// A new thread sends these words as soon as its channel's members are read.
    public var newThreadSends: String?
    /// A thread opens with the rename of its title up: as it holds it, or with these words in its field, saved at once.
    public var rename: Rename?
    /// An artifact's page opens with the confirmation to share it up, where its file is one the app refuses to open.
    public var artifactShare = false
    /// Search opens with these words typed and asked; then, once they are found, these next words typed.
    public var search: String?
    public var searchNext: String?
    /// Search opens on this scope (`threads`, `messages`, `people`, `artifacts`, `knowledge`): on the tab, narrowed to that kind with
    /// the field focused, as its tile leaves it.
    public var searchScope: String?
    /// Searches the person made before, newest first, kept as Search opens.
    public var searchRecents: [String] = []
    /// A channel's page opens its search, narrowed to it, as it shows.
    public var searchOpens = false
    /// The Search tab opens with its field focused and the keyboard up.
    public var searchFocused = false
    /// Home opens with New channel up, as this says.
    public var newChannel: NewChannelLaunch?
    /// A channel's page opens on its board.
    public var board = false
    /// A channel's page opens with its menu card up.
    public var channelMenu = false
    /// A thread opens with its task's sheet up, once its task is held.
    public var taskSheet = false
    /// ... and its first button pressed as it shows.
    public var taskPress = false
    /// A thread opens with its menu card up.
    public var threadMenu = false
    /// A thread presses Mark done once it is held, as its menu card would.
    public var marksDone = false
    /// A thread opens its first agent's steps once they are drawn.
    public var stepsOpen = false

    public enum Activity: Equatable, Sendable {
        case medium, large
    }

    public enum Rename: Equatable, Sendable {
        /// Up, the field holding the thread's title.
        case open
        /// Up, the field holding these words, saved as it shows.
        case save(String)
    }

    public init(
        homeScrolled: Bool = false, members: Bool = false, membersLarge: Bool = false, membersAdding: Bool = false, draft: String? = nil, earlierOpen: Bool = false, activity: Activity? = nil
    ) {
        self.homeScrolled = homeScrolled
        self.members = members
        self.membersLarge = membersLarge
        self.membersAdding = membersAdding
        self.draft = draft
        self.earlierOpen = earlierOpen
        self.activity = activity
    }
}
