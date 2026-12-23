import Foundation
import SailAPI
import SailDesign
import SailSession
import Testing
@testable import SailPhoneChannels
@testable import SailPhoneSessionDemo

/// People and agents: who a channel or a thread holds, the person first; each agent's one line, only what the server says of it
/// (its turn here, its run, its pause, the person signed out of its harness, its desk's next run); where an agent leads; and the pile
/// in the bar, counted as the sheet lists, read from the server's recorded examples where they say it.
@MainActor
struct PeopleTests {
    private let me = "fde-me", channel = "c"
    private let now = Date(timeIntervalSince1970: 1_796_000_000) // Mon 30 Nov 2026, 00:53 UTC

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.locale = Locale(identifier: "en_GB")
        return calendar
    }

    private func person(_ id: String, _ name: String, left: Bool = false) -> Member {
        Member(channelID: channel, kind: .known(.person), id: id, name: name, left: left)
    }

    private func harness(_ id: String, _ name: String, left: Bool = false) -> Member {
        Member(channelID: channel, kind: .known(.agent), id: id, name: name, left: left, harness: Member.Harness(rawValue: id).map(Open.known))
    }

    private func company(_ id: String, _ name: String) -> Member {
        Member(channelID: channel, kind: .known(.companyAgent), id: id, name: name, left: false, harness: .known(.claudeCode))
    }

    private var members: [Member] {
        [
            person("fde-zed", "Zed"), person(me, "Uday"), person("fde-ada", "Ada Lovelace"), person("fde-gone", "Gone", left: true),
            harness("codex", "Codex"), harness("claude-code", "Claude Code"), company("r-chief", "Chief of Staff"),
            Member(channelID: channel, kind: .unknown("robot"), id: "x", name: "Robot", left: false),
        ]
    }

    // MARK: Ordering

    @Test func aChannelListsThePersonFirstThenPeopleByNameThenAgentsByNameAndNoOneWhoLeft() {
        let roster = PeopleRoster(channel: members, me: me)
        #expect(roster.people.map(\.name) == ["Uday", "Ada Lovelace", "Zed"])
        #expect(roster.people.map(\.said) == [PeopleWords.you, nil, nil], "no presence is said: no server sends one")
        #expect(roster.agents.map(\.name) == ["Chief of Staff", "Claude Code", "Codex"])
        #expect(roster.agents.map(\.face) == [.companyAgent("Chief of Staff"), .agent("Claude Code", harness: "claude-code"), .agent("Codex", harness: "codex")])
        #expect(roster.count == 6, "a member of a kind this app does not know is neither listed nor counted")
    }

    @Test func aPersonWhoIsNotAMemberIsNotSaidToBeThem() {
        let roster = PeopleRoster(channel: [person("fde-ada", "Ada")], me: me)
        #expect(roster.people.map(\.you) == [false])
    }

    // MARK: An agent's line

    @Test func anAgentSaysNothingWhereTheServerSaysNothing() {
        let roster = PeopleRoster(channel: members, me: me)
        #expect(roster.agents.allSatisfy { $0.state == nil && $0.desk == nil })
    }

    @Test func aHarnessThePersonIsSignedOutOfSaysSoAndOneUnknownSaysNothing() {
        let agents = CompanyAgents(agents: [
            CompanyAgent(id: "claude-code", name: "Claude Code", harness: "claude-code", asksFirst: true, channels: [channel], signedIn: nil),
            CompanyAgent(id: "codex", name: "Codex", harness: "codex", asksFirst: false, channels: [channel], signedIn: false),
        ])
        let roster = PeopleRoster(channel: members, me: me, agents: agents, now: now)
        #expect(roster.agents.map(\.state) == [nil, nil, .signedOut])
        #expect(roster.agents.last?.said(now: now, calendar: calendar) == "Signed out")
    }

    @Test func aCompanyAgentSaysItsRunItsPauseOrItsDesksNextRunAndLeadsToItsDesk() {
        let at = now.addingTimeInterval(3 * 3600)
        let desks = ["r-chief": PeopleRoster.Desk(thread: "t-desk", nextRunAt: at)]
        let idle = PeopleRoster(channel: members, me: me, desks: desks, agents: list(status: .known(.idle)), now: now)
        #expect(idle.agents.first?.state == .nextCheck(at) && idle.agents.first?.desk == "t-desk")
        #expect(idle.agents.first?.said(now: now, calendar: calendar) == "Next check at 03:53")
        let working = PeopleRoster(channel: members, me: me, desks: desks, agents: list(status: .known(.working)), now: now)
        #expect(working.agents.first?.said(now: now, calendar: calendar) == "Working")
        let paused = PeopleRoster(channel: members, me: me, desks: desks, agents: list(status: .known(.paused)), now: now)
        #expect(paused.agents.first?.said(now: now, calendar: calendar) == "Paused")
        let later = PeopleRoster(channel: members, me: me, desks: desks, agents: list(status: .unknown("sleeping")), now: now)
        #expect(later.agents.first?.state == .nextCheck(at), "a status this app does not know says nothing over the desk")
    }

    @Test func aDesksRunThatIsPastSaysNothingAndAHarnessHasNoDesk() {
        let desks = ["r-chief": PeopleRoster.Desk(thread: "t-desk", nextRunAt: now.addingTimeInterval(-60)), "claude-code": PeopleRoster.Desk(thread: "t-other", nextRunAt: nil)]
        let roster = PeopleRoster(channel: members, me: me, desks: desks, now: now)
        #expect(roster.agents.first?.state == nil && roster.agents.first?.desk == "t-desk")
        #expect(roster.agents[1].desk == nil)
    }

    @Test func theNextCheckIsSaidByItsDay() {
        let today = now.addingTimeInterval(3600), tomorrow = now.addingTimeInterval(24 * 3600), later = now.addingTimeInterval(5 * 24 * 3600)
        #expect(PeopleWords.state(.nextCheck(today), now: now, calendar: calendar) == "Next check at 01:53")
        #expect(PeopleWords.state(.nextCheck(tomorrow), now: now, calendar: calendar) == "Next check tomorrow at 00:53")
        #expect(PeopleWords.state(.nextCheck(later), now: now, calendar: calendar) == "Next check on Saturday at 00:53")
    }

    @Test func noAgentOffersSignInOrResume() {
        // The phone cannot sign in to a harness nor resume a routine yet: a state is words alone, and only a desk leads anywhere.
        let roster = PeopleRoster(channel: members, me: me, agents: list(status: .known(.paused)), now: now)
        #expect(roster.agents.allSatisfy { $0.desk == nil })
    }

    // MARK: A thread

    @Test func aThreadListsItsParticipantsAsItSaysThemAndItsAgentsInItsOrder() {
        let thread = ThreadMembers(
            people: [.init(id: me, name: "Uday", you: true, directs: true), .init(id: "fde-ada", name: "Ada Lovelace", directs: false)],
            agents: [.init(id: "codex", name: "Codex", state: .working), .init(id: "r-chief", name: "Chief of Staff", state: .next), .init(id: "claude-code", name: "Claude Code")]
        )
        let agents = CompanyAgents(agents: [CompanyAgent(id: "codex", name: "Codex", harness: "codex", asksFirst: false, channels: [], signedIn: false)])
        let roster = PeopleRoster(thread: thread, members: members, desks: ["r-chief": .init(thread: "t-desk", nextRunAt: nil)], agents: agents, now: now)
        #expect(roster.people.map(\.said) == ["You · " + ThreadWords.directs, ThreadWords.comments])
        #expect(roster.agents.map(\.name) == ["Codex", "Chief of Staff", "Claude Code"])
        #expect(roster.agents.map(\.state) == [.working, .next, nil], "the thread's own word wins over the person signed out")
        #expect(roster.agents.map(\.face) == [.agent("Codex", harness: "codex"), .companyAgent("Chief of Staff"), .agent("Claude Code", harness: "claude-code")])
        #expect(roster.agents[1].desk == "t-desk" && roster.count == 5)
    }

    // MARK: The pile

    @Test func aChannelsPileShowsThePersonThenPeopleThenAgentsThreeAtMostAndCountsWhatTheSheetLists() {
        let pile = PeoplePile(channel: members, me: me)
        #expect(pile.count == PeopleRoster(channel: members, me: me).count)
        #expect(pile.faces == [.person("Uday"), .person("Zed"), .person("Ada Lovelace")], "the people in the server's order, the person first")
        let few = PeoplePile(channel: [harness("codex", "Codex"), person(me, "Uday")], me: me)
        #expect(few.faces == [.person("Uday"), .agent("Codex", harness: "codex")] && few.count == 2)
        #expect(PeoplePile(channel: [], me: me) == PeoplePile(faces: [], count: 0))
        #expect(PeopleWords.pile(5) == "People and agents, 5")
    }

    @Test func aThreadsPileShowsThePersonThenItsAgentsThenOthersTwoAtMostBesideMore() {
        let thread = ThreadMembers(
            people: [.init(id: me, name: "Uday", you: true), .init(id: "fde-ada", name: "Ada Lovelace")],
            agents: [.init(id: "r-chief", name: "Chief of Staff"), .init(id: "claude-code", name: "Claude Code")]
        )
        #expect(PeoplePile(thread: thread, members: members) == PeoplePile(faces: [.person("Uday"), .companyAgent("Chief of Staff")], count: 4))
        let four = PeoplePile(thread: thread, members: members, shown: 4)
        #expect(four.faces == [.person("Uday"), .companyAgent("Chief of Staff"), .agent("Claude Code", harness: "claude-code"), .person("Ada Lovelace")])
        let alone = ThreadMembers(people: [.init(id: "fde-ada", name: "Ada Lovelace")])
        #expect(PeoplePile(thread: alone, members: members).faces == [.person("Ada Lovelace")], "one who reads a thread they are not in sees its people")
    }

    @Test func aCompanyAgentsLettersAreItsCapitalisedWordsInitials() {
        #expect(PeopleRoster.initials(of: "Chief of Staff") == "CS")
        #expect(PeopleRoster.initials(of: "Eng Lead") == "EL")
        #expect(PeopleRoster.initials(of: "Revenue Counsel and Deals") == "RC")
        #expect(PeopleRoster.initials(of: "triage") == "TR")
    }

    @Test func aPileOfHundredsCountsThemAllAndDrawsThree() {
        let many = (0 ..< 800).map { person("fde-\($0)", "Person \($0)") } + (0 ..< 300).map { company("r-\($0)", "Agent \($0)") }
        let pile = PeoplePile(channel: many, me: "fde-500")
        #expect(pile.count == 1_100 && pile.faces.count == 3 && pile.faces.first == .person("Person 500"))
    }

    // MARK: The wire

    /// Read as the client reads them (the wire's instants are ISO-8601, which a bare decoder does not read).
    @Test func theRecordedMembersAndAgentsListMakeTheRoster() throws {
        let members = try Endpoint<MemberList>.members(channel: "c").decode(HTTPResponse(status: 200, body: Support.goldens.exchange("channel-members-company-agents", in: "wire-next").body)).members
        let agents = try Endpoint<CompanyAgents>.companyAgents.decode(HTTPResponse(status: 200, body: Support.goldens.exchange("company-agents-signed-in", in: "wire-next").body))
        let roster = PeopleRoster(channel: members, me: "fde_00000000000000000000000000000001", agents: agents, now: now)
        #expect(roster.people.map(\.name) == ["Sam"] && roster.people.first?.you == true)
        #expect(roster.agents.map(\.name) == ["Chief of Staff", "Claude Code"])
        #expect(roster.agents.map(\.face) == [.companyAgent("Chief of Staff"), .agent("Claude Code", harness: "claude-code")])
        #expect(roster.agents.map(\.state) == [nil, nil], "Claude Code is signed in; the Chief of Staff's desk is not held")
        let wire = try Endpoint<CompanyAgents>.companyAgents.decode(HTTPResponse(status: 200, body: Support.goldens.exchange("company-agents").body))
        #expect(PeopleRoster(channel: members, me: nil, agents: wire, now: now).agents.map(\.state) == [nil, .signedOut])
    }

    @Test func aDeskIsFoundAmongTheThreadsHeldByItsRoutine() async {
        let (session, _) = await Support.session()
        session.store.open(channel: Support.app, active: true)
        _ = await Support.eventually { session.store.threads[Support.app] != nil }
        let desks = PeopleRoster.desks(in: session.store.threads[Support.app] ?? [])
        #expect(desks[DemoThreads.chief]?.thread == DemoThreads.Known.chiefOfStaff)
        #expect(desks[DemoThreads.chief]?.nextRunAt != nil)
    }

    @Test func theDemoSheetSaysTheChiefsNextCheckAndCodexSignedOut() async {
        let (session, _) = await Support.session()
        let store = session.store
        store.open(channel: Support.app, active: true)
        store.readCompanyAgents()
        _ = await Support.eventually { store.members[Support.app] != nil && store.threads[Support.app] != nil && store.companyAgents?.list != nil }
        let roster = PeopleRoster(
            channel: store.members[Support.app] ?? [], me: store.me?.person.id, desks: PeopleRoster.desks(in: store.threads[Support.app] ?? []),
            agents: store.companyAgents?.list, now: Date()
        )
        let chief = roster.agents.first { $0.id == DemoThreads.chief }
        #expect(chief?.desk == DemoThreads.Known.chiefOfStaff)
        if case .nextCheck? = chief?.state {} else { Issue.record("the Chief of Staff says when it next runs: \(String(describing: chief?.state))") }
        #expect(roster.agents.first { $0.id == "codex" }?.state == .signedOut)
        #expect(roster.people.first?.you == true)
    }

    private func list(status: Open<CompanyRoutineAgent.Status>) -> CompanyAgents {
        CompanyAgents(agents: [], companyAgents: [CompanyRoutineAgent(id: "r-chief", slug: "chief-of-staff", name: "Chief of Staff", channelID: channel, status: status)])
    }
}
