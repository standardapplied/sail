import Foundation
import Observation
import SailPhoneSession
import SailPhoneShell
import SailSession

/// What Home draws from: ``HomeFacts`` worked out from the store, told to the screen only when they differ from what it shows, and the
/// sections the person folded.
///
/// It has the store hold Home's reads once the person is read: the threads at work across every channel (each channel's count), the
/// company's agents (the Agents page's own read) and every artifact the person may see; each is held, and kept true by the stream, so
/// Home shown again paints from the store with no request first. The agents' list is held only while Home shows: shown again, it is
/// read again, and the rows last drawn stay until it answers. It listens to the kinds its rows are made of and to no other, and only
/// while Home is on screen (``show(_:)``): a person reading a thread costs Home nothing. The agents' section, grouped
/// from the whole list, is worked out again only on its own kinds of change, so a company's every turn step costs it nothing. Many changes in one turn
/// of the main queue are one draw. While the person's finger is on the list (``hold(_:)``) the rows are not moved under it.
@MainActor @Observable
final class HomeFeed {
    static let kinds: SessionStore.Changed = [.me, .inbox, .counts, .running, .threads, .thread, .connection, .agents, .artifacts]

    private(set) var facts = HomeFacts.loading
    /// The sections the person folded, as kept for the company.
    private(set) var folds = HomeFolds()
    /// The person asked to see every channel (Show all): until Home is made anew.
    private(set) var everyChannel = false
    /// How many times the facts were worked out, which a test reads.
    @ObservationIgnored private(set) var drawn = 0
    /// How many times the screen was told new facts, which a test reads.
    @ObservationIgnored private(set) var shown = 0
    /// How many times the agents' section was worked out, which a test reads.
    @ObservationIgnored private(set) var agentsDrawn = 0
    @ObservationIgnored private let session: PhoneSession
    @ObservationIgnored private let recents: @MainActor () -> [Recent]
    @ObservationIgnored private let now: @MainActor () -> Date
    /// Where the folds are kept; nil keeps them for this showing alone.
    @ObservationIgnored private let defaults: UserDefaults?
    /// The company whose folds are held.
    @ObservationIgnored private var company: String?
    @ObservationIgnored private var subscription: Subscription?
    @ObservationIgnored private var scheduled = false
    /// The kinds of change heard since the last draw.
    @ObservationIgnored private var heard: SessionStore.Changed = []
    /// Whether the store was asked to hold what Home shows (the threads at work, the agents' list by its token, every artifact).
    @ObservationIgnored private var holds: (asked: Bool, agents: Int?) = (false, nil)
    /// The person's finger is on the list: new facts wait.
    @ObservationIgnored private var held = false
    @ObservationIgnored private var agents = HomeFacts.Listing<HomeFacts.AgentLine>.reading
    /// Who the person is and whether the company's agents are held, as the agents' rows were last worked out with.
    @ObservationIgnored private var agentsStanding: [String]?

    init(
        session: PhoneSession, recents: @escaping @MainActor () -> [Recent], defaults: UserDefaults? = nil, folded: Set<HomeFacts.Section>? = nil,
        now: @escaping @MainActor () -> Date = { Date() }
    ) {
        self.session = session
        self.recents = recents
        self.defaults = folded == nil ? defaults : nil
        self.now = now
        if let folded { folds = HomeFolds(folded: folded) }
    }

    isolated deinit {
        subscription?.cancel()
        release()
    }

    /// Whether this feed reads `session`.
    func serves(_ session: PhoneSession) -> Bool {
        self.session === session
    }

    /// Starts listening and shows what the store holds now. Once; ``stop()`` ends it.
    func start() {
        guard subscription == nil else { return }
        subscription = session.subscribe(to: Self.kinds) { [weak self] changed in self?.scheduleDraw(changed) }
        heard = Self.kinds
        draw()
    }

    func stop() {
        subscription?.cancel()
        subscription = nil
        held = false
        release()
    }

    /// Home is on screen, or not (a page pushed over it, another tab, Settings): listening only while it is.
    func show(_ shown: Bool) {
        shown ? start() : stop()
    }

    /// The person's finger is on the list, or lifted: the rows stay where they are while it is down.
    func hold(_ down: Bool) {
        guard down != held else { return }
        held = down
        if !down { draw() }
    }

    /// A draw at the end of this turn of the main queue: a thread event for each of hundreds of working agents is one draw.
    func scheduleDraw(_ changed: SessionStore.Changed = []) {
        heard.formUnion(changed)
        guard !scheduled else { return }
        scheduled = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            scheduled = false
            draw()
        }
    }

    /// The facts worked out again from the store, and told to the screen where they differ; the reads asked once a showing, when the
    /// person is read.
    func draw() {
        guard subscription != nil else { return }
        let store = session.store
        if let me = store.me {
            hold(store)
            restoreFolds(company: me.server.id)
        }
        drawn += 1
        let changed = heard
        heard = []
        // The agents' rows read of the person only who they are and whether the company's agents are held: a change of `me` that
        // leaves both as they were (a channel's flags, a count) works nothing out again.
        let standing = store.me.map { [$0.person.id, $0.server.agentsPaused == true ? "held" : ""] }
        let redrawsAgents = !changed.isDisjoint(with: [.agents, .connection]) || standing != agentsStanding
        if redrawsAgents {
            agentsStanding = standing
            agents = Self.keeping(agents, HomeFacts.agents(store, now: now()))
            agentsDrawn += 1
        }
        let artifacts = HomeFacts.artifacts(store)
        let next = HomeFacts(store: store, recents: recents(), agents: agents, artifacts: artifacts)
        guard !held, next != facts else { return }
        facts = next
        shown += 1
    }

    /// The rows last drawn stay while the list is read again (Home shown again); a failure or a new answer takes their place.
    private static func keeping<Row: Equatable & Sendable>(_ old: HomeFacts.Listing<Row>, _ new: HomeFacts.Listing<Row>) -> HomeFacts.Listing<Row> {
        new.state == .reading && old.state == .read ? old : new
    }

    /// What Home shows held by the store while it shows: asked once a showing, so a read that failed waits for Try again, never
    /// asked again by the draw its own failure starts.
    private func hold(_ store: SessionStore) {
        guard !holds.asked else { return }
        holds.asked = true
        store.watchRunning()
        holds.agents = store.watchCompanyAgents()
        store.list(artifactsOf: SessionStore.everyArtifact)
    }

    private func release() {
        guard holds.asked else { return }
        let store = session.store
        if let token = holds.agents { store.unwatchCompanyAgents(token) }
        store.unlist(artifactsOf: SessionStore.everyArtifact)
        holds = (false, nil)
    }

    private func restoreFolds(company id: String) {
        guard company != id else { return }
        company = id
        if let defaults { folds = HomeFolds.read(company: id, from: defaults) }
    }

    // MARK: What the person does

    /// Folds `section`, or opens it: kept for the company.
    func toggle(_ section: HomeFacts.Section) {
        folds.toggle(section)
        if let company, let defaults { folds.write(company: company, to: defaults) }
    }

    /// Show all under the channels.
    func showEveryChannel() {
        everyChannel = true
    }

    /// Try again on a section that could not be read, or on the person.
    func retry(_ scope: SessionStore.Scope) {
        session.store.retry(scope)
        scheduleDraw()
    }

    /// Try again on the agents' section: their list read again.
    func retryAgents() {
        guard holds.asked else { return }
        if let token = holds.agents { session.store.unwatchCompanyAgents(token) }
        holds.agents = session.store.watchCompanyAgents()
        scheduleDraw([.agents])
    }
}
