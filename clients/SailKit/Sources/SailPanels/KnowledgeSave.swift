import Foundation
import SailAPI

/// How the server's read of a knowledge file stands to the bytes it keeps (sail-plan/BACKEND-GAPS.md AA6): every read splits the file
/// on line breaks and joins the lines with `\n`, its final line break dropped. A read whose UTF-8 count is the file's `size_bytes` is the
/// file exactly; one that is not is the file's lines alone, and a save of it whole would rewrite bytes the person never touched (the
/// final line break, CRLF). What the stored lines are joined by is told from the difference where it says so plainly.
public enum KnowledgeBytes: Equatable, Sendable {
    /// The read is the file, byte for byte.
    case exact
    /// The read is the file's lines, which the file joins by `lineBreak`.
    case lines(lineBreak: String)

    /// How `content`, read whole, stands to a file of `sizeBytes`.
    public init(content: String, sizeBytes: Int) {
        let read = content.utf8.count
        guard read != sizeBytes else {
            self = .exact
            return
        }
        let breaks = content.utf8.reduce(0) { (count: Int, byte: UInt8) -> Int in byte == 10 ? count + 1 : count }
        let more = sizeBytes - read
        let crlf = more != 1 && breaks > 0 && (more == breaks || more == breaks + 2)
        self = .lines(lineBreak: crlf ? "\r\n" : "\n")
    }
}

/// The smallest run of whole lines a save by `old_text` + `new_text` (WIRE.md 4zu) can replace to make `edited` of `original` (both
/// as the server reads them, lines joined by `\n`): the lines that changed, and where lines were only added or taken away a line
/// beside them, so the text replaced is never empty; widened a line at a time, before then after, until the text replaced occurs exactly
/// once in the file (its lines joined by `lineBreak`), as the server asks. None where nothing changed, or where no run is unique.
public struct KnowledgeSpan: Equatable, Sendable {
    public let old: String
    public let new: String

    public enum Found: Equatable, Sendable {
        case unchanged
        case span(KnowledgeSpan)
        case notUnique
    }

    public init(old: String, new: String) {
        self.old = old
        self.new = new
    }

    public static func find(from original: String, to edited: String, lineBreak: String = "\n") -> Found {
        let before = original.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let after = edited.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var head = 0
        while head < before.count, head < after.count, before[head].utf8.elementsEqual(after[head].utf8) { head += 1 }
        var tail = 0
        while tail < before.count - head, tail < after.count - head, before[before.count - 1 - tail].utf8.elementsEqual(after[after.count - 1 - tail].utf8) { tail += 1 }
        if head == before.count, head == after.count { return .unchanged }
        let file = before.joined(separator: lineBreak)
        var widenBefore = true
        while true {
            let removed = Array(before[head ..< (before.count - tail)])
            let added = Array(after[head ..< (after.count - tail)])
            let empty = removed.isEmpty || added.isEmpty
            let old = removed.joined(separator: lineBreak)
            if !empty, !old.isEmpty, occurrences(of: old, in: file) == 1 {
                return .span(KnowledgeSpan(old: old, new: added.joined(separator: lineBreak)))
            }
            let canBefore = head > 0, canAfter = tail > 0
            guard canBefore || canAfter else { return .notUnique }
            if canBefore, widenBefore || !canAfter { head -= 1 } else { tail -= 1 }
            widenBefore.toggle()
        }
    }

    /// How many times `part` stands in `whole`, overlapping ones counted.
    static func occurrences(of part: String, in whole: String) -> Int {
        var count = 0
        var from = whole.startIndex
        while let found = whole.range(of: part, options: .literal, range: from ..< whole.endIndex) {
            count += 1
            if count > 1 { return count }
            from = whole.index(after: found.lowerBound)
        }
        return count
    }
}

/// The raw editor of one knowledge file (WIRE.md 4zu): what it was read as, at which revision (0 for a file not there yet) and how the
/// read stands to the stored bytes; what the person typed (whether they typed is a flag, never a compare of the whole text); and where
/// a save stands. A save sends the revision the words were read at, so someone else's write between is never written over unseen: the
/// server refuses it (`409`), the person's words stay, and the notice says who changed it, with their change to see. A read that is the
/// file exactly is saved whole; one that is not is saved only by the changed lines (``KnowledgeSpan``), never whole, and where those
/// cannot be placed safely the save is refused here, the words kept.
public struct KnowledgeDraft: Equatable, Sendable {
    /// Someone else's write the person was told of.
    public struct Notice: Equatable, Sendable {
        public let words: String
        /// Who wrote, by name where the server gives one.
        public let who: String?
        /// The revisions their change spans: from the one the person read to the one the file is at.
        public let from: Int
        public let to: Int
    }

    public enum Step: Equatable, Sendable {
        case editing
        case saving
    }

    /// What a save sends: the whole words, or the changed lines alone, over a revision.
    public enum Write: Equatable, Sendable {
        case whole(content: String, over: Int)
        case lines(KnowledgeSpan, over: Int)
    }

    public let scope: KnowledgeScope
    public let path: String
    /// The file's id, once there is a file.
    public private(set) var file: String?
    public private(set) var revision: Int
    public private(set) var original: String
    public private(set) var bytes: KnowledgeBytes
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
    public private(set) var notice: Notice?
    /// The server's words, or the editor's, for a save that did not take otherwise.
    public private(set) var refusal: String?

    /// A file read at `revision`, `content` its words as the server read them and `sizeBytes` its stored size; or a new one (revision
    /// 0, no words), which is saved whole.
    public init(scope: KnowledgeScope, path: String, file: String? = nil, revision: Int = 0, content: String = "", sizeBytes: Int? = nil) {
        self.scope = scope
        self.path = path
        self.file = file
        self.revision = revision
        original = content
        text = content
        bytes = sizeBytes.map { KnowledgeBytes(content: content, sizeBytes: $0) } ?? .exact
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

    /// A save asked: what it sends, or nil where none may be asked, the words are the file's own bytes (unchanged is the same UTF-8,
    /// never text that only reads the same), or its lines cannot be placed (said in ``refusal``).
    public mutating func save() -> Write? {
        guard saves else { return nil }
        refusal = nil
        let over = notice?.to ?? revision
        switch bytes {
        case .exact:
            if file != nil, text.utf8.elementsEqual(original.utf8) {
                edited = false
                return nil
            }
            step = .saving
            sent = Sent(text: text, version: version)
            return .whole(content: text, over: over)
        case let .lines(lineBreak):
            switch KnowledgeSpan.find(from: original, to: text, lineBreak: lineBreak) {
            case let .span(span):
                step = .saving
                sent = Sent(text: text, version: version)
                return .lines(span, over: over)
            case .unchanged:
                edited = false
                return nil
            case .notUnique:
                refusal = KnowledgeWords.notPlaced
                return nil
            }
        }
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
        notice = Notice(words: KnowledgeWords.changedWhileEditing(who), who: who, from: revision, to: conflict.currentRevision)
    }

    /// The save was refused otherwise, in `words`.
    public mutating func refused(_ words: String) {
        step = .editing
        sent = nil
        refusal = words
    }
}
