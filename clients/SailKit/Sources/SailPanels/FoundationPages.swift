import Foundation
import SailAPI
import SailDesign
import SailSession

/// A page of Configure that lists one of the company's foundations, read whole (``Foundations``): its sections, each under its head
/// with how many it holds, and its rows; or that it is read, could not be (the server's words, Try again where asking again may mend
/// it), or holds none. Only what the wire says is said.
public struct FoundationPage: Equatable, Sendable {
    public enum State: Equatable, Sendable {
        case reading
        case failed(String, mayTryAgain: Bool)
        /// None at all, in one line.
        case empty(String)
        case listed
    }

    public struct Row: Equatable, Identifiable, Sendable {
        public let id: String
        public let title: String
        public let detail: String?
        /// The quiet word at its end: a machine's status, a skill's Auto, a connector's state.
        public let note: String?
        /// The glyph before it, where its state is drawn (a machine's).
        public let glyph: StatusGlyph?
        /// It opens a page of its own.
        public let opens: Bool
        /// It waits on the person (a connector whose sign-in ended): its note is Needs you, which both apps draw in flare.
        public let needsYou: Bool

        public init(id: String, title: String, detail: String?, note: String?, glyph: StatusGlyph? = nil, opens: Bool = false, needsYou: Bool = false) {
            self.id = id
            self.title = title
            self.detail = detail
            self.note = note
            self.glyph = glyph
            self.opens = opens
            self.needsYou = needsYou
        }

        /// What VoiceOver says of it.
        public var said: String {
            [title, detail, note].compactMap(\.self).joined(separator: ", ")
        }
    }

    public struct Section: Equatable, Identifiable, Sendable {
        public let title: String
        public let rows: [Row]
        /// How many it holds in all; more than its rows where a search narrows them.
        public let count: Int

        public var id: String {
            title
        }
    }

    public let state: State
    public let sections: [Section]
    /// Nothing matches what was typed: the line said in place of the rows.
    public let noMatch: String?
    /// One of the two lists it draws could not be read while the other was: said quietly under what was, in the server's words.
    public let unread: String?

    init(state: State, sections: [Section] = [], noMatch: String? = nil, unread: String? = nil) {
        self.state = state
        self.sections = sections
        self.noMatch = noMatch
        self.unread = unread
    }

    /// The state of a read that holds nothing to list yet, or a failure; nil once it holds a list.
    static func unlisted<Value>(_ read: PageRead<Value>?) -> State? {
        switch read {
        case nil, .reading?: .reading
        case let .failed(error)?: .failed(error.description, mayTryAgain: error.mayTryAgain)
        case .read?: nil
        }
    }

    /// The state of a page drawn from two reads: read while either is, so it has its whole shape when it draws; failed where either
    /// failed, in the first one's words; nil once both hold a list.
    static func unlisted<First, Second>(_ first: PageRead<First>?, _ second: PageRead<Second>?) -> State? {
        let states = [unlisted(first), unlisted(second)]
        if states.contains(State.reading) { return .reading }
        return states.compactMap(\.self).first
    }

    /// The state of a page drawn from two lists, `parts` named as its quiet line says them: read while either is, so it has its whole
    /// shape when it draws; failed where both failed, in the first one's words, or where one failed and the other holds none; else
    /// listed (nil), with the words of the one that failed, if one did, to say under what the other holds.
    static func partly<First, Second>(_ first: PageRead<[First]>?, _ second: PageRead<[Second]>?, parts: (String, String)) -> (state: State?, unread: String?) {
        guard let first, let second, first != .reading, second != .reading else { return (.reading, nil) }
        switch (first.failure, second.failure) {
        case (nil, nil): return (nil, nil)
        case let (failed?, nil): return second.value?.isEmpty == false ? (nil, FoundationWords.unread(parts.0, failed.description)) : (unlisted(first), nil)
        case let (nil, failed?): return first.value?.isEmpty == false ? (nil, FoundationWords.unread(parts.1, failed.description)) : (unlisted(second), nil)
        case (_?, _?): return (unlisted(first), nil)
        }
    }

    /// Compute: the server itself first, where it runs sandboxes (WIRE.md 4zza: under Server, its row named This server), then the
    /// company's Cloud machines, then the person's own Macs, each by its name, with how many of its sandboxes run, its system where it
    /// reported one, and whether it is reached; each opens its page where the app has one (`opens`).
    public static func compute(_ read: PageRead<[CompanyRunner]>?, opens: Bool = false) -> Self {
        if let state = unlisted(read) { return Self(state: state) }
        let runners = (read?.value ?? []).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        guard !runners.isEmpty else { return Self(state: .empty(FoundationWords.noCompute)) }
        let row = { (runner: CompanyRunner) -> Row in machine(runner, opens: opens) }
        let local = runners.filter(\.isLocal).map(row)
        let cloud = runners.filter { !$0.isLocal && $0.kind != .known(.mac) }.map(row)
        let macs = runners.filter { !$0.isLocal && $0.kind == .known(.mac) }.map(row)
        let sections = [
            Section(title: FoundationWords.server, rows: local, count: local.count),
            Section(title: FoundationWords.cloud, rows: cloud, count: cloud.count),
            Section(title: FoundationWords.yourMacs, rows: macs, count: macs.count),
        ]
        return Self(state: .listed, sections: sections.filter { !$0.rows.isEmpty })
    }

    static func machine(_ runner: CompanyRunner, opens: Bool = false) -> Row {
        let system = [runner.os, runner.arch].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: " ")
        let running = FoundationWords.running(runner.activeComputers, of: runner.maxComputers)
        let detail = system.isEmpty ? running : running + FoundationWords.between + system
        let glyph: StatusGlyph = switch runner.status {
        case .known(.online): .running
        case .known(.offline): .ready
        case .known(.draining): .paused
        case .unknown: .stopped
        }
        return Row(id: runner.id, title: runner.name, detail: detail, note: FoundationWords.status(runner.status), glyph: glyph, opens: opens)
    }

    /// Skills: the person's own under Yours, drawn only where they have any, then the company's, each by name with what it is for and
    /// Auto where every channel takes it; narrowed to those whose name or line holds `query`, each section's count still all it holds.
    /// Each opens its page. It is read until both lists are; one that could not be read is said quietly under the other.
    public static func skills(_ read: PageRead<[Skill]>?, personal: PageRead<[Skill]>?, query: String = "") -> Self {
        let partly = partly(read, personal, parts: (FoundationWords.companySkills, FoundationWords.yourSkills))
        if let state = partly.state { return Self(state: state) }
        let company = byName(read?.value ?? [])
        let yours = byName(personal?.value ?? [])
        guard !company.isEmpty || !yours.isEmpty else { return Self(state: .empty(FoundationWords.noSkills)) }
        let typed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let sections = [skillSection(FoundationWords.yours, yours, typed: typed), skillSection(FoundationWords.company, company, typed: typed)]
        let drawn = sections.compactMap(\.self)
        let none = drawn.allSatisfy(\.rows.isEmpty)
        return Self(state: .listed, sections: none ? [] : drawn, noMatch: none ? FoundationWords.noMatch(typed) : nil, unread: partly.unread)
    }

    /// The skills of one section, by name.
    private static func byName(_ skills: [Skill]) -> [Skill] {
        skills.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// A section of `skills` narrowed to `typed`; none where it holds no skill at all, an empty one where none matches.
    private static func skillSection(_ title: String, _ skills: [Skill], typed: String) -> Section? {
        guard !skills.isEmpty else { return nil }
        let shown = typed.isEmpty ? skills : skills.filter { matches($0, typed) }
        let rows = shown.map { (skill: Skill) -> Row in
            Row(id: skill.id, title: skill.name, detail: oneLine(skill.description), note: skill.autoAttach ? FoundationWords.auto : nil, opens: true)
        }
        return Section(title: title, rows: rows, count: skills.count)
    }

    private static func matches(_ skill: Skill, _ typed: String) -> Bool {
        skill.name.localizedStandardContains(typed) || skill.description?.localizedStandardContains(typed) == true || skill.slug.localizedStandardContains(typed)
    }

    /// Connectors: the person's own under Yours (as Skills has them), then the company's under Company, then those of the person's
    /// channels under Channels, each by name with what it reaches (and a channel's connector its channel, by `channelNames`), and its
    /// state where it is not connected; each opens its page where the app has one (`opens`). It is read until both lists are; one that
    /// could not be read is said quietly under the other.
    public static func connectors(_ read: PageRead<[Connector]>?, personal: PageRead<[Connector]>?, channelNames: [String: String] = [:], opens: Bool = false) -> Self {
        let partly = partly(read, personal, parts: (FoundationWords.companyConnectors, FoundationWords.yourConnectors))
        if let state = partly.state { return Self(state: state) }
        let connected = read?.value ?? []
        let own = personal?.value ?? []
        guard !connected.isEmpty || !own.isEmpty else { return Self(state: .empty(FoundationWords.noConnectors)) }
        let yours = own.map { connector($0, channel: nil, opens: opens) }
        let company = connected.filter { $0.scope != .known(.channel) }.map { connector($0, channel: nil, opens: opens) }
        let channels = connected.filter { $0.scope == .known(.channel) }.map { connector($0, channel: $0.channelID.flatMap { channelNames[$0] }, opens: opens) }
        let sections = [
            Section(title: FoundationWords.yours, rows: rowsByName(yours), count: yours.count),
            Section(title: FoundationWords.company, rows: rowsByName(company), count: company.count),
            Section(title: FoundationWords.channels, rows: rowsByName(channels), count: channels.count),
        ]
        return Self(state: .listed, sections: sections.filter { !$0.rows.isEmpty }, unread: partly.unread)
    }

    private static func rowsByName(_ rows: [Row]) -> [Row] {
        rows.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    /// A connector's row: what it reaches, unless its name says just that ("Google Workspace"), then its channel's name where it is
    /// a channel's, then, where its grant lapsed, that its sign-in ended (the wire says not when).
    static func connector(_ connector: Connector, channel: String?, opens: Bool = false) -> Row {
        let provider = FoundationWords.provider(connector.provider)
        let reached = provider.caseInsensitiveCompare(connector.name) == .orderedSame ? nil : provider
        let lapsed = connector.status == .known(.needsReauth)
        let parts = [reached, channel.map(FoundationWords.channel), lapsed ? FoundationWords.signInEnded : nil].compactMap(\.self)
        let detail = parts.isEmpty ? nil : parts.joined(separator: FoundationWords.between)
        let note = FoundationWords.status(connector.status)
        return Row(id: connector.id, title: connector.name, detail: detail, note: note, opens: opens, needsYou: lapsed)
    }

    /// A text's first line, or nil where it says nothing.
    static func oneLine(_ text: String?) -> String? {
        let line = text?.split(whereSeparator: \.isNewline).first.map { $0.trimmingCharacters(in: .whitespaces) }
        return line?.isEmpty == false ? line : nil
    }
}

/// Where a page opened from a row of a list stands, whatever it is of (a skill, a connector, a machine): its lists being read, the
/// server's words where they could not be (Try again where asking again may mend it), gone once they are read without it, or shown.
public enum OpenedPageState: Equatable, Sendable {
    case reading
    case failed(String, mayTryAgain: Bool)
    case gone
    case shown
}

/// What a page opened from a row says of what it is of, as a row of its page: what it is, and its value in words.
public struct PageFact: Equatable, Sendable, Identifiable {
    public let title: String
    public let value: String

    public var id: String {
        title
    }
}

/// One skill's page, read-only: its name, what it is for, whether every channel takes it, what it says to an agent, and its version,
/// when it last changed and who changed it, by name, where the server knows (W4). A skill no longer among the company's or the
/// person's own is gone.
public struct SkillPageModel: Equatable, Sendable {
    public let state: OpenedPageState
    public let name: String
    public let description: String?
    public let auto: Bool
    public let content: String?
    public let version: String?

    /// Skill `id` among the company's (`read`) and the person's own (`personal`): shown as soon as either list holds it, else read
    /// while either is, failed where either failed, and gone once both are read without it.
    public init(_ id: String, read: PageRead<[Skill]>?, personal: PageRead<[Skill]>?, now: Date, timeZone: TimeZone = .current) {
        let skill = read?.value?.first { $0.id == id } ?? personal?.value?.first { $0.id == id }
        let unlisted = skill == nil ? FoundationPage.unlisted(read, personal) : nil
        state = unlisted.map { state in
            if case let .failed(words, again) = state { .failed(words, mayTryAgain: again) } else { .reading }
        } ?? (skill == nil ? .gone : .shown)
        name = skill?.name ?? ""
        description = skill?.description.flatMap { $0.isEmpty ? nil : $0 }
        auto = skill?.autoAttach == true
        content = skill?.content.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        let changed = skill?.updatedAt.map { EnvironmentWords.day($0, now: now, timeZone: timeZone) }
        version = skill.flatMap { FoundationWords.version($0.version, changed: changed, by: $0.updatedByName) }
    }
}
