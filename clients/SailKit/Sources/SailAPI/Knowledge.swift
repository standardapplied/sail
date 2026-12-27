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

/// A knowledge file read, whole or a window of its lines: the file, its words in the window (`startLine` to `endLine`, counted from 1),
/// how many lines it holds, and whether the window left lines out.
public struct KnowledgeRead: Codable, Equatable, Sendable {
    public let file: KnowledgeFile
    public let content: String
    public let startLine: Int
    public let endLine: Int
    public let totalLines: Int
    public let truncated: Bool

    public init(file: KnowledgeFile, content: String, startLine: Int, endLine: Int, totalLines: Int, truncated: Bool) {
        self.file = file
        self.content = content
        self.startLine = startLine
        self.endLine = endLine
        self.totalLines = totalLines
        self.truncated = truncated
    }

    private enum CodingKeys: String, CodingKey {
        case file, content, truncated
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

/// A knowledge file put in the server's trash, where it stays 30 days. WIRE.md 4zu says the answer is `{ id, deleted_at }`; no golden
/// records it yet, so only its id is read.
public struct KnowledgeDeleted: Decodable, Equatable, Sendable {
    public let id: String

    public init(id: String) {
        self.id = id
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

/// The body of a write: whose, where, over which revision (0 for a file not there yet), the words whole or one unique run of them
/// replaced (`old_text` by `new_text`), and a summary where one is said.
private struct KnowledgeWritten: Encodable {
    let scope: KnowledgeScope
    let path: String
    let expectedRevision: Int
    var content: String?
    var oldText: String?
    var newText: String?
    let summary: String?

    func encode(to encoder: any Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        let named = scope.query
        try fields.encode(named[0].1, forKey: .scope)
        try fields.encodeIfPresent(named[1].1, forKey: .channelID)
        try fields.encode(path, forKey: .path)
        try fields.encode(expectedRevision, forKey: .expectedRevision)
        try fields.encodeIfPresent(content, forKey: .content)
        try fields.encodeIfPresent(oldText, forKey: .oldText)
        try fields.encodeIfPresent(newText, forKey: .newText)
        try fields.encodeIfPresent(summary, forKey: .summary)
    }

    private enum CodingKeys: String, CodingKey {
        case scope, path, content, summary
        case channelID = "channel_id"
        case expectedRevision = "expected_revision"
        case oldText = "old_text"
        case newText = "new_text"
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

    /// Replaces `old`, which must occur exactly once in the file at `path` of `scope`, by `new`, over revision `expectedRevision`
    /// (WIRE.md 4zu's `old_text` + `new_text`): the rest of the file's bytes stay as stored. Refused where `old` is not found or not
    /// unique, and `409` as a whole write is. No golden records this form yet (sail-plan/BACKEND-GAPS.md AA7).
    public static func writeKnowledge(
        _ scope: KnowledgeScope, path: String, replacing old: String, with new: String, expectedRevision: Int
    ) throws(SailError) -> Self {
        let body = KnowledgeWritten(scope: scope, path: path, expectedRevision: expectedRevision, oldText: old, newText: new, summary: nil)
        return Self(.put, Route.knowledge + ["file"], body: try SailJSON.encode(body))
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
    /// Writes a knowledge file by `endpoint` (``Endpoint/writeKnowledge(_:path:content:expectedRevision:summary:)``): the file saved, or
    /// what the server's `409` says of the file now; any other refusal is thrown in the server's words.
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
