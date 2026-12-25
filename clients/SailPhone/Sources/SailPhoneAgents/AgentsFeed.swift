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
    /// Why the sign-in's capabilities could not be read: nothing is offered, and the page says why.
    public var unread: String?

    public init(admin: Bool, writes: Bool, unread: String? = nil) {
        self.admin = admin
        self.writes = writes
        self.unread = unread
    }

    /// Of `whoami`: nothing it does not name; a person not read yet may do nothing.
    public init(_ whoami: Whoami?) {
        let capabilities = whoami?.capabilities ?? []
        admin = capabilities.contains(.known(.admin))
        writes = capabilities.contains(.known(.write))
    }

    /// Of a sign-in whose capabilities could not be read, saying why in `words`.
    public static func unread(_ words: String) -> Self {
        Self(admin: false, writes: false, unread: words)
    }
}

/// The Agents page's and an agent's page's model: the shared ``AgentsPanelModel`` and ``AgentPageModel`` drawn from the phone's
/// session. It listens to the kinds of change they are drawn from (`agents`, `me`, `connection`, `people` for the person's standing,
/// and `threads` for what a working agent's desk is doing) and no other, so an agent's words arriving draw nothing here; a change of
/// threads draws again only where a working agent's desk it shows changed, so a company's every turn step draws nothing for the agents
/// that are not working. Each schedule's words are worked out once a routine, until the routines change. The store holds what it
/// shows while the page shows (``start()`` to its end), and reads it all again when the stream comes back after a break.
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
    /// Reads the person's sign-in again (their role may have changed), then draws again.
    @ObservationIgnored private let refreshStanding: @MainActor () async -> Void
    @ObservationIgnored private var subscription: Subscription?
    @ObservationIgnored private var wasLive = true
    /// How many times the model was drawn again from the store, which a test reads.
    @ObservationIgnored private(set) var builds = 0
    /// The desks last drawn, by thread: a change of threads that leaves them as they were draws nothing.
    @ObservationIgnored private var drawnDesks: [String: ChannelThread] = [:]
    /// Each routine's first schedule in words, worked out for the routines it was worked out from.
    @ObservationIgnored private var schedules: (of: [Routine]?, words: [String: String]) = (nil, [:])

    static let kinds: SessionStore.Changed = [.agents, .me, .threads, .connection, .people]
    static let firstRuns = 20, moreRuns = 30

    init(
        session: PhoneSession, page: Page, standing: @escaping @MainActor () -> AgentsStanding, refreshStanding: @escaping @MainActor () async -> Void = {},
        now: @escaping @MainActor () -> Date = { Date() }
    ) {
        self.session = session
        self.page = page
        self.standing = standing
        self.refreshStanding = refreshStanding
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
        if changed.contains(.people) { rereadStanding() }
        if changed == .threads, desks() == drawnDesks { return }
        redraw()
    }

    /// The company's people changed (`person.changed`, a role among them): the person's sign-in is read again, and the page drawn with
    /// what it says.
    private func rereadStanding() {
        Task { [weak self] in
            await self?.refreshStanding()
            self?.redraw()
        }
    }

    /// Both models drawn again from the store, as of now; each kept where nothing it shows changed.
    func redraw() {
        builds += 1
        let facts = facts()
        drawnDesks = facts.desks
        switch page {
        case .all:
            let drawn = AgentsPanelModel(facts, whole: whole)
            if drawn != panel { panel = drawn }
        case let .one(id):
            let drawn = AgentPageModel(id, facts: facts, runs: store.routineRuns[id])
            if drawn != agent { agent = drawn }
        }
    }

    /// What the models are drawn from, as the store holds it: the desks looked up only for the agents that keep one and work (or whose
    /// page this is), in their own channel's threads; the names only of the people an agent waits on, from its channel's members held.
    func facts() -> AgentsFacts {
        var facts = AgentsFacts()
        let list = store.companyAgents?.list
        facts.agents = list
        facts.agentsFailed = store.companyAgents.flatMap { if case let .failed(error) = $0 { error } else { nil } }
        facts.routines = store.routines?.value
        facts.routinesFailed = store.routines?.failure
        facts.me = store.me
        let standing = standing()
        (facts.admin, facts.writes, facts.standingUnread) = (standing.admin, standing.writes, standing.unread.map { AgentWords.standingUnread + " " + $0 })
        facts.now = now()
        facts.desks = desks()
        for agent in list?.companyAgents ?? [] {
            guard let owner = agent.needsSignInBy, owner != store.me?.person.id else { continue }
            if let name = store.members[agent.channelID]?.first(where: { $0.id == owner })?.name { facts.names[owner] = name }
        }
        facts.schedules = schedules(for: facts.routines, calendar: facts.calendar)
        for routine in store.agentWrites.keys {
            if let outcome = store.outcome(ofAgent: routine) { facts.outcomes[routine] = outcome }
        }
        facts.companyHold = store.companyHold
        return facts
    }

    /// The desks the page draws: of the agents that work, or of the agent whose page this is.
    private func desks() -> [String: ChannelThread] {
        var desks: [String: ChannelThread] = [:]
        for agent in store.companyAgents?.list?.companyAgents ?? [] where agent.threadID != nil && (page == .one(agent.id) || agent.status == .known(.working)) {
            if let desk = store.threads[agent.channelID]?.first(where: { $0.id == agent.threadID }) { desks[desk.id] = desk }
        }
        return desks
    }

    /// Each routine's first schedule in words, worked out again only when the routines changed.
    private func schedules(for routines: [Routine]?, calendar: Calendar) -> [String: String] {
        guard routines != schedules.of else { return schedules.words }
        var words: [String: String] = [:]
        for routine in routines ?? [] {
            if let said = AgentsFacts.said(ScheduleWords.firstSchedule(of: routine, calendar: calendar)) { words[routine.id] = said }
        }
        schedules = (routines, words)
        return words
    }

    // MARK: Acts

    func showWhole(_ group: AgentsPanelModel.Group) {
        whole.insert(group)
        redraw()
    }

    /// Try again: everything the page shows read again through its own hold, once.
    func tryAgain() {
        store.readAgentsAgain()
    }

    func letGoRefusal(_ id: String) {
        store.letGoAgentWrite(id)
    }

    func letGoHold() {
        store.letGoCompanyHold()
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
        store.askRuns(of: id, limit: runs)
    }

    /// The agent's page reads its runs again, after they could not be read.
    func readRunsAgain() {
        guard case let .one(id) = page else { return }
        store.readRunsAgain(of: id)
    }

    /// The channel company agent `id` lives in, for its resume.
    func channel(of id: String) -> String? {
        store.companyAgents?.list?.companyAgents?.first { $0.id == id }?.channelID
    }
}
