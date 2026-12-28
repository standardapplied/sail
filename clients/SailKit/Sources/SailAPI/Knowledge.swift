import Foundation

/// Whose knowledge a file is (WIRE.md 4zu): the company's, a channel's (by its id), or the caller's own (`person`, which names no one:
/// the server reads it as the caller's). What a list, a search and a write name it by.
public enum KnowledgeScope: Hashable, Sendable {
    case company
    case channel(String)
    case mine

    /// The scope as the wire names it, and the channel it names where it is a channel's.
    var query: [(String, String?)] {
        switch self {
        case .company: [("scope", "company"), ("channel_id", nil)]
        case let .channel(id): [("scope", "channel"), ("channel_id", id)]
        case .mine: [("scope", "person"), ("channel_id", nil)]
        }
    }

    /// The scope of `file`, as it names it; nil for one of a scope this app does not know, or a channel's that names no channel.
    public init?(of file: KnowledgeFile) {
        self.init(file.scope, channel: file.channelID)
    }

    /// The scope a change told of names, as ``init(of:)`` reads a file's.
    public init?(of change: KnowledgeChange) {
        self.init(change.scope, channel: change.channelID)
    }

    /// The scope a line found names, as ``init(of:)`` reads a file's.
    public init?(of match: KnowledgeMatches.Match) {
        self.init(match.scope, channel: match.channelID)
    }

    /// The scope of a file a search found, as ``init(of:)`` reads a file's.
    public init?(of hit: SearchKnowledge) {
        self.init(hit.scope, channel: hit.channelID)
    }

    init?(_ kind: Open<KnowledgeFile.Kind>, channel: String?) {
        switch kind {
        case .known(.company): self = .company
        case .known(.person): self = .mine
        case .known(.channel):
            guard let channel, !channel.isEmpty else { return nil }
            self = .channel(channel)
        case .unknown: return nil
        }
    }
}

/// A knowledge file (WIRE.md 4zu): its id, whose it is (`scope`, and the channel of a channel's, the owner of a person's), its relative
/// POSIX path, its size and lines, its revision (from 1, one more each write), whether it is protected (only admins write it), and who
/// made it and last changed it, and when, with their names where the server gives them.
public struct KnowledgeFile: Codable, Equatable, Identifiable, Sendable {
    public enum Kind: String, CaseIterable, Sendable {
        case company, channel, person
    }

    public let id: String
    public let scope: Open<Kind>
    public let channelID: String?
    public let ownerID: String?
    public let path: String
    public let sizeBytes: Int
    public let lineCount: Int
    public let revision: Int
    public let protected: Bool
    public let createdBy: String
    public let createdByName: String?
    public let createdAt: Date
    public let updatedBy: String
    public let updatedByName: String?
    public let updatedAt: Date

    public init(
        id: String, scope: Open<Kind>, channelID: String? = nil, ownerID: String? = nil, path: String, sizeBytes: Int, lineCount: Int, revision: Int,
        protected: Bool = false, createdBy: String, createdByName: String? = nil, createdAt: Date, updatedBy: String, updatedByName: String? = nil,
        updatedAt: Date
    ) {
        self.id = id
        self.scope = scope
        self.channelID = channelID
        self.ownerID = ownerID
        self.path = path
        self.sizeBytes = sizeBytes
        self.lineCount = lineCount
        self.revision = revision
        self.protected = protected
        self.createdBy = createdBy
        self.createdByName = createdByName
        self.createdAt = createdAt
        self.updatedBy = updatedBy
        self.updatedByName = updatedByName
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, scope, path, revision, protected
        case channelID = "channel_id"
        case ownerID = "owner_id"
        case sizeBytes = "size_bytes"
        case lineCount = "line_count"
        case createdBy = "created_by"
        case createdByName = "created_by_name"
        case createdAt = "created_at"
        case updatedBy = "updated_by"
        case updatedByName = "updated_by_name"
        case updatedAt = "updated_at"
    }
}

/// A page of knowledge files the caller may read, by path (or by rank, for a search): `nextCursor`, where more follow, passed back as
/// it came for the next page.
public struct KnowledgePage: Codable, Equatable, Sendable {
    public let files: [KnowledgeFile]
    public let nextCursor: String?

    public init(files: [KnowledgeFile], nextCursor: String? = nil) {
        self.files = files
        self.nextCursor = nextCursor
    }

    private enum CodingKeys: String, CodingKey {
        case files
        case nextCursor = "next_cursor"
    }
}

/// One level of a scope's knowledge (WIRE.md 4zw, AA3): the folders right under a prefix, by path, each with how many files it holds at
/// any depth and whether it is a protected folder, on the first page alone (at most 500; `foldersTruncated` where more were left out);
/// and the files at that level, a page at a time by `nextCursor`.
public struct KnowledgeLevel: Codable, Equatable, Sendable {
    public struct Folder: Codable, Equatable, Sendable {
        /// Its path from the scope's top, with no trailing slash.
        public let path: String
        public let fileCount: Int
        public let protected: Bool

        public init(path: String, fileCount: Int, protected: Bool = false) {
            self.path = path
            self.fileCount = fileCount
            self.protected = protected
        }

        public init(from decoder: any Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            path = try fields.decode(String.self, forKey: .path)
            fileCount = try fields.decode(Int.self, forKey: .fileCount)
            protected = try fields.decodeIfPresent(Bool.self, forKey: .protected) ?? false
        }

        /// As the server writes it: `protected` only when true.
        public func encode(to encoder: any Encoder) throws {
            var fields = encoder.container(keyedBy: CodingKeys.self)
            try fields.encode(path, forKey: .path)
            try fields.encode(fileCount, forKey: .fileCount)
            if protected { try fields.encode(true, forKey: .protected) }
        }

        private enum CodingKeys: String, CodingKey {
            case path, protected
            case fileCount = "file_count"
        }
    }

    public let folders: [Folder]
    public let foldersTruncated: Bool
    public let files: [KnowledgeFile]
    public let nextCursor: String?

    public init(folders: [Folder] = [], foldersTruncated: Bool = false, files: [KnowledgeFile] = [], nextCursor: String? = nil) {
        self.folders = folders
        self.foldersTruncated = foldersTruncated
        self.files = files
        self.nextCursor = nextCursor
    }

    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        folders = try fields.decode([Folder].self, forKey: .folders)
        foldersTruncated = try fields.decodeIfPresent(Bool.self, forKey: .foldersTruncated) ?? false
        files = try fields.decode([KnowledgeFile].self, forKey: .files)
        nextCursor = try fields.decodeIfPresent(String.self, forKey: .nextCursor)
    }

    /// As the server writes it: `folders_truncated` only when true, `next_cursor` only where more follow.
    public func encode(to encoder: any Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(folders, forKey: .folders)
        if foldersTruncated { try fields.encode(true, forKey: .foldersTruncated) }
        try fields.encode(files, forKey: .files)
        try fields.encodeIfPresent(nextCursor, forKey: .nextCursor)
    }

    private enum CodingKeys: String, CodingKey {
        case folders, files
        case foldersTruncated = "folders_truncated"
        case nextCursor = "next_cursor"
    }
}

/// How many active files each scope the caller reads holds (WIRE.md 4zw, AA5): the company's, the caller's own, and each channel that
/// holds any (a channel left out holds none).
public struct KnowledgeCounts: Codable, Equatable, Sendable {
    public let company: Int
    public let person: Int
    public let channels: [String: Int]

    public init(company: Int, person: Int, channels: [String: Int] = [:]) {
        self.company = company
        self.person = person
        self.channels = channels
    }

    /// The files `scope` holds.
    public func count(_ scope: KnowledgeScope) -> Int {
        switch scope {
        case .company: company
        case .mine: person
        case let .channel(id): channels[id] ?? 0
        }
    }
}

/// A knowledge file read, whole or a window of its lines: the file, its words in the window (`startLine` to `endLine`, counted from 1),
/// how many lines it holds, and whether the window left lines out. A windowed read is the file's lines joined by `\n`, its final line
/// break dropped; an exact one (`raw`, WIRE.md 4zw AA6) is the stored bytes verbatim, CRLF and a final line break kept, and is what an
/// editor opens and a save is made from.
public struct KnowledgeRead: Codable, Equatable, Sendable {
    public let file: KnowledgeFile
    public let content: String
    public let startLine: Int
    public let endLine: Int
    public let totalLines: Int
    public let truncated: Bool
    public let raw: Bool

    public init(file: KnowledgeFile, content: String, startLine: Int, endLine: Int, totalLines: Int, truncated: Bool, raw: Bool = false) {
        self.file = file
        self.content = content
        self.startLine = startLine
        self.endLine = endLine
        self.totalLines = totalLines
        self.truncated = truncated
        self.raw = raw
    }

    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        file = try fields.decode(KnowledgeFile.self, forKey: .file)
        content = try fields.decode(String.self, forKey: .content)
        startLine = try fields.decode(Int.self, forKey: .startLine)
        endLine = try fields.decode(Int.self, forKey: .endLine)
        totalLines = try fields.decode(Int.self, forKey: .totalLines)
        truncated = try fields.decode(Bool.self, forKey: .truncated)
        raw = try fields.decodeIfPresent(Bool.self, forKey: .raw) ?? false
    }

    /// As the server writes it: `raw` only on an exact read.
    public func encode(to encoder: any Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(file, forKey: .file)
        try fields.encode(content, forKey: .content)
        try fields.encode(startLine, forKey: .startLine)
        try fields.encode(endLine, forKey: .endLine)
        try fields.encode(totalLines, forKey: .totalLines)
        try fields.encode(truncated, forKey: .truncated)
        if raw { try fields.encode(true, forKey: .raw) }
    }

    private enum CodingKeys: String, CodingKey {
        case file, content, truncated, raw
        case startLine = "start_line"
        case endLine = "end_line"
        case totalLines = "total_lines"
    }
}

/// A knowledge file as a write left it.
public struct KnowledgeSaved: Codable, Equatable, Sendable {
    public let file: KnowledgeFile

    public init(file: KnowledgeFile) {
        self.file = file
    }
}

/// Rows added to a table (WIRE.md 4zw, AA8): the file as it is now, how many lines were added, and how many rows were skipped as
/// duplicates where any were.
public struct KnowledgeAppended: Codable, Equatable, Sendable {
    public let file: KnowledgeFile
    public let appendedLines: Int
    public let skippedDuplicates: Int?

    public init(file: KnowledgeFile, appendedLines: Int, skippedDuplicates: Int? = nil) {
        self.file = file
        self.appendedLines = appendedLines
        self.skippedDuplicates = skippedDuplicates
    }

    private enum CodingKeys: String, CodingKey {
        case file
        case appendedLines = "appended_lines"
        case skippedDuplicates = "skipped_duplicates"
    }
}

/// What a write refused for its revision carries beside the refusal (`409`): the revision the file is at, and who changed it last and
/// when, by name where the server gives one.
public struct KnowledgeConflict: Decodable, Equatable, Sendable {
    public let error: Refusal
    public let currentRevision: Int
    public let updatedBy: String
    public let updatedByName: String?
    public let updatedAt: Date

    public init(error: Refusal, currentRevision: Int, updatedBy: String, updatedByName: String? = nil, updatedAt: Date) {
        self.error = error
        self.currentRevision = currentRevision
        self.updatedBy = updatedBy
        self.updatedByName = updatedByName
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case error
        case currentRevision = "current_revision"
        case updatedBy = "updated_by"
        case updatedByName = "updated_by_name"
        case updatedAt = "updated_at"
    }
}

/// How a write of a knowledge file ended: saved, or refused for its revision, someone else's write between the read and this one.
public enum KnowledgeWrite: Equatable, Sendable {
    case saved(KnowledgeFile)
    case conflict(KnowledgeConflict)
}

/// Lines of the caller's knowledge files that hold a pattern, each with its file, its number and the lines around it; `truncated`
/// where the server stopped before it looked through every file.
public struct KnowledgeMatches: Codable, Equatable, Sendable {
    public struct Match: Codable, Equatable, Sendable {
        public let fileID: String
        public let scope: Open<KnowledgeFile.Kind>
        public let channelID: String?
        public let path: String
        public let revision: Int
        public let line: Int
        public let text: String
        public let before: [String]
        public let after: [String]

        public init(
            fileID: String, scope: Open<KnowledgeFile.Kind>, channelID: String? = nil, path: String, revision: Int, line: Int, text: String,
            before: [String] = [], after: [String] = []
        ) {
            self.fileID = fileID
            self.scope = scope
            self.channelID = channelID
            self.path = path
            self.revision = revision
            self.line = line
            self.text = text
            self.before = before
            self.after = after
        }

        private enum CodingKeys: String, CodingKey {
            case scope, path, revision, line, text, before, after
            case fileID = "file_id"
            case channelID = "channel_id"
        }
    }

    public let matches: [Match]
    public let truncated: Bool

    public init(matches: [Match], truncated: Bool = false) {
        self.matches = matches
        self.truncated = truncated
    }

    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        matches = try fields.decode([Match].self, forKey: .matches)
        truncated = try fields.decodeIfPresent(Bool.self, forKey: .truncated) ?? false
    }

    /// As the server writes it: `truncated` only when true.
    public func encode(to encoder: any Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(matches, forKey: .matches)
        if truncated { try fields.encode(true, forKey: .truncated) }
    }

    private enum CodingKeys: String, CodingKey {
        case matches, truncated
    }
}

/// How one revision of a knowledge file differs from another: the lines added and removed, its hunks (the shape of a workspace file's
/// diff, ``DocumentDiff/Hunk``), and the same as unified text.
public struct KnowledgeDiff: Codable, Equatable, Sendable {
    public let fileID: String
    public let path: String
    public let from: Int
    public let to: Int
    public let changed: Bool
    public let additions: Int
    public let deletions: Int
    public let hunks: [DocumentDiff.Hunk]
    public let unified: String

    public init(fileID: String, path: String, from: Int, to: Int, changed: Bool, additions: Int, deletions: Int, hunks: [DocumentDiff.Hunk], unified: String) {
        self.fileID = fileID
        self.path = path
        self.from = from
        self.to = to
        self.changed = changed
        self.additions = additions
        self.deletions = deletions
        self.hunks = hunks
        self.unified = unified
    }

    private enum CodingKeys: String, CodingKey {
        case path, from, to, changed, additions, deletions, hunks, unified
        case fileID = "file_id"
    }
}

/// The versions a knowledge file keeps (WIRE.md 4zw, AA1), newest first, unpaged: up to the ``kept`` the server holds. Each says its
/// revision, its size and lines, who wrote it (by their id, whether a person or an agent (4zy, AC2), and their name where the server
/// gives one), the summary they gave (`""` for none) and when.
public struct KnowledgeRevisions: Codable, Equatable, Sendable {
    public struct Revision: Codable, Equatable, Sendable {
        /// Who wrote a version: a person (a deleted one too), or an agent (a company agent's routine or a harness).
        public enum AuthorKind: String, CaseIterable, Sendable {
            case person, agent
        }

        public let revision: Int
        public let sizeBytes: Int
        public let lineCount: Int
        public let authorID: String
        public let authorKind: Open<AuthorKind>
        public let authorName: String?
        public let summary: String
        public let createdAt: Date

        public init(
            revision: Int, sizeBytes: Int, lineCount: Int, authorID: String, authorKind: Open<AuthorKind>, authorName: String? = nil, summary: String = "",
            createdAt: Date
        ) {
            self.revision = revision
            self.sizeBytes = sizeBytes
            self.lineCount = lineCount
            self.authorID = authorID
            self.authorKind = authorKind
            self.authorName = authorName
            self.summary = summary
            self.createdAt = createdAt
        }

        private enum CodingKeys: String, CodingKey {
            case revision, summary
            case sizeBytes = "size_bytes"
            case lineCount = "line_count"
            case authorID = "author_id"
            case authorKind = "author_kind"
            case authorName = "author_name"
            case createdAt = "created_at"
        }
    }

    /// The most versions the server keeps of a file, its newest.
    public static let kept = 50

    public let fileID: String
    public let revisions: [Revision]

    public init(fileID: String, revisions: [Revision]) {
        self.fileID = fileID
        self.revisions = revisions
    }

    private enum CodingKeys: String, CodingKey {
        case revisions
        case fileID = "file_id"
    }
}

/// A knowledge file put in the server's trash, where it stays 30 days: its id and when it went (WIRE.md 4zw, AA2).
public struct KnowledgeDeleted: Codable, Equatable, Sendable {
    public let id: String
    public let deletedAt: Date

    public init(id: String, deletedAt: Date) {
        self.id = id
        self.deletedAt = deletedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case deletedAt = "deleted_at"
    }
}

/// What a `knowledge.changed` tells (WIRE.md 4zu): a file written, moved, restored or put in the trash (`deleted`), by its id, whose it
/// is, its path and its revision now.
public struct KnowledgeChange: Codable, Equatable, Sendable {
    public let id: String
    public let scope: Open<KnowledgeFile.Kind>
    public let channelID: String?
    public let path: String
    public let revision: Int
    public let deleted: Bool

    public init(id: String, scope: Open<KnowledgeFile.Kind>, channelID: String? = nil, path: String, revision: Int, deleted: Bool = false) {
        self.id = id
        self.scope = scope
        self.channelID = channelID
        self.path = path
        self.revision = revision
        self.deleted = deleted
    }

    private enum CodingKeys: String, CodingKey {
        case id, scope, path, revision, deleted
        case channelID = "channel_id"
    }
}

/// The body of a write: whose, where, over which revision (0 for a file not there yet), the words whole, and a summary where one is said.
private struct KnowledgeWritten: Encodable {
    let scope: KnowledgeScope
    let path: String
    let expectedRevision: Int
    let content: String
    let summary: String?

    func encode(to encoder: any Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        let named = scope.query
        try fields.encode(named[0].1, forKey: .scope)
        try fields.encodeIfPresent(named[1].1, forKey: .channelID)
        try fields.encode(path, forKey: .path)
        try fields.encode(expectedRevision, forKey: .expectedRevision)
        try fields.encode(content, forKey: .content)
        try fields.encodeIfPresent(summary, forKey: .summary)
    }

    private enum CodingKeys: String, CodingKey {
        case scope, path, content, summary
        case channelID = "channel_id"
        case expectedRevision = "expected_revision"
    }
}

extension Route {
    package static let knowledge = ["v1", "knowledge"]

    package static func knowledge(_ id: String) -> [String] {
        knowledge + [id]
    }
}

extension Endpoint where Response == KnowledgePage {
    /// A page of the files of `scope` the caller may read, by path: those under `prefix` where one is given, those that match `query`
    /// (by rank) where one is; the first page, or the one after `cursor`, passed back as it came.
    public static func knowledge(
        _ scope: KnowledgeScope, prefix: String? = nil, matching query: String? = nil, cursor: String? = nil, limit: Int? = nil
    ) -> Self {
        var asked = scope.query
        asked.append(("prefix", prefix))
        asked.append(("q", query))
        asked.append(("limit", limit.map(String.init)))
        asked.append(("cursor", cursor))
        return Self(.get, Route.knowledge, query: asked)
    }
}

extension Endpoint where Response == KnowledgeLevel {
    /// One level of `scope`: the folders and files right under `prefix` (a folder's path with its slash; none for the top), the first
    /// page, or the one after `cursor`, passed back as it came.
    public static func knowledgeLevel(_ scope: KnowledgeScope, prefix: String? = nil, cursor: String? = nil, limit: Int? = nil) -> Self {
        var asked = scope.query
        asked.append(("prefix", prefix))
        asked.append(("depth", "1"))
        asked.append(("limit", limit.map(String.init)))
        asked.append(("cursor", cursor))
        return Self(.get, Route.knowledge, query: asked)
    }
}

extension Endpoint where Response == KnowledgeCounts {
    /// How many files each scope the caller reads holds.
    public static var knowledgeCounts: Self {
        Self(.get, Route.knowledge + ["counts"])
    }
}

extension Endpoint where Response == KnowledgeMatches {
    /// The lines of the caller's files holding `pattern` (as words, not a pattern), in `scope` where one is given, with `context` lines
    /// before and after each.
    public static func knowledgeLines(holding pattern: String, in scope: KnowledgeScope? = nil, context: Int? = nil, limit: Int? = nil) -> Self {
        var asked: [(String, String?)] = [("pattern", pattern)]
        asked += scope?.query ?? []
        asked.append(("context", context.map(String.init)))
        asked.append(("limit", limit.map(String.init)))
        return Self(.get, Route.knowledge + ["grep"], query: asked)
    }
}

extension Endpoint where Response == KnowledgeRead {
    /// Knowledge file `id`, whole, or `count` of its lines from line `start` (from 1).
    public static func knowledgeFile(_ id: String, from start: Int? = nil, count: Int? = nil) -> Self {
        Self(.get, Route.knowledge(id), query: [("start_line", start.map(String.init)), ("line_count", count.map(String.init))])
    }

    /// Knowledge file `id` exactly as stored (`raw=true`, WIRE.md 4zw AA6): every byte, CRLF and the final line break as they are,
    /// whole, never a window. What an editor opens, so a save of it changes nothing the person did not touch.
    public static func exactKnowledgeFile(_ id: String) -> Self {
        Self(.get, Route.knowledge(id), query: [("raw", "true")])
    }
}

extension Endpoint where Response == KnowledgeSaved {
    /// Writes `content` whole at `path` of `scope`, over revision `expectedRevision` (0: a file not there yet), with `summary` where one
    /// is said. Answers the file (`201` made, `200` changed); refused `409` where the file is at another revision, or another file holds
    /// the path, and `403` where the path is protected and the caller no admin. ``SailClient/writeKnowledge(_:)`` reads the `409`.
    public static func writeKnowledge(
        _ scope: KnowledgeScope, path: String, content: String, expectedRevision: Int, summary: String? = nil
    ) throws(SailError) -> Self {
        let body = KnowledgeWritten(scope: scope, path: path, expectedRevision: expectedRevision, content: content, summary: summary)
        return Self(.put, Route.knowledge + ["file"], body: try SailJSON.encode(body))
    }

}

/// The body of rows added to a table: whose, where, the rows, and a summary where one is said.
private struct KnowledgeRowsAdded: Encodable {
    let scope: KnowledgeScope
    let path: String
    let rows: [[String]]
    let summary: String?

    func encode(to encoder: any Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        let named = scope.query
        try fields.encode(named[0].1, forKey: .scope)
        try fields.encodeIfPresent(named[1].1, forKey: .channelID)
        try fields.encode(path, forKey: .path)
        try fields.encode(rows, forKey: .rows)
        try fields.encodeIfPresent(summary, forKey: .summary)
    }

    private enum CodingKeys: String, CodingKey {
        case scope, path, rows, summary
        case channelID = "channel_id"
    }
}

extension Endpoint where Response == KnowledgeAppended {
    /// Adds `rows` to the end of the table at `path` of `scope` (WIRE.md 4zw, AA8), each a value a column in the header's order, with
    /// `summary` where one is said. Refused `422` where a row is not the header's width.
    public static func appendKnowledgeRows(_ scope: KnowledgeScope, path: String, rows: [[String]], summary: String? = nil) throws(SailError) -> Self {
        let body = KnowledgeRowsAdded(scope: scope, path: path, rows: rows, summary: summary)
        return Self(.post, Route.knowledge + ["file"], action: "append", body: try SailJSON.encode(body))
    }
}

/// The body of a rename: the new path, over the revision the file was read at.
private struct KnowledgeRenamed: Encodable {
    let path: String
    let expectedRevision: Int

    private enum CodingKeys: String, CodingKey {
        case path
        case expectedRevision = "expected_revision"
    }
}

/// The body of a restore from the trash: nothing, which the server reads as "out of the trash".
private struct KnowledgeUntrashed: Encodable {}

/// The body of a restore of a version: the revision written back, over the revision the person was shown as newest.
private struct KnowledgeRestored: Encodable {
    let revision: Int
    let expectedRevision: Int

    private enum CodingKeys: String, CodingKey {
        case revision
        case expectedRevision = "expected_revision"
    }
}

extension Endpoint where Response == KnowledgeRevisions {
    /// The versions knowledge file `id` keeps, newest first.
    public static func knowledgeRevisions(_ id: String) -> Self {
        Self(.get, Route.knowledge(id) + ["revisions"])
    }
}

extension Endpoint where Response == KnowledgeSaved {
    /// Writes revision `revision` (from 1) of knowledge file `id` back as its newest (WIRE.md 4zw, AA2) over revision
    /// `expectedRevision`, the newest the person was shown (4zy, AC1), so a write between is never written over unseen: nothing is
    /// lost, the version it replaces stays in its history. Answers the file at its new revision; refused `409` where the file is at
    /// another revision, which ``SailClient/writeKnowledge(_:)`` reads.
    public static func restoreKnowledge(_ id: String, revision: Int, expectedRevision: Int) throws(SailError) -> Self {
        let body = KnowledgeRestored(revision: revision, expectedRevision: expectedRevision)
        return Self(.post, Route.knowledge(id), action: "restore", body: try SailJSON.encode(body))
    }

    /// Takes knowledge file `id` back out of the server's trash, where a delete put it for 30 days (WIRE.md 4zw, AA2): `{}`, which
    /// answers the file as it stood.
    public static func restoreKnowledgeFromTrash(_ id: String) throws(SailError) -> Self {
        Self(.post, Route.knowledge(id), action: "restore", body: try SailJSON.encode(KnowledgeUntrashed()))
    }

    /// Moves knowledge file `id` to `path` (WIRE.md 4zw, AA2) over revision `expectedRevision`, so a write between is never moved
    /// unseen. Answers the file at its new path and revision; refused `409` where the file is at another revision (4zy, AC6), which
    /// ``SailClient/writeKnowledge(_:)`` reads, and in the server's words where the path is taken or not one it takes.
    public static func renameKnowledge(_ id: String, to path: String, expectedRevision: Int) throws(SailError) -> Self {
        Self(.patch, Route.knowledge(id), body: try SailJSON.encode(KnowledgeRenamed(path: path, expectedRevision: expectedRevision)))
    }
}

extension Endpoint where Response == KnowledgeDiff {
    /// How revision `to` of knowledge file `id` differs from revision `from`.
    public static func knowledgeDiff(_ id: String, from: Int, to: Int) -> Self {
        Self(.get, Route.knowledge(id) + ["diff"], query: [("from", String(from)), ("to", String(to))])
    }
}

extension Endpoint where Response == KnowledgeDeleted {
    /// Puts knowledge file `id` in the server's trash, where it can be restored for 30 days.
    public static func deleteKnowledge(_ id: String) -> Self {
        Self(.delete, Route.knowledge(id))
    }
}

extension SailClient {
    /// Writes a knowledge file by `endpoint`, each sent over the revision the person read (a write,
    /// ``Endpoint/writeKnowledge(_:path:content:expectedRevision:summary:)``; a version restored,
    /// ``Endpoint/restoreKnowledge(_:revision:expectedRevision:)``; a rename, ``Endpoint/renameKnowledge(_:to:expectedRevision:)``):
    /// the file saved, or what the server's `409` says of the file now; any other refusal, a `409` that names no revision among them
    /// (a path taken), is thrown in the server's words.
    public func writeKnowledge(_ endpoint: Endpoint<KnowledgeSaved>) async throws(SailError) -> KnowledgeWrite {
        let answer = try await transport.send(authorized(endpoint.request))
        if answer.status == 409, let conflict = try? SailJSON.decode(KnowledgeConflict.self, from: answer.body, route: endpoint.request.route) {
            return .conflict(conflict)
        }
        do throws(SailError) {
            return .saved(try endpoint.decode(answer).file)
        } catch {
            try sessionEnded(by: error)
            throw error
        }
    }
}
