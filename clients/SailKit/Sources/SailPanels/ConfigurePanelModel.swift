import Foundation
import SailAPI
import SailChat
import SailDesign
import SailSession

/// Where an admin's hold of every agent of the company stands, as the Agents page and Configure offer it: whether every agent is
/// held (`me.server.agents_paused`), what may be asked (Pause all while they run, Resume all while held, an admin's alone), whether
/// it is on its way, and the server's refusal of it in its words.
public struct CompanyHoldOffer: Equatable, Sendable {
    public enum Act: Equatable, Sendable {
        case pauseAll, resumeAll
    }

    public let held: Bool
    /// What the person may ask; nil for one who is no admin, or whose standing could not be read.
    public let act: Act?
    public let busy: Bool
    public let refusal: String?

    /// Of `held`, the person's `hold` asked, and whether they may ask one (`offers`).
    public init(held: Bool, hold: CompanyHold?, offers: Bool) {
        self.held = held
        act = offers ? (held ? .resumeAll : .pauseAll) : nil
        let asks = hold.map { $0.paused != held } == true
        busy = asks && hold?.failed == nil
        refusal = asks ? hold?.failed.map { ChatWords.refusal($0) ?? $0.description } : nil
    }
}

/// What Configure's first page is drawn from, all of it held already: the foundations read, the person and their server (its pause
/// and the day's spend), the agents' list, what the person may do and their hold of every agent.
public struct ConfigureFacts: Equatable, Sendable {
    public var foundations = Foundations()
    public var me: Me?
    public var agents: SessionStore.AgentsRead?
    public var admin = false
    public var writes = true
    public var standingUnread: String?
    public var companyHold: CompanyHold?
    public var locale = Locale.current

    public init() {}

    /// What `store` holds now, for the person standing as `standing`: the Mac and the phone draw Configure from this one reading.
    @MainActor
    public init(store: SessionStore, standing: AgentsStanding) {
        foundations = store.foundations
        me = store.me
        agents = store.companyAgents
        admin = standing.admin
        writes = standing.writes
        standingUnread = standing.unreadSaid
        companyHold = store.companyHold
    }
}

/// Configure's first page, reached from the drawer: **Company**, a row each for Compute, Skills (the company's and the person's own)
/// and Connectors (the company's and its channels') with how many at its end where they are read; **Agents**, the day's spend against
/// its cap with a line of how much, and whether the company's agents run, how many and how many work now, with Pause all or Resume all
/// for an admin.
public struct ConfigurePanelModel: Equatable, Sendable {
    public enum Page: String, CaseIterable, Sendable {
        case compute, skills, connectors

        public var title: String {
            switch self {
            case .compute: FoundationWords.compute
            case .skills: FoundationWords.skills
            case .connectors: FoundationWords.connectors
            }
        }

        /// What it lists, as its loader and its failure name it: the machines, the skills, the connectors.
        public var listed: String {
            switch self {
            case .compute: FoundationWords.machines
            case .skills, .connectors: title.lowercased()
            }
        }

        /// What its page says under its notice where it lists none.
        public var emptySaid: String {
            switch self {
            case .compute: FoundationWords.noComputeSaid
            case .skills: FoundationWords.noSkillsSaid
            case .connectors: FoundationWords.noConnectorsSaid
            }
        }

        public var symbol: Symbol {
            switch self {
            case .compute: .computer
            case .skills: .skill
            case .connectors: .connector
            }
        }

        /// The foundations it lists: Skills and Connectors the company's and the person's own.
        public var foundations: Set<Foundation> {
            switch self {
            case .compute: [.runners]
            case .skills: [.skills, .personalSkills]
            case .connectors: [.connectors, .personalConnectors]
            }
        }

        /// What tells it changed.
        public var changed: SessionStore.Changed {
            foundations.reduce(into: SessionStore.Changed()) { $0.formUnion($1.changed) }
        }
    }

    /// A row of Company: its page and how many it lists, nil until they are read.
    public struct Row: Equatable, Identifiable, Sendable {
        public let page: Page
        public let count: String?

        public var id: Page {
            page
        }

        /// What VoiceOver says of it.
        public var said: String {
            [page.title, count].compactMap(\.self).joined(separator: ", ")
        }
    }

    /// The day's spend: in money, against the cap where one is set ("$41.80 of $120.00"), and the share of it spent, nil with no cap.
    public struct Spend: Equatable, Sendable {
        public let said: String
        public let share: Double?
    }

    /// Whether the company's agents run: its line, how many there are and work, and the hold an admin may ask.
    public struct Running: Equatable, Sendable {
        public let title: String
        public let detail: String?
        public let glyph: StatusGlyph
        public let hold: CompanyHoldOffer
    }

    public let rows: [Row]
    /// The day's spend; nil until the server says a spend or a budget, so no default amount is ever said.
    public let spend: Spend?
    /// Whether the agents run; nil until the person and the agents' list are both read, so nothing is said of them before.
    public let running: Running?
    /// Why what the person may do could not be read; nothing is offered, and this says why.
    public let standingUnread: String?

    public init(_ facts: ConfigureFacts) {
        rows = Page.allCases.map { Row(page: $0, count: Self.count($0, facts.foundations)) }
        let server = facts.me?.server
        spend = server.flatMap { Self.spend(of: $0, locale: facts.locale) }
        running = server.flatMap { server in facts.agents?.list.map { Self.running(server: server, list: $0, facts: facts) } }
        standingUnread = facts.standingUnread
    }

    /// The day's spend of `server` against its cap; nil where it says neither a spend nor a budget.
    static func spend(of server: Me.Server, locale: Locale) -> Spend? {
        let budget = server.dailyBudgetCents.flatMap { $0 > 0 ? $0 : nil }
        guard server.dailySpentCents != nil || budget != nil else { return nil }
        let spent = server.dailySpentCents ?? 0
        return Spend(said: AgentWords.spend(spent, of: budget, locale: locale), share: budget.map { min(max(Double(spent) / Double($0), 0), 1) })
    }

    /// Whether the agents of `list` run, with the hold the person may ask.
    static func running(server: Me.Server, list: CompanyAgents, facts: ConfigureFacts) -> Running {
        let held = server.agentsPaused == true
        let offers = facts.admin && facts.writes && facts.standingUnread == nil
        let hold = CompanyHoldOffer(held: held, hold: facts.companyHold, offers: offers)
        let company = list.companyAgents ?? []
        let working = company.filter { $0.status == .known(.working) }.count
        let detail = company.isEmpty ? AgentWords.empty : FoundationWords.agents(company.count, working: held ? 0 : working)
        let glyph: StatusGlyph = held ? .paused : working > 0 ? .working : .running
        return Running(title: held ? AgentWords.companyPaused : FoundationWords.running, detail: detail, glyph: glyph, hold: hold)
    }

    /// How many page `page` lists, as its row's end says it; nil while they are read or where they could not be.
    static func count(_ page: Page, _ foundations: Foundations) -> String? {
        switch page {
        case .compute:
            let runners = foundations.runners?.value
            return runners.map { FoundationWords.online($0.filter { $0.status == .known(.online) }.count, of: $0.count) }
        case .skills: return sum(foundations.skills, foundations.personalSkills)
        case .connectors: return sum(foundations.connectors, foundations.personalConnectors)
        }
    }

    /// How many two lists hold together; nil until both are read, or one where the other could not be (its page says so quietly).
    private static func sum<First, Second>(_ first: PageRead<[First]>?, _ second: PageRead<[Second]>?) -> String? {
        switch (first, second) {
        case let (.read(one)?, .read(other)?): (one.count + other.count).formatted()
        case let (.read(one)?, .failed?): one.count.formatted()
        case let (.failed?, .read(other)?): other.count.formatted()
        default: nil
        }
    }
}
