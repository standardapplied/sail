import Foundation
import Observation
import SailAPI
import SailPanels
import SailSession

/// Configure ▸ Agents and an agent's page, the phone's shared models drawn from the Mac's store: the Agents page
/// (``AgentsPanelModel``) with the company's hold and the day's spend against its cap (``ConfigurePanelModel``), and one agent's page
/// (``AgentPageModel``) with its runs, from the kit's one reading of the store (``AgentsFacts/init(store:standing:page:schedules:now:)``).
/// While a page shows the store holds the agents, the routines and the agent's runs (``show(agent:)`` to ``hide()``) and keeps them live
/// by the stream; a change of the kinds they are drawn from draws them again, a change of threads only where a desk drawn changed, and
/// the stream back after a break reads them all again. A write goes through the store, busy in place and refused in the server's
/// words; Run now and Pause all agents are asked first (``asks``).
@Observable
@MainActor
package final class ConfigureAgents {
    /// What a write asks before it goes: Run now, with what it costs and where it writes; Pause all agents, with what it holds.
    package enum Question: Equatable, Sendable {
        case runNow(name: String, said: String)
        case pauseAll

        package var title: String {
            switch self {
            case let .runNow(name, _): AgentWords.runNowAsk(name)
            case .pauseAll: AgentWords.pauseAll + "?"
            }
        }

        package var body: String {
            switch self {
            case let .runNow(_, said): said
            case .pauseAll: AgentWords.pauseAllSaid
            }
        }

        /// Its confirm button's words.
        package var confirm: String {
            switch self {
            case .runNow: AgentWords.runNow
            case .pauseAll: AgentWords.pause
            }
        }
    }

    package private(set) var panel = AgentsPanelModel(AgentsFacts())
    /// The company's hold and the day's spend, as Configure's Agents on the phone says them.
    package private(set) var company = ConfigurePanelModel(ConfigureFacts())
    /// The agent whose page shows; nil while the list does.
    package private(set) var agent: AgentPageModel?
    /// The groups the person chose to see whole.
    package private(set) var whole: Set<AgentsPanelModel.Group> = []
    /// How many runs the agent's page asks.
    package private(set) var runs = ConfigureAgents.firstRuns
    /// The agent whose page shows, by its id; nil while the list does, and while no page of the agents shows (``shows``).
    package private(set) var page: String?
    /// A page of the agents shows: the store holds what it draws.
    package private(set) var shows = false
    /// The form that makes a company agent or edits one, a page over the list.
    package let editing = ConfigureAgentEdit()
    /// How many times the models were drawn again from the store, which a test reads.
    @ObservationIgnored package private(set) var builds = 0

    /// The store of the person signed in; nil, no one is. Set while a page shows, the holds of the last are given back.
    @ObservationIgnored var store: SessionStore? {
        willSet { if newValue !== store { letGo() } }
        didSet {
            guard store !== oldValue else { return }
            rereads = AgentsRereads()
            editing.use(store)
            if shows { hold() }
        }
    }

    /// What the person may do, as their sign-in says it, read each time the pages draw.
    @ObservationIgnored package var standing: @MainActor () -> AgentsStanding = { AgentsStanding(nil) } {
        didSet { editing.standing = standing }
    }

    /// Reads the person's sign-in again (their role may have changed); the pages draw again once it answers.
    @ObservationIgnored package var refreshStanding: @MainActor () async -> Void = {}
    @ObservationIgnored package var now: @MainActor () -> Date = { Date() } {
        didSet { editing.now = now }
    }

    /// Asks the person `question`, telling `answer` whether they confirmed it; false where it could not be asked (a sheet is up).
    @ObservationIgnored var asks: @MainActor (Question, _ answer: @escaping @MainActor (Bool) -> Void) -> Bool = { _, _ in false }
    /// A thread opened from an agent's page (its desk, a run's): its channel and the thread.
    @ObservationIgnored var onThread: @MainActor (_ channel: String, _ thread: String) -> Void = { _, _ in }
    @ObservationIgnored private var holds: (agents: Int?, runs: Int?) = (nil, nil)
    @ObservationIgnored private var schedules = ScheduleBook()
    @ObservationIgnored private var drawnDesks: [String: ChannelThread] = [:]
    @ObservationIgnored private var rereads = AgentsRereads()

    /// The kinds of change the pages are drawn from: the agents and routines, the person and their server (its hold, its spend), their
    /// channels' threads (a desk's turn), the connection, and the company's people (a role among them).
    static let kinds: SessionStore.Changed = [.agents, .me, .threads, .connection, .people]
    package static let firstRuns = 20, moreRuns = 30

    package init() {}

    /// The Agents page shows, or agent `id`'s page: the store holds the agents, the routines and, for an agent's page, its runs, the
    /// holds of what no longer shows given back.
    package func show(agent id: String?) {
        guard !shows || id != page else { return }
        let before = page
        (shows, page) = (true, id)
        if before != id { runs = Self.firstRuns }
        if holds.agents == nil { holds.agents = store?.showAgents() }
        if let before, before != id { store?.hideRuns(of: before, token: holds.runs) }
        if let id, before != id || holds.runs == nil { holds.runs = store?.showRuns(of: id, limit: runs) }
        redraw()
    }

    /// No page of the agents shows: every hold is given back.
    package func hide() {
        guard shows else { return }
        letGo()
        (shows, page) = (false, nil)
        rereads = AgentsRereads()
    }

    private func hold() {
        holds.agents = store?.showAgents()
        if let page { holds.runs = store?.showRuns(of: page, limit: runs) }
        redraw()
    }

    private func letGo() {
        if let page { store?.hideRuns(of: page, token: holds.runs) }
        store?.hideAgents(holds.agents)
        holds = (nil, nil)
    }

    /// What the store told while a page of the agents shows, decided on the kinds the pages are drawn from alone (a message among
    /// them draws nothing): drawn again where one of them changed; a change of threads alone only where a desk drawn changed; the
    /// stream back after a break reads everything shown again, and it or the company's people changed reads again what the person may
    /// do (``AgentsRereads``, as the phone does).
    package func told(_ changed: SessionStore.Changed) {
        editing.told(changed)
        guard shows, let store else { return }
        let asked = rereads.heard(changed, live: store.connection == .live)
        if asked.everything { store.readAgentsAgain() }
        if asked.standing { rereadStanding() }
        let relevant = changed.intersection(Self.kinds)
        guard !relevant.isEmpty else { return }
        if relevant == .threads, desks() == drawnDesks { return }
        redraw()
    }

    /// The person's sign-in read again, then the pages drawn with what it says.
    private func rereadStanding() {
        Task { [weak self] in
            await self?.refreshStanding()
            self?.redraw()
        }
    }

    /// Both models drawn again from the store, as of now; each kept where nothing it shows changed.
    package func redraw() {
        guard let store else { return }
        builds += 1
        let standing = standing()
        let facts = AgentsFacts(store: store, standing: standing, page: page, schedules: &schedules, now: now())
        drawnDesks = facts.desks
        let drawn = AgentsPanelModel(facts, whole: whole)
        if drawn != panel { panel = drawn }
        let line = ConfigurePanelModel(ConfigureFacts(store: store, standing: standing))
        if line != company { company = line }
        let one = page.map { AgentPageModel($0, facts: facts, runs: store.routineRuns[$0]) }
        if one != agent { agent = one }
    }

    private func desks() -> [String: ChannelThread] {
        AgentsFacts.desks(of: store?.companyAgents?.list?.companyAgents ?? [], in: store?.threads ?? [:], page: page)
    }

    /// What the list offers to add, in the kit's words, where the person may make an agent: anyone who writes, in a channel of theirs.
    package var adds: String? {
        panel.adds ? AgentFormWords.newAgent : nil
    }

    // MARK: Acts

    package func showWhole(_ group: AgentsPanelModel.Group) {
        whole.insert(group)
        redraw()
    }

    /// Try again: everything the page shows read again through its own hold, once.
    package func tryAgain() {
        store?.readAgentsAgain()
    }

    package func letGoRefusal(_ id: String) {
        store?.letGoAgentWrite(id)
    }

    package func letGoHold() {
        store?.letGoCompanyHold()
    }

    /// Resume company agent `id`, in its channel.
    package func resume(_ id: String) {
        guard let channel = channel(of: id) else { return }
        store?.letGoAgentWrite(id)
        store?.resume(agent: id, in: channel)
    }

    package func pause(_ id: String) {
        store?.letGoAgentWrite(id)
        store?.pause(agent: id)
    }

    /// Run now on the agent's page: asked first, with what it costs and where it writes, then sent to the store it was asked of, and
    /// to no other.
    package func askRunNow() {
        guard let agent, agent.acts.contains(.runNow) else { return }
        let id = agent.id, asking = store
        _ = asks(.runNow(name: agent.name, said: agent.runNowSaid)) { [weak self] confirmed in
            guard confirmed, let self, let store, store === asking else { return }
            store.letGoAgentWrite(id)
            store.runNow(agent: id)
        }
    }

    /// Pause all agents, asked first; Resume all at once. What is confirmed goes only to the store it was asked of: another person
    /// signed in meanwhile sends nothing.
    package func holdAll(_ paused: Bool) {
        guard paused else { return send(hold: false) }
        let asking = store
        _ = asks(.pauseAll) { [weak self] confirmed in
            guard confirmed, let self, let store, store === asking else { return }
            send(hold: true)
        }
    }

    private func send(hold paused: Bool) {
        store?.letGoCompanyHold()
        store?.holdCompanyAgents(paused)
    }

    /// The agent's page asks for more of its runs, while more may be asked: drawn again at once, so Show more runs is not offered
    /// while that read is out (its runs as many as asked only once it lands), and two presses never skip a page.
    package func moreRuns() {
        guard let page, case .listed(_, more: true)? = agent?.runs else { return }
        runs = min(runs + Self.moreRuns, SessionStore.mostRuns)
        store?.askRuns(of: page, limit: runs)
        redraw()
    }

    /// The agent's page reads its runs again, after they could not be read.
    package func readRunsAgain() {
        guard let page else { return }
        store?.readRunsAgain(of: page)
    }

    /// A thread of the agent's page opened: its desk, or the thread a run ran in, in the agent's channel.
    package func open(thread: String) {
        guard let page, let channel = channel(of: page) else { return }
        onThread(channel, thread)
    }

    /// The channel company agent `id` lives in.
    func channel(of id: String) -> String? {
        store?.companyAgents?.list?.companyAgents?.first { $0.id == id }?.channelID
    }
}
