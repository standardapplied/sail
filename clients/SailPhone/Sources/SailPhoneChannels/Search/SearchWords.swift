import SailPanels

/// What Search says, each once.
enum SearchWords {
    static let title = "Search"
    static let hintTitle = "Search your company"
    static let hint = "Threads, messages, people and knowledge in your channels."
    static let recent = "Recent"
    static let clear = "Clear"
    static let clearSaid = "Clear recent searches"
    static let close = "Close search"
    static let clearField = "Clear the search"
    static let searching = "Searching"
    static let waiting = "Waiting for the server"
    static let cannotSearch = "Sail can’t search"
    static let refused = "Can’t search for that"
    static let everywhere = "Search all channels"
    /// The way out of a search narrowed to one kind that found nothing: the filter let go, everything searched.
    static let allKinds = "Clear filter"
    static let tooLong = "Searches are at most 200 characters."
    static let moreFailed = "The next results did not load."
    static let copyHandle = "Copy handle"
    static let you = "You", youMark = "(you)"
    static let searchAgain = "Searches for it again"
    static let scopes = "Search in"
    static let filters = "Search for"
    static let filterRemoved = "Filter removed"

    /// A tile's hint to VoiceOver: what choosing it does.
    static func narrows(_ scope: SearchModel.Scope) -> String {
        "Narrows the search to " + name(scope).lowercased()
    }

    static let loadingArtifacts = "Loading artifacts"

    /// The head over a filter's newest before words.
    static func latest(_ scope: SearchModel.Scope) -> String {
        scope == .people ? name(scope) : "Recent " + name(scope).lowercased()
    }

    /// The field's placeholder: what it searches, the kind it is narrowed to where it is; at the accessibility sizes, where the
    /// kind's chip beside it leaves no room for more, just "Search".
    static func prompt(_ scope: SearchModel.Scope, accessibilitySize: Bool = false) -> String {
        scope == .all || accessibilitySize ? "Search" : "Search " + name(scope).lowercased()
    }

    /// The chip in the field of a search narrowed to `scope`, to VoiceOver: what it is and what a tap does.
    static func removeFilter(_ scope: SearchModel.Scope) -> String {
        "Searching \(name(scope).lowercased()) only. Remove filter"
    }

    /// A scope's chip, and its section's head.
    static func name(_ scope: SearchModel.Scope) -> String {
        switch scope {
        case .all: "All"
        case .threads: "Threads"
        case .messages: "Messages"
        case .people: "People"
        case .artifacts: "Artifacts"
        case .knowledge: "Knowledge"
        }
    }

    /// The foot of a section of All that holds more than it shows: the scope's own page.
    static func showAll(_ scope: SearchModel.Scope) -> String {
        "Show all " + name(scope).lowercased()
    }

    /// The channel the search is narrowed to, as its chip in the field says it.
    static func inChannel(_ name: String) -> String {
        "# " + name
    }

    static func removeChannel(_ name: String) -> String {
        "Search in \(name) only. Remove"
    }

    /// Nothing found for `query`.
    static func none(_ query: String) -> String {
        "No results for “\(query)”"
    }

    /// Under it, where the search was narrowed: what it looked through.
    static func narrowed(scope: SearchModel.Scope, channel: String?) -> String? {
        let kind = scope == .all ? nil : name(scope).lowercased()
        switch (kind, channel) {
        case let (kind?, channel?): return "Searched \(kind) in # \(channel) only."
        case let (kind?, nil): return "Searched \(kind) only."
        case let (nil, channel?): return "Searched # \(channel) only."
        case (nil, nil): return nil
        }
    }
}
