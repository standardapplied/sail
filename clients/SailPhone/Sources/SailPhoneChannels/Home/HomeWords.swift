/// What Home says, in one place.
enum HomeWords {
    static let needsYou = "Needs you"
    static let working = "Working"
    static let unread = "Unread"
    static let recent = "Recent"
    static let channels = "Channels"
    static let agents = "Agents"
    static let artifacts = "Artifacts"
    static let noChannels = "No channels yet"
    static let noChannelsBody = "When someone adds you to a channel, its threads show here."
    static let noAgents = "No agents yet."
    static let noArtifacts = "Nothing published yet."
    static let loading = "Loading Home"
    static let cannotLoad = "Sail can’t load Home"
    /// A tile's count while it is not known yet.
    static let counting = " "

    static func title(of tile: HomeFacts.Tile) -> String {
        switch tile {
        case .needsYou: needsYou
        case .working: working
        case .unread: unread
        case .recent: recent
        }
    }

    static func title(of section: HomeFacts.Section) -> String {
        switch section {
        case .channels: channels
        case .agents: agents
        case .artifacts: artifacts
        }
    }

    static func waiting(_ count: Int) -> String {
        count == 0 ? "All clear" : HomeFacts.counted(count) + " waiting"
    }

    static func agents(_ count: Int) -> String {
        count == 0 ? "None at work" : count == 1 ? "1 agent" : HomeFacts.counted(count) + " agents"
    }

    /// The Unread tile from the server's count of unread threads.
    static func unread(_ threads: Int) -> String {
        threads == 0 ? "All read" : threads == 1 ? "1 thread" : HomeFacts.counted(threads) + " threads"
    }

    /// The Unread tile from the channels holding something unread, for a server that counts no unread threads.
    static func unreadIn(_ channels: Int) -> String {
        channels == 0 ? "All read" : channels == 1 ? "In 1 channel" : "In " + HomeFacts.counted(channels) + " channels"
    }

    static func threads(_ count: Int) -> String {
        count == 0 ? "None yet" : count == 1 ? "1 thread" : HomeFacts.counted(count) + " threads"
    }

    /// The foot of the channels' section while it holds more than it shows.
    static func showAll(_ count: Int) -> String {
        "Show all " + HomeFacts.counted(count)
    }

    /// A section's plus, to VoiceOver and as its tip: a new one of what it lists.
    static func add(_ section: HomeFacts.Section) -> String {
        switch section {
        case .channels: "New channel"
        case .agents: "New agent"
        case .artifacts: "New artifact"
        }
    }

    /// A section's fold, to VoiceOver.
    static func fold(_ section: HomeFacts.Section, folded: Bool) -> String {
        (folded ? "Show " : "Hide ") + title(of: section)
    }
}
