/// What Home says, in one place.
enum HomeWords {
    static let needsYou = "Needs you"
    static let working = "Working"
    static let recent = "Recent"
    static let channels = "Channels"
    static let search = "Search"
    static let nothingNeedsYou = "Nothing needs you."
    static let noChannels = "No channels yet"
    static let noChannelsBody = "When someone adds you to a channel, its threads show here."
    static let loading = "Loading Home"
    /// Before why the server paused a company agent.
    static let paused = "Paused: "
    static let cannotLoad = "Sail can’t load Home"

    /// The foot of a section that holds more than it shows.
    static func showAll(_ count: String?) -> String {
        count.map { "Show all \($0)" } ?? "Show all"
    }
}
