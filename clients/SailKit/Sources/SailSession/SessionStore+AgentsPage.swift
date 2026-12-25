import SailAPI
import SailChat

/// A list a screen shows, read whole: being read, read, or why it could not be.
public enum PageRead<Value: Equatable & Sendable>: Equatable, Sendable {
    case reading
    case read(Value)
    case failed(SailError)

    /// What was read; nil while it is read, or when it could not be.
    public var value: Value? {
        if case let .read(value) = self { value } else { nil }
    }

    /// Why it could not be read; nil while it is read, or when it was.
    public var failure: SailError? {
        if case let .failed(error) = self { error } else { nil }
    }
}

/// The runs of a company agent whose page shows: how many its page asks, the read of them, and how many pages hold them.
public struct RunsShown: Equatable, Sendable {
    public let routine: String
    public internal(set) var limit: Int
    public internal(set) var read: PageRead<[RoutineRun]>
    /// The pages that hold them, by the token each was given.
    var holders: Set<Int> = []
    var reads = Floored()
    /// Which holding of them it is: a read asked for one let go is never taken for the next's.
    var made = 0

    public init(routine: String, limit: Int, read: PageRead<[RoutineRun]>) {
        self.routine = routine
        self.limit = limit
        self.read = read
    }

    public static func == (one: Self, other: Self) -> Bool {
        one.routine == other.routine && one.limit == other.limit && one.read == other.read
    }
}

/// A pause, a resume or a run of a company agent asked from the Agents page (WIRE.md 4p, 4r): under way until its answer, then held
/// until the agents' list read after the answer lands, so its row moves once, to where the server says it stands; or failed, said on
/// the row in the server's words while the page shows. One that failed in words made nothing (``SailError/tookNothing``); any other
/// failure may follow what the server did (`mayBeTaken`).
public struct AgentWrite: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case pause, resume, run
    }

    public let kind: Kind
    public internal(set) var failed: SailError?
    public internal(set) var mayBeTaken = false
    /// How many agents' reads had gone when it was answered: the first that goes after says what it made.
    var answeredAfter: Int?
    /// Where the agent stood when it failed: once the agents' list says it stands otherwise, the refusal (a run open, say) no longer
    /// holds and goes.
    var stoodAt: Open<CompanyRoutineAgent.Status>?
}

/// An admin's hold of every agent of the company, or its release (`PATCH /v1/server { agents_paused }`, WIRE.md 4w K4c): under way
/// until the server answers (its answer is the server as it now stands, placed in `me`), or failed.
public struct CompanyHold: Equatable, Sendable {
    public let paused: Bool
    public internal(set) var failed: SailError?

    public init(paused: Bool, failed: SailError? = nil) {
        self.paused = paused
        self.failed = failed
    }
}

/// One list read whole, again as the stream says it changed: one read at a time, what is heard while one is on its way asking one more
/// after it, so a burst of events is two reads at most; and no two sent closer than a floor, so a company whose hundreds of agents
/// each say their routine changed every few seconds costs a read a floor at most, never one an event.
struct Floored: Equatable {
    private(set) var asked = 0
    private(set) var reading = false
    private(set) var stale = false
    /// The read asked has gone (it is not waiting out the floor): what is heard now asks one more after it.
    private(set) var going = false
    /// When the last read went, on the store's clock.
    private(set) var sentAt: Duration?

    /// A read is wanted: the number of the one to send (once the floor has passed), or nil where one is waiting (it will read what is
    /// heard now) or on its way (one more is sent after it).
    mutating func want() -> Int? {
        guard !reading else {
            if going { stale = true }
            return nil
        }
        asked += 1
        (reading, stale) = (true, false)
        return asked
    }

    /// How long read `number` waits at `now` before it goes.
    func wait(now: Duration, floor: Duration) -> Duration {
        (sentAt.map { $0 + floor } ?? .zero) - now
    }

    /// Read `number` goes at `now`, unless another was asked or the list let go meanwhile: whether it still goes.
    mutating func send(_ number: Int, now: Duration) -> Bool {
        guard number == asked else { return false }
        (sentAt, going) = (now, true)
        return true
    }

    /// Read `number` landed: whether it is the newest asked, and whether one more is owed after it.
    mutating func landed(_ number: Int) -> (newest: Bool, again: Bool) {
        guard number == asked else { return (false, false) }
        (reading, going) = (false, false)
        return (true, stale)
    }

    /// The list is let go: an answer on its way, or a read waiting, is not held; when the last went is kept.
    mutating func letGo() {
        asked += 1
        (reading, stale, going) = (false, false, false)
    }
}

/// The Agents page's hold: its watch of the agents' list, how many pages hold it, its read of the routines, and when its last read of
/// the agents' list went.
struct AgentsPageHold: Equatable {
    var token: Int?
    /// The pages that show it now, the Agents page and each agent's page, by the token each was given; it is let go once none does.
    var holders: Set<Int> = []
    /// How many tokens were given, to pages and to holdings of runs.
    var tokens = 0
    var routines = Floored()
    /// When the last read of the agents' list went, and how many went: a write answered is settled by the first read that goes after.
    var agentsSentAt: Duration?
    var agentsSent = 0
    /// The agents' read that waits out the floor, by the number it was asked under: what is heard meanwhile it will read, so it asks no
    /// more. One overtaken (a read at once asked since) is waited on by nobody.
    var waitingFor: Int?
    /// How many holdings of runs were made.
    var runsMade = 0
}

extension SessionStore {
    /// An agents' read is waiting out the floor, the one asked last.
    var agentsWaiting: Bool {
        agentsPage.waitingFor != nil && agentsPage.waitingFor == agentsAsked
    }

    /// The page's runs at most (WIRE.md: a page of 1 to 100).
    nonisolated public static let mostRuns = 100
    /// The least time between two reads of a list the Agents page shows (the agents', the routines', an agent's runs), as the People
    /// sheet's live members have it.
    public static let agentsFloor: Duration = .seconds(2)

    /// The Agents page, or an agent's page, shows: the agents' list is read and held as a thread screen holds it
    /// (``watchCompanyAgents()``), under the page's own hold, and the company's routines are read beside it (their owners, rules, last
    /// runs and spend), both read again while one shows as the stream says the agents or the routines changed, no closer than
    /// ``agentsFloor``; each page that shows holds them until it gives back the token this returns (``hideAgents(_:)``). Nothing, and
    /// no token, unless the store ``asks``; a second page reads nothing twice.
    @discardableResult
    public func showAgents() -> Int? {
        guard asks else { return nil }
        agentsPage.tokens += 1
        agentsPage.holders.insert(agentsPage.tokens)
        if agentsPage.token == nil { agentsPage.token = watchCompanyAgents() }
        if routines == nil || routines?.failure != nil {
            routines = .reading
            onChange(.agents)
            readRoutines()
        }
        return agentsPage.tokens
    }

    /// The page that was given `token` is gone (a page that was given none held nothing, and gives back nothing): once none shows, the
    /// page's hold of the agents' list ends (the list goes unless another screen holds it), the routines and runs are let go, a pull
    /// waiting for a read is let go, and so is every write that failed or was answered (one on its way still ends by its own answer).
    public func hideAgents(_ token: Int?) {
        guard let token, agentsPage.holders.remove(token) != nil, agentsPage.holders.isEmpty else { return }
        if let watch = agentsPage.token { unwatchCompanyAgents(watch) }
        agentsPage.token = nil
        agentsPage.routines.letGo()
        (routines, routineRuns) = (nil, [:])
        agentWrites = agentWrites.filter { $0.value.failed == nil && $0.value.answeredAfter == nil }
        if companyHold?.failed != nil { companyHold = nil }
        refreshed(sent: .max)
    }

    /// The person pulled to refresh: everything shown is read again (``readAgentsAgain()``), and this returns once the agents' list's
    /// read that went after the pull lands, or the page goes. The floor bounds how often a pull reads.
    public func refreshAgents() async {
        guard agentsPage.token != nil, asks else { return }
        let after = agentsPage.agentsSent
        readAgentsAgain()
        if agentsReading, !agentsWaiting { agentsStale = true }
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in agentsRefreshes.append((after, done)) }
    }

    /// The agents' read that was the `sent`-th to go landed: each pull that waits for a read sent after it asked is done.
    func refreshed(sent: Int) {
        let done = agentsRefreshes.filter { sent > $0.after }
        agentsRefreshes.removeAll { sent > $0.after }
        for refresh in done { refresh.done.resume() }
    }

    /// The Agents page is shown again after a break, or the person asked (Try again, a pull): everything it shows is read again
    /// through the holds there are, one read of each (one already on its way is that read), kept shown meanwhile.
    public func readAgentsAgain() {
        guard agentsPage.token != nil else { return }
        readHeldAgents()
        if routines?.failure != nil {
            routines = .reading
            onChange(.agents)
        }
        if !agentsPage.routines.reading { readRoutines() }
        for (routine, held) in routineRuns where !held.reads.reading { readRuns(of: routine) }
    }

    /// The runs of company agent `routine` held for one more page that shows them, its `limit` newest (to ``mostRuns``), read now
    /// unless held already, and again as the stream says that routine changed. Each page that shows them holds them until it gives back
    /// the token this returns (``hideRuns(of:token:)``); the agent's page under another keeps its own. None unless the store ``asks``.
    @discardableResult
    public func showRuns(of routine: String, limit: Int) -> Int? {
        guard asks else { return nil }
        agentsPage.tokens += 1
        let token = agentsPage.tokens
        if var held = routineRuns[routine] {
            held.holders.insert(token)
            routineRuns[routine] = held
            if held.read.failure != nil { readRunsAgain(of: routine) }
            return token
        }
        var shown = RunsShown(routine: routine, limit: Self.limited(limit), read: .reading)
        shown.holders = [token]
        shown.made = token
        routineRuns[routine] = shown
        onChange(.agents)
        readRuns(of: routine)
        return token
    }

    /// The page of company agent `routine` asks for its `limit` newest runs: read again with as many, the ones held shown meanwhile.
    public func askRuns(of routine: String, limit: Int) {
        guard var held = routineRuns[routine], held.limit != Self.limited(limit) else { return }
        held.limit = Self.limited(limit)
        routineRuns[routine] = held
        readRuns(of: routine)
    }

    /// The runs of company agent `routine`, which could not be read, read again.
    public func readRunsAgain(of routine: String) {
        guard var held = routineRuns[routine] else { return }
        if held.read.failure != nil {
            held.read = .reading
            routineRuns[routine] = held
            onChange(.agents)
        }
        readRuns(of: routine)
    }

    /// The page of company agent `routine` that was given `token` is gone: its runs are let go with the last that held them; a token not
    /// given for them gives back nothing.
    public func hideRuns(of routine: String, token: Int?) {
        guard let token, var held = routineRuns[routine], held.holders.remove(token) != nil else { return }
        routineRuns[routine] = held.holders.isEmpty ? nil : held
    }

    /// The runs of `routine` where they are still the holding `made`.
    private func runs(_ routine: String, made: Int) -> RunsShown? {
        routineRuns[routine].flatMap { $0.made == made ? $0 : nil }
    }

    private static func limited(_ limit: Int) -> Int {
        min(max(1, limit), mostRuns)
    }

    /// The stream said the company's routines or agents changed: the routines are read again, no closer than the floor (the agents'
    /// list by ``agentsChanged()``). The wire has no read of one routine, so the list is read whole.
    func agentsPageChanged() {
        guard agentsPage.token != nil else { return }
        readRoutines()
    }

    /// The stream said routine `id` changed (`foundations.changed`): its runs are read again where a page holds them, and nothing
    /// else's.
    func routineTold(_ id: String) {
        guard routineRuns[id] != nil else { return }
        readRuns(of: id)
    }

    private func readRoutines() {
        guard let number = agentsPage.routines.want() else { return }
        spawn { [self] in
            let wait = agentsPage.routines.wait(now: uptime(), floor: Self.agentsFloor)
            if wait > .zero { guard (try? await sleep(wait)) != nil else { return } }
            guard !Task.isCancelled, agentsPage.routines.send(number, now: uptime()) else { return }
            let read: PageRead<[Routine]>?
            do throws(SailError) {
                read = .read(try await client.send(.routines).routines)
            } catch {
                read = Task.isCancelled || ends(error) ? nil : .failed(error)
            }
            guard !Task.isCancelled else { return }
            let (newest, again) = agentsPage.routines.landed(number)
            guard newest else { return }
            if let read, routines != nil, read.value != nil || routines?.value == nil {
                routines = read
                onChange(.agents)
            }
            if again { readRoutines() }
        }
    }

    private func readRuns(of routine: String) {
        guard var held = routineRuns[routine] else { return }
        let wanted = held.reads.want()
        routineRuns[routine] = held
        guard let number = wanted else { return }
        let made = held.made
        spawn { [self] in
            let wait = runs(routine, made: made)?.reads.wait(now: uptime(), floor: Self.agentsFloor) ?? .zero
            if wait > .zero { guard (try? await sleep(wait)) != nil else { return } }
            guard !Task.isCancelled, var going = runs(routine, made: made), going.reads.send(number, now: uptime()) else { return }
            routineRuns[routine] = going
            let limit = going.limit
            let read: PageRead<[RoutineRun]>?
            do throws(SailError) {
                read = .read(try await client.send(.runs(ofRoutine: routine, limit: limit)).runs)
            } catch {
                read = Task.isCancelled || ends(error) ? nil : .failed(error)
            }
            guard !Task.isCancelled, var landed = runs(routine, made: made) else { return }
            let (newest, again) = landed.reads.landed(number)
            routineRuns[routine] = landed
            guard newest else { return }
            if let read, read.value != nil || landed.read.value == nil {
                landed.read = read
                routineRuns[routine] = landed
                onChange(.agents)
            }
            if again || landed.limit != limit { readRuns(of: routine) }
        }
    }

    // MARK: Writes

    /// Pauses company agent `routine` (its owner or an admin alone may: refused `403` in the server's words, said on its row).
    public func pause(agent routine: String) {
        write(.pause, routine) { [client] () async throws(SailError) in _ = try await client.send(try .pause(routine: routine)) }
    }

    /// Resumes company agent `routine` of `channel`, paused by a person or by the server after failed runs: the one resume of
    /// ``resume(routine:in:)``, its members held placed resumed.
    public func resume(agent routine: String, in channel: String) {
        write(.resume, routine) { [self] () async throws(SailError) in try await resumed(routine: routine, in: channel) }
    }

    /// Runs company agent `routine` now (its owner or an admin alone may; refused `409` while a run of it is open). The run reaches the
    /// page by the stream.
    public func runNow(agent routine: String) {
        write(.run, routine) { [client] () async throws(SailError) in _ = try await client.send(.runNow(routine: routine)) }
    }

    /// Where the person's write to company agent `routine` stands, and which it is; nil when none is under way or failed. One answered
    /// stays under way until the agents' list read after it lands.
    public func outcome(ofAgent routine: String) -> (kind: AgentWrite.Kind, outcome: CommandOutcome)? {
        guard let write = agentWrites[routine] else { return nil }
        guard let error = write.failed else { return (write.kind, .underWay) }
        let words = ChatWords.refusal(error) ?? error.description
        return (write.kind, write.mayBeTaken ? .unconfirmed(words) : .refused(words))
    }

    /// The person lets go of the write to `routine` that failed.
    public func letGoAgentWrite(_ routine: String) {
        guard agentWrites[routine]?.failed != nil else { return }
        agentWrites[routine] = nil
        onChange(.agents)
    }

    /// The `sent`-th agents' read to go landed: every write answered before it went has made what it made, and the list says so.
    func settleAgentWrites(sent: Int) {
        let settled = agentWrites.filter { $0.value.answeredAfter.map { sent > $0 } == true }.keys
        guard !settled.isEmpty else { return }
        for routine in settled { agentWrites[routine] = nil }
        onChange(.agents)
    }

    /// The agents' list now held says some agent stands otherwise than when a write to it failed: that refusal no longer holds, and
    /// goes.
    func forgetStaleRefusals() {
        let agents = Dictionary((companyAgents?.list?.companyAgents ?? []).map { ($0.id, $0.status) }, uniquingKeysWith: { first, _ in first })
        let stale = agentWrites.filter { $0.value.failed != nil && $0.value.stoodAt != nil && agents[$0.key] != $0.value.stoodAt }.keys
        for routine in stale { agentWrites[routine] = nil }
    }

    /// Holds every agent of the company (`paused`) or lets them go: an admin's alone (`403`, said under the banner in the server's
    /// words). The answer, the server as it now stands, is placed in `me` unless an event told it later.
    public func holdCompanyAgents(_ paused: Bool) {
        guard asks, companyHold == nil || companyHold?.failed != nil else { return }
        companyHold = CompanyHold(paused: paused)
        onChange(.me)
        spawn { [self] in
            do throws(SailError) {
                let (server, at) = try await answered(try .changeServer(agentsPaused: paused))
                if let held = meAt, at > held { me = me?.serving(server) }
                companyHold = nil
            } catch {
                guard !Task.isCancelled, !ends(error), companyHold?.paused == paused else { return }
                companyHold?.failed = error
            }
            onChange(.me)
        }
    }

    /// The person lets go of the hold or release that failed.
    public func letGoCompanyHold() {
        guard companyHold?.failed != nil else { return }
        companyHold = nil
        onChange(.me)
    }

    /// One write to `routine`, while none is under way: `send` asks the server; answered, it waits for the agents' list read after it.
    private func write(_ kind: AgentWrite.Kind, _ routine: String, send: @escaping @MainActor () async throws(SailError) -> Void) {
        guard asks, agentWrites[routine].map({ $0.failed != nil }) ?? true else { return }
        agentWrites[routine] = AgentWrite(kind: kind)
        onChange(.agents)
        spawn { [self] in
            do throws(SailError) {
                try await send()
                guard agentWrites[routine]?.kind == kind else { return }
                agentWrites[routine]?.answeredAfter = agentsPage.agentsSent
                if companyAgents == nil { agentWrites[routine] = nil } else { agentsChangedNow() }
            } catch {
                guard !Task.isCancelled, !ends(error), agentWrites[routine]?.kind == kind else { return }
                if agentsPage.token == nil {
                    agentWrites[routine] = nil
                } else {
                    agentWrites[routine]?.failed = error
                    agentWrites[routine]?.mayBeTaken = !error.tookNothing
                    agentWrites[routine]?.stoodAt = companyAgents?.list?.companyAgents?.first { $0.id == routine }?.status
                }
            }
            onChange(.agents)
        }
    }
}
