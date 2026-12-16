import SailDesign

/// What the side panels say, each once.
package enum PanelWords {
    package static let chooseAChannel = "Choose a channel first.", notReached = "Sail is not reaching your control plane."
    package static let loading = "Loading…", noThreads = "No threads yet", cannotList = "Sail can’t list the threads"
    package static let readFailed = "Threads could not be read. Try again.", showMore = "Show more", new = "new"
    package static let expand = "Expand", collapse = "Collapse", expanded = "Expanded", collapsed = "Collapsed"
    package static let showThreads = "Show threads", hideThreads = "Hide threads"
    package static let newThreadIn = "New thread in this channel", channelActions = "Channel actions", threadActions = "Thread actions"

    /// Show more, where how many more is known: "Show 3 more".
    package static func showMore(_ count: Int) -> String {
        "Show \(count) more"
    }
}
