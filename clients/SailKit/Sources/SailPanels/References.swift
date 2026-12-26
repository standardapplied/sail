import Foundation
import SailAPI
import SailDesign
import SailSession

/// A thing a composer's `@` list offers to refer to (WIRE.md 4zg): the reference a pick sends, the words its row shows with the typed
/// words in them marked, the line under them, and the artifact's kind where it is one, for its glyph.
public struct ReferenceOption: Equatable, Sendable, Identifiable {
    public let ref: MessageRef
    public let title: String
    /// Where the typed words stand in ``title``.
    public let marks: [Range<String.Index>]
    public let detail: String?
    public let artifactKind: Artifact.Kind?
    /// A quiet word at the row's end: a file changed in the thread's work.
    public let note: String?

    public init(
        ref: MessageRef, title: String, marks: [Range<String.Index>] = [], detail: String? = nil, artifactKind: Artifact.Kind? = nil, note: String? = nil
    ) {
        self.ref = ref
        self.title = title
        self.marks = marks
        self.detail = detail
        self.artifactKind = artifactKind
        self.note = note
    }

    public var id: String {
        ref.kind.rawValue + ":" + ref.id
    }
}

/// A file of the thread's computer that the list offers (its path in the workspace), and whether it changed in this thread's work.
public struct ReferenceFile: Equatable, Sendable {
    public let path: String
    public let changed: Bool

    public init(path: String, changed: Bool = false) {
        self.path = path
        self.changed = changed
    }
}

/// What the list can say of the thread's files: nothing (the person is not the thread's owner, the thread has no computer, or no
/// reader is joined yet), the computer stopped (its owner may start it, and is starting it), being read, found, or not read.
public enum ReferenceFiles: Equatable, Sendable {
    case absent
    case stopped(starting: Bool)
    case reading
    case found([ReferenceFile])
    case failed(String)
}

/// One group of the `@` list below its people and agents: its kind, which names its head, and what it holds.
public struct ReferenceGroup: Equatable, Sendable, Identifiable {
    public enum Kind: String, CaseIterable, Sendable {
        /// The thread's own artifacts, newest first, while nothing is typed.
        case inThread
        case artifacts, threads, files, skills
        /// The search of artifacts and threads, while it failed: one line for both, as one request asks for both.
        case search
    }

    public enum State: Equatable, Sendable {
        case rows([ReferenceOption])
        /// Being read: as many skeleton rows as stand for it.
        case loading(Int)
        /// Not read, in the server's words.
        case failed(String)
        /// The thread's computer is stopped and the person owns it: they may start it to attach files.
        case startComputer(starting: Bool)
    }

    public let kind: Kind
    public let state: State

    public init(kind: Kind, state: State) {
        self.kind = kind
        self.state = state
    }

    public var id: Kind {
        kind
    }

    /// Its rows, none while it loads or failed.
    public var options: [ReferenceOption] {
        if case let .rows(rows) = state { rows } else { [] }
    }
}

/// What the `@` list is drawn from, apart from its people and agents: what is typed after the `@`, the thread it is written in (none on
/// a new thread's page), what the store holds of the thread's artifacts and the company's skills, what the search found, the files
/// the thread's computer offers, and how many references the words hold already.
public struct ReferenceFacts: Equatable, Sendable {
    public var typed: String
    public var thread: String?
    /// The thread's artifacts as held, newest changed first; nil while they are read.
    public var threadArtifacts: [Artifact]?
    public var threadArtifactsFailed: String?
    /// What the search shows (``SearchModel/shown``), whether it is for what is typed now, whether one is under way, and why the last failed.
    public var search: SearchModel.Results?
    public var searchCurrent: Bool
    public var searching: Bool
    public var searchFailed: String?
    public var skills: PageRead<[Skill]>?
    /// The person's own skills, where the list may offer them (a thread they own and direct alone, or a new one); nil elsewhere.
    public var personalSkills: PageRead<[Skill]>?
    public var files: ReferenceFiles
    public var held: Int

    public init(
        typed: String, thread: String? = nil, threadArtifacts: [Artifact]? = nil, threadArtifactsFailed: String? = nil, search: SearchModel.Results? = nil,
        searchCurrent: Bool = false, searching: Bool = false, searchFailed: String? = nil, skills: PageRead<[Skill]>? = nil,
        personalSkills: PageRead<[Skill]>? = nil, files: ReferenceFiles = .absent, held: Int = 0
    ) {
        self.typed = typed
        self.thread = thread
        self.threadArtifacts = threadArtifacts
        self.threadArtifactsFailed = threadArtifactsFailed
        self.search = search
        self.searchCurrent = searchCurrent
        self.searching = searching
        self.searchFailed = searchFailed
        self.skills = skills
        self.personalSkills = personalSkills
        self.files = files
        self.held = held
    }
}

/// The `@` list's groups of things (WIRE.md 4zg), one pure function of what is held, so a list drawn again is the same list:
///
/// - Nothing typed: "In this thread", the thread's own artifacts, newest first, ``inThreadFew`` of them.
/// - Typed: Artifacts, Threads, Files and Skills, in that order, ``few`` of each, the typed words marked as Search marks them. The
///   thread's own artifacts that match stand first among the artifacts, at once; the search's (asked from two characters, scoped to
///   the thread's channel, as the server expands no artifact or thread of another channel) follow, the thread itself left out of the
///   threads. The skills are the person's own, where offered, then the company's, matched here by name and slug at any length; a
///   person's skill whose slug a company skill has too is left out, as the company's wins that slug (WIRE.md 4x).
/// - A group being read is skeleton rows; one not read says so in one line and leaves the others standing; a group with nothing
///   to offer is not drawn.
/// - Once the words hold ``MessageRef/most`` references, no group is offered: ``isFull`` says why.
public enum ReferenceListing {
    /// How many rows a group shows; the thread's own artifacts while nothing is typed, fewer, so the line under them stays in sight.
    public static let few = 3, inThreadFew = 2
    /// The skeleton rows a group being read stands as.
    public static let waiting = 2

    public static func isFull(_ facts: ReferenceFacts) -> Bool {
        facts.held >= MessageRef.most
    }

    public static func groups(_ facts: ReferenceFacts) -> [ReferenceGroup] {
        guard !isFull(facts) else { return [] }
        let typed = facts.typed.trimmingCharacters(in: .whitespaces)
        guard !typed.isEmpty else { return inThread(facts).map { [$0] } ?? [] }
        var groups: [ReferenceGroup] = []
        let found = searched(facts, typed: typed)
        if let failed = found.failed {
            let own = artifacts(facts, typed: typed, hits: [])
            if !own.isEmpty { groups.append(ReferenceGroup(kind: .artifacts, state: .rows(own))) }
            groups.append(ReferenceGroup(kind: .search, state: .failed(failed)))
        } else {
            let own = artifacts(facts, typed: typed, hits: found.artifacts)
            if found.waiting, own.isEmpty {
                groups.append(ReferenceGroup(kind: .artifacts, state: .loading(waiting)))
            } else if !own.isEmpty {
                groups.append(ReferenceGroup(kind: .artifacts, state: .rows(own)))
            }
            if found.waiting {
                groups.append(ReferenceGroup(kind: .threads, state: .loading(1)))
            } else if !found.threads.isEmpty {
                groups.append(ReferenceGroup(kind: .threads, state: .rows(found.threads)))
            }
        }
        if let files = files(facts, typed: typed) { groups.append(files) }
        if let skills = skills(facts, typed: typed) { groups.append(skills) }
        return groups
    }

    /// The thread's own artifacts while nothing is typed; none on a new thread, or where it has none.
    private static func inThread(_ facts: ReferenceFacts) -> ReferenceGroup? {
        guard facts.thread != nil else { return nil }
        if let failed = facts.threadArtifactsFailed, facts.threadArtifacts == nil { return ReferenceGroup(kind: .inThread, state: .failed(failed)) }
        guard let held = facts.threadArtifacts else { return ReferenceGroup(kind: .inThread, state: .loading(waiting)) }
        let rows = held.prefix(inThreadFew).map { option($0, typed: "") }
        return rows.isEmpty ? nil : ReferenceGroup(kind: .inThread, state: .rows(rows))
    }

    /// The search's artifacts and threads for `typed`: what it found, whether it is still to answer with nothing to show meanwhile,
    /// and its failure's words. Under two characters it asks nothing, and finds nothing.
    private static func searched(_ facts: ReferenceFacts, typed: String) -> (artifacts: [SearchArtifact], threads: [ReferenceOption], waiting: Bool, failed: String?) {
        guard typed.unicodeScalars.count >= SearchModel.least else { return ([], [], false, nil) }
        if let failed = facts.searchFailed, !facts.searching { return ([], [], false, failed) }
        // While a new query is read, what the last one found stays, as on the search page; only a first one waits with nothing.
        guard let shown = facts.search else { return ([], [], true, nil) }
        let query = shown.key.query
        let threads = shown.threads.filter { $0.id != facts.thread }.prefix(few).map { thread in
            let title = Shown(thread.title, otherwise: ThreadWords.untitled).text
            return ReferenceOption(
                ref: MessageRef(kind: .known(.thread), id: thread.id, label: label(title)), title: title, marks: SearchMarks.ranges(in: title, query: query),
                detail: "# " + Shown(thread.channelName, otherwise: "").text
            )
        }
        return (shown.artifactHits, Array(threads), false, nil)
    }

    /// The thread's own artifacts that match `typed`, then the search's `hits` not among them, ``few`` in all.
    private static func artifacts(_ facts: ReferenceFacts, typed: String, hits: [SearchArtifact]) -> [ReferenceOption] {
        let own = (facts.threadArtifacts ?? []).filter { matches($0.title, typed) || matches($0.filename, typed) }
        let ids = Set(own.map(\.id))
        let mine = own.map { option($0, typed: typed) }
        let found = hits.filter { !ids.contains($0.id) }.map { hit in
            option(id: hit.id, title: hit.title, kind: hit.kind, typed: typed, place: hit.threadID == facts.thread ? nil : hit.channelName.map { "# " + $0 })
        }
        return Array((mine + found).prefix(few))
    }

    private static func option(_ artifact: Artifact, typed: String) -> ReferenceOption {
        option(id: artifact.id, title: artifact.title, kind: artifact.kind, typed: typed, place: nil)
    }

    private static func option(id: String, title raw: String, kind: Open<Artifact.Kind>, typed: String, place: String?) -> ReferenceOption {
        let title = Shown(raw).text
        let detail = [ArtifactWords.name(of: kind), place].compactMap(\.self).joined(separator: " · ")
        let known: Artifact.Kind = if case let .known(known) = kind { known } else { .file }
        return ReferenceOption(
            ref: MessageRef(kind: .known(.artifact), id: id, label: label(title)), title: title, marks: SearchMarks.ranges(in: title, query: typed), detail: detail,
            artifactKind: known
        )
    }

    /// The thread's files that match `typed`, by any part of their path; none while the list offers no files.
    private static func files(_ facts: ReferenceFacts, typed: String) -> ReferenceGroup? {
        switch facts.files {
        case .absent: return nil
        case let .stopped(starting): return ReferenceGroup(kind: .files, state: .startComputer(starting: starting))
        case .reading: return ReferenceGroup(kind: .files, state: .loading(waiting))
        case let .failed(words): return ReferenceGroup(kind: .files, state: .failed(words))
        case let .found(files):
            let rows = files.filter { matches($0.path, typed) }.prefix(few).map { file in
                let parts = file.path.split(separator: "/").map(String.init)
                let name = parts.last ?? file.path
                let folder = parts.dropLast().joined(separator: "/")
                return ReferenceOption(
                    ref: MessageRef(kind: .known(.file), id: file.path, label: label(name)), title: name, marks: SearchMarks.ranges(in: name, query: typed),
                    detail: folder.isEmpty ? nil : folder, note: file.changed ? ReferenceWords.changed : nil
                )
            }
            return rows.isEmpty ? nil : ReferenceGroup(kind: .files, state: .rows(Array(rows)))
        }
    }

    /// The person's own skills, where offered, then the company's, whose name or slug holds `typed`, a person's skill of a slug the
    /// company has too left out; a skill is sent by its id (WIRE.md 4zg), which the server finds among the person's own and the
    /// company's. Being read while either list is; a list that could not be read leaves its skills out and the other's offered, and
    /// only both unread is said. None while the company's were never asked (the store asks nothing offline).
    private static func skills(_ facts: ReferenceFacts, typed: String) -> ReferenceGroup? {
        guard let company = facts.skills else { return nil }
        let personal = facts.personalSkills
        if company == .reading || personal == .reading { return ReferenceGroup(kind: .skills, state: .loading(1)) }
        if let failed = company.failure, personal?.value == nil { return ReferenceGroup(kind: .skills, state: .failed(failed.description)) }
        let companySkills = company.value ?? []
        let taken = Set(companySkills.map(\.slug))
        let yours = (personal?.value ?? []).filter { !taken.contains($0.slug) }
        var offered: [(skill: Skill, detail: String)] = yours.map { (skill: Skill) in (skill, ReferenceWords.yourSkill) }
        offered += companySkills.map { (skill: Skill) in (skill, ReferenceWords.companySkill) }
        let matching = offered.filter { matches($0.skill.name, typed) || matches($0.skill.slug, typed) }
        let rows = matching.prefix(few).map { (offer: (skill: Skill, detail: String)) -> ReferenceOption in
            skillOption(offer.skill, detail: offer.detail, typed: typed)
        }
        return rows.isEmpty ? nil : ReferenceGroup(kind: .skills, state: .rows(Array(rows)))
    }

    private static func skillOption(_ skill: Skill, detail: String, typed: String) -> ReferenceOption {
        let name = Shown(skill.name, otherwise: skill.slug).text
        return ReferenceOption(
            ref: MessageRef(kind: .known(.skill), id: skill.id, label: label(name)), title: name, marks: SearchMarks.ranges(in: name, query: typed),
            detail: detail
        )
    }

    /// Whether `text` holds `typed`, case and accents aside.
    static func matches(_ text: String, _ typed: String) -> Bool {
        text.range(of: typed, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    }

    /// `words` as a reference's label, as the server takes it (`MessageRefs.cleanLabel`, which refuses the whole message otherwise):
    /// one line, every control character a space, its ends trimmed, and at most ``MessageRef/longestLabel`` UTF-16 units (Java's
    /// `String.length()`), cut between characters, never inside one. A label left blank the server drops, and keeps the reference.
    public static func label(_ words: String) -> String {
        var line = String.UnicodeScalarView()
        for scalar in words.unicodeScalars {
            let breaks = scalar.properties.generalCategory == .control || CharacterSet.newlines.contains(scalar)
            line.append(breaks ? " " : scalar)
        }
        var kept = ""
        var units = 0
        for character in String(line).trimmingCharacters(in: .whitespaces) {
            units += character.utf16.count
            guard units <= MessageRef.longestLabel else { break }
            kept.append(character)
        }
        return kept.trimmingCharacters(in: .whitespaces)
    }
}

/// What the `@` list says of its things, the Mac's and the phone's alike.
public enum ReferenceWords {
    public static let companySkill = "Company skill"
    public static let yourSkill = "Your skill"
    public static let full = "A message holds 20 references at most."
    public static let startComputer = "Start the computer to attach files"
    public static let start = "Start"
    public static let starting = "Starting"
    public static let changed = "Changed"

    /// A group's head.
    public static func head(_ kind: ReferenceGroup.Kind) -> String {
        switch kind {
        case .inThread: "In this thread"
        case .artifacts: "Artifacts"
        case .threads: "Threads"
        case .files: "Files"
        case .skills: "Skills"
        case .search: "Artifacts and threads"
        }
    }

    /// Under the list while nothing is typed: what typing finds.
    public static func hint(files: Bool) -> String {
        files ? "Type to find threads, files and skills" : "Type to find artifacts, threads and skills"
    }

    /// When typing found nothing anywhere.
    public static func nothing(_ typed: String) -> String {
        "Nothing found for \u{201C}\(typed)\u{201D}"
    }

    /// What VoiceOver says a reference is, after its words.
    public static func kind(_ kind: Open<MessageRef.Kind>) -> String {
        switch kind {
        case .known(.artifact): "artifact"
        case .known(.thread): "thread"
        case .known(.file): "file"
        case .known(.skill): "skill"
        case .unknown: "reference"
        }
    }
}
