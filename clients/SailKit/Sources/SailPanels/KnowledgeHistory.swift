import Foundation
import SailAPI

/// A knowledge file's history as its page lists it (WIRE.md 4zw, AA1): its versions newest first, each by its author's mark (an agent's
/// square for an id the caller holds as an agent's, else a person's disc), its summary only where one was given, and who wrote it and
/// when. Each opens the diff against the version before it; the oldest kept has none to be diffed against. `capped` where the list is
/// exactly the ``KnowledgeRevisions/kept`` the server holds, so older versions may have gone.
public struct KnowledgeHistory: Equatable, Sendable {
    public enum Mark: Equatable, Sendable {
        case agent(String)
        case person(String)
    }

    public struct Row: Equatable, Identifiable, Sendable {
        /// Its revision.
        public let id: Int
        public let mark: Mark
        public let summary: String?
        public let detail: String
        /// The revision it is diffed against, nil for the oldest kept.
        public let before: Int?
        /// It is the file as it stands: nothing to restore.
        public let newest: Bool
    }

    public let rows: [Row]
    public let capped: Bool

    public init(_ versions: KnowledgeRevisions, agents: Set<String>, now: Date, timeZone: TimeZone = .current) {
        let listed = versions.revisions
        rows = listed.indices.map { (at: Int) -> Row in
            let version = listed[at]
            let name = version.authorName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let mark: Mark = agents.contains(version.authorID) ? .agent(name) : .person(name)
            let summary = version.summary.trimmingCharacters(in: .whitespacesAndNewlines)
            let detail = KnowledgeWords.said(by: name, at: version.createdAt, now: now, timeZone: timeZone)
            let before = at + 1 < listed.count ? listed[at + 1].revision : nil
            return Row(id: version.revision, mark: mark, summary: summary.isEmpty ? nil : summary, detail: detail, before: before, newest: at == 0)
        }
        capped = listed.count == KnowledgeRevisions.kept
    }
}
