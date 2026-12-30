import Foundation
import SailAPI
import SailDesign
import SailSession

/// Who made a skill's version, as a page names them: "You" for the person, else their name where the app holds one, else the name
/// the server gives with the version (WIRE.md 4zze AH2), else no one.
public struct SkillAuthors: Equatable, Sendable {
    public let me: String?
    public let names: [String: String]

    public init(me: String?, names: [String: String]) {
        self.me = me
        self.names = names
    }

    func name(_ id: String) -> String? {
        if id == me { return SkillFormWords.you }
        return names[id].flatMap { $0.isEmpty ? nil : $0 }
    }

    /// "Ada Lovelace · 3 d ago"; "3 d ago" where no one is named.
    func said(_ version: SkillVersion, now: Date) -> String {
        let when = Ago.said(now.timeIntervalSince(version.createdAt))
        let who = name(version.createdBy) ?? version.createdByName.flatMap { $0.isEmpty ? nil : $0 }
        return who.map { $0 + SkillFormWords.between + when } ?? when
    }
}

/// A skill's history (WIRE.md 4x): its versions newest first, each "Version 3" over who made it and when, the skill's current one
/// marked so; or that they are read, or could not be (the server's words, Try again where asking again may mend it).
public struct SkillHistory: Equatable, Sendable {
    public enum State: Equatable, Sendable {
        case reading
        case failed(String, mayTryAgain: Bool)
        case listed
    }

    public struct Row: Equatable, Identifiable, Sendable {
        public let id: Int
        public let title: String
        public let detail: String
        /// The skill's version now.
        public let current: Bool
    }

    public let state: State
    public let rows: [Row]

    /// Of `read`, the skill at version `current`, its makers named by `authors`, as of `now`.
    public init(_ read: PageRead<[SkillVersion]>?, current: Int?, authors: SkillAuthors, now: Date) {
        switch read {
        case nil, .reading?:
            (state, rows) = (.reading, [])
        case let .failed(error)?:
            (state, rows) = (.failed(SkillFormWords.refusal(error), mayTryAgain: error.mayTryAgain), [])
        case let .read(versions)?:
            state = .listed
            rows = versions.sorted { $0.version > $1.version }.map { (version: SkillVersion) -> Row in
                Row(id: version.version, title: SkillFormWords.version(version.version), detail: authors.said(version, now: now), current: version.version == current)
            }
        }
    }
}

/// One version of a skill opened from its history: "Version 2" over who made it and when, its name, line and text as they were then
/// (the text alone: the app's diff view draws the server's hunks, and the wire diffs no skill), and whether it may be rolled back to,
/// asked first in words that say which version it becomes. The skill's current version is not offered; nor to one who may not write it.
public struct SkillVersionPage: Equatable, Sendable {
    public let number: Int
    public let title: String
    public let detail: String
    public let name: String
    public let description: String?
    public let text: String
    public let rollsBack: Bool
    public let ask: String
    public let note: String

    public init(_ version: SkillVersion, current: Int?, may: SkillMay, authors: SkillAuthors, now: Date) {
        number = version.version
        title = SkillFormWords.version(version.version)
        detail = authors.said(version, now: now)
        name = version.name
        description = version.description.flatMap { $0.isEmpty ? nil : $0 }
        text = version.content
        rollsBack = may.writes && version.version != current
        ask = SkillFormWords.rollBackAsk(version.version)
        note = SkillFormWords.rollBackNote(current: current)
    }
}
