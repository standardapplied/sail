import Foundation

/// What `GET /v1/search` finds for the caller (WIRE.md section 4x K5g, section 4zp T1–T5, section 4zx): messages, threads, people,
/// artifacts and knowledge files, each only where the caller may see it (an active member of a channel not archived, a restricted thread only to its participants),
/// ranked by the server. Its snippets are plain text cut by the server to about 160 characters around the first match, with `…` where
/// cut; hits carry optional UTF-16 `matches` ranges into `snippet`. `more` tells per kind whether more hits exist past `limit`. `next`
/// is the cursor of the next page, given only for a scope that pages (``SearchScope/pages``) and only while more are left.
public struct SearchResults: Codable, Equatable, Sendable {
    /// Whether more hits exist past `limit` for each kind; knowledge's only where the answer holds knowledge at all (always for
    /// `scope=knowledge`, on `scope=all` only where some matched).
    public struct More: Codable, Equatable, Sendable {
        public let messages: Bool
        public let threads: Bool
        public let people: Bool
        public let artifacts: Bool
        public let knowledge: Bool?

        public init(messages: Bool = false, threads: Bool = false, people: Bool = false, artifacts: Bool = false, knowledge: Bool? = nil) {
            self.messages = messages
            self.threads = threads
            self.people = people
            self.artifacts = artifacts
            self.knowledge = knowledge
        }
    }

    /// The query as the server read it, trimmed.
    public let query: String
    public let messages: [SearchMessage]
    public let threads: [SearchThread]
    public let people: [SearchPerson]
    public let artifacts: [SearchArtifact]
    /// The knowledge files found (WIRE.md 4zx); the server leaves the key out of an answer of everything that found none, and so
    /// does this when it is written.
    public let knowledge: [SearchKnowledge]
    public let more: More?
    public let next: String?

    public init(
        query: String, messages: [SearchMessage] = [], threads: [SearchThread] = [], people: [SearchPerson] = [],
        artifacts: [SearchArtifact] = [], knowledge: [SearchKnowledge] = [], more: More? = nil, next: String? = nil
    ) {
        self.query = query
        self.messages = messages
        self.threads = threads
        self.people = people
        self.artifacts = artifacts
        self.knowledge = knowledge
        self.more = more
        self.next = next
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        query = try values.decode(String.self, forKey: .query)
        messages = try values.decodeIfPresent([SearchMessage].self, forKey: .messages) ?? []
        threads = try values.decodeIfPresent([SearchThread].self, forKey: .threads) ?? []
        people = try values.decodeIfPresent([SearchPerson].self, forKey: .people) ?? []
        artifacts = try values.decodeIfPresent([SearchArtifact].self, forKey: .artifacts) ?? []
        knowledge = try values.decodeIfPresent([SearchKnowledge].self, forKey: .knowledge) ?? []
        more = try values.decodeIfPresent(More.self, forKey: .more)
        next = try values.decodeIfPresent(String.self, forKey: .next)
    }

    public func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(query, forKey: .query)
        try values.encode(messages, forKey: .messages)
        try values.encode(threads, forKey: .threads)
        try values.encode(people, forKey: .people)
        try values.encode(artifacts, forKey: .artifacts)
        if !knowledge.isEmpty { try values.encode(knowledge, forKey: .knowledge) }
        try values.encodeIfPresent(more, forKey: .more)
        try values.encodeIfPresent(next, forKey: .next)
    }

    private enum CodingKeys: String, CodingKey {
        case query, messages, threads, people, artifacts, knowledge, more, next
    }
}

/// A UTF-16 code-unit range inside a search hit's `snippet` matching a query word (WIRE.md section 4zp, T5).
public struct SearchMatch: Codable, Equatable, Sendable {
    public let start: Int
    public let length: Int

    public init(start: Int, length: Int) {
        self.start = start
        self.length = length
    }
}

/// A message that matched: where it is (its thread, by title, and its channel, by name), who wrote it (id, display name and kind),
/// its whole text and the server's snippet of it (with optional match offsets), and when.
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
    public let authorName: String?
    public let authorKind: Open<Member.Kind>?
    public let text: String
    public let snippet: String
    public let matches: [SearchMatch]?
    public let at: Date

    public init(
        id: String, threadID: String, channelID: String, channelName: String, threadTitle: String?, seq: Int, author: String, text: String, snippet: String, at: Date,
        authorName: String? = nil, authorKind: Open<Member.Kind>? = nil, matches: [SearchMatch]? = nil
    ) {
        self.id = id
        self.threadID = threadID
        self.channelID = channelID
        self.channelName = channelName
        self.threadTitle = threadTitle
        self.seq = seq
        self.author = author
        self.authorName = authorName
        self.authorKind = authorKind
        self.text = text
        self.snippet = snippet
        self.matches = matches
        self.at = at
    }

    private enum CodingKeys: String, CodingKey {
        case id, seq, author, text, snippet, matches, at
        case threadID = "thread_id"
        case channelID = "channel_id"
        case channelName = "channel_name"
        case threadTitle = "thread_title"
        case authorName = "author_name"
        case authorKind = "author_kind"
    }
}

/// A thread whose title matched: its channel by name, the server's snippet of its title (with optional match offsets), and when it last moved.
public struct SearchThread: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let channelID: String
    public let channelName: String
    public let title: String
    public let snippet: String
    public let matches: [SearchMatch]?
    public let activity: Int
    public let lastAt: Date?
    public let visibility: Open<ChannelThread.Visibility>?

    public init(
        id: String, channelID: String, channelName: String, title: String, snippet: String, activity: Int = 0, lastAt: Date? = nil,
        visibility: Open<ChannelThread.Visibility>? = nil, matches: [SearchMatch]? = nil
    ) {
        self.id = id
        self.channelID = channelID
        self.channelName = channelName
        self.title = title
        self.snippet = snippet
        self.matches = matches
        self.activity = activity
        self.lastAt = lastAt
        self.visibility = visibility
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, snippet, matches, activity, visibility
        case channelID = "channel_id"
        case channelName = "channel_name"
        case lastAt = "last_at"
    }
}

/// An artifact whose title, filename or kind matched (WIRE.md section 4zp, T2): the artifact's metadata alongside its snippet and
/// optional match offsets.
public struct SearchArtifact: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let title: String
    public let kind: Open<Artifact.Kind>
    public let mimeType: String
    public let filename: String
    public let contentHash: String
    public let sizeBytes: Int
    public let scope: Open<Artifact.Scope>
    public let channelID: String?
    public let channelName: String?
    public let threadID: String?
    public let ownerID: String
    public let createdBy: String
    public let workspacePath: String?
    public let sourceURL: String?
    public let contentURL: String?
    public let snippet: String
    public let matches: [SearchMatch]?
    public let createdAt: Date
    public let updatedAt: Date

    public init(
        id: String, title: String, kind: Open<Artifact.Kind>, mimeType: String, filename: String, contentHash: String, sizeBytes: Int, scope: Open<Artifact.Scope>,
        channelID: String? = nil, channelName: String? = nil, threadID: String? = nil, ownerID: String, createdBy: String, workspacePath: String? = nil,
        sourceURL: String? = nil, contentURL: String? = nil, snippet: String, matches: [SearchMatch]? = nil, createdAt: Date, updatedAt: Date
    ) {
        self.id = id
        self.title = title
        self.kind = kind
        self.mimeType = mimeType
        self.filename = filename
        self.contentHash = contentHash
        self.sizeBytes = sizeBytes
        self.scope = scope
        self.channelID = channelID
        self.channelName = channelName
        self.threadID = threadID
        self.ownerID = ownerID
        self.createdBy = createdBy
        self.workspacePath = workspacePath
        self.sourceURL = sourceURL
        self.contentURL = contentURL
        self.snippet = snippet
        self.matches = matches
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, kind, filename, scope, snippet, matches
        case mimeType = "mime_type"
        case contentHash = "content_hash"
        case sizeBytes = "size_bytes"
        case channelID = "channel_id"
        case channelName = "channel_name"
        case threadID = "thread_id"
        case ownerID = "owner_id"
        case createdBy = "created_by"
        case workspacePath = "workspace_path"
        case sourceURL = "source_url"
        case contentURL = "content_url"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
}

/// A knowledge file whose words matched (WIRE.md section 4zx): the file (its id, whose it is, the channel of a channel's by id and
/// name, its path, size, lines and revision, whether only admins write it, who changed it last and when) and the server's snippet of
/// its words with optional UTF-16 match ranges. The answer's `owner_id` of a person's own file is not read: nothing recorded holds
/// one, and a person's own file is the caller's.
public struct SearchKnowledge: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let scope: Open<KnowledgeFile.Kind>
    public let channelID: String?
    public let channelName: String?
    public let path: String
    public let sizeBytes: Int
    public let lineCount: Int
    public let revision: Int
    public let protected: Bool
    public let updatedBy: String
    public let updatedByName: String?
    public let updatedAt: Date
    public let snippet: String
    public let matches: [SearchMatch]?

    public init(
        id: String, scope: Open<KnowledgeFile.Kind>, channelID: String? = nil, channelName: String? = nil, path: String, sizeBytes: Int, lineCount: Int,
        revision: Int, protected: Bool = false, updatedBy: String, updatedByName: String? = nil, updatedAt: Date, snippet: String, matches: [SearchMatch]? = nil
    ) {
        self.id = id
        self.scope = scope
        self.channelID = channelID
        self.channelName = channelName
        self.path = path
        self.sizeBytes = sizeBytes
        self.lineCount = lineCount
        self.revision = revision
        self.protected = protected
        self.updatedBy = updatedBy
        self.updatedByName = updatedByName
        self.updatedAt = updatedAt
        self.snippet = snippet
        self.matches = matches
    }

    private enum CodingKeys: String, CodingKey {
        case id, scope, path, revision, protected, snippet, matches
        case channelID = "channel_id"
        case channelName = "channel_name"
        case sizeBytes = "size_bytes"
        case lineCount = "line_count"
        case updatedBy = "updated_by"
        case updatedByName = "updated_by_name"
        case updatedAt = "updated_at"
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

/// What a search looks through: everything (a first page of each, unpaged), or one kind, which messages, threads, artifacts and
/// knowledge page.
public enum SearchScope: String, CaseIterable, Sendable {
    case all, messages, threads, people, artifacts, knowledge

    /// Whether the server takes a `before` cursor with it: messages, threads, artifacts and knowledge; it refuses one with any other.
    public var pages: Bool {
        self == .messages || self == .threads || self == .artifacts || self == .knowledge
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
