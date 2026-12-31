import Foundation
import Observation
import SailAPI
import SailSession

/// A webhook trigger just made: where it is called and its secret, shown once on its sheet and let go as the sheet closes.
public struct WebhookShown: Identifiable, Equatable, Sendable {
    public let id: String
    /// Where it is called; nil where the app does not know the server's address, the sheet then saying the route.
    public let address: String?
    public let secret: WebhookSecret

    /// The secret as its sheet draws it: its kind's prefix and dots, so it is not read over a shoulder (its copy takes it whole).
    public var masked: String {
        FormWords.masked(secret.revealed)
    }
}

/// One company agent's edit page over the store, the same on the Mac and the phone: the ``AgentForm`` it draws, made as the agent is
/// read (a new agent's at once) and told each later read of it (another person's change, ``heard()``); the save, sent write by write
/// in the form's order through the store's one write at a time of each object; the delete; and the webhooks made by a save, each
/// shown once. A secret is held here only until its sheet closes (``closeWebhook()``), and nowhere else.
@MainActor @Observable
public final class AgentEditor {
    public enum State: Equatable, Sendable {
        case reading
        case failed(String, mayTryAgain: Bool)
        case shown
    }

    public private(set) var state = State.reading
    public private(set) var form: AgentForm?
    /// The webhooks the last save made, the first shown on its sheet.
    public private(set) var webhooks: [WebhookShown] = []
    public private(set) var deleting = false
    public private(set) var deleteRefusal: String?
    /// The agent is deleted: the page goes.
    public private(set) var deleted = false

    @ObservationIgnored private let store: SessionStore
    @ObservationIgnored private var agent: String?
    /// The channel a new agent starts at home in.
    @ObservationIgnored private let home: String?
    @ObservationIgnored private let standing: @MainActor () -> AgentsStanding
    @ObservationIgnored private let server: @MainActor () -> URL?
    @ObservationIgnored private let zone: String
    @ObservationIgnored private var hold: Int?
    @ObservationIgnored private var agentsWatch: Int?
    @ObservationIgnored private var applied: AgentHeld?
    /// The reads of the agent that went before this page's last save was over: none of them is taken.
    @ObservationIgnored private var takesAfter = 0
    /// The page went: a save still on its way finishes its writes and keeps any secret they make, but holds nothing more of the store.
    @ObservationIgnored private var stopped = false
    /// When the page was opened: a create whose answer was lost takes the agent it finds under its slug only if it was made since.
    @ObservationIgnored private let opened: Date

    /// The page of company agent `agent`, or of a new one (nil); `standing` says what the person may do, `server` where the server
    /// is (a webhook's address), `zone` the zone a new schedule is read in, `home` the channel a new one starts at home in.
    public init(
        store: SessionStore, agent: String?, home: String? = nil, standing: @escaping @MainActor () -> AgentsStanding,
        server: @escaping @MainActor () -> URL?,
        zone: String = TimeZone.current.identifier, now: @MainActor () -> Date = { Date() }
    ) {
        opened = now()
        self.store = store
        self.agent = agent
        self.home = home
        self.standing = standing
        self.server = server
        self.zone = zone
    }

    /// The agent's id, once it exists.
    public var id: String? {
        agent
    }

    /// The page shows: the agent is read and held (a new agent's form made at once), and the coding agents are read for its engine.
    public func start() {
        guard hold == nil, agentsWatch == nil else { return }
        agentsWatch = store.watchCompanyAgents()
        if let agent {
            hold = store.showAgentEdit(agent)
            heard()
        } else {
            let first = harnesses.first?.id
            form = AgentForm(writes: standing().writes, channel: home, agent: first, zone: zone, channels: channelNames)
            state = .shown
        }
    }

    /// The page is gone: what it held is let go, and a save still on its way takes no hold again. A secret a write makes after this is
    /// still kept for its sheet: it is said once, never dropped unseen.
    public func stop() {
        stopped = true
        if let agent { store.hideAgentEdit(agent, token: hold) }
        if let agentsWatch { store.unwatchCompanyAgents(agentsWatch) }
        (hold, agentsWatch) = (nil, nil)
    }

    /// The store changed what the page shows: a new agent runs on the first coding agent once the agents' list is read; a read of the
    /// agent that is new is taken, the first as the form, a later one as another person's change; never while a save is on its way, nor
    /// one that went before the last save was over (its writes overtook it).
    public func heard() {
        if agent == nil, let first = harnesses.first { form?.runs(on: first.id) }
        guard let agent, form?.saving != true, let read = store.heldAgent(agent) else { return }
        guard form == nil || store.heldAgentRead(agent) > takesAfter else { return }
        switch read {
        case .reading:
            if form == nil { state = .reading }
        case let .failed(error):
            if form == nil { state = .failed(AgentForm.words(error), mayTryAgain: error.mayTryAgain) }
        case let .read(held):
            guard held != applied else { return }
            applied = held
            if var shown = form {
                shown.reread(held)
                form = shown
            } else {
                let me = store.me?.person.id
                let standing = standing()
                form = AgentForm(held, me: me, admin: standing.admin, writes: standing.writes, zone: zone, channels: channelNames)
            }
            state = .shown
        }
    }

    /// Try again, after the agent could not be read.
    public func tryAgain() {
        guard let agent else { return }
        store.readAgentEditAgain(agent)
    }

    // MARK: The person's edits

    public var values: AgentValues {
        get { form?.values ?? AgentValues() }
        set { form?.values = newValue }
    }

    public func add(_ draft: TriggerDraft) {
        form?.add(draft)
    }

    public func change(trigger id: String, to draft: TriggerDraft) {
        form?.change(trigger: id, to: draft)
    }

    public func turn(trigger id: String, on: Bool) {
        form?.turn(trigger: id, on: on)
    }

    public func delete(trigger id: String) {
        form?.delete(trigger: id)
    }

    public func grant(_ action: RoutineGrant.Action, in channel: String, _ wanted: Bool) {
        form?.grant(action, in: channel, wanted)
    }

    public func letGoNotice() {
        form?.letGoNotice()
    }

    /// The webhook `id`'s sheet closed: its secret is let go, and the next one made (if any) is shown.
    public func closeWebhook(_ id: String) {
        webhooks.removeAll { $0.id == id }
    }

    // MARK: What the page offers

    /// The channels the person is an active member of, which a home channel and a grant are picked from, by name.
    public var channels: [Channel] {
        (store.me?.channels ?? []).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// The coding agents a company agent may run on, as the agents' list names them.
    public var harnesses: [(id: String, name: String)] {
        (store.companyAgents?.list?.agents ?? []).map { (agent: CompanyAgent) -> (id: String, name: String) in (id: agent.harness, name: agent.name) }
    }

    private var channelNames: [String: String] {
        Dictionary((store.me?.channels ?? []).map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
    }

    /// Where a webhook trigger `trigger` is called, on the person's server; the routine's own webhook where `own`.
    public func address(of trigger: String, own: Bool = false, routine: String? = nil) -> String? {
        guard let server = server(), let routine = routine ?? agent else { return nil }
        let path = own ? "/v1/webhooks/routines/" + routine : "/v1/webhooks/triggers/" + trigger
        return server.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + path
    }

    // MARK: Writes

    /// The check pressed: each write of the save sent in turn, each answer or refusal told to the form where it lands.
    public func save() async {
        guard var begun = form, begun.save() else { return }
        form = begun
        while let ask = form?.next() {
            do throws(SailError) {
                let answer = try await send(ask)
                form?.answered(ask, with: answer)
            } catch {
                form?.refused(ask, error)
            }
        }
        guard let agent, !stopped else { return }
        takesAfter = store.agentReadsSent(agent)
        if hold == nil { hold = store.showAgentEdit(agent) } else { store.readAgentEditAgain(agent) }
    }

    private func send(_ ask: AgentAsk) async throws(SailError) -> AgentAnswer {
        switch ask {
        case let .create(fields):
            let made: RoutineSettings
            do throws(SailError) {
                made = try await store.createAgent(fields)
            } catch {
                guard let found = await madeBefore(fields, refused: error) else { throw error }
                made = found
            }
            agent = made.id
            return .routine(made)
        case let .change(routine, fields):
            return .routine(try await store.changeAgent(routine, fields))
        case let .addTrigger(_, routine, fields):
            let made = try await store.addTrigger(to: routine, fields)
            if let secret = made.secret {
                webhooks.append(WebhookShown(id: made.trigger.id, address: address(of: made.trigger.id, routine: routine), secret: secret))
            }
            return .trigger(made.trigger)
        case let .changeTrigger(_, trigger, routine, fields):
            return .trigger(try await store.changeTrigger(trigger, of: routine, fields))
        case let .deleteTrigger(_, trigger, routine):
            try await store.deleteTrigger(trigger, of: routine)
            return .gone
        case let .grant(_, routine, action, channel):
            return .grant(try await store.grant(action, in: channel, to: routine))
        case let .revoke(_, grant, routine):
            try await store.revokeGrant(grant, of: routine)
            return .gone
        }
    }

    /// A create sent again after its answer was lost, refused for its slug taken: the agent under that slug, where the person made it
    /// since this page opened (so the first create landed); nil where it is someone else's, older, or not to be read, the refusal then
    /// standing.
    private func madeBefore(_ fields: RoutineFields, refused error: SailError) async -> RoutineSettings? {
        guard form?.createUnconfirmed != nil, let slug = fields.slug, case let .refused(refusal) = error, refusal.code == .known(.conflict) else { return nil }
        guard let found = try? await store.agentRoutine(slug), let me = store.me?.person.id, found.createdBy == me else { return nil }
        guard let made = found.createdAt, made >= opened else { return nil }
        return found
    }

    /// Delete agent, asked first: the agent deleted and the page gone, or the server's refusal said.
    public func delete() async {
        guard let agent, !deleting, form?.mayEdit == true, form?.saving != true else { return }
        (deleting, deleteRefusal) = (true, nil)
        do throws(SailError) {
            try await store.deleteAgent(agent)
            deleted = true
        } catch {
            deleteRefusal = AgentForm.words(error)
        }
        deleting = false
    }
}
