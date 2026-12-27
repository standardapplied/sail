import Foundation
import SailAPI
import SailDesign

/// The words of the knowledge pages, each once.
public enum KnowledgeWords {
    public static let title = "Knowledge", company = "Company", mine = "Mine", whose = "Whose knowledge to show"
    public static let search = "Search knowledge", newFile = "New file", edit = "Edit", history = "History"
    public static let save = "Save", saving = "Saving", create = "Create", creating = "Creating"
    public static let delete = "Delete", deleting = "Deleting", deleteNote = "You can restore it for 30 days."
    public static let empty = "No files yet", emptyNote = "Notes, playbooks and tables your agents read and keep."
    public static let reading = "Reading knowledge", readingFile = "Reading the file", readingDiff = "Reading the change"
    public static let unread = "Knowledge could not be read", fileUnread = "The file could not be read", gone = "This file is gone"
    public static let goneNote = "It was deleted or moved."
    public static let seeTheirChange = "See their change", theirChange = "Their change"
    public static let unchanged = "No changes"
    public static let leave = "Discard your changes?", leaveNote = "What you typed is not saved.", discard = "Discard", keepEditing = "Keep editing"
    public static let name = "Name", namePrompt = "pricing.md", nameTitle = "New file"
    public static let nameNote = "Ends in .md unless you give another kind."
    public static let inNames = "Files", inLines = "In files"
    public static let nothingFound = "Nothing found"
    public static let readOnly = "Read only"

    /// The allowed kinds, said: "Use .md, .txt, … or .toml."
    public static var useAllowed: String {
        let kinds = KnowledgeName.allowed.map { "." + $0 }
        return "Use " + kinds.dropLast().joined(separator: ", ") + " or " + (kinds.last ?? "") + "."
    }

    /// Who last changed a file and when, and how many rows a table holds, the parts there are alone: "Bob · 2 h ago · 412 rows".
    public static func line(_ file: KnowledgeFile, now: Date, timeZone: TimeZone) -> String {
        var parts: [String] = []
        if let who = file.updatedByName?.trimmingCharacters(in: .whitespacesAndNewlines), !who.isEmpty { parts.append(who) }
        parts.append(when(file.updatedAt, now: now, timeZone: timeZone))
        if let rows = rows(file) { parts.append(rows) }
        return parts.joined(separator: " · ")
    }

    /// A table's rows under its header line: "412 rows", "1 row"; nil for a file that is no table, or a table of its header alone.
    public static func rows(_ file: KnowledgeFile) -> String? {
        guard case .table = KnowledgeKind(file.path), file.lineCount > 1 else { return nil }
        let count = file.lineCount - 1
        return count == 1 ? "1 row" : "\(count.formatted()) rows"
    }

    /// When, as a row says it: "2 h ago" today, "Yesterday", then the day, "12 Dec", with the year where it is another.
    public static func when(_ date: Date, now: Date, timeZone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        calendar.locale = Locale(identifier: "en_US_POSIX")
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        if days <= 0 { return Ago.said(max(0, now.timeIntervalSince(date))) }
        if days == 1 { return "Yesterday" }
        let parts = calendar.dateComponents([.day, .month, .year], from: date)
        let day = "\(parts.day ?? 1) \(calendar.shortMonthSymbols[max((parts.month ?? 1) - 1, 0)])"
        return parts.year == calendar.component(.year, from: now) ? day : day + " \(parts.year ?? 0)"
    }

    /// A folder's files, once every file of the scope is listed: "4 files", "1 file".
    public static func files(_ count: Int) -> String {
        count == 1 ? "1 file" : "\(count.formatted()) files"
    }

    /// Someone else's write between the person's read and their save: "Bob changed this while you were editing."
    public static func changedWhileEditing(_ name: String?) -> String {
        let who = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(who?.isEmpty == false ? who ?? "" : "Someone") changed this while you were editing."
    }

    /// A delete asked: "Delete pricing.md?"
    public static func deleteAsk(_ name: String) -> String {
        "Delete \(name)?"
    }

    /// A line found in a file: "decisions.md · line 4".
    public static func found(_ path: String, line: Int) -> String {
        "\(path) · line \(line.formatted())"
    }
}

/// What a knowledge file is drawn as, by its extension: Markdown, rendered; a table (comma- or tab-separated), as rows; any other text,
/// in the code face.
public enum KnowledgeKind: Equatable, Sendable {
    case markdown
    case table(separator: Character)
    case text

    public init(_ path: String) {
        switch KnowledgeName.kind(of: path) {
        case "md": self = .markdown
        case "csv": self = .table(separator: ",")
        case "tsv": self = .table(separator: "\t")
        default: self = .text
        }
    }

    /// The glyph a row of it leads with.
    public static func symbol(_ path: String) -> Symbol {
        switch KnowledgeName.kind(of: path) {
        case "csv", "tsv": .sheet
        case "json", "jsonl", "yaml", "yml", "toml": .data
        default: .docText
        }
    }
}

/// A new file's name as the person types it (WIRE.md 4zu: a relative path of an allowed text kind): the path it makes, ".md" added
/// where it names no kind, or why it cannot be one.
public enum KnowledgeName {
    /// The kinds the server writes.
    public static let allowed = ["md", "txt", "csv", "tsv", "json", "jsonl", "yaml", "yml", "toml"]

    public enum Checked: Equatable, Sendable {
        /// Nothing typed yet.
        case empty
        case path(String)
        case refused(String)
    }

    /// The extension of the last part of `path`, lowercased; "" where it has none.
    public static func kind(of path: String) -> String {
        let leaf = path.split(separator: "/").last.map(String.init) ?? path
        guard let dot = leaf.lastIndex(of: "."), dot != leaf.startIndex else { return "" }
        return leaf[leaf.index(after: dot)...].lowercased()
    }

    /// `typed` as a path under folder `prefix` (its trailing slash included, "" at the top).
    public static func check(_ typed: String, under prefix: String = "") -> Checked {
        let name = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return .empty }
        let leaf = name.split(separator: "/").last.map(String.init) ?? name
        let named = leaf.contains(".") && !leaf.hasPrefix(".") ? name : name + ".md"
        guard allowed.contains(kind(of: named)) else { return .refused(KnowledgeWords.useAllowed) }
        return .path(prefix + named)
    }
}

/// What the person may do with knowledge, as the server rules it (WIRE.md 4zu): a viewer writes nothing; an admin writes every file;
/// anyone else writes a file that is not protected, in the company's knowledge, their channels' and their own. A role the server did
/// not say (an older server) is taken as a member's, and the server's refusal says any more.
public struct KnowledgeReach: Equatable, Sendable {
    public let role: Open<Role>?

    public init(role: Open<Role>?) {
        self.role = role
    }

    /// Whether the person may write a file of `protected`ness: change it, delete it, or make one.
    public func writes(protected: Bool) -> Bool {
        switch role {
        case .known(.viewer)?: false
        case .known(.admin)?: true
        default: !protected
        }
    }
}

/// Whose knowledge the page can show, as its title's card lists it: the company's and the person's own, then each of their channels in
/// the order they are listed; the one shown marked. A file count is said nowhere: no list read gives one without a read per scope.
public struct KnowledgeScopes: Equatable, Sendable {
    public struct Item: Equatable, Identifiable, Sendable {
        public let id: String
        public let scope: KnowledgeScope
        public let title: String
        public let symbol: Symbol
        public let isCurrent: Bool
    }

    /// The company and the person's own, then the channels.
    public let groups: [[Item]]

    public init(channels: [Channel], current: KnowledgeScope) {
        let first = [
            Item(id: Self.id(.company), scope: .company, title: KnowledgeWords.company, symbol: .company, isCurrent: current == .company),
            Item(id: Self.id(.mine), scope: .mine, title: KnowledgeWords.mine, symbol: .lock, isCurrent: current == .mine),
        ]
        let listed = channels.map { (channel: Channel) -> Item in
            let scope = KnowledgeScope.channel(channel.id)
            return Item(id: Self.id(scope), scope: scope, title: channel.name, symbol: .hash, isCurrent: current == scope)
        }
        groups = listed.isEmpty ? [first] : [first, listed]
    }

    /// The scope picked by its item's id.
    public func scope(_ id: String) -> KnowledgeScope? {
        groups.joined().first { $0.id == id }?.scope
    }

    public static func id(_ scope: KnowledgeScope) -> String {
        switch scope {
        case .company: "company"
        case .mine: "mine"
        case let .channel(id): "channel:" + id
        }
    }

    /// The scope's name in words: "Company", "Mine", "# deals"; a channel the person is no longer in, "Channel".
    public static func name(_ scope: KnowledgeScope, channels: [Channel]) -> String {
        switch scope {
        case .company: KnowledgeWords.company
        case .mine: KnowledgeWords.mine
        case let .channel(id): channels.first { $0.id == id }.map { "# " + $0.name } ?? "Channel"
        }
    }
}

/// A folder of knowledge as its page lists it, built from the flat paths of the files read under it: its folders first, then its files,
/// each by name. A folder says how many files it holds only once every file of the scope under it is read (`complete`), and is locked
/// when every file of it is protected; a file says who changed it last and when, and a table its rows.
public struct KnowledgeListing: Equatable, Sendable {
    public struct Folder: Equatable, Identifiable, Sendable {
        /// Its path, with its trailing slash: the prefix its own page lists.
        public let id: String
        public let name: String
        public let detail: String?
        public let locked: Bool
    }

    public struct Row: Equatable, Identifiable, Sendable {
        public let id: String
        public let name: String
        public let detail: String
        public let symbol: Symbol
        public let locked: Bool
        public let file: KnowledgeFile
    }

    public enum Entry: Equatable, Identifiable, Sendable {
        case folder(Folder)
        case file(Row)

        public var id: String {
            switch self {
            case let .folder(folder): "folder:" + folder.id
            case let .file(row): "file:" + row.id
            }
        }
    }

    public let entries: [Entry]

    public init(_ files: [KnowledgeFile], under prefix: String, complete: Bool, now: Date, timeZone: TimeZone = .current) {
        var folders: [String: (count: Int, locked: Bool)] = [:]
        var rows: [Row] = []
        for file in files where file.path.hasPrefix(prefix) {
            let rest = file.path.dropFirst(prefix.count)
            if let slash = rest.firstIndex(of: "/") {
                let name = String(rest[..<slash])
                let held = folders[name] ?? (0, true)
                folders[name] = (held.count + 1, held.locked && file.protected)
            } else {
                let detail = KnowledgeWords.line(file, now: now, timeZone: timeZone)
                rows.append(Row(id: file.id, name: String(rest), detail: detail, symbol: KnowledgeKind.symbol(file.path), locked: file.protected, file: file))
            }
        }
        let named = folders.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        let shown = named.map { (name: String) -> Entry in
            let held = folders[name] ?? (0, false)
            return .folder(Folder(id: prefix + name + "/", name: name, detail: complete ? KnowledgeWords.files(held.count) : nil, locked: held.locked))
        }
        let sorted = rows.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        entries = shown + sorted.map { (row: Row) -> Entry in .file(row) }
    }
}

/// A comma- or tab-separated table's rows (RFC 4180): a quoted field may hold the separator, a line break and a doubled quote; a line
/// ending in a carriage return and a line feed ends there; the last line's empty end is no row.
public enum KnowledgeTable {
    public static func rows(of text: String, separator: Character) -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var quoted = false
        var characters = text.makeIterator()
        var pending: Character? = characters.next()
        while let character = pending {
            pending = characters.next()
            if quoted {
                if character == "\"" {
                    if pending == "\"" { field.append("\""); pending = characters.next() } else { quoted = false }
                } else {
                    field.append(character)
                }
            } else if character == "\"" && field.isEmpty {
                quoted = true
            } else if character == separator {
                row.append(field)
                field = ""
            } else if character == "\n" || character == "\r\n" || character == "\r" {
                row.append(field)
                rows.append(row)
                (row, field) = ([], "")
            } else {
                field.append(character)
            }
        }
        if !field.isEmpty || !row.isEmpty {
            row.append(field)
            rows.append(row)
        }
        return rows
    }
}

/// The raw editor of one knowledge file (WIRE.md 4zu): what it was read as and at which revision (0 for a file not there yet), what the
/// person typed, and where a save stands. A save sends the revision the words were read at, so someone else's write between is never
/// written over unseen: the server refuses it (`409`), the person's words stay, and the notice says who changed it, with their change
/// to see. Saved again past that notice, it is sent over the revision the notice named: the person has been told.
public struct KnowledgeDraft: Equatable, Sendable {
    /// Someone else's write the person was told of.
    public struct Notice: Equatable, Sendable {
        public let words: String
        /// The revisions their change spans: from the one the person read to the one the file is at.
        public let from: Int
        public let to: Int
    }

    public enum Step: Equatable, Sendable {
        case editing
        case saving
    }

    public let scope: KnowledgeScope
    public let path: String
    /// The file's id, once there is a file.
    public private(set) var file: String?
    public private(set) var revision: Int
    public private(set) var original: String
    public var text: String
    public private(set) var step = Step.editing
    public private(set) var notice: Notice?
    /// The server's words for a save it refused otherwise.
    public private(set) var refusal: String?

    /// A file read at `revision`, `content` its words; or a new one (revision 0, no words).
    public init(scope: KnowledgeScope, path: String, file: String? = nil, revision: Int = 0, content: String = "") {
        self.scope = scope
        self.path = path
        self.file = file
        self.revision = revision
        original = content
        text = content
    }

    /// The person typed something it was not.
    public var changed: Bool {
        text != original
    }

    /// A save may be asked: something changed, or a new file is made, and none is on its way.
    public var saves: Bool {
        step == .editing && (changed || file == nil)
    }

    /// A save asked: the revision it is sent over, or nil where none may be asked.
    public mutating func save() -> Int? {
        guard saves else { return nil }
        step = .saving
        refusal = nil
        return notice?.to ?? revision
    }

    /// The save took: what was typed is what the file holds now, at its new revision.
    public mutating func saved(_ saved: KnowledgeFile, content: String) {
        (file, revision, original, step, notice) = (saved.id, saved.revision, content, .editing, nil)
    }

    /// The save was refused for its revision: the person's words stay; the notice says who wrote, where there is a file to diff.
    public mutating func conflicted(_ conflict: KnowledgeConflict) {
        step = .editing
        guard file != nil else {
            refusal = conflict.error.message
            return
        }
        notice = Notice(words: KnowledgeWords.changedWhileEditing(conflict.updatedByName), from: revision, to: conflict.currentRevision)
    }

    /// The save was refused otherwise, in the server's `words`.
    public mutating func refused(_ words: String) {
        step = .editing
        refusal = words
    }
}
