import Foundation
import SailAPI
import SailDesign
import SailSession

/// One company agent's page (`AgentsFacts` and its runs drawn), its detail behind one tap: a head (its tile, its name, what runs it,
/// where it stands); **Now**, the thread it works in; **Schedule**, every rule that wakes it in plain words and when it runs next;
/// **Recent runs**, newest first, each with its result, when, how long, and its cost where an API key paid; **Spend today**, with its
/// cap; and the acts the person may take, absent (not dimmed) where they may not: Resume while it is paused, else Run now and Pause. Only what the wire says is said.
public struct AgentPageModel: Equatable, Sendable {
    /// What the page is: the agents' list being read, unread, the agent not among them (gone, or in a channel the person left), or shown.
    public enum State: Equatable, Sendable {
        case reading
        case failed(String, mayTryAgain: Bool)
        case gone
        case shown
    }

    public enum Act: Hashable, Sendable {
        case resume, runNow, pause, openDesk(String), signIn(harness: String, named: String)
    }

    /// A line of Now: a thread, what is said under it, and the thread it opens.
    public struct NowLine: Equatable, Sendable {
        public let title: String
        public let detail: String?
        public let thread: String?
    }

    public struct RunRow: Equatable, Identifiable, Sendable {
        public let id: String
        public let glyph: StatusGlyph
        public let title: String
        /// What the run said of itself, or why it failed.
        public let detail: String?
        /// When it started, how long it took, what it cost: "Today at 08:30 · 12 s · $0.34".
        public let facts: String
        public let thread: String?
        public let said: String
    }

    /// The runs: being read, read (with whether more may be asked), or why they could not be.
    public enum Runs: Equatable, Sendable {
        case reading
        case failed(String, mayTryAgain: Bool)
        case listed([RunRow], more: Bool)
    }

    public let state: State
    public let id: String
    public let name: String
    public let face: AgentFace
    public let kind: String
    /// Where it stands, on the line under its kind: "Working", "Paused · Container failed to start", "Next run at 14:00", "Idle".
    public let standing: String
    public let description: String?
    /// Its own runs wait on the person's sign-in to this harness.
    public let signIn: Act?
    public let now: [NowLine]
    /// A run of it is open: Now heads its thread; else the thread is its desk, at rest.
    public let working: Bool
    public let schedule: [ScheduleWords.Line]
    public let nextRun: String?
    public let runs: Runs
    public let spend: String?
    /// The one act that matters now (drawn as the primary), then the quiet ones.
    public let primary: Act?
    public let acts: [Act]
    /// The person's write on its way, and the server's refusal of the last one, in its words.
    public let busy: AgentWrite.Kind?
    public let refusal: String?
    /// What a run by hand costs and where it writes, for Run now's question.
    public let runNowSaid: String

    /// The page of company agent `id`, from `facts` and its `runs` as held (`nil` until asked).
    public init(_ id: String, facts: AgentsFacts, runs held: RunsShown?) {
        self.id = id
        let agent = facts.agents?.companyAgents?.first { $0.id == id }
        let routine = facts.routine(id)
        name = agent?.name ?? routine?.name ?? ""
        face = .company(AgentWords.initials(of: name))
        guard let agent else {
            state = facts.agents == nil ? facts.agentsFailed.map { .failed($0.description, mayTryAgain: $0.mayTryAgain) } ?? .reading : .gone
            (kind, standing, description, signIn, now, schedule, nextRun, spend, working) = ("", "", nil, nil, [], [], nil, nil, false)
            (runs, primary, acts, busy, refusal, runNowSaid) = (.reading, nil, [], nil, nil, "")
            return
        }
        state = .shown
        let harness = agent.harness.map(facts.harnessName)
        kind = AgentWords.kind(runtime: agent.runtimeKind, harness: harness)
        description = agent.description.flatMap { $0.isEmpty ? nil : $0 }
        let paused = agent.status == .known(.paused) || !agent.enabled
        let next = agent.nextRunAt.flatMap { $0 > facts.now ? $0 : nil }
        let why = AgentWords.paused(reason: agent.pausedReason, failures: agent.consecutiveFailures)
        standing = if paused {
            [AgentWords.paused, why].compactMap(\.self).joined(separator: " · ")
        } else if agent.status == .known(.working) {
            AgentWords.working
        } else if let next {
            AgentWords.nextRun(next, now: facts.now, calendar: facts.calendar)
        } else {
            AgentWords.idle
        }
        let mine = agent.needsSignInBy != nil && agent.needsSignInBy == facts.me?.person.id
        signIn = mine && facts.writes ? agent.harness.map { Act.signIn(harness: $0, named: harness ?? $0) } : nil
        now = Self.now(agent, facts: facts)
        working = agent.status == .known(.working) && !paused
        let names = Dictionary((facts.me?.channels ?? []).map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        schedule = routine.map { ScheduleWords.lines(of: $0, channels: names, calendar: facts.calendar) } ?? []
        // The head says the next run where it says nothing else; the schedule says it only while the head says it works.
        nextRun = working ? next.map { AgentWords.nextRun($0, now: facts.now, calendar: facts.calendar) } : nil
        runs = Self.runs(held, of: id, facts: facts)
        spend = routine.flatMap { routine in
            let budget = routine.dailyBudgetCents.flatMap { $0 > 0 ? $0 : nil }
            return routine.dailySpentCents == nil && budget == nil ? nil : AgentWords.spend(routine.dailySpentCents, of: budget, locale: facts.locale)
        }
        let may = facts.mayChange(agent)
        // Its desk is a row of its own under the acts (Now, or Desk thread), so it is not offered twice.
        primary = may && paused ? .resume : nil
        acts = may && !paused ? [.runNow, .pause] : []
        let write = facts.outcomes[id]
        busy = write?.outcome == .underWay ? write?.kind : nil
        refusal = write.flatMap { AgentsPanelModel.words($0.outcome) }
        let pays: AgentWords.Pays = if agent.runtimeKind == "helios" {
            .companyKey
        } else if routine?.ownerID == facts.me?.person.id, routine != nil {
            agent.authSource == .known(.apiKey) ? .yourKey(harness ?? "") : .yourSubscription(harness ?? "")
        } else {
            .owners(harness ?? "coding agent")
        }
        runNowSaid = AgentWords.runNowSaid(
            pays: pays, spent: routine?.dailySpentCents, desk: routine?.threadMode == .known(.reuseThread) || agent.threadID != nil,
            channel: facts.channelName(agent.channelID), locale: facts.locale
        )
    }

    /// Now: the desk thread it keeps, with what its open turn is doing; else, while it works, the channel its run is in.
    static func now(_ agent: CompanyRoutineAgent, facts: AgentsFacts) -> [NowLine] {
        let working = agent.status == .known(.working)
        if let id = agent.threadID {
            let desk = facts.desks[id]
            let doing = desk?.turn?.doing.flatMap { $0.isEmpty ? nil : AgentsPanelModel.oneLine($0) }
            let detail = working ? doing ?? AgentWords.working : nil
            return [NowLine(title: desk.map { $0.title.isEmpty ? "Desk thread" : $0.title } ?? "Desk thread", detail: detail, thread: id)]
        }
        guard working else { return [] }
        return [NowLine(title: facts.channelName(agent.channelID).map { "# " + $0 } ?? AgentWords.working, detail: AgentWords.working, thread: nil)]
    }

    /// The runs held, newest first: more may be asked while as many came as were asked and fewer than the page's most.
    static func runs(_ held: RunsShown?, of id: String, facts: AgentsFacts) -> Runs {
        guard let held, held.routine == id else { return .reading }
        switch held.read {
        case .reading: return .reading
        case let .failed(error): return .failed(error.description, mayTryAgain: error.mayTryAgain)
        case let .read(runs):
            let rows = runs.map { run(_: $0, facts: facts) }
            return .listed(rows, more: runs.count >= held.limit && held.limit < SessionStore.mostRuns)
        }
    }

    static func run(_ run: RoutineRun, facts: AgentsFacts) -> RunRow {
        let when = RoutineWords.when(run.startedAt, now: facts.now, calendar: facts.calendar)
        let took = AgentWords.duration(from: run.startedAt, to: run.endedAt)
        let cost = run.billingSource == .known(.apiKey) ? run.costCents.map { AgentWords.money($0, locale: facts.locale) } : nil
        let started = when.prefix(1).uppercased() + when.dropFirst()
        let factsLine = [started, took, cost].compactMap(\.self).joined(separator: " · ")
        let detail = [run.error, run.summary].compactMap { $0.flatMap { $0.isEmpty ? nil : AgentsPanelModel.oneLine($0) } }.first
        let title = AgentWords.run(run.status)
        return RunRow(
            id: run.id, glyph: AgentWords.glyph(run.status), title: title, detail: detail, facts: factsLine, thread: run.threadID,
            said: [title, detail, factsLine].compactMap(\.self).joined(separator: ", ")
        )
    }
}
