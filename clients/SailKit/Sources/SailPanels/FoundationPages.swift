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
        /// The quiet word at its end: a computer's status, a skill's Auto, an integration's Off.
        public let note: String?
        /// The glyph before it, where its state is drawn (a computer's).
        public let glyph: StatusGlyph?
        /// It opens a page of its own.
        public let opens: Bool

        public init(id: String, title: String, detail: String?, note: String?, glyph: StatusGlyph? = nil, opens: Bool = false) {
            self.id = id
            self.title = title
            self.detail = detail
            self.note = note
            self.glyph = glyph
            self.opens = opens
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

    init(state: State, sections: [Section] = [], noMatch: String? = nil) {
        self.state = state
        self.sections = sections
        self.noMatch = noMatch
    }

    /// The state of a read that holds nothing to list yet, or a failure; nil once it holds a list.
    static func unlisted<Value>(_ read: PageRead<Value>?) -> State? {
        switch read {
        case nil, .reading?: .reading
        case let .failed(error)?: .failed(error.description, mayTryAgain: error.mayTryAgain)
        case .read?: nil
        }
    }

    /// Computers: the company's Cloud computers, then the person's own Macs, each by name, with how many of its computers run, its
    /// system where it reported one, and whether it is reached.
    public static func computers(_ read: PageRead<[CompanyRunner]>?) -> Self {
        if let state = unlisted(read) { return Self(state: state) }
        let runners = (read?.value ?? []).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        guard !runners.isEmpty else { return Self(state: .empty(FoundationWords.noComputers)) }
        let cloud = runners.filter { $0.kind != .known(.mac) }.map(computer)
        let macs = runners.filter { $0.kind == .known(.mac) }.map(computer)
        let sections = [Section(title: FoundationWords.cloud, rows: cloud, count: cloud.count), Section(title: FoundationWords.yourMacs, rows: macs, count: macs.count)]
        return Self(state: .listed, sections: sections.filter { !$0.rows.isEmpty })
    }

    static func computer(_ runner: CompanyRunner) -> Row {
        let system = [runner.os, runner.arch].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: " ")
        let running = FoundationWords.running(runner.activeComputers, of: runner.maxComputers)
        let detail = system.isEmpty ? running : running + FoundationWords.between + system
        let glyph: StatusGlyph = switch runner.status {
        case .known(.online): .running
        case .known(.offline): .ready
        case .unknown: .stopped
        }
        return Row(id: runner.id, title: runner.name, detail: detail, note: FoundationWords.status(runner.status), glyph: glyph)
    }

    /// Skills: the company's, by name, each with what it is for and Auto where every channel takes it; narrowed to those whose name or
    /// line holds `query`, the count of the section still all it holds. Each opens its page.
    public static func skills(_ read: PageRead<[Skill]>?, query: String = "") -> Self {
        if let state = unlisted(read) { return Self(state: state) }
        let skills = (read?.value ?? []).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        guard !skills.isEmpty else { return Self(state: .empty(FoundationWords.noSkills)) }
        let typed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let shown = typed.isEmpty ? skills : skills.filter { matches($0, typed) }
        let rows = shown.map { skill in
            Row(id: skill.id, title: skill.name, detail: oneLine(skill.description), note: skill.autoAttach ? FoundationWords.auto : nil, opens: true)
        }
        let section = Section(title: FoundationWords.company, rows: rows, count: skills.count)
        return Self(state: .listed, sections: [section], noMatch: rows.isEmpty ? FoundationWords.noMatch(typed) : nil)
    }

    private static func matches(_ skill: Skill, _ typed: String) -> Bool {
        skill.name.localizedStandardContains(typed) || skill.description?.localizedStandardContains(typed) == true || skill.slug.localizedStandardContains(typed)
    }

    /// Integrations: the company's, by name, each with how an agent reaches it and Off where it is not on.
    public static func integrations(_ read: PageRead<[Integration]>?) -> Self {
        if let state = unlisted(read) { return Self(state: state) }
        let integrations = (read?.value ?? []).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        guard !integrations.isEmpty else { return Self(state: .empty(FoundationWords.noIntegrations)) }
        let rows = integrations.map { integration in
            let reached = switch integration.kind {
            case .known(.mcpStdio): FoundationWords.byACommand
            case .known(.mcpHTTP): FoundationWords.overHTTP
            case let .unknown(word): word
            }
            return Row(id: integration.id, title: integration.name, detail: reached, note: integration.enabled ? nil : FoundationWords.off)
        }
        return Self(state: .listed, sections: [Section(title: FoundationWords.company, rows: rows, count: rows.count)])
    }

    /// A text's first line, or nil where it says nothing.
    static func oneLine(_ text: String?) -> String? {
        let line = text?.split(whereSeparator: \.isNewline).first.map { $0.trimmingCharacters(in: .whitespaces) }
        return line?.isEmpty == false ? line : nil
    }
}

/// One skill's page, read-only: its name, what it is for, whether every channel takes it, what it says to an agent, and its version
/// and when it last changed. A skill no longer among the company's is gone.
public struct SkillPageModel: Equatable, Sendable {
    public enum State: Equatable, Sendable {
        case reading
        case failed(String, mayTryAgain: Bool)
        case gone
        case shown
    }

    public let state: State
    public let name: String
    public let description: String?
    public let auto: Bool
    public let content: String?
    public let version: String?

    public init(_ id: String, read: PageRead<[Skill]>?, now: Date, timeZone: TimeZone = .current) {
        let skill = read?.value?.first { $0.id == id }
        state = FoundationPage.unlisted(read).map { state in
            if case let .failed(words, again) = state { .failed(words, mayTryAgain: again) } else { .reading }
        } ?? (skill == nil ? .gone : .shown)
        name = skill?.name ?? ""
        description = skill?.description.flatMap { $0.isEmpty ? nil : $0 }
        auto = skill?.autoAttach == true
        content = skill?.content.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        let changed = skill?.updatedAt.map { EnvironmentWords.day($0, now: now, timeZone: timeZone) }
        version = skill.flatMap { FoundationWords.version($0.version, changed: changed) }
    }
}
