import SailDesign

/// What the side panels say, each once.
public enum PanelWords {
    public static let chooseAChannel = "Choose a channel first.", notReached = "Sail is not reaching your server."
    /// What VoiceOver hears of a list being read, never drawn: a skeleton stands in its place.
    public static let loading = "Loading…", waitingForServer = "Waiting for the server"
    public static let noThreads = "No threads yet", cannotList = "Sail can’t list the threads"
    public static let readFailed = "Threads could not be read. Try again.", showMore = "Show more", new = "new"
    public static let expand = "Expand", collapse = "Collapse", expanded = "Expanded", collapsed = "Collapsed"
    public static let showThreads = "Show threads", hideThreads = "Hide threads"
    public static let newThreadIn = "New thread in this channel", channelActions = "Channel actions", threadActions = "Thread actions"
    /// A channel's ⋯ menu (the gallery's S3.5) and a thread row's done.
    public static let rename = "Rename", markAllRead = "Mark all read", notifications = "Notifications", channelSettings = "Channel settings"
    public static let allMessages = "All messages", needsYouOnly = "Needs you only", nothing = "Nothing"
    public static let pin = "Pin to top", unpin = "Unpin", archive = "Archive channel", leave = "Leave channel"
    public static let markDone = "Mark done", reopen = "Reopen", writing = "Sail is saving the last change."

    /// Show more, where how many more is known: "Show 3 more".
    public static func showMore(_ count: Int) -> String {
        "Show \(count) more"
    }
}
