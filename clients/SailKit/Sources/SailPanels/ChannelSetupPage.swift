import Foundation
import SailAPI
import SailSession

/// What a channel's Setup is drawn from, all of it held: the channel's setup, the company's templates and skills it may be given, what
/// the person may do, and the names, the clock and the zone its lines are said in.
public struct ChannelSetupFacts: Equatable, Sendable {
    public var setup: PageRead<ChannelSetup>?
    public var templates: PageRead<[SandboxTemplate]>?
    /// The company's skills.
    public var skills: PageRead<[Skill]>?
    public var standing = AgentsStanding(admin: false, writes: false)
    /// Every agent of the company is held.
    public var companyHeld = false
    public var channelNames: [String: String] = [:]
    /// The person, and the names of the people the Environment names, by id.
    public var me: String?
    public var names: [String: String] = [:]
    /// The company skills another write is on its way to: none of them is attached or detached meanwhile.
    public var written: Set<String> = []
    public var now = Date()
    public var calendar = Calendar.current

    public init() {}

    /// The Environment's page of the same channel, whose words the Template section says.
    func environment(_ held: ChannelEnvironment) -> EnvironmentPageModel {
        var facts = EnvironmentFacts()
        facts.environment = held
        (facts.me, facts.names) = (me, names)
        (facts.now, facts.timeZone) = (now, calendar.timeZone)
        return EnvironmentPageModel(facts)
    }

    /// The person may write in the channel at all.
    var writes: Bool {
        standing.writes && standing.unread == nil
    }
}

/// A channel's Setup as it is drawn (WIRE.md 4zzd AE7): its template with what it gives a sandbox, the company's agents that live in
/// it, the skills its agents are given, and its own connectors. A section with nothing in it is its one offer, or, to one who may not
/// take it, absent; no row ever says there is none. Where anything stands is said in words.
public struct ChannelSetupPage: Equatable, Sendable {
    /// One section: absent, its offer alone, or what it holds, with its offer where the person may take it.
    public enum Section<Content: Equatable & Sendable>: Equatable, Sendable {
        case absent
        case offer(String)
        case shown(Content, offer: String?)

        init(_ content: Content?, offer: String?) {
            self = if let content { .shown(content, offer: offer) } else { offer.map(Section.offer) ?? .absent }
        }

        public var content: Content? {
            if case let .shown(content, _) = self { content } else { nil }
        }

        /// The words of what it offers; nil where the person may take nothing of it.
        public var offer: String? {
            switch self {
            case .absent: nil
            case let .offer(words): words
            case let .shown(_, words): words
            }
        }
    }

    /// The channel's template and what its sandboxes get of it, in the Environment page's words.
    public struct Template: Equatable, Sendable {
        /// Its name; its slug until the templates are read, and nil where none was assigned by name.
        public let name: String?
        /// Where it stands: "Current", "Building", "Being edited".
        public let state: String
        public let stateSaid: String?
        public let repositories: [EnvironmentPageModel.Row]
        public let size: EnvironmentPageModel.Row?
        public let sizeNotes: [String]
    }

    /// An agent, a skill or a connector, by its name.
    public struct Row: Equatable, Identifiable, Sendable {
        public let id: String
        public let title: String
        /// What it says of itself, a line each: every trigger that wakes an agent, what a skill is for, what a connector reaches.
        public let lines: [String]
        /// Where it stands: "On", "Paused"; "Every channel takes it"; "Connected", "Needs you".
        public let state: String?
        /// It waits on the person: a connector whose sign-in ended.
        public let needsYou: Bool
        /// The person may take it off the channel: a skill attached to it.
        public let detaches: Bool

        init(id: String, title: String, lines: [String] = [], state: String? = nil, needsYou: Bool = false, detaches: Bool = false) {
            self.id = id
            self.title = title
            self.lines = lines
            self.state = state
            self.needsYou = needsYou
            self.detaches = detaches
        }

        /// What VoiceOver says of it.
        public var said: String {
            ([title] + lines + [state].compactMap(\.self)).joined(separator: ", ")
        }
    }

    /// A template or a skill the person may give the channel; a template by its slug, the channel's own `chosen`.
    public struct Choice: Equatable, Identifiable, Sendable {
        public let id: String
        public let title: String
        public let detail: String?
        public let chosen: Bool
    }

    public let state: OpenedPageState
    public let template: Section<Template>
    public let agents: Section<[Row]>
    public let skills: Section<[Row]>
    public let connectors: Section<[Row]>
    /// What Change template and Attach a skill list, by name; empty where the person may not.
    public let templateChoices: [Choice]
    public let skillChoices: [Choice]
    /// Why the templates or the company's skills to choose from could not be read, a line each, to one who may choose.
    public let unread: [String]
    /// Why what the person may do could not be read: nothing is offered, and this says why.
    public let standingUnread: String?

    /// It is shown and has nothing to show or offer: ``ChannelSetupWords/empty`` stands in its place.
    public var isEmpty: Bool {
        state == .shown && template == .absent && agents == .absent && skills == .absent && connectors == .absent
    }

    public init(_ facts: ChannelSetupFacts) {
        state = Self.state(facts.setup)
        standingUnread = facts.standing.unreadSaid
        guard let setup = facts.setup?.value else {
            (template, agents, skills, connectors) = (.absent, .absent, .absent, .absent)
            (templateChoices, skillChoices, unread) = ([], [], [])
            return
        }
        let assigns = facts.writes && (!setup.environment.setUp || setup.environment.may?.change == true)
        let attaches = SkillMay(.company, standing: facts.standing).attaches
        templateChoices = assigns ? Self.templates(facts.templates?.value ?? [], assigned: setup.template) : []
        skillChoices = attaches ? Self.attachable(facts, to: setup) : []
        unread = [
            assigns ? facts.templates?.failure.map { FoundationWords.unread(ChannelSetupWords.templates, $0.description) } : nil,
            attaches ? facts.skills?.failure.map { FoundationWords.unread(FoundationWords.companySkills, $0.description) } : nil,
        ].compactMap(\.self)
        let held = Self.template(setup, facts: facts)
        let choose = held == nil ? ChannelSetupWords.chooseTemplate : ChannelSetupWords.changeTemplate
        template = Section(held, offer: templateChoices.contains { !$0.chosen } ? choose : nil)
        agents = Self.section(Self.byTitle(setup.agents.map { Self.row($0, facts: facts) }, \.title), offer: facts.writes ? ChannelSetupWords.newAgent : nil)
        skills = Self.section(Self.skills(setup, facts: facts, detaches: attaches), offer: skillChoices.isEmpty ? nil : ChannelSetupWords.attachSkill)
        let connects = ConnectorWhose.offered(standing: facts.standing).contains(.channel(nil))
        connectors = Self.section(Self.byTitle(setup.connectors.map(Self.row), \.title), offer: connects ? ChannelSetupWords.addConnector : nil)
    }

    private static func state(_ read: PageRead<ChannelSetup>?) -> OpenedPageState {
        switch read {
        case nil, .reading?: .reading
        case let .failed(error)?: error.isNotFound ? .gone : .failed(error.description, mayTryAgain: error.mayTryAgain)
        case .read?: .shown
        }
    }

    /// The channel's template; nil where its Environment is not set up.
    private static func template(_ setup: ChannelSetup, facts: ChannelSetupFacts) -> Template? {
        let page = facts.environment(setup.environment)
        guard let head = page.head else { return nil }
        let name = setup.template.map { slug in facts.templates?.value?.first { $0.slug == slug }?.name ?? slug }
        return Template(name: name, state: head.title, stateSaid: head.detail, repositories: page.repositories, size: page.size, sizeNotes: page.sizeNotes)
    }

    /// The templates the server lets the person assign, which are those they may change, and the channel's own. A channel with a
    /// template gives it up only to one who may change that one too; one with none asks no more.
    private static func templates(_ templates: [SandboxTemplate], assigned: String?) -> [Choice] {
        byTitle(templates.filter { $0.may.change || $0.slug == assigned }.map { template in
            Choice(id: template.slug, title: template.name, detail: FoundationPage.oneLine(template.description), chosen: template.slug == assigned)
        }, \.title)
    }

    /// The company's skills the channel does not take yet, but those another write is on its way to.
    private static func attachable(_ facts: ChannelSetupFacts, to setup: ChannelSetup) -> [Choice] {
        let taken = Set((setup.skills + setup.autoAttachedSkills).map(\.id)).union(facts.written)
        return byTitle((facts.skills?.value ?? []).filter { !$0.autoAttach && !taken.contains($0.id) }.map { skill in
            Choice(id: skill.id, title: skill.name, detail: FoundationPage.oneLine(skill.description), chosen: false)
        }, \.title)
    }

    /// The skills attached to the channel, then those every channel takes; one that is both is said once, as every channel's.
    private static func skills(_ setup: ChannelSetup, facts: ChannelSetupFacts, detaches: Bool) -> [Row] {
        let every = Set(setup.autoAttachedSkills.map(\.id))
        let attached = setup.skills.filter { !every.contains($0.id) }.map { row($0, state: nil, detaches: detaches && !facts.written.contains($0.id)) }
        let company = setup.autoAttachedSkills.map { row($0, state: ChannelSetupWords.everyChannel, detaches: false) }
        return byTitle(attached, \.title) + byTitle(company, \.title)
    }

    private static func row(_ skill: Skill, state: String?, detaches: Bool) -> Row {
        Row(id: skill.id, title: skill.name, lines: [FoundationPage.oneLine(skill.description)].compactMap(\.self), state: state, detaches: detaches)
    }

    private static func row(_ agent: Routine, facts: ChannelSetupFacts) -> Row {
        let running = facts.companyHeld ? AgentWords.heldWithCompany : ChannelSetupWords.on
        let lines = ScheduleWords.lines(of: agent, channels: facts.channelNames, calendar: facts.calendar).map(\.said)
        return Row(id: agent.id, title: agent.name, lines: lines, state: agent.enabled ? running : AgentWords.paused)
    }

    private static func row(_ connector: Connector) -> Row {
        let listed = FoundationPage.connector(connector, channel: nil)
        return Row(
            id: listed.id, title: listed.title, lines: [listed.detail].compactMap(\.self), state: listed.note ?? ChannelSetupWords.connected,
            needsYou: listed.needsYou
        )
    }

    private static func section(_ rows: [Row], offer: String?) -> Section<[Row]> {
        Section(rows.isEmpty ? nil : rows, offer: offer)
    }

    private static func byTitle<Item>(_ items: [Item], _ title: KeyPath<Item, String>) -> [Item] {
        items.sorted { $0[keyPath: title].localizedStandardCompare($1[keyPath: title]) == .orderedAscending }
    }
}

extension ScheduleWords.Line {
    /// The line as one string: its words, or its cron with its zone, marked off where its rule is turned off.
    var said: String {
        switch self {
        case let .words(words): words
        case let .cron(cron, zone, off): [cron, zone, off ? ScheduleWords.off : nil].compactMap(\.self).joined(separator: " ")
        }
    }
}
