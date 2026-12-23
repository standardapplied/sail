import Foundation
import SailAPI
import SailDesign
import SailSession

/// Who is in a channel or a thread, as People and agents says it: the people, the person first and said to be them, then the others
/// by name; then the agents, each with the one line of what it is doing that the server says of it, and where it leads when it has a
/// desk in this channel. Pure over what the store already holds (the channel's members, the threads it holds of the channel, and the
/// agents' list while the sheet shows), so drawing it reads nothing.
///
/// Only what the wire says is said: no presence of a person (no server sends one), no count of an agent's threads, no reason it
/// paused, and no Sign in or Resume, which this app cannot do yet.
struct PeopleRoster: Equatable {
    /// How a member is drawn: a person's disc, a harness agent's square with its program's letters, or a company agent's square with
    /// its name's initials.
    enum Face: Equatable {
        case person(String)
        case agent(String, harness: String?)
        case companyAgent(String)
    }

    struct Person: Equatable, Identifiable {
        let id: String
        let name: String
        let you: Bool
        /// What is said under their name past "You": whether their replies direct the thread's agents, in a thread that has some.
        let detail: String?

        var face: Face {
            .person(name)
        }

        /// The line under their name: "You", what they do in the thread, both, or nothing.
        var said: String? {
            let words = [you ? PeopleWords.you : nil, detail].compactMap(\.self)
            return words.isEmpty ? nil : words.joined(separator: " · ")
        }
    }

    /// What an agent is doing, as the server says it: its turn in this thread is open, it runs next or later behind it; it works
    /// somewhere (a company agent's run is open); the person is signed out of its harness; it is paused; or its desk wakes it next at
    /// a time.
    enum State: Equatable {
        case working, next, queued, signedOut, paused
        case nextCheck(Date)
    }

    struct Agent: Equatable, Identifiable {
        let id: String
        let name: String
        let face: Face
        let state: State?
        /// The desk thread it keeps in this channel, where the channel holds it: what a tap opens.
        let desk: String?

        /// The line under its name as of `now`; nil when the server says nothing of it.
        func said(now: Date, calendar: Calendar = .current) -> String? {
            state.map { PeopleWords.state($0, now: now, calendar: calendar) }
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
        self.people = (people.filter { $0.id == me } + others).map { Person(id: $0.id, name: $0.name, you: $0.id == me, detail: nil) }
        self.agents = present.filter(Self.isAgent).sorted(by: Self.byName).map { member in
            Self.agent(
                id: member.id, name: member.name, company: member.kind == .known(.companyAgent), harness: member.harness?.rawValue, inThread: nil, desks: desks,
                agents: agents, now: now
            )
        }
    }

    /// A thread's: its participants as the thread screen names them (the person first, each said to direct or to comment while an
    /// agent takes part), then its agents in the thread's order, each said as the thread has it (working, next, queued) and
    /// otherwise as the channel's members, its desks and the agents' list say it.
    init(thread: ThreadMembers, members: [Member], desks: [String: Desk] = [:], agents: CompanyAgents? = nil, now: Date = Date()) {
        people = thread.people.enumerated().map { index, person in
            Person(id: person.id ?? "person-\(index)", name: person.name, you: person.you, detail: person.said)
        }
        self.agents = thread.agents.enumerated().map { index, agent in
            let id = agent.id ?? "agent-\(index)"
            let member = members.first { $0.id == id && Self.isAgent($0) }
            let state: State? = switch agent.state {
            case .working?: .working
            case .next?: .next
            case .queued?: .queued
            case nil: nil
            }
            return Self.agent(id: id, name: agent.name, company: member?.kind == .known(.companyAgent), harness: member?.harness?.rawValue, inThread: state, desks: desks, agents: agents, now: now)
        }
    }

    /// A company agent's letters: the first letters of its name's capitalised words, two at most, "Chief of Staff" as "CS"; the first
    /// two letters of its name where no word is capitalised.
    static func initials(of name: String) -> String {
        let words = name.split(whereSeparator: \.isWhitespace)
        let capitals = words.compactMap(\.first).filter(\.isUppercase)
        return capitals.isEmpty ? String(name.prefix(2)).uppercased() : String(capitals.prefix(2))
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

    /// An agent, a company's own or a harness, with the one thing said of it: what the thread says first; else, of a company agent,
    /// its run open or its pause, then its desk's next run while that is ahead; of a harness, that the person is signed out of it.
    private static func agent(
        id: String, name: String, company: Bool, harness: String?, inThread: State?, desks: [String: Desk], agents: CompanyAgents?, now: Date
    ) -> Agent {
        let desk = company ? desks[id] : nil
        let face: Face = company ? .companyAgent(name) : .agent(name, harness: harness ?? id)
        let state: State? = inThread ?? {
            guard company else { return agents?.agents.first { $0.harness == (harness ?? id) }?.signedIn == false ? .signedOut : nil }
            switch agents?.companyAgents?.first(where: { $0.id == id })?.status {
            case .known(.working)?: return .working
            case .known(.paused)?: return .paused
            default: return desk?.nextRunAt.flatMap { $0 > now ? .nextCheck($0) : nil }
            }
        }()
        return Agent(id: id, name: name, face: face, state: state, desk: desk?.thread)
    }
}

/// The words of People and agents, each once.
enum PeopleWords {
    static let title = ThreadWords.members
    static let people = "People", agents = "Agents", you = "You"
    static let addPeople = "Add people", addToChannel = "Add to the channel"
    static let working = ThreadWords.working, next = ThreadWords.next, queued = ThreadWords.queued
    static let signedOut = "Signed out", paused = "Paused"
    /// Said under Agents when the agents' list could not be read: what they are doing is not said.
    static let agentsUnread = "Sail can’t say what the agents are doing."

    /// The pile's words to VoiceOver: "People and agents, 5".
    static func pile(_ count: Int) -> String {
        "\(title), \(count)"
    }

    /// An agent's line: "Working", "Signed out", "Next check at 14:00", "Next check tomorrow at 08:00", "Next check Mon 28 Dec at
    /// 08:00".
    static func state(_ state: PeopleRoster.State, now: Date, calendar: Calendar) -> String {
        switch state {
        case .working: working
        case .next: next
        case .queued: queued
        case .signedOut: signedOut
        case .paused: paused
        case let .nextCheck(at): nextCheck(at, now: now, calendar: calendar)
        }
    }

    static func nextCheck(_ at: Date, now: Date, calendar: Calendar) -> String {
        let locale = calendar.locale ?? .current
        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        let time = at.formatted(style.hour(.twoDigits(amPM: .abbreviated)).minute(.twoDigits))
        if calendar.isDate(at, inSameDayAs: now) { return "Next check at \(time)" }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(at, inSameDayAs: tomorrow) { return "Next check tomorrow at \(time)" }
        let day = at.formatted(style.weekday(.abbreviated).day().month(.abbreviated))
        return "Next check \(day) at \(time)"
    }
}
