import Foundation
import SailAPI
import SailDesign

/// The words of the knowledge pages, each once.
public enum KnowledgeWords {
    public static let title = "Knowledge", company = "Company", mine = "Mine", whose = "Whose knowledge to show"
    public static let search = "Search knowledge", newFile = "New file", edit = "Edit", more = "More"
    public static let save = "Save", saving = "Saving", create = "Create"
    public static let delete = "Delete", deleting = "Deleting", deleteNote = "You can restore it for 30 days."
    public static let empty = "No files yet", emptyNote = "Notes, playbooks and tables your agents read and keep."
    public static let reading = "Reading knowledge", readingFile = "Reading the file", readingDiff = "Reading the change"
    public static let unread = "Knowledge could not be read", fileUnread = "The file could not be read", gone = "This file is gone"
    public static let goneNote = "It was deleted or moved."
    public static let seeTheirChange = "See their change", theirChange = "Their change"
    public static let history = "History", readingHistory = "Reading the history", historyUnread = "The history could not be read"
    public static let restore = "Restore this version", restoring = "Restoring", restoreAsk = "Restore this version?"
    public static let restoreButton = "Restore"
    public static let tooLargeToEdit = "This file is too large to edit on a phone."
    public static let notExact = "The server did not send this file exactly, so it is not opened to edit."
    public static let addRow = "Add row", add = "Add", adding = "Adding"
    public static let rename = "Rename", renaming = "Renaming", renameTitle = "Rename file"
    public static let foldersCut = "Only the first 500 folders are shown."
    public static let kept = "The server keeps the last \(KnowledgeRevisions.kept) versions."
    public static let unchanged = "No changes"
    public static let leave = "Discard your changes?", leaveNote = "What you typed is not saved.", discard = "Discard", keepEditing = "Keep editing"
    public static let name = "Name", namePrompt = "pricing.md", nameTitle = "New file"
    public static let nameNote = "Ends in .md unless you give another kind."
    public static let inNames = "Files", inLines = "In files"
    public static let nothingFound = "Nothing found", showMore = "Show more", moreUnread = "The rest could not be read."
    public static let replace = "Replace", useTheirs = "Use theirs", useTheirsNote = "Your text is discarded and their version opens."
    public static let replaceNote = "Your text takes the place of what they wrote."
    public static let reserved = "Only company admins write this file."
    public static let badName = "A name cannot start with /, hold an empty part, . or .., or hidden characters."
    public static let longName = "That name is too long."

    /// The allowed kinds, said: "Use .md, .txt, … or .toml."
    public static let useAllowed = "Use .md, .txt, .csv, .tsv, .json, .jsonl, .yaml, .yml or .toml."

    /// Who last changed a file and when, the parts there are alone: "Bob · 2 h ago".
    public static func line(_ file: KnowledgeFile, now: Date, timeZone: TimeZone) -> String {
        said(by: file.updatedByName, at: file.updatedAt, now: now, timeZone: timeZone)
    }

    /// Who did something and when, the parts there are alone: "Bob · 2 h ago", "Yesterday".
    public static func said(by name: String?, at date: Date, now: Date, timeZone: TimeZone) -> String {
        let at = when(date, now: now, timeZone: timeZone)
        guard let who = name?.trimmingCharacters(in: .whitespacesAndNewlines), !who.isEmpty else { return at }
        return who + " · " + at
    }

    /// A table's rows under its header line, once every row of it is read and parsed: "412 rows", "1 row"; nil for none.
    public static func rows(_ count: Int) -> String? {
        switch count {
        case ..<1: nil
        case 1: "1 row"
        default: "\(count.formatted()) rows"
        }
    }

    /// Replacing someone else's write, asked: "Replace Bob's change?"
    public static func replaceAsk(_ name: String?) -> String {
        guard let who = name, !who.isEmpty else { return "Replace their change?" }
        return "Replace " + who + "’s change?"
    }

    /// The file being edited is not where the save went: "pricing.md was moved or deleted while you were editing."
    public static func moved(_ path: String) -> String {
        path + " was moved or deleted while you were editing."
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

    /// A folder's files, as the server counts them: "4 files", "1 file".
    public static func files(_ count: Int) -> String {
        count == 1 ? "1 file" : "\(count.formatted()) files"
    }

    /// Someone else's write between the person's read and their save: "Bob changed this while you were editing."
    public static func changedWhileEditing(_ name: String?) -> String {
        changed(by: name, while: "editing")
    }

    /// Someone else's write between what the person was shown and their restore or rename: "Bob changed this while you were looking."
    public static func changedWhileLooking(_ name: String?) -> String {
        changed(by: name, while: "looking")
    }

    /// Someone else's move of a file between what the person was shown at `path` and the file read again at `now`: "Ada renamed this to
    /// plan-v2.md." in the same folder; "Ada moved this to archive/." keeping its name; "Ada moved this to archive/plan-v2.md." else;
    /// "the top" for the scope's top.
    public static func moved(by name: String?, from path: String, to now: String) -> String {
        let (was, at) = (DiffFacts.split(path), DiffFacts.split(now))
        let who = someone(name)
        if was.folder == at.folder { return "\(who) renamed this to \(at.name)." }
        let folder = at.folder.isEmpty ? "the top" : at.folder + "/"
        return was.name == at.name ? "\(who) moved this to \(folder)." : "\(who) moved this to \(now)."
    }

    /// Where a file is now, under a rename's notice: "It is now archive/plan.md."
    public static func now(_ path: String) -> String {
        "It is now \(path)."
    }

    /// Who changed a file, said after the person's own act could not take: "Ada changed it."
    public static func changedIt(_ name: String?) -> String {
        "\(someone(name)) changed it."
    }

    private static func someone(_ name: String?) -> String {
        let named = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return named.isEmpty ? "Someone" : named
    }

    private static func changed(by name: String?, while doing: String) -> String {
        "\(someone(name)) changed this while you were \(doing)."
    }

    /// A version's change, under its page's bar: the lines added and removed it holds ("1 added · 2 removed"), and for the file's first
    /// version (revision 1 diffed against nothing, WIRE.md 4zy AC3) led by "Added" as an added file is; the oldest version kept past the
    /// server's cap, also diffed against nothing, was no new file and says its lines alone. Nil where nothing is said.
    public static func change(_ facts: DiffFacts, from: Int, to: Int) -> String? {
        guard from == 0, to == 1 else { return facts.summary }
        let added = CheckpointWords.status(.known(.added))
        return facts.summary.map { (lines: String) -> String in added + " · " + lines } ?? added
    }

    /// What a restore asked says it does: below the server's cap nothing goes; at it, the oldest kept version goes, and where that is the
    /// version restored, its words live on as the newest.
    public static func restoreNote(capped: Bool, oldest: Bool) -> String {
        guard capped else { return "It becomes the newest version. Nothing is lost." }
        let kept = "The server keeps \(KnowledgeRevisions.kept)"
        guard oldest else { return "It becomes the newest version. \(kept), so the oldest kept version goes." }
        return "Its words become the newest version. \(kept), so this oldest version then leaves the history."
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

    /// The longest path the server keeps.
    public static let longest = 512

    /// The names only admins write, whatever folder holds them, case aside (WIRE.md 4zu, protected paths).
    public static let reservedNames: Set<String> = [
        "agents.md", "claude.md", "gemini.md", "skill.md", "playbook.md", "policy.md", "copilot-instructions.md", ".cursorrules", ".windsurfrules",
    ]
    /// The folders whose every file only admins write, at any depth.
    public static let reservedFolders: Set<String> = [".sail", ".claude", ".codex", ".cursor", ".github", ".vscode", ".agents"]
    /// The folder at the top whose every file only admins write.
    public static let reservedPrefix = "policies/"

    /// The names the server keeps with no extension (WIRE.md 4zu: reserved, protected).
    public static let extensionless: Set<String> = [".cursorrules", ".windsurfrules"]

    /// `typed` as a path under folder `prefix` (its trailing slash included, "" at the top), for a person who is an admin or not: the
    /// path, `.adding` put on where it names no kind (".md" for a new file; a renamed file's own; nothing where nil), a name that starts
    /// with a dot kept as typed where `keepsDotfiles`; or why the server would refuse it. This mirrors the server's rules (WIRE.md 4zu:
    /// a relative POSIX path of at most 512 characters, of an allowed kind or a reserved extensionless name, with no control or format
    /// characters, and the protected paths only admins write) so the person hears it before anything is sent; the server still decides.
    public static func check(_ typed: String, under prefix: String = "", admin: Bool = false, adding: String? = "md", keepsDotfiles: Bool = false) -> Checked {
        let name = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return .empty }
        if malformed(prefix + name) { return .refused(KnowledgeWords.badName) }
        let leaf = name.split(separator: "/", omittingEmptySubsequences: false).last.map(String.init) ?? name
        let kept = leaf.contains(".") && !leaf.hasPrefix(".") || leaf.hasPrefix(".") && keepsDotfiles
        let named = kept ? name : adding.map { (added: String) -> String in name + "." + added } ?? name
        let path = prefix + named
        if path.count > longest { return .refused(KnowledgeWords.longName) }
        let leafNamed = named.split(separator: "/").last.map(String.init) ?? named
        guard allowed.contains(kind(of: named)) || extensionless.contains(leafNamed.lowercased()) else { return .refused(KnowledgeWords.useAllowed) }
        if protected(path), !admin { return .refused(KnowledgeWords.reserved) }
        return .path(path)
    }

    /// Whether `path` is not one the server takes: one that starts with a slash, holds an empty part or a `.` or `..` part, or holds a
    /// control or format (bidi override) character.
    public static func malformed(_ path: String) -> Bool {
        if path.hasPrefix("/") { return true }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        if parts.contains(where: { (part: Substring) -> Bool in part.isEmpty || part == "." || part == ".." }) { return true }
        return path.unicodeScalars.contains { (scalar: Unicode.Scalar) -> Bool in
            scalar.properties.generalCategory == .control || scalar.properties.generalCategory == .format
        }
    }

    /// Whether `path` is one only admins write by its name or its folders (an admin may also mark any file protected; the file says so).
    public static func protected(_ path: String) -> Bool {
        let lowered = path.lowercased()
        if lowered.hasPrefix(reservedPrefix) { return true }
        let parts = lowered.split(separator: "/").map(String.init)
        if let leaf = parts.last, reservedNames.contains(leaf) { return true }
        return parts.dropLast().contains { reservedFolders.contains($0) }
    }

    /// Whether every file under folder `prefix` (its slash included) is one only admins write.
    public static func protectedFolder(_ prefix: String) -> Bool {
        let lowered = prefix.lowercased()
        if lowered.hasPrefix(reservedPrefix) { return true }
        return lowered.split(separator: "/").contains { reservedFolders.contains(String($0)) }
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

    /// Whether the person may make a file in folder `prefix` (its slash included): not under a folder only admins write, unless they are one.
    public func makes(in prefix: String) -> Bool {
        writes(protected: KnowledgeName.protectedFolder(prefix))
    }

    public var admin: Bool {
        role == .known(.admin)
    }
}

/// Whose knowledge the page can show, as its title's card lists it: the company's and the person's own, then each of their channels in
/// the order they are listed; the one shown marked; each with how many files it holds where the counts are read (WIRE.md 4zw, AA5) and
/// it holds any, else nothing.
public struct KnowledgeScopes: Equatable, Sendable {
    public struct Item: Equatable, Identifiable, Sendable {
        public let id: String
        public let scope: KnowledgeScope
        public let title: String
        public let symbol: Symbol
        public let isCurrent: Bool
        public let value: String?
    }

    /// The company and the person's own, then the channels.
    public let groups: [[Item]]

    public init(channels: [Channel], current: KnowledgeScope, counts: KnowledgeCounts? = nil) {
        func item(_ scope: KnowledgeScope, _ title: String, _ symbol: Symbol) -> Item {
            let count = counts?.count(scope) ?? 0
            return Item(id: Self.id(scope), scope: scope, title: title, symbol: symbol, isCurrent: current == scope, value: count > 0 ? count.formatted() : nil)
        }
        let first = [item(.company, KnowledgeWords.company, .company), item(.mine, KnowledgeWords.mine, .lock)]
        let listed = channels.map { (channel: Channel) -> Item in item(.channel(channel.id), channel.name, .hash) }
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

/// One level of knowledge as its page lists it (WIRE.md 4zw, AA3): its folders first, each by its name, how many files it holds where it
/// holds any, and locked where the server says it is protected; then its files by name, each saying who changed it last and when.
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

    public init(folders: [KnowledgeLevel.Folder], files: [KnowledgeFile], now: Date, timeZone: TimeZone = .current) {
        let named = folders.map { (folder: KnowledgeLevel.Folder) -> Folder in
            let name = folder.path.split(separator: "/").last.map(String.init) ?? folder.path
            let detail = folder.fileCount > 0 ? KnowledgeWords.files(folder.fileCount) : nil
            return Folder(id: folder.path + "/", name: name, detail: detail, locked: folder.protected)
        }
        let shown = named.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }.map { (folder: Folder) -> Entry in .folder(folder) }
        let rows = files.map { (file: KnowledgeFile) -> Row in
            let name = file.path.split(separator: "/").last.map(String.init) ?? file.path
            let detail = KnowledgeWords.line(file, now: now, timeZone: timeZone)
            return Row(id: file.id, name: name, detail: detail, symbol: KnowledgeKind.symbol(file.path), locked: file.protected, file: file)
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
