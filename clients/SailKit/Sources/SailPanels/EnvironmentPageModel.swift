import Foundation
import SailAPI
import SailDesign
import SailSession

/// What a channel's Environment page on the phone is drawn from, all of it held: the Environment held for the channel, why its read
/// failed, the names of the people it names, the person, and the clock and zone its times are said in.
public struct EnvironmentFacts: Equatable, Sendable {
    /// The Environment held for the channel (``HeldEnvironment``), and the build seen to finish while it was held.
    public var environment: ChannelEnvironment?
    public var built: ChannelEnvironment.Template.Build?
    public var failed: SailError?
    /// The name of each person the Environment names (who built, saved or edits its template), by id, where it is known.
    public var names: [String: String] = [:]
    public var me: String?
    public var now = Date()
    public var timeZone = TimeZone.current

    public init() {}

    /// Who the Environment's `id` is: "you", or their name; nil where it is not held, which is then not said.
    func named(_ id: String) -> String? {
        id == me ? "you" : names[id]
    }
}

/// A channel's Environment, read on the phone (WIRE.md 4j, 4l): where its template stands in one strong line with a line under it,
/// then its repositories, its sandbox's size and its template's version, saved note and the like; read-only, its change the Mac's.
/// A channel with none says so in one line; a read that failed says why, with Try again where it may help.
public struct EnvironmentPageModel: Equatable, Sendable {
    public enum State: Equatable, Sendable {
        case reading
        case failed(String, mayTryAgain: Bool)
        case notSetUp
        case shown
    }

    /// Where the template stands: its words, the line under them, and its glyph, none where none is built.
    public struct Head: Equatable, Sendable {
        public let title: String
        public let detail: String?
        public let glyph: StatusGlyph?

        public init(title: String, detail: String?, glyph: StatusGlyph?) {
            self.title = title
            self.detail = detail
            self.glyph = glyph
        }
    }

    public struct Row: Equatable, Sendable {
        public let title: String
        public let detail: String?

        public init(title: String, detail: String?) {
            self.title = title
            self.detail = detail
        }
    }

    public let state: State
    public let head: Head?
    public let repositories: [Row]
    /// The size, cores and memory over the disk; nil where none is set.
    public let size: Row?
    /// What is said of the size under it: one being applied, workspaces that kept their old one.
    public let sizeNotes: [String]
    /// The template's version, who saved it and when; nil where it has none.
    public let template: Row?
    /// What was said of the version saved.
    public let note: String?

    public init(_ facts: EnvironmentFacts) {
        guard let environment = facts.environment else {
            state = facts.failed.map { .failed($0.description, mayTryAgain: $0.mayTryAgain) } ?? .reading
            (head, repositories, size, sizeNotes, template, note) = (nil, [], nil, [], nil, nil)
            return
        }
        repositories = environment.repositories.map { Row(title: EnvironmentWords.address($0.url), detail: $0.path) }
        size = environment.computer.map { Row(title: FoundationWords.size(cpu: $0.cpu, memory: $0.memory), detail: FoundationWords.disk($0.disk)) }
        sizeNotes = Self.notes(environment.computer)
        guard environment.setUp else {
            (state, head, template, note) = (.notSetUp, nil, nil, nil)
            return
        }
        state = .shown
        head = Self.head(environment.template, built: facts.built, facts: facts)
        template = Self.version(environment.template, facts: facts)
        note = environment.template?.note.flatMap { $0.isEmpty ? nil : $0 }
    }

    private static func notes(_ computer: ChannelEnvironment.Computer?) -> [String] {
        guard let computer else { return [] }
        let kept = computer.keptCount
        let applying = computer.applying ? [EnvironmentWords.applying] : []
        return applying + (kept > 0 ? [EnvironmentWords.kept(count: kept, others: false)] : [])
    }

    /// The head of a set-up channel's Environment, by where its template stands.
    static func head(_ template: ChannelEnvironment.Template?, built: ChannelEnvironment.Template.Build?, facts: EnvironmentFacts) -> Head {
        guard let template else { return Head(title: FoundationWords.noTemplate, detail: EnvironmentWords.missing, glyph: nil) }
        if let editing = template.editing {
            let since = TemplateBuild.clock(editing.since, facts.timeZone)
            let said = EnvironmentWords.editing(facts.named(editing.by) ?? "Someone", you: editing.by == facts.me, since: since)
            return Head(title: FoundationWords.editing, detail: said, glyph: .waiting)
        }
        switch template.state {
        case .known(.building):
            let build = template.build
            let detail = build.map { FoundationWords.building(step: $0.step, of: $0.steps, by: facts.named($0.by), at: TemplateBuild.clock($0.startedAt, facts.timeZone)) }
            return Head(title: FoundationWords.building, detail: detail, glyph: .working)
        case .known(.ready):
            if let reason = template.build?.reason { return Head(title: EnvironmentWords.buildFailed, detail: reason, glyph: .failed) }
            if template.stale { return Head(title: FoundationWords.current, detail: EnvironmentWords.stale, glyph: .done) }
            let title = built == nil ? FoundationWords.current : EnvironmentWords.built
            return Head(title: title, detail: template.version.map(EnvironmentWords.newThreadsStart), glyph: .done)
        case .known(.failed):
            let reason = template.build?.reason ?? template.failed?.reason
            return Head(title: EnvironmentWords.buildFailed, detail: reason ?? EnvironmentWords.missing, glyph: .failed)
        case .known(.missing): return Head(title: FoundationWords.noTemplate, detail: EnvironmentWords.missing, glyph: nil)
        case .known(.unavailable): return Head(title: FoundationWords.noTemplates, detail: EnvironmentWords.unavailable, glyph: .stopped)
        case let .unknown(word): return Head(title: word.prefix(1).uppercased() + word.dropFirst(), detail: nil, glyph: .ready)
        }
    }

    /// The template's version, and who saved it and when where the wire says it.
    static func version(_ template: ChannelEnvironment.Template?, facts: EnvironmentFacts) -> Row? {
        guard let version = template?.version else { return nil }
        let saved = template?.savedAt.map { EnvironmentWords.day($0, now: facts.now, timeZone: facts.timeZone) }
        let by = template?.savedBy.flatMap(facts.named).map { "by " + $0 }
        let when = [saved, by].compactMap(\.self).joined(separator: " ")
        return Row(title: version, detail: when.isEmpty ? nil : EnvironmentWords.saved + " " + when)
    }
}
