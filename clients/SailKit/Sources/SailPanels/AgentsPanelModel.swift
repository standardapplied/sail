import Foundation
import SailAPI
import SailChat
import SailDesign
import SailSession

/// What the Agents page and one agent's page are drawn from, all of it already held (the store's agents' list, routines and runs, the
/// person and their channels, the desks among the threads held, the person's writes), so drawing reads nothing. Only what the wire
/// says is said: nothing is counted or guessed past it.
public struct AgentsFacts: Equatable, Sendable {
    public var agents: CompanyAgents?
    /// Why the agents' list could not be read, where nothing of it is held.
    public var agentsFailed: SailError?
    /// The company's routines (owners, rules, last runs, spend); nil while they are not read, or could not be. Indexed by id as set.
    public var routines: [Routine]? {
        didSet { routineIndex = Dictionary((routines ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }) }
    }

    /// Why the routines could not be read: who owns each agent, what wakes it and what it spent are then not said.
    public var routinesFailed: SailError?
    /// The person and their channels, the channels' names indexed as set.
    public var me: Me? {
        didSet { channelNames = Dictionary((me?.channels ?? []).map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first }) }
    }

    /// The person may change the company (`admin` among their capabilities).
    public var admin = false
    /// The person may write at all (a viewer may not).
    public var writes = true
    /// Why what the person may do could not be read (their sign-in's capabilities): no act is offered, and this says why.
    public var standingUnread: String?
    /// The desk threads held, by their id: a working agent's line says what its desk is doing.
    public var desks: [String: ChannelThread] = [:]
    /// The names of the people held (a channel's members), by id: whose sign-in an agent waits on.
    public var names: [String: String] = [:]
    /// Each routine's first schedule as its row says it, by routine, where the one who draws worked it out already (it keeps them
    /// until the routines change); worked out here otherwise.
    public var schedules: [String: String] = [:]
    /// Where the person's write to each company agent stands, by its routine.
    public var outcomes: [String: (kind: AgentWrite.Kind, outcome: CommandOutcome)] = [:]
    public var companyHold: CompanyHold?
    public var now = Date()
    public var calendar = Calendar.current
    public var locale = Locale.current
    public private(set) var routineIndex: [String: Routine] = [:]
    public private(set) var channelNames: [String: String] = [:]

    public init() {}

    public static func == (one: Self, other: Self) -> Bool {
        one.agents == other.agents && one.agentsFailed == other.agentsFailed && one.routines == other.routines && one.me == other.me
            && one.routinesFailed == other.routinesFailed && one.standingUnread == other.standingUnread && one.names == other.names
            && one.schedules == other.schedules
            && one.admin == other.admin && one.writes == other.writes && one.desks == other.desks && one.companyHold == other.companyHold
            && one.now == other.now && one.calendar == other.calendar && one.locale == other.locale
            && one.outcomes.mapValues { "\($0.kind)\($0.outcome)" } == other.outcomes.mapValues { "\($0.kind)\($0.outcome)" }
    }

    /// The routine of company agent `id`, where the routines are read.
    func routine(_ id: String) -> Routine? {
        routineIndex[id]
    }

    /// Whether the person may pause, resume or run company agent `agent`: they write, and they are an admin or its owner (WIRE.md
    /// 4p: owner or admin). Its owner is the routines' to say: until they are read, only an admin may.
    func mayChange(_ agent: CompanyRoutineAgent) -> Bool {
        guard writes, standingUnread == nil else { return false }
        return admin || (me?.person.id).map { routine(agent.id)?.ownerID == $0 } == true
    }

    func channelName(_ id: String) -> String? {
        channelNames[id]
    }

    /// What a harness is called: its name in the agents' list, else the app's.
    func harnessName(_ harness: String) -> String {
        agents?.agents.first { $0.harness == harness }?.name ?? EnvironmentWords.agent(harness)
    }

    /// Every agent of the company is held.
    var companyHeld: Bool {
        me?.server.agentsPaused == true
    }

    /// Why a run by hand of `agent` would be cancelled or refused, said where Run now would stand: the company held (the server
    /// cancels it), its channel's agents paused, or a run of it open (`409`); nil where it may run.
    func runNowBlocked(_ agent: CompanyRoutineAgent) -> String? {
        if companyHeld { return AgentWords.companyHeld }
        if me?.channels.first(where: { $0.id == agent.channelID })?.agentsPaused == true {
            return AgentWords.channelHeld(channelName(agent.channelID))
        }
        return agent.status == .known(.working) ? AgentWords.running : nil
    }

    /// Of a company agent whose own runs wait on another person's sign-in (`needs_sign_in_by` not the person): "Ada needs to sign in to
    /// Claude Code"; nil otherwise.
    func waitsOn(_ agent: CompanyRoutineAgent) -> String? {
        guard let owner = agent.needsSignInBy, owner != me?.person.id, let harness = agent.harness else { return nil }
        return AgentWords.needsSignIn(names[owner], to: harnessName(harness))
    }

    /// Its first schedule as a row says it: kept, or worked out.
    func schedule(_ routine: Routine) -> String? {
        schedules[routine.id] ?? Self.said(ScheduleWords.firstSchedule(of: routine, calendar: calendar))
    }

    /// A line as one string: its words, or its cron with its zone.
    public static func said(_ line: ScheduleWords.Line?) -> String? {
        switch line {
        case let .words(words)?: words
        case let .cron(cron, zone, _)?: [cron, zone].compactMap(\.self).joined(separator: " ")
        case nil: nil
        }
    }
}

/// How an agent's tile is drawn: a company agent's letters, or a coding agent's program mark.
public enum AgentFace: Equatable, Sendable {
    case company(String)
    case harness(String, name: String)
}

/// The Agents page (`AgentsFacts` drawn): the company's agents grouped by what matters now, not by name. **Needs you** (its own runs
/// wait on the person's sign-in; or the server paused it after failed runs and the person may resume it), **Working** (a run is open),
/// **Scheduled** (on, with a next run), **Paused**, **Idle**; then **Coding agents**, the harnesses the person's channels offer, with
/// the person's sign-in to each. Within a group, by name, so a row moves only when the server says it changed. A group of more than
/// ``cap`` shows its first and Show all, never every row of a company of hundreds; one shown whole is the person's choice.
public struct AgentsPanelModel: Equatable, Sendable {
    public enum Group: String, CaseIterable, Sendable {
        case needsYou, working, scheduled, paused, idle, coding

        public var title: String {
            switch self {
            case .needsYou: AgentWords.needsYou
            case .working: AgentWords.working
            case .scheduled: AgentWords.scheduled
            case .paused: AgentWords.paused
            case .idle: AgentWords.idle
            case .coding: AgentWords.coding
            }
        }
    }

    /// What the page is: the agents being read, unread (the server's words, and whether Try again may help), none at all, or listed.
    public enum State: Equatable, Sendable {
        case reading
        case failed(String, mayTryAgain: Bool)
        case empty
        case listed
    }

    /// What a row offers at its end, where the person may: Resume, or Sign in to a harness.
    public enum Offer: Equatable, Sendable {
        case resume(channel: String)
        case signIn(harness: String, named: String)
    }

    /// A last run's result, at a row's end: its glyph and its words.
    public struct Mark: Equatable, Sendable {
        public let glyph: StatusGlyph
        public let said: String

        public init(glyph: StatusGlyph, said: String) {
            self.glyph = glyph
            self.said = said
        }
    }

    public struct Row: Equatable, Identifiable, Sendable {
        public let id: String
        public let name: String
        public let face: AgentFace
        public let detail: String?
        /// The quiet fact at its end: when it runs next, how long ago it ran or started.
        public let trailing: String?
        public let mark: Mark?
        public let offer: Offer?
        /// Its offer is on its way; and the server's refusal of it, in its words.
        public let busy: Bool
        public let refusal: String?
        /// A company agent's row opens its page; a coding agent's opens nothing.
        public let opens: Bool
        /// The row to VoiceOver, as one sentence.
        public let said: String
    }

    public struct Section: Equatable, Identifiable, Sendable {
        public let group: Group
        public let rows: [Row]
        /// How many it holds in all; more than `rows` where it is capped.
        public let count: Int

        public var id: String {
            group.rawValue
        }

        public var capped: Bool {
            count > rows.count
        }
    }

    /// One quiet line over the list while every agent of the company is held: Resume all where the person is an admin.
    public struct Banner: Equatable, Sendable {
        public let resumes: Bool
        public let busy: Bool
        public let refusal: String?

        public init(resumes: Bool, busy: Bool, refusal: String?) {
            self.resumes = resumes
            self.busy = busy
            self.refusal = refusal
        }
    }

    /// Pause all agents, an admin's, while it is on its way or after it did not take: the server's words, kept until let go or asked
    /// again.
    public struct PauseAll: Equatable, Sendable {
        public let busy: Bool
        public let refusal: String?

        public init(busy: Bool, refusal: String?) {
            self.busy = busy
            self.refusal = refusal
        }
    }

    /// The rows a group shows before Show all.
    public static let cap = 8

    public let state: State
    public let banner: Banner?
    public let sections: [Section]
    /// Whether the person may hold every agent of the company: an admin, while they are not held.
    public let pausesAll: Bool
    /// The company has no agents of its own, though coding agents are offered: said in one line over them.
    public let companyEmpty: Bool
    /// Pause all agents on its way, or what the server said of it where it did not take; nil otherwise.
    public let pauseAll: PauseAll?
    /// Why the routines (owners, schedules, spend) could not be read, said with Try again; nil where they were.
    public let routinesUnread: String?
    /// Why what the person may do could not be read; nil where it was.
    public let standingUnread: String?

    /// The page drawn from `facts`, the groups the person chose to see whole in `whole`.
    public init(_ facts: AgentsFacts, whole: Set<Group> = []) {
        let company = facts.agents?.companyAgents ?? []
        let held = facts.me?.server.agentsPaused == true
        let hold = facts.companyHold
        let words = hold?.failed.map { ChatWords.refusal($0) ?? $0.description }
        let offers = facts.admin && facts.writes && facts.standingUnread == nil
        banner = held ? Banner(resumes: offers, busy: hold != nil && hold?.failed == nil && hold?.paused == false, refusal: hold?.paused == false ? words : nil) : nil
        pausesAll = !held && offers
        pauseAll = hold?.paused == true && !held ? PauseAll(busy: hold?.failed == nil, refusal: words) : nil
        routinesUnread = facts.agents == nil ? nil : facts.routinesFailed?.description
        standingUnread = facts.standingUnread
        guard let agents = facts.agents else {
            state = facts.agentsFailed.map { .failed($0.description, mayTryAgain: $0.mayTryAgain) } ?? .reading
            sections = []
            companyEmpty = false
            return
        }
        var grouped: [Group: [Row]] = [:]
        for agent in company.sorted(by: Self.byName) {
            let (group, row) = Self.row(agent, facts: facts)
            grouped[group, default: []].append(row)
        }
        grouped[.coding] = agents.agents.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }.map { Self.row($0, facts: facts) }
        sections = Group.allCases.compactMap { group in
            guard let rows = grouped[group], !rows.isEmpty else { return nil }
            let shown = whole.contains(group) || rows.count <= Self.cap + 1 ? rows : Array(rows.prefix(Self.cap))
            return Section(group: group, rows: shown, count: rows.count)
        }
        state = company.isEmpty && agents.agents.isEmpty ? .empty : .listed
        companyEmpty = company.isEmpty && !agents.agents.isEmpty
    }

    private static func byName(_ one: CompanyRoutineAgent, _ other: CompanyRoutineAgent) -> Bool {
        one.name.localizedStandardCompare(other.name) == .orderedAscending
    }

    /// Where company agent `agent` stands and its row. Its section follows only what the server says of it (paused, working, its next
    /// run, whose sign-in it waits on), never the clock: a run that falls due stays in Scheduled, "Due now", until the server says it
    /// works, so no row moves on a redraw for the time alone. Where another person must sign in for its runs, the row keeps its own
    /// line and shows the failed mark at its end, the sentence said to VoiceOver and on the agent's page.
    static func row(_ agent: CompanyRoutineAgent, facts: AgentsFacts) -> (Group, Row) {
        let routine = facts.routine(agent.id)
        let may = facts.mayChange(agent)
        let write = facts.outcomes[agent.id]
        let busy = write?.outcome == .underWay
        let refusal = write.flatMap { Self.words($0.outcome) }
        let why = AgentWords.paused(reason: agent.pausedReason, failures: agent.consecutiveFailures)
        let harness = agent.harness.map(facts.harnessName)
        let face = AgentFace.company(AgentWords.initials(of: agent.name))
        let paused = agent.status == .known(.paused) || !agent.enabled
        let mine = agent.needsSignInBy != nil && agent.needsSignInBy == facts.me?.person.id && facts.writes
        let waitsOn = facts.waitsOn(agent)
        let group: Group
        var detail: String?, trailing: String?, mark: Mark?, offer: Offer?
        if mine, let runsOn = agent.harness, let harness, !paused {
            group = .needsYou
            detail = AgentWords.needsYourSignIn(harness)
            offer = .signIn(harness: runsOn, named: harness)
        } else if paused {
            group = why != nil && may && (agent.consecutiveFailures ?? 0) > 0 ? .needsYou : .paused
            detail = why ?? AgentWords.paused
            offer = may ? .resume(channel: agent.channelID) : nil
        } else if agent.status == .known(.working) {
            group = .working
            detail = working(agent, facts: facts)
            trailing = routine?.lastRun.flatMap { [.known(.running), .known(.queued)].contains($0.status) ? Ago.short(facts.now.timeIntervalSince($0.at)) : nil }
        } else if let next = agent.nextRunAt {
            group = .scheduled
            if facts.companyHeld {
                detail = AgentWords.heldWithCompany
            } else {
                detail = routine.flatMap(facts.schedule) ?? AgentWords.nextRun(next, now: facts.now, calendar: facts.calendar)
                trailing = next > facts.now ? AgentWords.ahead(next, now: facts.now) : AgentWords.due
            }
            mark = routine?.lastRun.map { Mark(glyph: AgentWords.glyph($0.status), said: "Last run " + AgentWords.run($0.status).lowercased()) }
        } else {
            group = .idle
            detail = agent.description.flatMap { $0.isEmpty ? nil : oneLine($0) } ?? AgentWords.mentioned
            trailing = (routine?.lastRun?.at ?? agent.lastRunAt).map { Ago.short(facts.now.timeIntervalSince($0)) }
        }
        if let waitsOn, group != .needsYou { mark = Mark(glyph: .failed, said: waitsOn) }
        let spokenTrailing = trailing.map { group == .scheduled && $0 != AgentWords.due ? "next run " + $0 : $0 }
        let said = ([agent.name, "agent", detail, mark?.said, spokenTrailing, refusal] as [String?])
            .compactMap(\.self).joined(separator: ", ")
        return (group, Row(id: agent.id, name: agent.name, face: face, detail: detail, trailing: trailing, mark: mark, offer: offer, busy: busy, refusal: refusal, opens: true, said: said))
    }

    /// A coding agent's row: its name and the person's sign-in to it, Sign in where they are signed out and may.
    static func row(_ agent: CompanyAgent, facts: AgentsFacts) -> Row {
        let signIn = AgentWords.signIn(agent.signedIn, source: agent.authSource)
        let offer: Offer? = agent.signedIn == false && facts.writes ? .signIn(harness: agent.harness, named: agent.name) : nil
        let said = [agent.name, "coding agent", signIn].compactMap(\.self).joined(separator: ", ")
        return Row(
            id: "harness." + agent.id, name: agent.name, face: .harness(agent.harness, name: agent.name), detail: signIn, trailing: nil, mark: nil,
            offer: offer, busy: false, refusal: nil, opens: false, said: said
        )
    }

    /// A working agent's line: what its desk's open turn is doing, in which thread; else in which channel its run is.
    static func working(_ agent: CompanyRoutineAgent, facts: AgentsFacts) -> String {
        if let desk = agent.threadID.flatMap({ facts.desks[$0] }) {
            let title = desk.title.isEmpty ? "its desk" : desk.title
            if let doing = desk.turn?.doing, !doing.isEmpty { return oneLine(doing) + " · in " + title }
            return "In " + title
        }
        return facts.channelName(agent.channelID).map { "In # " + $0 } ?? AgentWords.working
    }

    static func oneLine(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).first.map { String($0).trimmingCharacters(in: .whitespaces) } ?? ""
    }

    /// A write's refusal in the server's words; nil while it is on its way.
    static func words(_ outcome: CommandOutcome) -> String? {
        switch outcome {
        case let .refused(words), let .unconfirmed(words): words
        case .underWay, .made: nil
        }
    }
}
