import Foundation
import SailAPI

/// Someone else's write the person was told of, where a write of theirs was refused for its revision: what is said, who wrote (by name
/// where the server gives one), the revisions their change spans, from the one the person was shown to the one the file is at, whether
/// it changed the file's words (See their change is offered only then), and where the file is now, where it was read again.
public struct KnowledgeNotice: Equatable, Sendable {
    public let words: String
    public let who: String?
    public let from: Int
    public let to: Int
    public let changesWords: Bool
    public let now: String?

    init(words: String, who: String?, from: Int, to: Int, changesWords: Bool = true, now: String? = nil) {
        self.words = words
        self.who = who
        self.from = from
        self.to = to
        self.changesWords = changesWords
        self.now = now
    }

    /// Someone else's write between the revision the person was shown (`shown`, the file then at `path`) and their restore or rename
    /// (WIRE.md 4zy, AC1, AC6), said from the file read again since (`now`): moved or renamed where its path is another, else changed;
    /// its words changed where the diff between says so (`changed`; where that could not be read, See their change is offered and the
    /// diff says what it can). Nothing is guessed where the file was not read again.
    static func looking(_ conflict: KnowledgeConflict, shown: Int, path: String, now: KnowledgeFile?, changed: Bool?) -> KnowledgeNotice {
        let who = conflict.updatedByName
        let moved = now.map(\.path).flatMap { (at: String) -> String? in at.utf8.elementsEqual(path.utf8) ? nil : at }
        let words = moved.map { (at: String) -> String in KnowledgeWords.moved(by: who, from: path, to: at) } ?? KnowledgeWords.changedWhileLooking(who)
        return KnowledgeNotice(words: words, who: who, from: shown, to: conflict.currentRevision, changesWords: changed ?? true, now: now?.path)
    }
}

/// The editor of one knowledge file (WIRE.md 4zu): the words it was read as, exactly as stored (``Endpoint/exactKnowledgeFile(_:)``,
/// WIRE.md 4zw AA6), at which revision (0 for a file not there yet); what the person typed (whether they typed is a flag, never a
/// compare of the whole text); and where a save stands. A save sends the words whole, so every byte the person did not touch goes back
/// as it was read, and the revision they were read at, so someone else's write between is never written over unseen: the server refuses
/// it (`409`), the person's words stay, and the notice says who changed it, with their change to see.
public struct KnowledgeDraft: Equatable, Sendable {
    public enum Step: Equatable, Sendable {
        case editing
        case saving
    }

    /// What a save sends: the whole words, over a revision.
    public struct Write: Equatable, Sendable {
        public let content: String
        public let over: Int

        public init(content: String, over: Int) {
            self.content = content
            self.over = over
        }
    }

    public let scope: KnowledgeScope
    public let path: String
    /// The file's id, once there is a file.
    public private(set) var file: String?
    public private(set) var revision: Int
    public private(set) var original: String
    /// What the person typed; setting it marks the draft changed.
    public var text: String {
        didSet {
            guard !oldValue.utf8.elementsEqual(text.utf8) else { return }
            version += 1
            if !edited { edited = true }
        }
    }
    /// How many times the words were changed: a save remembers the count it sent at, so words typed while it is on its way stay
    /// unsaved when it lands.
    private var version = 0
    /// The words a save on its way sent, and the count they were sent at.
    private var sent: Sent?

    private struct Sent: Equatable, Sendable {
        let text: String
        let version: Int
    }
    /// The person typed since the last read or save.
    public private(set) var edited = false
    public private(set) var step = Step.editing
    public private(set) var notice: KnowledgeNotice?
    /// The server's words, or the editor's, for a save that did not take otherwise.
    public private(set) var refusal: String?

    /// A file read exactly at `revision`, `content` its stored words; or a new one (revision 0, no words).
    public init(scope: KnowledgeScope, path: String, file: String? = nil, revision: Int = 0, content: String = "") {
        self.scope = scope
        self.path = path
        self.file = file
        self.revision = revision
        original = content
        text = content
    }

    /// The person typed in an editor that keeps the words itself (the rich editor): marked changed, the words given at the save.
    public mutating func touch() {
        version += 1
        if !edited { edited = true }
    }

    /// The editor's undo came back to a step: where its words are the file's bytes as last read or saved, nothing is left to save.
    /// Asked only when an undo or a redo lands, so no keystroke compares the whole text.
    public mutating func returned(to words: String) {
        guard step == .editing, words.utf8.elementsEqual(original.utf8) else { return }
        text = words
        edited = false
    }

    /// The person typed something.
    public var changed: Bool {
        edited
    }

    /// A save may be asked: something changed, or a new file is made, and none is on its way.
    public var saves: Bool {
        step == .editing && (edited || file == nil)
    }

    /// A save asked: what it sends, or nil where none may be asked or the words are the file's own bytes (unchanged is the same UTF-8,
    /// never text that only reads the same).
    public mutating func save() -> Write? {
        guard saves else { return nil }
        refusal = nil
        if file != nil, text.utf8.elementsEqual(original.utf8) {
            edited = false
            return nil
        }
        step = .saving
        sent = Sent(text: text, version: version)
        return Write(content: text, over: notice?.to ?? revision)
    }

    /// The save took: the words it sent are what the file holds now, at its new revision; words typed since it was sent stay
    /// changed, to be sent next.
    public mutating func saved(_ saved: KnowledgeFile) {
        let held = sent ?? Sent(text: text, version: version)
        (file, revision, original, step, notice) = (saved.id, saved.revision, held.text, .editing, nil)
        edited = version != held.version
        sent = nil
    }

    /// The save was refused for its revision: the person's words stay; the notice says who wrote, where there is a file to diff.
    public mutating func conflicted(_ conflict: KnowledgeConflict) {
        step = .editing
        sent = nil
        guard file != nil else {
            refusal = conflict.error.message
            return
        }
        let who = conflict.updatedByName
        notice = KnowledgeNotice(words: KnowledgeWords.changedWhileEditing(who), who: who, from: revision, to: conflict.currentRevision)
    }

    /// The save was refused otherwise, in `words`.
    public mutating func refused(_ words: String) {
        step = .editing
        sent = nil
        refusal = words
    }
}

extension KnowledgeDraft {
    /// The largest file, in stored bytes, the phone opens to edit: past it a phone's text view is slow to type in.
    public static let largest = 512 * 1024

    /// Whether `file` is small enough for the phone to edit.
    public static func edits(_ file: KnowledgeFile) -> Bool {
        file.sizeBytes <= largest
    }

    /// Why `read` is not opened to edit, or nil where it is: only an exact, whole read (WIRE.md 4zw, AA6) of a file within ``largest``.
    /// A windowed read drops the final line break and joins CRLF as LF, and a truncated one is not all of it: either saved whole would
    /// rewrite bytes the person never saw.
    public static func refusal(opening read: KnowledgeRead) -> String? {
        if !edits(read.file) { return KnowledgeWords.tooLargeToEdit }
        guard read.raw, !read.truncated else { return KnowledgeWords.notExact }
        return nil
    }
}

/// A row to add to the end of a table (WIRE.md 4zw, AA8): one value a column of its header, in the header's order, each as typed; sent
/// once anything but spaces is typed, busy while it goes, the server's words kept where it is refused (and let go once typed again).
public struct KnowledgeRowDraft: Equatable, Sendable {
    public enum Step: Equatable, Sendable {
        case editing
        case saving
        case added
    }

    public let columns: [String]
    public var values: [String] {
        didSet { if values != oldValue { refusal = nil } }
    }
    public private(set) var step = Step.editing
    public private(set) var refusal: String?

    public init(columns: [String]) {
        self.columns = columns
        values = Array(repeating: "", count: columns.count)
    }

    /// Something is typed and nothing is on its way.
    public var saves: Bool {
        step == .editing && values.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    /// The rows a save sends, the draft then busy; nil where none may be sent.
    public mutating func send() -> [[String]]? {
        guard saves else { return nil }
        step = .saving
        refusal = nil
        return [values]
    }

    public mutating func added() {
        step = .added
    }

    public mutating func refused(_ words: String) {
        step = .editing
        refusal = words
    }
}

/// A knowledge file's rename, asked by its name in its folder (WIRE.md 4zw, AA2): the name typed, the path it makes there (``KnowledgeName``
/// rules, the file's own kind kept where it names none), sent only where that is a new path the server would take, over the revision the
/// person was shown; busy while it goes; the server's words kept where it is refused, and let go once typed again. Refused for its
/// revision (4zy, AC6), the notice says who changed the file while the person was looking and where it is now, until the next rename is
/// sent; the draft takes the file as read again (``reread(_:)``), its path and revision, the name typed kept, in the folder it is in now
/// (which the notice says); until it has, no rename is sent.
public struct KnowledgeRenameDraft: Equatable, Sendable {
    public enum Step: Equatable, Sendable {
        case editing
        case saving
    }

    /// What a rename sends: the new path, over the revision the person was shown.
    public struct Ask: Equatable, Sendable {
        public let path: String
        public let over: Int
    }

    /// The file's path and revision as the person was last shown them.
    public private(set) var path: String
    public private(set) var revision: Int
    public let admin: Bool
    public var typed: String {
        didSet { if typed != oldValue { refusal = nil } }
    }
    public private(set) var step = Step.editing
    public private(set) var notice: KnowledgeNotice?
    /// Refused for its revision, the file is not read again yet: nothing is sent until it is.
    public private(set) var awaitsReread = false
    private var refusal: String?

    public init(path: String, revision: Int, admin: Bool) {
        self.path = path
        self.revision = revision
        self.admin = admin
        typed = Self.leaf(path)
    }

    private static func leaf(_ path: String) -> String {
        path.split(separator: "/").last.map(String.init) ?? path
    }

    /// The folder it stays in, its slash included; "" at the top.
    public var folder: String {
        guard let slash = path.lastIndex(of: "/") else { return "" }
        return String(path[...slash])
    }

    /// The name typed as a path in its folder: a name with no kind keeps the file's own (never ".md" put on a table), a name that starts
    /// with a dot is kept as typed.
    private var checked: KnowledgeName.Checked {
        let own = KnowledgeName.kind(of: path)
        return KnowledgeName.check(typed, under: folder, admin: admin, adding: own.isEmpty ? nil : own, keepsDotfiles: true)
    }

    /// The new path the name makes, where it is one the server would take and the file is read as it is.
    public var target: String? {
        guard !awaitsReread, case let .path(made) = checked, made != path else { return nil }
        return made
    }

    /// What is said under the field: the server's refusal, or why the name cannot be one; nil for nothing.
    public var note: String? {
        if let refusal { return refusal }
        if case let .refused(words) = checked { return words }
        return nil
    }

    /// What a rename sends, the draft then busy; nil where none may be sent.
    public mutating func send() -> Ask? {
        guard step == .editing, let made = target else { return nil }
        step = .saving
        refusal = nil
        notice = nil
        return Ask(path: made, over: revision)
    }

    public mutating func refused(_ words: String) {
        step = .editing
        refusal = words
    }

    /// Refused for its revision: who changed it said, from the file read again (`now`, nil where it could not be read) and whether its
    /// words changed between (`changed`); the name typed kept, and the file taken as read again, or awaited.
    public mutating func conflicted(_ conflict: KnowledgeConflict, now: KnowledgeFile?, changed: Bool?) {
        step = .editing
        notice = KnowledgeNotice.looking(conflict, shown: revision, path: path, now: now, changed: changed)
        if let now { reread(now) } else { awaitsReread = true }
    }

    /// The file read again: its path and revision are what a rename goes from now; the name typed stays, in the folder it is in now; a
    /// name not typed follows the file's own.
    public mutating func reread(_ file: KnowledgeFile) {
        if typed == Self.leaf(path) { typed = Self.leaf(file.path) }
        path = file.path
        revision = file.revision
        awaitsReread = false
    }
}
