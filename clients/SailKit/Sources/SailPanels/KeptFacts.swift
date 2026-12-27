import Foundation
import SailAPI
import SailDesign

/// A checkpoint as a row of a thread's Kept says it (WIRE.md 4q): its label, or the words of the kind of point it is where it has
/// none (one kept before an agent's turn naming the agent where the server does, 4zt Y3), and when it was kept, as of now.
public struct CheckpointRow: Equatable, Identifiable, Sendable {
    public let id: String
    public let title: String
    public let when: String
    /// The person kept it (a manual checkpoint), not Sail.
    public let yours: Bool

    public init(_ checkpoint: Checkpoint, now: Date, timeZone: TimeZone) {
        id = checkpoint.id
        title = Self.title(checkpoint)
        when = CheckpointWords.when(checkpoint.createdAt, now: now, timeZone: timeZone)
        yours = checkpoint.kind == .known(.manual)
    }

    static func title(_ checkpoint: Checkpoint) -> String {
        if let label = checkpoint.label?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty { return label }
        switch checkpoint.kind {
        case .known(.autoPreTurn): return CheckpointWords.before(turnOf: checkpoint.agentName)
        case .known(.preRestore): return CheckpointWords.beforeRestore
        case .known(.manual), .unknown: return CheckpointWords.untitled
        }
    }
}

/// A thread's checkpoints as Kept lists them: the person's own first, then Sail's (before a turn, before a restore), each newest
/// first; Sail's folded past the first few, saying how many more there are, until the person shows them all.
public struct CheckpointList: Equatable, Sendable {
    /// How many of Sail's checkpoints show before Show more.
    public static let automaticShown = 3

    public let yours: [CheckpointRow]
    public let automatic: [CheckpointRow]
    /// How many of Sail's checkpoints are folded away.
    public let hidden: Int

    /// `checkpoints` as the server lists them, newest first.
    public init(_ checkpoints: [Checkpoint], showsAll: Bool = false, now: Date, timeZone: TimeZone = .current) {
        let rows = checkpoints.sorted { $0.createdAt > $1.createdAt }.map { (checkpoint: Checkpoint) -> CheckpointRow in
            CheckpointRow(checkpoint, now: now, timeZone: timeZone)
        }
        yours = rows.filter(\.yours)
        let sails = rows.filter { !$0.yours }
        let shown = showsAll ? sails.count : min(sails.count, Self.automaticShown)
        automatic = Array(sails.prefix(shown))
        hidden = sails.count - shown
    }

    /// Whether the thread has none.
    public var isEmpty: Bool {
        yours.isEmpty && automatic.isEmpty && hidden == 0
    }
}

/// One file's diff as its page says it (WIRE.md 4q): its name over the folder holding it, a summary of how it changed and since when,
/// and its hunks, each headed by the lines it spans, each line with its kind and its numbers before and now; or why there are no lines
/// to show: a binary file, one unchanged, or one over the server's size for a diff.
public struct DiffFacts: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case kept, added, deleted
        /// A kind this app does not know: drawn as a kept line.
        case other
    }

    public struct Line: Equatable, Identifiable, Sendable {
        /// Its place in the diff, counted across hunks.
        public let id: Int
        public let kind: Kind
        /// Its number in the base, and now; none where it is not there.
        public let old: Int?
        public let new: Int?
        public let text: String
        /// The line to VoiceOver: "Added, line 14: - Team: $20 per seat".
        public let said: String
    }

    public struct Hunk: Equatable, Identifiable, Sendable {
        public let id: Int
        /// The lines it spans now (before, for one that only removes): "Lines 12–19".
        public let head: String
        public let lines: [Line]
        /// The most digits a line number of it has: the room its numbers are right-aligned in.
        public let digits: Int
        /// Its line of the most characters, which a page measures once for the width every line of it takes.
        public let widest: Line?
    }

    public enum Body: Equatable, Sendable {
        case hunks([Hunk])
        /// No lines to show, in words: a binary file, or one unchanged.
        case none(String)
        /// Over the server's size for a diff, in its words: the page offers the file whole.
        case tooLarge(String)
    }

    public let name: String
    /// The folder holding it under the workspace, "" at its top.
    public let folder: String
    /// "Modified · 4 added · 2 removed · since the last commit"; nil for a file too large to diff.
    public let summary: String?
    public let body: Body

    /// `diff` as the server answered it; `since` the checkpoint's name it is against, where its base is a checkpoint.
    public init(_ diff: DocumentDiff, since checkpoint: String? = nil) {
        (name, folder) = Self.split(diff.path)
        var parts = [CheckpointWords.status(diff.status)]
        if diff.additions > 0 { parts.append(CheckpointWords.added(diff.additions)) }
        if diff.deletions > 0 { parts.append(CheckpointWords.removed(diff.deletions)) }
        let since = diff.base == DiffFacts.head ? CheckpointWords.sinceCommit : CheckpointWords.since(checkpoint)
        parts.append(since)
        summary = parts.joined(separator: " · ")
        if diff.binary {
            body = .none(CheckpointWords.binary)
        } else if diff.hunks.isEmpty {
            body = .none(CheckpointWords.unchanged(since))
        } else {
            body = .hunks(Self.hunks(diff.hunks))
        }
    }

    /// File `path`, refused a diff for its size in the server's `words`.
    public init(tooLarge path: String, words: String) {
        (name, folder) = Self.split(path)
        summary = nil
        body = .tooLarge(words)
    }

    /// A knowledge file's diff of one revision against another (WIRE.md 4zu), its hunks drawn as a workspace file's: "1 added · 2
    /// removed", the parts it holds alone; one with no lines changed said in words.
    public init(knowledge diff: KnowledgeDiff) {
        (name, folder) = Self.split(diff.path)
        var parts: [String] = []
        if diff.additions > 0 { parts.append(CheckpointWords.added(diff.additions)) }
        if diff.deletions > 0 { parts.append(CheckpointWords.removed(diff.deletions)) }
        summary = parts.isEmpty ? nil : parts.joined(separator: " · ")
        body = diff.hunks.isEmpty ? .none(KnowledgeWords.unchanged) : .hunks(Self.hunks(diff.hunks))
    }

    /// The base a diff against the last commit names.
    static let head = "HEAD"

    public static func split(_ path: String) -> (name: String, folder: String) {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        return (String(parts.last ?? ""), parts.dropLast().joined(separator: "/"))
    }

    private static func hunks(_ hunks: [DocumentDiff.Hunk]) -> [Hunk] {
        var next = 0
        var made: [Hunk] = []
        for (index, hunk) in hunks.enumerated() {
            var lines: [Line] = []
            var largest = 0
            var widest: (line: Line, count: Int)?
            for line in hunk.lines {
                let drawn = Self.line(line, id: next)
                lines.append(drawn)
                largest = max(largest, drawn.old ?? 0, drawn.new ?? 0)
                let count = drawn.text.count
                if count > widest?.count ?? -1 { widest = (drawn, count) }
                next += 1
            }
            made.append(Hunk(id: index, head: Self.head(of: hunk), lines: lines, digits: String(largest).count, widest: widest?.line))
        }
        return made
    }

    private static func line(_ line: DocumentDiff.Line, id: Int) -> Line {
        let kind: Kind = switch line.op {
        case .known(.context): .kept
        case .known(.add): .added
        case .known(.delete): .deleted
        case .unknown: .other
        }
        let number: Int? = if kind == .deleted { line.oldLine } else { line.newLine ?? line.oldLine }
        let said = CheckpointWords.said(kind, number: number, text: line.text)
        return Line(id: id, kind: kind, old: line.oldLine, new: line.newLine, text: line.text, said: said)
    }

    /// The lines a hunk spans now, or before where it holds none now.
    private static func head(of hunk: DocumentDiff.Hunk) -> String {
        let (start, count) = hunk.newCount > 0 ? (hunk.newStart, hunk.newCount) : (hunk.oldStart, hunk.oldCount)
        return CheckpointWords.lines(start, through: start + max(count, 1) - 1)
    }
}

extension ChannelThread.Computer {
    /// Whether the server keeps points of it to go back to: not of one on a person's own Mac (`runner_kind` `personal_mac`, WIRE.md 4zt
    /// Y4), whose points it refuses; a computer that names no runner is the server's own, which keeps them.
    public var keepsPoints: Bool {
        runnerKind != CompanyRunner.Kind.mac.rawValue
    }
}

/// The words of a thread's checkpoints and its files' diffs, each once.
public enum CheckpointWords {
    public static let title = "Restore points", yours = "Yours", automatic = "Automatic", row = "Restore points"
    /// Under Restore points on the computer's page, before the newest point's age.
    public static let savedBefore = "Saved before each agent turn"
    public static let keep = "Keep", keeping = "Keeping"
    public static let restore = "Restore", restoring = "Restoring", stopAndRestore = "Stop and restore"
    public static let delete = "Delete", deleting = "Deleting"
    public static let untitled = "Restore point", beforeTurn = "Before a turn", beforeRestore = "Before a restore"
    public static let empty = "No restore points yet."
    public static let restoreNote = "Restoring puts every file back to this point. Sail keeps the present first, so you can come back."
    public static let interruptNote = "Restoring now stops its turn. What it has written since this point is saved as “Before a restore”."
    public static let seeChanges = "See what changed since", openFile = "Open file", changedTitle = "Changed since"
    public static let nothingChanged = "Nothing changed since this point."
    public static let sinceCommit = "since the last commit"
    public static let binary = "Binary file"

    /// A file with no lines changed: "No changes since the last commit".
    public static func unchanged(_ since: String) -> String {
        "No changes \(since)"
    }

    /// A point kept before an agent's turn, by the agent's name where the server gives one: "Before Claude Code’s turn"; else
    /// "Before a turn".
    public static func before(turnOf agent: String?) -> String {
        guard let name = agent?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return beforeTurn }
        return "Before \(name)’s turn"
    }

    /// Show more, under Sail's checkpoints folded away: "Show 14 more".
    public static func showMore(_ count: Int) -> String {
        "Show \(count.formatted()) more"
    }

    /// When a checkpoint was kept: "40 min ago" today, else the day and time, "Yesterday at 16:12".
    public static func when(_ date: Date, now: Date, timeZone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        guard calendar.isDate(date, inSameDayAs: now), date <= now else { return EnvironmentWords.day(date, now: now, timeZone: timeZone) }
        return Ago.said(now.timeIntervalSince(date))
    }

    /// How many files changed since a point, after when it was kept: "12 files changed since", "1 file changed since", "Nothing
    /// changed since".
    public static func changed(_ count: Int) -> String {
        switch count {
        case 0: "Nothing changed since"
        case 1: "1 file changed since"
        default: "\(count.formatted()) files changed since"
        }
    }

    /// How many files at least changed since a point, where the server's list is partial: "12+ files changed since".
    public static func changed(atLeast count: Int) -> String {
        "\(count.formatted())+ files changed since"
    }

    /// A point's page under its title: "Saved 40 min ago".
    public static func kept(_ when: String) -> String {
        "Saved \(when)"
    }

    /// Who is working in the thread, over the choice to stop its turn and restore: "Claude Code is working".
    public static func working(_ agent: String) -> String {
        "\(agent) is working"
    }

    public static func since(_ checkpoint: String?) -> String {
        checkpoint.map { "since \($0)" } ?? "since the checkpoint"
    }

    public static func added(_ count: Int) -> String {
        "\(count.formatted()) added"
    }

    public static func removed(_ count: Int) -> String {
        "\(count.formatted()) removed"
    }

    static func status(_ status: Open<DocumentDiff.Status>) -> String {
        switch status {
        case .known(.added): "Added"
        case .known(.modified): "Modified"
        case .known(.deleted): "Deleted"
        case .known(.unchanged): "Unchanged"
        case .unknown: "Changed"
        }
    }

    /// A hunk's head: "Lines 12–19", or "Line 12" for one.
    static func lines(_ start: Int, through end: Int) -> String {
        start == end ? "Line \(start)" : "Lines \(start)–\(end)"
    }

    static func said(_ kind: DiffFacts.Kind, number: Int?, text: String) -> String {
        let how = switch kind {
        case .added: "Added"
        case .deleted: "Removed"
        case .kept, .other: "Unchanged"
        }
        let place = number.map { ", line \($0)" } ?? ""
        return "\(how)\(place): \(text)"
    }
}
