import Foundation
import Observation
import SailAPI
import SailPanels
import SailPhoneSession
import SailSession

/// What the person may do, as the server says it of their sign-in (`whoami.capabilities`): change the company (an admin), and write at
/// all (a viewer may not). A client gates what it offers on these, never on a role it maps to powers itself.
public struct AgentsStanding: Equatable, Sendable {
    public var admin: Bool
    public var writes: Bool

    public init(admin: Bool, writes: Bool) {
        self.admin = admin
        self.writes = writes
    }

    /// Of `whoami`: nothing it does not name; a person not read yet may do nothing.
    public init(_ whoami: Whoami?) {
        let capabilities = whoami?.capabilities ?? []
        admin = capabilities.contains(.known(.admin))
        writes = capabilities.contains(.known(.write))
    }
}

/// The Agents page's and an agent's page's model: the shared ``AgentsPanelModel`` and ``AgentPageModel`` drawn from the phone's
/// session. It listens to the kinds of change they are drawn from (`agents`, `me`, `threads`, `connection`) and no other, so an agent's
/// words arriving draw nothing here; each one draws the model again from the store, kept where nothing it shows changed. The store
/// holds what it shows while the page shows (``start()`` to its end), and reads it all again when the stream comes back after a break.
@MainActor @Observable
final class AgentsFeed {
    /// The page: every agent, or one.
    enum Page: Equatable {
        case all
        case one(String)
    }

    private(set) var panel = AgentsPanelModel(AgentsFacts())
    private(set) var agent: AgentPageModel?
    /// The groups the person chose to see whole.
    private(set) var whole: Set<AgentsPanelModel.Group> = []
    /// How many runs the agent's page asks.
    private(set) var runs = AgentsFeed.firstRuns
    @ObservationIgnored let page: Page
    @ObservationIgnored private let session: PhoneSession
    @ObservationIgnored private let standing: @MainActor () -> AgentsStanding
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private var subscription: Subscription?
    @ObservationIgnored private var wasLive = true

    static let kinds: SessionStore.Changed = [.agents, .me, .threads, .connection]
    static let firstRuns = 20, moreRuns = 30

    init(session: PhoneSession, page: Page, standing: @escaping @MainActor () -> AgentsStanding, now: @escaping @MainActor () -> Date = { Date() }) {
        self.session = session
        self.page = page
        self.standing = standing
        self.now = now
    }

    var store: SessionStore {
        session.store
    }

    /// The page shows: the store holds what it shows, and every change of its kinds draws it again.
    func start() {
        guard subscription == nil else { return }
        subscription = session.subscribe(to: Self.kinds) { [weak self] changed in self?.heard(changed) }
        store.showAgents()
        if case let .one(id) = page { store.showRuns(of: id, limit: runs) }
        redraw()
    }

    /// A feed that never started holds nothing, so it lets go of nothing.
    isolated deinit {
        guard let subscription else { return }
        subscription.cancel()
        if case let .one(id) = page { store.hideRuns(of: id) }
        store.hideAgents()
    }

    private func heard(_ changed: SessionStore.Changed) {
        if changed.contains(.connection) {
            let live = store.connection == .live
            if live, !wasLive { store.readAgentsAgain() }
            wasLive = live
        }
        redraw()
    }

    /// Both models drawn again from the store, as of now; each kept where nothing it shows changed.
    func redraw() {
        let facts = facts()
        switch page {
        case .all:
            let drawn = AgentsPanelModel(facts, whole: whole)
            if drawn != panel { panel = drawn }
        case let .one(id):
            let drawn = AgentPageModel(id, facts: facts, runs: store.routineRuns)
            if drawn != agent { agent = drawn }
        }
    }

    /// What the models are drawn from, as the store holds it: the desks looked up only for the agents that keep one, in their own
    /// channel's threads.
    func facts() -> AgentsFacts {
        var facts = AgentsFacts()
        let list = store.companyAgents?.list
        facts.agents = list
        facts.agentsFailed = store.companyAgents.flatMap { if case let .failed(error) = $0 { error } else { nil } }
        facts.routines = store.routines?.value
        facts.me = store.me
        let standing = standing()
        (facts.admin, facts.writes) = (standing.admin, standing.writes)
        facts.now = now()
        var desks: [String: ChannelThread] = [:]
        for agent in list?.companyAgents ?? [] where agent.threadID != nil && (page == .one(agent.id) || agent.status == .known(.working)) {
            if let desk = store.threads[agent.channelID]?.first(where: { $0.id == agent.threadID }) { desks[desk.id] = desk }
        }
        facts.desks = desks
        for routine in store.agentWrites.keys {
            if let outcome = store.outcome(ofAgent: routine) { facts.outcomes[routine] = outcome }
        }
        facts.companyHold = store.companyHold
        return facts
    }

    // MARK: Acts

    func showWhole(_ group: AgentsPanelModel.Group) {
        whole.insert(group)
        redraw()
    }

    func tryAgain() {
        store.readCompanyAgents()
        store.readAgentsAgain()
    }

    func resume(_ id: String, in channel: String) {
        store.letGoAgentWrite(id)
        store.resume(agent: id, in: channel)
    }

    func pause(_ id: String) {
        store.letGoAgentWrite(id)
        store.pause(agent: id)
    }

    func runNow(_ id: String) {
        store.letGoAgentWrite(id)
        store.runNow(agent: id)
    }

    func holdAll(_ paused: Bool) {
        store.letGoCompanyHold()
        store.holdCompanyAgents(paused)
    }

    /// The agent's page asks for more of its runs.
    func moreRuns() {
        guard case let .one(id) = page else { return }
        runs = min(runs + Self.moreRuns, SessionStore.mostRuns)
        store.showRuns(of: id, limit: runs)
    }

    /// The agent's page reads its runs again, after they could not be read.
    func readRunsAgain() {
        guard case let .one(id) = page else { return }
        store.hideRuns(of: id)
        store.showRuns(of: id, limit: runs)
    }

    /// The channel company agent `id` lives in, for its resume.
    func channel(of id: String) -> String? {
        store.companyAgents?.list?.companyAgents?.first { $0.id == id }?.channelID
    }
}
