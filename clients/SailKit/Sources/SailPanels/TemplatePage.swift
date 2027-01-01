import Foundation
import SailAPI
import SailDesign
import SailSession

/// What a named template's page is drawn from, all of it held: the template, whether it is gone or could not be read, the people
/// and channels it names, the person and what they may do, and the clock and zone its times are said in.
public struct TemplateFacts: Equatable, Sendable {
    public var template: SandboxTemplate?
    public var gone = false
    public var failed: SailError?
    public var standing = AgentsStanding(admin: false, writes: false)
    public var me: String?
    /// The company's people, and the person's channels, by id.
    public var names: [String: String] = [:]
    public var channelNames: [String: String] = [:]
    public var now = Date()
    public var timeZone = TimeZone.current

    public init() {}

    var writes: Bool {
        standing.writes && standing.unread == nil
    }

    /// Who `id` is: "you", or their name, Sail's own as "Sail"; nil where it is not held.
    func named(_ id: String) -> String? {
        if id == me { return "you" }
        return id == "sail" ? "Sail" : names[id]
    }

    /// The channels of `template` the person's channels hold, by name; nil where none.
    func usedBy(_ template: SandboxTemplate) -> String? {
        let named = template.channels.compactMap { channelNames[$0] }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        return named.isEmpty ? nil : NamedTemplateWords.usedBy(named)
    }
}

/// What the person may be offered of a named template, as the server would take it from what is held: its build and edit verbs, a
/// change of it, making it the default, and deleting it. Delete is not offered of the default or of one a channel of the person's
/// uses; what else holds one (a channel that is not theirs, a sandbox, a thread that chose it) only the server knows, and it
/// refuses in its words.
public enum TemplateOffer: Hashable, Sendable {
    case build, edit, continueEditing, save, discard, takeOver, change, makeDefault, delete

    static func of(_ template: SandboxTemplate, facts: TemplateFacts) -> [Self] {
        guard facts.writes, let me = facts.me else { return [] }
        let offers = template.offers(me: me)
        var out: [Self] = []
        if offers.build { out.append(.build) }
        if offers.edit { out.append(.edit) }
        if offers.continueEditing { out += [.continueEditing, .save, .discard] }
        if offers.takeOver { out.append(.takeOver) }
        if template.may.change { out.append(.change) }
        if facts.standing.admin, !template.isDefault { out.append(.makeDefault) }
        if template.may.change, !template.isDefault, template.channels.isEmpty { out.append(.delete) }
        return out
    }
}

/// A named template's page as it is drawn: what it is and who uses it, where it stands in words, what it is made of, and what may
/// be done with it. What has no value is absent.
public struct TemplatePage: Equatable, Sendable {
    public let state: OpenedPageState
    public let name: String?
    public let description: String?
    public let isDefault: Bool
    /// "Used by # app, # ops".
    public let usedBy: String?
    /// Where it stands, "Current", "Building", "Being edited", and what is said of that, a line each.
    public let standing: String?
    public let lines: [String]
    /// The glyph a channel's Environment says the same standing with; none where the words are Not built.
    public let glyph: StatusGlyph?
    /// Why the last verb of an edit did not finish.
    public let failure: [String]
    /// The groups of a build running or failed.
    public let build: [TemplateBuild.Group]
    public let repositories: [EnvironmentPageModel.Row]
    public let size: EnvironmentPageModel.Row?
    public let sizeNotes: [String]
    public let version: EnvironmentPageModel.Row?
    public let note: String?
    public let offers: [TemplateOffer]
    /// Build is offered as Build again.
    public let buildsAgain: Bool
    /// Nothing tells the app as this one moves: Refresh is how it is seen.
    public let refreshNote: String?
    /// Why what the person may do could not be read: nothing is offered, and this says why.
    public let standingUnread: String?

    public init(_ facts: TemplateFacts) {
        standingUnread = facts.standing.unreadSaid
        guard let template = facts.template else {
            state = facts.gone ? .gone : facts.failed.map { .failed($0.description, mayTryAgain: $0.mayTryAgain) } ?? .reading
            (name, description, isDefault, usedBy, standing, version, note, refreshNote, size, glyph) = (nil, nil, false, nil, nil, nil, nil, nil, nil, nil)
            (lines, failure, build, repositories, sizeNotes, offers, buildsAgain) = ([], [], [], [], [], [], false)
            return
        }
        state = .shown
        name = template.name
        description = template.description.flatMap { $0.isEmpty ? nil : $0 }
        isDefault = template.isDefault
        usedBy = facts.usedBy(template)
        let stands = template.template
        (standing, lines) = Self.standing(template, facts: facts)
        failure = Self.failure(stands)
        build = Self.groups(stands)
        repositories = template.repositories.map { EnvironmentPageModel.Row(title: EnvironmentWords.address($0.url), detail: $0.path) }
        size = template.computer.map { EnvironmentPageModel.Row(title: FoundationWords.size(cpu: $0.cpu, memory: $0.memory), detail: FoundationWords.disk($0.disk)) }
        sizeNotes = (template.computer?.applying == true ? [EnvironmentWords.applying] : [])
            + (template.computer.map { $0.keptCount > 0 ? [EnvironmentWords.kept(count: $0.keptCount, others: false)] : [] } ?? [])
        var facing = EnvironmentFacts()
        (facing.me, facing.names, facing.now, facing.timeZone) = (facts.me, facts.names, facts.now, facts.timeZone)
        // A server that builds none is Not built here, where a channel's Environment says No templates with a glyph.
        glyph = stands.flatMap { $0.editing == nil && $0.state == .known(.unavailable) ? nil : EnvironmentPageModel.head($0, built: nil, facts: facing).glyph }
        version = EnvironmentPageModel.version(stands, facts: facing)
        note = stands?.note.flatMap { $0.isEmpty ? nil : $0 }
        offers = TemplateOffer.of(template, facts: facts)
        buildsAgain = stands?.state == .known(.failed) || stands?.build?.reason != nil
        refreshNote = template.channels.isEmpty && Self.moving(stands) ? NamedTemplateWords.refreshToSee : nil
    }

    /// Where `template` stands as a list's row says it; nil where the server has not said, or builds none.
    static func word(_ template: ChannelEnvironment.Template?) -> String? {
        guard let template else { return nil }
        if template.editing != nil { return NamedTemplateWords.editing }
        return switch template.state {
        case .known(.building): NamedTemplateWords.building
        case .known(.ready): template.build?.reason != nil ? NamedTemplateWords.buildFailed : template.stale ? NamedTemplateWords.outOfDate : NamedTemplateWords.current
        case .known(.failed): NamedTemplateWords.buildFailed
        case .known(.missing): NamedTemplateWords.notBuilt
        case .known(.unavailable): NamedTemplateWords.notBuilt
        case let .unknown(word): FoundationWords.told(word)
        }
    }

    /// Something is under way on it that ends by itself.
    private static func moving(_ template: ChannelEnvironment.Template?) -> Bool {
        if let editing = template?.editing { return !editing.rests }
        return template?.state == .known(.building)
    }

    private static func standing(_ template: SandboxTemplate, facts: TemplateFacts) -> (String?, [String]) {
        guard let stands = template.template else { return (nil, []) }
        if let editing = stands.editing { return (NamedTemplateWords.editing, said(editing, facts: facts)) }
        let ask = template.may.template ? [] : [EnvironmentWords.askToBuild]
        switch stands.state {
        case .known(.building):
            let line = stands.build.map { FoundationWords.building(step: $0.step, of: $0.steps, by: facts.named($0.by), at: TemplateBuild.clock($0.startedAt, facts.timeZone)) }
            return (NamedTemplateWords.building, [line].compactMap(\.self))
        case .known(.ready):
            if let reason = stands.build?.reason { return (NamedTemplateWords.buildFailed, TemplateBuild.reason(reason, remedy: stands.build?.remedy)) }
            if stands.stale { return (NamedTemplateWords.outOfDate, [EnvironmentWords.stale] + ask) }
            return (NamedTemplateWords.current, stands.version.map { [NamedTemplateWords.newSandboxesStart($0)] } ?? [])
        case .known(.failed):
            let reason = TemplateBuild.reason(stands.build?.reason, remedy: stands.build?.remedy)
            return (NamedTemplateWords.buildFailed, reason.isEmpty ? [NamedTemplateWords.missingSaid] : reason)
        case .known(.missing): return (NamedTemplateWords.notBuilt, [NamedTemplateWords.missingSaid] + ask)
        case .known(.unavailable): return (NamedTemplateWords.notBuilt, [EnvironmentWords.unavailable])
        case let .unknown(word): return (FoundationWords.told(word), [])
        }
    }

    private static func said(_ editing: ChannelEnvironment.Template.Editing, facts: TemplateFacts) -> [String] {
        let who = EnvironmentWords.editing(facts.named(editing.by) ?? "Someone", you: editing.by == facts.me, since: TemplateBuild.clock(editing.since, facts.timeZone))
        let doing: String? = switch editing.phase {
        case .known(.opening): NamedTemplateWords.starting
        case .known(.saving): NamedTemplateWords.savingChanges
        case .known(.discarding): NamedTemplateWords.discardingChanges
        case .known(.takingOver): editing.from.map { NamedTemplateWords.takingOver(from: facts.named($0) ?? "someone") }
        case .known(.stopped): NamedTemplateWords.stopped
        case .known(.open), .unknown: nil
        }
        return [who, doing].compactMap(\.self)
    }

    private static func failure(_ template: ChannelEnvironment.Template?) -> [String] {
        guard let failed = template?.failed else { return [] }
        return [NamedTemplateWords.failed(failed.verb)] + TemplateBuild.reason(failed.reason, remedy: failed.remedy)
    }

    private static func groups(_ template: ChannelEnvironment.Template?) -> [TemplateBuild.Group] {
        guard let template, let build = template.build else { return [] }
        let failed = template.state == .known(.failed) || build.reason != nil
        guard failed || template.state == .known(.building) else { return [] }
        return TemplateBuild.marks(groups: build.groups, of: build.steps, at: build.step, failed: failed)
    }
}
