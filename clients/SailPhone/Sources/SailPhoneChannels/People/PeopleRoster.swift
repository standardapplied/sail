import Foundation
import SailAPI
import SailDesign
import SailPanels
import SailSession

/// Who is in a channel or a thread, as People and agents says it: the people, the person first and said to be them, then the others
/// by name, each with when they were last active; then the agents, each with the one line of what it is doing that the server says
/// of it (and why, where it is paused), and where it leads when it has a desk. Pure over what the store already holds (the channel's
/// members, the threads it holds of the channel, and the agents' list while the sheet shows), so drawing it reads nothing.
///
/// Only what the wire says is said (WIRE.md 4zh): a member's own word (`status`, `working_threads`, `next_run_at`, `thread_id`,
/// `last_active_at`) first, then the agents' list and the desks held. Sign in is offered for the person's own sign-in of a harness the
/// list says they are signed out of (`signed_in: false`, WIRE.md 4u), never where it cannot say (`null`). A company agent run on a
/// harness says the same of the person's own sign-in to that harness (WIRE.md 4zj, P4: its runs in the person's threads run on it), and
/// Sign in is the harness's; where its owner, another person, is the one signed out (`needs_sign_in_by`, whose sign-in its own runs take),
/// it says so, with nothing to press. One run by Sail's own runtime needs no one's sign-in, and the wire says nothing of it.
struct PeopleRoster: Equatable {
    /// How a member is drawn: a person's disc, a harness agent's square with its program's letters, or a company agent's square with
    /// its name's initials.
    enum Face: Equatable {
        case person(String)
        case agent(String, harness: String?)
        case companyAgent(String)

        /// Whether it draws one of the company's own agents, whose row opens that agent's page.
        var isCompanyAgent: Bool {
            if case .companyAgent = self { true } else { false }
        }
    }

    struct Person: Equatable, Identifiable {
        let id: String
        let name: String
        let you: Bool
        /// What is said under their name past "You": whether their replies direct the thread's agents, in a thread that has some.
        let detail: String?
        /// When the server last saw them, to the minute and at most every five (`last_active_at`); never said of the person.
        var lastActiveAt: Date?

        var face: Face {
            .person(name)
        }

        /// The line under their name as of `now`: "You", or when they were last active; then what they do in the thread; or nothing.
        func said(now: Date) -> String? {
            let words = [you ? PeopleWords.you : lastActiveAt.map { PeopleWords.active($0, now: now) }, detail].compactMap(\.self)
            return words.isEmpty ? nil : words.joined(separator: " · ")
        }
    }

    /// What an agent is doing, as the server says it: its turn in this thread is open, it runs next or later behind it; it works
    /// somewhere (a company agent's run is open), in so many of the channel's threads; the person is signed out of its harness; it is
    /// paused, and why; or its desk wakes it next at a time.
    enum State: Equatable {
        case working, next, queued, signedOut
        case workingIn(Int)
        case paused(why: String?)
        case nextCheck(Date)
    }

    struct Agent: Equatable, Identifiable {
        let id: String
        let name: String
        let face: Face
        let state: State?
        /// The desk thread it keeps, where the server or the threads held name one: what a tap opens.
        let desk: String?
        /// A company agent the server paused: its row offers Resume, which the server refuses to one who may not (the Inbox's rule).
        var resumable = false
        /// The harness the person signs in to from its row: a harness agent the agents' list says they are signed out of, or the
        /// harness a company agent runs on that the server says they are signed out of; nil otherwise.
        var signsIn: String?
        /// What that harness is called, which its sign-in's sheet names: "Claude Code".
        var signsInNamed: String?
        /// Of a company agent whose owner, another person, must sign in for its own runs: "Ada needs to sign in to Claude Code".
        var waitsOn: String?

        /// The line under its name as of `now`; nil when the server says nothing of it.
        func said(now: Date, calendar: Calendar = .current) -> String? {
            state.map { PeopleWords.state($0, now: now, calendar: calendar) }
        }

        /// The thread a tap on its row opens, from a sheet over thread `here`: its desk, the "See why" of a paused agent, unless the
        /// sheet is over that thread already; nil where its row leads nowhere.
        func opens(from here: String?) -> String? {
            desk == here ? nil : desk
        }

        /// Why it is paused, on the line under that; else whose sign-in it waits on; nil unless the server says.
        var why: String? {
            if case let .paused(why)? = state { why } else { waitsOn }
        }
    }

    /// A routine's desk thread in the channel, by the routine's id: the thread, and when the routine next runs.
    struct Desk: Equatable {
        let thread: String
        let nextRunAt: Date?
    }

    let people: [Person]
    let agents: [Agent]

    /// Everyone in it: what the pile counts.
    var count: Int {
        people.count + agents.count
    }

    /// A channel's: its members that have not left, `me` first and said to be them, the other people by name, then its agents by
    /// name. Members of a kind this app does not know are left out.
    init(channel members: [Member], me: String?, desks: [String: Desk] = [:], agents: CompanyAgents? = nil, now: Date = Date()) {
        let present = members.filter { !$0.left }
        let people = present.filter { $0.kind == .known(.person) }
        let others = people.filter { $0.id != me }.sorted(by: Self.byName)
        self.people = (people.filter { $0.id == me } + others).map { Person(id: $0.id, name: $0.name, you: $0.id == me, detail: nil, lastActiveAt: $0.lastActiveAt) }
        let said = Said(agents, people: people, me: me)
        self.agents = present.filter(Self.isAgent).sorted(by: Self.byName).map { member in
            Self.agent(id: member.id, name: member.name, member: member, inThread: nil, desks: desks, said: said, now: now)
        }
    }

    /// A thread's: its participants as the thread screen names them (the person first, each said to direct or to comment while an
    /// agent takes part), then its agents in the thread's order, each said as the thread has it (working, next, queued) and
    /// otherwise as the channel's members, its desks and the agents' list say it.
    init(thread: ThreadMembers, members: [Member], desks: [String: Desk] = [:], agents: CompanyAgents? = nil, now: Date = Date()) {
        let held = Dictionary(members.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        people = thread.people.enumerated().map { index, person in
            Person(id: person.id ?? "person-\(index)", name: person.name, you: person.you, detail: person.said, lastActiveAt: person.id.flatMap { held[$0]?.lastActiveAt })
        }
        let said = Said(agents, people: members.filter { $0.kind == .known(.person) }, me: thread.people.first { $0.you }?.id)
        self.agents = thread.agents.enumerated().map { index, agent in
            let id = agent.id ?? "agent-\(index)"
            let member = held[id].flatMap { Self.isAgent($0) ? $0 : nil }
            let state: State? = switch agent.state {
            case .working?: .working
            case .next?: .next
            case .queued?: .queued
            case nil: nil
            }
            return Self.agent(id: id, name: agent.name, member: member, inThread: state, desks: desks, said: said, now: now)
        }
    }

    /// A company agent's letters: the first letters of its name's capitalised words, two at most, "Chief of Staff" as "CS"; the first
    /// two letters of its name where no word is capitalised.
    static func initials(of name: String) -> String {
        AgentWords.initials(of: name)
    }

    /// The desks among `threads` (a channel's, as held), by their routine's id: one pass, the newest first where two name one.
    static func desks(in threads: [ChannelThread]) -> [String: Desk] {
        threads.reduce(into: [:]) { desks, thread in
            guard let routine = thread.routine, desks[routine.id] == nil else { return }
            desks[routine.id] = Desk(thread: thread.id, nextRunAt: routine.nextRunAt)
        }
    }

    private static func isAgent(_ member: Member) -> Bool {
        member.kind == .known(.agent) || member.kind == .known(.companyAgent)
    }

    private static func byName(_ one: Member, _ other: Member) -> Bool {
        one.name.localizedStandardCompare(other.name) == .orderedAscending
    }

    /// What the agents' list says, by whom it is of, read once for a roster: each company agent by its id, each harness by its
    /// program (the first where two name one); and the people's names by their id, and who the person is, to say whose sign-in a
    /// company agent waits on.
    private struct Said {
        let company: [String: CompanyRoutineAgent]
        let harnesses: [String: CompanyAgent]
        let names: [String: String]
        let me: String?

        init(_ agents: CompanyAgents?, people: [Member], me: String?) {
            company = Dictionary((agents?.companyAgents ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            harnesses = Dictionary((agents?.agents ?? []).map { ($0.harness, $0) }, uniquingKeysWith: { first, _ in first })
            names = Dictionary(people.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
            self.me = me
        }

        /// What harness `harness` is called: its name in the agents' list, else the app's.
        func named(_ harness: String) -> String {
            harnesses[harness]?.name ?? EnvironmentWords.agent(harness)
        }
    }

    /// An agent, a company's own or a harness, with the one thing said of it: what the thread says first; else, of a company agent,
    /// its pause and why, its run open (in so many threads), then its next check while that is ahead; of a harness, the threads it
    /// works in, or that the person is signed out of it. Its member's own word wins over the agents' list and the desks held.
    private static func agent(id: String, name: String, member: Member?, inThread: State?, desks: [String: Desk], said: Said, now: Date) -> Agent {
        let company = member?.kind == .known(.companyAgent)
        let harness = member?.harness?.rawValue
        let listed = company ? said.company[id] : nil
        let desk = company ? desks[id] : nil
        let face: Face = company ? .companyAgent(name) : .agent(name, harness: harness ?? id)
        let status = member?.status ?? listed?.status
        let working = member?.workingThreads.flatMap { $0 > 0 ? State.workingIn($0) : nil }
        let paused = company && status == .known(.paused)
        let state: State? = inThread ?? {
            guard company else { return working ?? (said.harnesses[harness ?? id]?.signedIn == false ? .signedOut : nil) }
            if paused {
                return .paused(why: PeopleWords.paused(
                    reason: member?.pausedReason ?? listed?.pausedReason, failures: member?.consecutiveFailures ?? listed?.consecutiveFailures
                ))
            }
            if let working { return working }
            if status == .known(.working) { return .working }
            let next = [member?.nextRunAt, listed?.nextRunAt, desk?.nextRunAt].compactMap(\.self).filter { $0 > now }.min()
            return next.map(State.nextCheck)
        }()
        let thread = company ? member?.threadID ?? listed?.threadID ?? desk?.thread : nil
        guard company else {
            let signsIn = said.harnesses[harness ?? id]?.signedIn == false ? harness ?? id : nil
            return Agent(id: id, name: name, face: face, state: state, desk: thread, resumable: paused, signsIn: signsIn, signsInNamed: signsIn.map(said.named))
        }
        let runsOn = harness ?? listed?.harness
        let signsIn = (member?.signedIn ?? listed?.signedIn) == false ? runsOn : nil
        let owner = member?.needsSignInBy ?? listed?.needsSignInBy
        let waitsOn = owner.flatMap { owner in owner == said.me ? nil : runsOn.map { PeopleWords.needsSignIn(said.names[owner], to: said.named($0)) } }
        return Agent(
            id: id, name: name, face: face, state: state ?? (signsIn == nil ? nil : .signedOut), desk: thread, resumable: paused, signsIn: signsIn,
            signsInNamed: signsIn.map(said.named), waitsOn: waitsOn
        )
    }
}

/// The words of People and agents, each once.
enum PeopleWords {
    static let title = ThreadWords.members
    static let people = "People", agents = "Agents", you = "You"
    static let addPeople = "Add people", addAgents = "Add agents"
    /// Every agent of the channel takes part in the thread already; none of the channel's agents to add.
    static let everyAgentIn = "Every agent here is already in this thread.", noAgents = "This channel has no agents to add."
    static let add = "Add", adding = "Adding", tryAgain = "Try again", askAgain = "Ask again"

    /// From a thread, the row to its channel's Add people: "Add people to # app"; "Add people to the channel" where its name is not held.
    static func addPeople(to channel: String?) -> String {
        channel.map { "Add people to # " + $0 } ?? "Add people to the channel"
    }
    static let working = ThreadWords.working, next = ThreadWords.next, queued = ThreadWords.queued
    static let signedOut = "Signed out", paused = "Paused", resume = "Resume", resuming = "Resuming", activeNow = "Active now"
    /// What a list's skeleton says to VoiceOver while it is read, and under it once the read is slow.
    static let reading = "Loading", waitingOn = "Waiting for the server"
    /// The shape of a list of members while it is read: a section's head over rows of a face and two lines, as the rows that take
    /// its place stand.
    static let skeleton: [SkeletonRow] = [.subHead, .twoLine, .twoLine, .twoLine]
    /// How long a person is said to be active now after the server last saw them: it marks a person seen at most every 5 minutes
    /// (WIRE.md 4zh, O5: `PersonPresence.TOUCH_INTERVAL`) and truncates the time to the minute, losing up to 1 more; so one active
    /// all along may read up to 5:59 old.
    static let activeNowWithin: TimeInterval = (5 + 1) * 60
    /// Said under Agents when the agents' list could not be read: what they are doing is not said.
    static let agentsUnread = "Sail can’t say what the agents are doing."

    /// The pile's words to VoiceOver: "People and agents, 5".
    static func pile(_ count: Int) -> String {
        "\(title), \(count)"
    }

    /// An agent's line: "Working", "Working in 2 threads", "Signed out", "Paused", "Next check at 14:00", "Next check tomorrow at
    /// 08:00" (``RoutineWords``, as the channel's desk row and the thread's line say it).
    static func state(_ state: PeopleRoster.State, now: Date, calendar: Calendar) -> String {
        switch state {
        case .working: working
        case let .workingIn(threads): threads == 1 ? "Working in 1 thread" : "Working in \(threads) threads"
        case .next: next
        case .queued: queued
        case .signedOut: signedOut
        case .paused: paused
        case let .nextCheck(at): RoutineWords.nextCheck(at, now: now, calendar: calendar)
        }
    }

    /// Why a company agent is paused: the server's reason, on one line; else how many of its runs failed in a row; nil where it
    /// says neither.
    static func paused(reason: String?, failures: Int?) -> String? {
        if let reason = reason.map({ TwoLineRow.oneLine($0).trimmingCharacters(in: .whitespaces) }), !reason.isEmpty { return reason }
        guard let failures, failures > 0 else { return nil }
        return failures == 1 ? "A run failed" : "\(failures) runs failed in a row"
    }

    /// The count shown in a pile: the true count to 99, then "99+", so its room in the bar is bounded. VoiceOver is told the true
    /// count (``pile(_:)``).
    static func pileCount(_ count: Int) -> String {
        count > 99 ? "99+" : String(count)
    }

    /// When a person was last active, as of `now`: "Active now" within ``activeNowWithin``, else "Active 2 h ago" (``Ago``).
    static func active(_ at: Date, now: Date) -> String {
        let seconds = now.timeIntervalSince(at)
        return seconds <= activeNowWithin ? activeNow : "Active " + Ago.said(seconds)
    }

    /// A row to VoiceOver, as one sentence: "Eng Lead, agent, Paused, Container failed to start".
    static func spoken(name: String, kind: String, lines: [String?]) -> String {
        ([name, kind] + lines.compactMap(\.self)).joined(separator: ", ")
    }

    static let person = "person", agent = "agent", opensDesk = "Opens its desk", viewAgent = "View agent"

    /// Of a company agent whose owner must sign in for its own runs: "Ada needs to sign in to Claude Code"; "Its owner needs to sign in
    /// to Claude Code" where the person is not one the sheet names.
    static func needsSignIn(_ person: String?, to harness: String) -> String {
        (person ?? "Its owner") + " needs to sign in to " + harness
    }
}
