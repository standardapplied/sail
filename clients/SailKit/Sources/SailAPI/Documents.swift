import Foundation

/// A file of a thread's workspace as the server lists it (WIRE.md 4q, 4zr W5): its path under the workspace, its name, what kind of
/// document it reads as, its size, when it was last changed, and whether it differs from the workspace's last commit; listed as changed
/// since a base (4zt Y1), how it changed (`status`: added, modified or deleted).
public struct ThreadDocument: Codable, Equatable, Sendable {
    public enum Kind: String, CaseIterable, Sendable {
        case markdown, pdf, docx, table, html, code, other
    }

    public let path: String
    public let name: String
    public let kind: Open<Kind>
    public let sizeBytes: Int64
    public let modifiedAt: Date
    public let changed: Bool
    public let status: Open<DocumentDiff.Status>?

    public init(
        path: String, name: String, kind: Open<Kind>, sizeBytes: Int64, modifiedAt: Date, changed: Bool = false, status: Open<DocumentDiff.Status>? = nil
    ) {
        self.path = path
        self.name = name
        self.kind = kind
        self.sizeBytes = sizeBytes
        self.modifiedAt = modifiedAt
        self.changed = changed
        self.status = status
    }

    private enum CodingKeys: String, CodingKey {
        case path, name, kind, changed, status
        case sizeBytes = "size_bytes"
        case modifiedAt = "modified_at"
    }
}

/// A thread's workspace files, or those holding every word asked, closest first, changed files first: `truncated` where more matched
/// than the server lists, or the workspace held more files than it looks through; and the newest checkpoint, where there is one. Asked
/// for the files changed since a base (4zt Y1), the base it names (a checkpoint's id, or `HEAD`) and how many files changed in all
/// (`changedCount`, before any `limit` cut the list).
public struct ThreadDocuments: Codable, Equatable, Sendable {
    public let documents: [ThreadDocument]
    public let truncated: Bool
    public let latestCheckpoint: Checkpoint?
    public let base: String?
    public let changedCount: Int?

    public init(documents: [ThreadDocument], truncated: Bool = false, latestCheckpoint: Checkpoint? = nil, base: String? = nil, changedCount: Int? = nil) {
        self.documents = documents
        self.truncated = truncated
        self.latestCheckpoint = latestCheckpoint
        self.base = base
        self.changedCount = changedCount
    }

    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        documents = try fields.decode([ThreadDocument].self, forKey: .documents)
        truncated = try fields.decodeIfPresent(Bool.self, forKey: .truncated) ?? false
        latestCheckpoint = try fields.decodeIfPresent(Checkpoint.self, forKey: .latestCheckpoint)
        base = try fields.decodeIfPresent(String.self, forKey: .base)
        changedCount = try fields.decodeIfPresent(Int.self, forKey: .changedCount)
    }

    /// As the server writes it: `truncated` only when true.
    public func encode(to encoder: any Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(documents, forKey: .documents)
        if truncated { try fields.encode(true, forKey: .truncated) }
        try fields.encodeIfPresent(latestCheckpoint, forKey: .latestCheckpoint)
        try fields.encodeIfPresent(base, forKey: .base)
        try fields.encodeIfPresent(changedCount, forKey: .changedCount)
    }

    private enum CodingKeys: String, CodingKey {
        case documents, truncated, base
        case latestCheckpoint = "latest_checkpoint"
        case changedCount = "changed_count"
    }
}

/// How one file of a thread's workspace differs from a base (WIRE.md 4q): the workspace's last commit (`HEAD`) or a checkpoint, by its
/// id. Its hunks of lines, each line kept, added or deleted with its numbers in the base (`oldLine`) and now (`newLine`); none for a
/// binary file, whose counts are nought.
public struct DocumentDiff: Codable, Equatable, Sendable {
    public enum Status: String, CaseIterable, Sendable {
        case added, modified, deleted, unchanged
    }

    public struct Hunk: Codable, Equatable, Sendable {
        public let oldStart: Int
        public let oldCount: Int
        public let newStart: Int
        public let newCount: Int
        public let lines: [Line]

        public init(oldStart: Int, oldCount: Int, newStart: Int, newCount: Int, lines: [Line]) {
            self.oldStart = oldStart
            self.oldCount = oldCount
            self.newStart = newStart
            self.newCount = newCount
            self.lines = lines
        }

        private enum CodingKeys: String, CodingKey {
            case lines
            case oldStart = "old_start"
            case oldCount = "old_count"
            case newStart = "new_start"
            case newCount = "new_count"
        }
    }

    public struct Line: Codable, Equatable, Sendable {
        public enum Op: String, CaseIterable, Sendable {
            case context, add, delete
        }

        public let op: Open<Op>
        public let text: String
        public let oldLine: Int?
        public let newLine: Int?

        public init(op: Open<Op>, text: String, oldLine: Int? = nil, newLine: Int? = nil) {
            self.op = op
            self.text = text
            self.oldLine = oldLine
            self.newLine = newLine
        }

        private enum CodingKeys: String, CodingKey {
            case op, text
            case oldLine = "old_line"
            case newLine = "new_line"
        }
    }

    public let path: String
    public let base: String
    public let kind: Open<ThreadDocument.Kind>
    public let status: Open<Status>
    public let binary: Bool
    public let changed: Bool
    public let additions: Int
    public let deletions: Int
    public let hunks: [Hunk]
    public let unified: String

    public init(
        path: String, base: String, kind: Open<ThreadDocument.Kind>, status: Open<Status>, binary: Bool = false, changed: Bool, additions: Int, deletions: Int,
        hunks: [Hunk], unified: String = ""
    ) {
        self.path = path
        self.base = base
        self.kind = kind
        self.status = status
        self.binary = binary
        self.changed = changed
        self.additions = additions
        self.deletions = deletions
        self.hunks = hunks
        self.unified = unified
    }
}

extension ThreadDocuments {
    /// The most a find's words may be (WIRE.md 4zr W5: `q` up to 200 characters), counted in UTF-16 units as the server counts them.
    public static let longestWords = 200

    /// `words` as a find sends them: cut to ``longestWords`` between characters, never inside one, the space at the cut trimmed.
    public static func findable(_ words: String) -> String {
        guard words.utf16.count > longestWords else { return words }
        var kept = ""
        var units = 0
        for character in words {
            units += character.utf16.count
            if units > longestWords { break }
            kept.append(character)
        }
        return kept.trimmingCharacters(in: .whitespaces)
    }
}

extension Route {
    package static func documents(thread id: String) -> [String] {
        thread(id) + ["documents"]
    }
}

extension Endpoint where Response == ThreadDocuments {
    /// Thread `id`'s workspace files, changed ones first; with `words`, those whose path holds every one of them, closest first; at
    /// most `limit` (1 to 500; the server's 500 where none is given): its owner's to ask, while its computer runs.
    public static func documents(thread id: String, matching words: String? = nil, limit: Int? = nil) -> Self {
        Self(.get, Route.documents(thread: id), query: [("q", words), ("limit", limit.map(String.init))])
    }

    /// Thread `id`'s files changed since checkpoint `base` (its id; or `HEAD`, the last commit), each with how it changed, and how many
    /// changed in all; at most `limit` (1 to 500; the server's 500 where none is given): its owner's to ask (WIRE.md 4zt Y1).
    public static func documents(thread id: String, changedSince base: String, limit: Int? = nil) -> Self {
        Self(.get, Route.documents(thread: id), query: [("base", base), ("limit", limit.map(String.init))])
    }
}

extension Endpoint where Response == DocumentDiff {
    /// How file `path` (under the workspace) of thread `id` differs from `base`, a checkpoint's id, or the last commit where none is
    /// given: its owner's to ask. Refused over the server's size for a diff (`request_too_large`).
    public static func documentDiff(thread id: String, path: String, base: String? = nil) -> Self {
        Self(.get, Route.documents(thread: id) + ["diff"], query: [("path", path), ("base", base)])
    }
}
