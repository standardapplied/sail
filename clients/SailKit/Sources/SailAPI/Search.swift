import Foundation

/// What `GET /v1/search` finds for the caller (WIRE.md section 4x, K5g): messages, threads and people, each only where the caller may
/// see it (an active member of a channel not archived, a restricted thread only to its participants), ranked by the server. Its
/// snippets are plain text cut by the server to about 160 characters around the first match, with `…` where cut; they carry no
/// markers, so a client marks the matches itself. `next` is the cursor of the next page, given only for a scope that pages
/// (``SearchScope/pages``) and only while more are left.
public struct SearchResults: Codable, Equatable, Sendable {
    /// The query as the server read it, trimmed.
    public let query: String
    public let messages: [SearchMessage]
    public let threads: [SearchThread]
    public let people: [SearchPerson]
    public let next: String?

    public init(query: String, messages: [SearchMessage] = [], threads: [SearchThread] = [], people: [SearchPerson] = [], next: String? = nil) {
        self.query = query
        self.messages = messages
        self.threads = threads
        self.people = people
        self.next = next
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        query = try values.decode(String.self, forKey: .query)
        messages = try values.decodeIfPresent([SearchMessage].self, forKey: .messages) ?? []
        threads = try values.decodeIfPresent([SearchThread].self, forKey: .threads) ?? []
        people = try values.decodeIfPresent([SearchPerson].self, forKey: .people) ?? []
        next = try values.decodeIfPresent(String.self, forKey: .next)
    }

    private enum CodingKeys: String, CodingKey {
        case query, messages, threads, people, next
    }
}

/// A message that matched: where it is (its thread, by title, and its channel, by name), who wrote it (an id the client names), its
/// whole text and the server's snippet of it, and when.
public struct SearchMessage: Codable, Equatable, Sendable, Identifiable {
    /// `<thread_id>.<seq>`.
    public let id: String
    public let threadID: String
    public let channelID: String
    public let channelName: String
    /// The thread's title; nil or empty for an untitled thread.
    public let threadTitle: String?
    public let seq: Int
    public let author: String
    public let text: String
    public let snippet: String
    public let at: Date

    public init(
        id: String, threadID: String, channelID: String, channelName: String, threadTitle: String?, seq: Int, author: String, text: String, snippet: String, at: Date
    ) {
        self.id = id
        self.threadID = threadID
        self.channelID = channelID
        self.channelName = channelName
        self.threadTitle = threadTitle
        self.seq = seq
        self.author = author
        self.text = text
        self.snippet = snippet
        self.at = at
    }

    private enum CodingKeys: String, CodingKey {
        case id, seq, author, text, snippet, at
        case threadID = "thread_id"
        case channelID = "channel_id"
        case channelName = "channel_name"
        case threadTitle = "thread_title"
    }
}

/// A thread whose title matched: its channel by name, the server's snippet of its title, and when it last moved.
public struct SearchThread: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let channelID: String
    public let channelName: String
    public let title: String
    public let snippet: String
    public let activity: Int
    public let lastAt: Date?
    public let visibility: Open<ChannelThread.Visibility>?

    public init(
        id: String, channelID: String, channelName: String, title: String, snippet: String, activity: Int = 0, lastAt: Date? = nil,
        visibility: Open<ChannelThread.Visibility>? = nil
    ) {
        self.id = id
        self.channelID = channelID
        self.channelName = channelName
        self.title = title
        self.snippet = snippet
        self.activity = activity
        self.lastAt = lastAt
        self.visibility = visibility
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, snippet, activity, visibility
        case channelID = "channel_id"
        case channelName = "channel_name"
        case lastAt = "last_at"
    }
}

/// A person whose handle or name holds the query: an active person of the company, or of the channel the search is in.
public struct SearchPerson: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let handle: String
    /// Their name, else their handle.
    public let name: String

    public init(id: String, handle: String, name: String) {
        self.id = id
        self.handle = handle
        self.name = name
    }
}

/// What a search looks through: everything (a first page of each, unpaged), or one kind, which messages and threads page.
public enum SearchScope: String, CaseIterable, Sendable {
    case all, messages, threads, people

    /// Whether the server takes a `before` cursor with it: messages and threads alone; it refuses one with any other.
    public var pages: Bool {
        self == .messages || self == .threads
    }
}

extension Route {
    package static let search = ["v1", "search"]
}

extension Endpoint where Response == SearchResults {
    /// The search for `query` in `scope`, in channel `channel` alone where one is named (`404` unless the caller is an active member
    /// of it), at most `limit` of each kind (1 to 50; the server's default is 20), the page after `before` where the scope pages. The
    /// query is the person's own words: it goes in this request's query, percent-encoded, and nowhere else.
    public static func search(_ query: String, scope: SearchScope = .all, channel: String? = nil, limit: Int? = nil, before: String? = nil) -> Self {
        Self(
            .get, Route.search,
            query: [
                ("q", query), ("scope", scope == .all ? nil : scope.rawValue), ("channel_id", channel), ("limit", limit.map(String.init)),
                ("before", scope.pages ? before : nil),
            ]
        )
    }
}

extension Endpoint where Response == ArtifactPage {
    /// The artifacts the caller may see whose title, file name or kind match `query` (WIRE.md 4za, `GET /v1/artifacts?q=`), in channel
    /// `channel` alone where one is named, newest change first: the first page, or the one after `cursor`.
    public static func artifacts(matching query: String, channel: String? = nil, cursor: String? = nil, limit: Int? = nil) -> Self {
        Self(.get, Route.artifacts, query: [("q", query), ("channel_id", channel), ("limit", limit.map(String.init)), ("cursor", cursor)])
    }
}
