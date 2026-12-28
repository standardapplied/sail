import SailAPI

/// A company agent as its edit page reads it (WIRE.md 4zzd AE1–AE3): its routine whole, the rules that wake it, and its grants in
/// other channels.
public struct AgentHeld: Equatable, Sendable {
    public let settings: RoutineSettings
    public let triggers: [RoutineTrigger]
    public let grants: [RoutineGrant]

    public init(settings: RoutineSettings, triggers: [RoutineTrigger], grants: [RoutineGrant]) {
        self.settings = settings
        self.triggers = triggers
        self.grants = grants
    }
}

/// The agents whose edit page shows, each read whole as it first shows and again as the stream says that routine changed, and the
/// writes on their way, by the object each writes.
struct AgentEdits: Equatable {
    var held: [String: PageRead<AgentHeld>] = [:]
    var holders: [String: Set<Int>] = [:]
    var reads: [String: Floored] = [:]
    var tokens = 0
    var underWay: Set<String> = []
    /// How many reads of each agent went, and which of them the agent held was read by.
    var sent: [String: Int] = [:]
    var heldBy: [String: Int] = [:]
}

extension SessionStore {
    /// Company agent `id` as its edit page holds it: being read, read, or why it could not be; nil while no page shows it.
    public func heldAgent(_ id: String) -> PageRead<AgentHeld>? {
        agentEdits.held[id]
    }

    /// How many reads of agent `id` went so far, and the number of the one that read what is held: a page that wrote the agent takes
    /// only a read that went after its writes were answered.
    public func agentReadsSent(_ id: String) -> Int {
        agentEdits.sent[id] ?? 0
    }

    public func heldAgentRead(_ id: String) -> Int {
        agentEdits.heldBy[id] ?? 0
    }

    /// An edit page of company agent `id` shows: it is read whole (its routine, its triggers, its grants), then read again while one
    /// shows as the stream says that routine changed (`foundations.changed`), no closer than ``agentsFloor``, never another agent's
    /// change; each page holds it until it gives back the token this returns (``hideAgentEdit(_:token:)``). Nothing, and no token,
    /// unless the store ``asks``; a second page reads nothing twice.
    @discardableResult
    public func showAgentEdit(_ id: String) -> Int? {
        guard asks else { return nil }
        agentEdits.tokens += 1
        let token = agentEdits.tokens
        let shown = agentEdits.holders[id, default: []].isEmpty == false
        agentEdits.holders[id, default: []].insert(token)
        if !shown || agentEdits.held[id]?.failure != nil { readAgentEdit(id, saying: true) }
        return token
    }

    /// The edit page given `token` is gone: once none shows agent `id`, it is let go and an answer on its way is not held.
    public func hideAgentEdit(_ id: String, token: Int?) {
        guard let token, agentEdits.holders[id]?.remove(token) != nil, agentEdits.holders[id]?.isEmpty == true else { return }
        agentEdits.holders[id] = nil
        agentEdits.held[id] = nil
        agentEdits.heldBy[id] = nil
        agentEdits.reads[id]?.letGo()
    }

    /// The person asked (Try again), the page wrote the agent, or the stream came back after a break: agent `id` is read again where
    /// a page shows it, once more after a read on its way, no closer than the floor.
    public func readAgentEditAgain(_ id: String) {
        guard agentEdits.holders[id] != nil else { return }
        readAgentEdit(id, saying: agentEdits.held[id]?.failure != nil)
    }

    /// The stream said routine `id` changed: read again where an edit page shows it, no closer than the floor.
    func agentEditTold(_ id: String) {
        guard agentEdits.holders[id] != nil else { return }
        readAgentEdit(id, saying: false)
    }

    private func readAgentEdit(_ id: String, saying: Bool) {
        if saying || agentEdits.held[id] == nil {
            if agentEdits.held[id]?.value == nil { agentEdits.held[id] = .reading }
            onChange(.routines)
        }
        guard let number = agentEdits.reads[id, default: Floored()].want() else { return }
        spawn { [self] in
            let wait = agentEdits.reads[id]?.wait(now: uptime(), floor: Self.agentsFloor) ?? .zero
            if wait > .zero { guard (try? await sleep(wait)) != nil else { return } }
            guard !Task.isCancelled, agentEdits.reads[id]?.send(number, now: uptime()) == true else { return }
            agentEdits.sent[id, default: 0] += 1
            let sentAs = agentEdits.sent[id] ?? 0
            let read: PageRead<AgentHeld>
            do throws(SailError) {
                let settings = try await client.send(.routine(id))
                let triggers = try await client.send(.triggers(ofRoutine: id)).triggers
                let grants = try await client.send(.grants(ofRoutine: id)).grants
                read = .read(AgentHeld(settings: settings, triggers: triggers, grants: grants))
            } catch {
                guard !Task.isCancelled, !ends(error) else { return }
                read = .failed(error)
            }
            guard !Task.isCancelled, let landed = agentEdits.reads[id]?.landed(number), landed.newest else { return }
            if read.value != nil || agentEdits.held[id]?.value == nil {
                agentEdits.held[id] = read
                agentEdits.heldBy[id] = sentAs
                onChange(.routines)
            }
            if landed.again { readAgentEdit(id, saying: false) }
        }
    }

    // MARK: Writes

    /// Makes a company agent (`POST /v1/routines`): its routine as the server answers it, or the server's refusal in its words.
    public func createAgent(_ fields: RoutineFields) async throws(SailError) -> RoutineSettings {
        try await writing("new:" + (fields.slug ?? "")) { [client] () async throws(SailError) in try await client.send(try .createRoutine(fields)).routine }
    }

    /// Company agent `id` (or its slug) read whole, once: a create whose answer was lost looks for what it may have made.
    public func agentRoutine(_ id: String) async throws(SailError) -> RoutineSettings {
        try await writing("read:" + id) { [client] () async throws(SailError) in try await client.send(.routine(id)) }
    }

    /// Changes company agent `id` by what `fields` sets alone (`PUT /v1/routines/{id}`): its owner or an admin alone may.
    public func changeAgent(_ id: String, _ fields: RoutineFields) async throws(SailError) -> RoutineSettings {
        try await writing("routine:" + id) { [client] () async throws(SailError) in try await client.send(try .changeRoutine(id, fields)) }
    }

    /// Deletes company agent `id`: its edit page's hold goes with it.
    public func deleteAgent(_ id: String) async throws(SailError) {
        _ = try await writing("routine:" + id) { [client] () async throws(SailError) in try await client.send(.deleteRoutine(id)) }
        agentEdits.held[id] = nil
        onChange(.routines)
    }

    /// Adds a trigger to company agent `id`. A webhook's secret is in the answer alone: the store keeps none of it.
    public func addTrigger(to id: String, _ fields: TriggerFields) async throws(SailError) -> TriggerMade {
        try await writing("triggers:" + id) { [client] () async throws(SailError) in try await client.send(try .addTrigger(toRoutine: id, fields)) }
    }

    public func changeTrigger(_ trigger: String, of id: String, _ fields: TriggerFields) async throws(SailError) -> RoutineTrigger {
        try await writing("trigger:" + trigger) { [client] () async throws(SailError) in try await client.send(try .changeTrigger(trigger, ofRoutine: id, fields)) }
    }

    public func deleteTrigger(_ trigger: String, of id: String) async throws(SailError) {
        _ = try await writing("trigger:" + trigger) { [client] () async throws(SailError) in try await client.send(.deleteTrigger(trigger, ofRoutine: id)) }
    }

    /// Grants company agent `id` `action` in `channel`; sent again it answers the same grant.
    public func grant(_ action: RoutineGrant.Action, in channel: String, to id: String) async throws(SailError) -> RoutineGrant {
        try await writing("grant:" + id + ":" + action.rawValue + ":" + channel) { [client] () async throws(SailError) in
            try await client.send(try .grant(action, in: channel, toRoutine: id))
        }
    }

    public func revokeGrant(_ grant: String, of id: String) async throws(SailError) {
        _ = try await writing("grant:" + grant) { [client] () async throws(SailError) in try await client.send(.revokeGrant(grant, ofRoutine: id)) }
    }

    /// One write of `object` at a time: a second while the first is on its way is not sent, nor any while the store does not ask.
    private func writing<Answer: Sendable>(_ object: String, _ send: @MainActor () async throws(SailError) -> Answer) async throws(SailError) -> Answer {
        guard asks else { throw .unreachable(Self.notAsking) }
        guard agentEdits.underWay.insert(object).inserted else { throw .unsendable(Self.underWay) }
        defer { agentEdits.underWay.remove(object) }
        do {
            return try await send()
        } catch {
            _ = ends(error)
            throw error
        }
    }

    static let notAsking = "Sail is not connected to the server.", underWay = "That change is already on its way."
}
