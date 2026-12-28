import Foundation
import SailAPI

/// A knowledge file's history as its page lists it (WIRE.md 4zw, AA1): its versions newest first, each by its author's mark (an agent's
/// square or a person's disc, as the server says the author is, 4zy AC2), its summary only where one was given, and who wrote it and
/// when. Each opens the diff against the version before it, the oldest kept against nothing (revision 0, WIRE.md 4zy AC3): an added
/// file where it is the file's first. `capped` where the list is exactly the ``KnowledgeRevisions/kept`` the server holds, so older versions may have
/// gone.
public struct KnowledgeHistory: Equatable, Sendable {
    /// An author's mark: an agent's square, a person's disc, or none where the server named no one or a kind this app does not know
    /// (nothing is invented for them).
    public enum Mark: Equatable, Sendable {
        case agent(String)
        case person(String)
        case none
    }

    public struct Row: Equatable, Identifiable, Sendable {
        /// Its revision.
        public let id: Int
        public let mark: Mark
        public let summary: String?
        public let detail: String
        /// The revision it is diffed against: the one before it, 0 (nothing) for the oldest kept.
        public let before: Int
        /// It is the file as it stands: nothing to restore.
        public let newest: Bool
    }

    public let rows: [Row]
    public let capped: Bool

    /// The newest revision listed.
    public var newest: Int? {
        rows.first?.id
    }

    /// Whether the file is known at a newer revision than the history lists (`revision`, told since it was read): a version restored
    /// from it could write over a change the person has not seen.
    public func stale(at revision: Int?) -> Bool {
        guard let revision, let newest else { return false }
        return revision > newest
    }

    public init(_ versions: KnowledgeRevisions, now: Date, timeZone: TimeZone = .current) {
        let listed = versions.revisions
        rows = listed.indices.map { (at: Int) -> Row in
            let version = listed[at]
            let name = version.authorName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let mark = Self.mark(version.authorKind, name: name)
            let summary = version.summary.trimmingCharacters(in: .whitespacesAndNewlines)
            let detail = KnowledgeWords.said(by: name, at: version.createdAt, now: now, timeZone: timeZone)
            let before = at + 1 < listed.count ? listed[at + 1].revision : 0
            return Row(id: version.revision, mark: mark, summary: summary.isEmpty ? nil : summary, detail: detail, before: before, newest: at == 0)
        }
        capped = listed.count == KnowledgeRevisions.kept
    }

    private static func mark(_ kind: Open<KnowledgeRevisions.Revision.AuthorKind>, name: String) -> Mark {
        guard !name.isEmpty else { return .none }
        switch kind {
        case .known(.agent): return .agent(name)
        case .known(.person): return .person(name)
        case .unknown: return .none
        }
    }
}

/// A version's restore (WIRE.md 4zw AA2, 4zy AC1): version `revision` written back as the file's newest over `newest`, the revision the
/// person was shown as newest, so the server refuses (`409`) a write between rather than restore over it unseen: nothing is restored,
/// the notice says who changed it while they were looking, spanning the shown newest to the revision it is at, and it is not offered
/// again from where it was asked. Withheld before anything is sent while the file is known at a newer revision than shown (a round trip
/// saved; the server's precondition is the safety). One at a time, busy while it goes; any other refusal in the server's words.
public struct KnowledgeRestore: Equatable, Sendable {
    public enum Step: Equatable, Sendable {
        case ready
        case restoring
        case restored
    }

    /// What a restore sends: the version written back, over the revision shown as newest.
    public struct Ask: Equatable, Sendable {
        public let revision: Int
        public let over: Int
    }

    public let revision: Int
    public let newest: Int
    public private(set) var step = Step.ready
    public private(set) var notice: KnowledgeNotice?
    public private(set) var refusal: String?

    public init(revision: Int, newest: Int) {
        self.revision = revision
        self.newest = newest
    }

    /// Whether it may be asked, the file known at `seen` (the newest revision told since; nil for none): none on its way or done, no
    /// change told while the person looked, and the file not known past the newest shown.
    public func offered(seen: Int?) -> Bool {
        step == .ready && notice == nil && (seen ?? newest) <= newest
    }

    /// A restore asked: what it sends, the restore then busy; nil where it may not be asked.
    public mutating func send(seen: Int?) -> Ask? {
        guard offered(seen: seen) else { return nil }
        step = .restoring
        refusal = nil
        return Ask(revision: revision, over: newest)
    }

    public mutating func restored() {
        step = .restored
    }

    /// Refused for its revision, the file shown at `path`: nothing restored, and who changed it said, from the file read again (`now`,
    /// nil where it could not be read) and whether its words changed between (`changed`).
    public mutating func conflicted(_ conflict: KnowledgeConflict, path: String, now: KnowledgeFile?, changed: Bool?) {
        step = .ready
        notice = KnowledgeNotice.looking(conflict, shown: newest, path: path, now: now, changed: changed)
    }

    public mutating func refused(_ words: String) {
        step = .ready
        refusal = words
    }
}
