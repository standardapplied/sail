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

/// The runs of the company agent whose page shows: which, how many asked, and the read of them.
public struct RunsShown: Equatable, Sendable {
    public let routine: String
    public let limit: Int
    public internal(set) var read: PageRead<[RoutineRun]>

    public init(routine: String, limit: Int, read: PageRead<[RoutineRun]>) {
        self.routine = routine
        self.limit = limit
        self.read = read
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
    /// The agents' reads asked when it was answered: the first read asked after these says what it made.
    var answeredAfter: Int?
}

/// An admin's hold of every agent of the company, or its release (`PATCH /v1/server { agents_paused }`, WIRE.md 4w K4c): under way
/// until the server answers (its answer is the server as it now stands, placed in `me`), or failed.
public struct CompanyHold: Equatable, Sendable {
    public let paused: Bool
    public internal(set) var failed: SailError?
}

/// One list read whole, again as the stream says it changed: one read at a time, what is heard while one is on its way asking one more
/// after it, so a burst of events is two reads at most.
struct Coalesced: Equatable {
    private(set) var asked = 0
    private(set) var reading = false
    private(set) var stale = false

    /// A read is wanted: the number of the one to send now, or nil where one is on its way (it is sent again after).
    mutating func want() -> Int? {
        guard !reading else {
            stale = true
            return nil
        }
        asked += 1
        (reading, stale) = (true, false)
        return asked
    }

    /// Read `number` landed: whether it is the newest asked, and whether one more is owed after it.
    mutating func landed(_ number: Int) -> (newest: Bool, again: Bool) {
        guard number == asked else { return (false, false) }
        reading = false
        return (true, stale)
    }

    /// The list is let go: an answer on its way is not held.
    mutating func letGo() {
        asked += 1
        (reading, stale) = (false, false)
    }
}

/// The Agents page's hold: its watch of the agents' list, and its reads of the routines and of one agent's runs.
struct AgentsPageHold: Equatable {
    var token: Int?
    /// How many pages show it now: the Agents page and each agent's page; it is let go once none does.
    var holders = 0
    var routines = Coalesced()
    var runs = Coalesced()
}

extension SessionStore {
    /// The page's runs at most (WIRE.md: a page of 1 to 100).
    nonisolated public static let mostRuns = 100

    /// The Agents page, or an agent's page, shows: the agents' list is read and held as a thread screen holds it
    /// (``watchCompanyAgents()``), and the company's routines are read beside it (their owners, rules, last runs and spend), both read
    /// again while one shows as the stream says the agents or the routines changed; each page that shows holds them until it
    /// ``hideAgents()``. Nothing unless the store ``asks``; a second page reads nothing twice.
    public func showAgents() {
        guard asks else { return }
        agentsPage.holders += 1
        if agentsPage.token == nil { agentsPage.token = watchCompanyAgents() }
        if routines == nil || routines?.failure != nil {
            routines = .reading
            onChange(.agents)
            readRoutines()
        }
    }

    /// A page that showed them is gone: once none does, the hold of the agents' list ends, the routines and runs are let go, and so
    /// is every write that failed or was answered (one on its way still ends by its own answer).
    public func hideAgents() {
        agentsPage.holders = max(0, agentsPage.holders - 1)
        guard agentsPage.holders == 0 else { return }
        if let token = agentsPage.token { unwatchCompanyAgents(token) }
        agentsPage.token = nil
        agentsPage.routines.letGo()
        agentsPage.runs.letGo()
        (routines, routineRuns) = (nil, nil)
        agentWrites = agentWrites.filter { $0.value.failed == nil && $0.value.answeredAfter == nil }
        if companyHold?.failed != nil { companyHold = nil }
    }

    /// The Agents page is shown again after a break, or the person asked: everything it shows is read again, kept shown meanwhile.
    public func readAgentsAgain() {
        guard agentsPage.token != nil else { return }
        if companyAgents?.list == nil { readCompanyAgents() }
        agentsChanged()
        readRoutines()
        if routineRuns != nil { readRuns() }
    }

    /// The page of company agent `routine` shows its `limit` newest runs (to ``mostRuns``), read again as the stream says its routines
    /// changed; a page that asks more reads them again, the ones held shown meanwhile.
    public func showRuns(of routine: String, limit: Int) {
        guard asks else { return }
        let limit = min(max(1, limit), Self.mostRuns)
        if let held = routineRuns, held.routine == routine, held.limit == limit, held.read.failure == nil { return }
        let kept = routineRuns?.routine == routine ? routineRuns?.read.value : nil
        routineRuns = RunsShown(routine: routine, limit: limit, read: kept.map(PageRead.read) ?? .reading)
        onChange(.agents)
        readRuns()
    }

    /// The page of company agent `routine` is gone: its runs are let go.
    public func hideRuns(of routine: String) {
        guard routineRuns?.routine == routine else { return }
        routineRuns = nil
        agentsPage.runs.letGo()
    }

    /// The stream said the company's routines or agents changed: what the Agents page shows is read again (the agents' list is read
    /// again by ``agentsChanged()``).
    func agentsPageChanged() {
        guard agentsPage.token != nil else { return }
        readRoutines()
        if routineRuns != nil { readRuns() }
    }

    private func readRoutines() {
        guard let number = agentsPage.routines.want() else { return }
        spawn { [self] in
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

    private func readRuns() {
        guard let shown = routineRuns, let number = agentsPage.runs.want() else { return }
        spawn { [self] in
            let read: PageRead<[RoutineRun]>?
            do throws(SailError) {
                read = .read(try await client.send(.runs(ofRoutine: shown.routine, limit: shown.limit)).runs)
            } catch {
                read = Task.isCancelled || ends(error) ? nil : .failed(error)
            }
            guard !Task.isCancelled else { return }
            let (newest, again) = agentsPage.runs.landed(number)
            guard newest else { return }
            guard let read, var held = routineRuns, held.routine == shown.routine else { return }
            // A page that asked for more meanwhile reads them now; what it held stays shown.
            guard held.limit == shown.limit else { return readRuns() }
            if read.value != nil || held.read.value == nil {
                held.read = read
                routineRuns = held
                onChange(.agents)
            }
            if again { readRuns() }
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

    /// An agents' list read numbered `number` landed: every write answered before it was asked has made what it made.
    func settleAgentWrites(read number: Int) {
        let settled = agentWrites.filter { $0.value.answeredAfter.map { number > $0 } == true }.keys
        guard !settled.isEmpty else { return }
        for routine in settled { agentWrites[routine] = nil }
        onChange(.agents)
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
                agentWrites[routine]?.answeredAfter = agentsAsked
                if companyAgents == nil { agentWrites[routine] = nil } else { agentsChanged() }
            } catch {
                guard !Task.isCancelled, !ends(error), agentWrites[routine]?.kind == kind else { return }
                if agentsPage.token == nil {
                    agentWrites[routine] = nil
                } else {
                    agentWrites[routine]?.failed = error
                    agentWrites[routine]?.mayBeTaken = !error.tookNothing
                }
            }
            onChange(.agents)
        }
    }
}
