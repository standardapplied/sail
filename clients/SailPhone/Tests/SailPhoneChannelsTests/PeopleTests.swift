import Foundation
import SailAPI
import SailDesign
import SailSession
import Testing
@testable import SailPhoneChannels
@testable import SailPhoneSessionDemo

/// People and agents: who a channel or a thread holds, the person first, each other person with when they were last active; each
/// agent's one line, only what the server says of it (its turn here, the threads it works in, its run, its pause and why, the person
/// signed out of its harness, its next check); where an agent leads and which offers Resume; and the pile in the bar, counted as the
/// sheet lists, read from the server's recorded examples where they say it.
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
        #expect(roster.people.map { $0.said(now: now) } == [PeopleWords.you, nil, nil], "no presence is said where the server sends none")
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

    // MARK: Sign in

    /// The person's own sign-in, by what the agents' list says of it for them (WIRE.md 4u): Sign in where it says they are signed out,
    /// nothing where they are in or it cannot say; never for a company agent, Sail's runtime's or one run on a harness, whose sign-in
    /// the wire does not say the person's would mend.
    @Test func signInIsOfferedForAHarnessThePersonIsSignedOutOfAndForNoOtherAgent() {
        let helios = Member(channelID: channel, kind: .known(.companyAgent), id: "r-helios", name: "Revenue Counsel", left: false)
        let agents = CompanyAgents(
            agents: [
                CompanyAgent(id: "claude-code", name: "Claude Code", harness: "claude-code", asksFirst: true, channels: [channel], signedIn: false),
                CompanyAgent(id: "codex", name: "Codex", harness: "codex", asksFirst: false, channels: [channel], signedIn: true, authSource: .known(.subscription)),
                CompanyAgent(id: "antigravity", name: "Antigravity", harness: "antigravity", asksFirst: false, channels: [channel], signedIn: nil),
            ],
            companyAgents: [
                CompanyRoutineAgent(id: "r-chief", slug: "chief-of-staff", name: "Chief of Staff", channelID: channel, harness: "claude-code"),
                CompanyRoutineAgent(id: "r-helios", slug: "revenue-counsel", name: "Revenue Counsel", channelID: channel, runtimeKind: "helios"),
            ]
        )
        let roster = PeopleRoster(channel: members + [harness("antigravity", "Antigravity"), helios], me: me, agents: agents, now: now)
        let offered = Dictionary(uniqueKeysWithValues: roster.agents.map { ($0.name, $0.signsIn) })
        #expect(offered["Claude Code"] == .some("claude-code"), "signed out: Sign in, for the harness")
        #expect(offered["Codex"] == .some(nil), "signed in: nothing")
        #expect(offered["Antigravity"] == .some(nil), "the server cannot say: nothing")
        #expect(offered["Chief of Staff"] == .some(nil), "a company agent on the signed-out harness: nothing")
        #expect(offered["Revenue Counsel"] == .some(nil), "a company agent on Sail's runtime: nothing")
        #expect(roster.agents.first { $0.name == "Claude Code" }?.state == .signedOut)
        #expect(PeopleRoster(channel: members, me: me, now: now).agents.allSatisfy { $0.signsIn == nil }, "no list read, nothing offered")
    }

    @Test func aThreadsAgentOffersSignInAsTheChannelsDoes() {
        let thread = ThreadMembers(people: [.init(id: me, name: "Uday", you: true)], agents: [.init(id: "claude-code", name: "Claude Code", state: .working), .init(id: "r-chief", name: "Chief of Staff")])
        let agents = CompanyAgents(agents: [CompanyAgent(id: "claude-code", name: "Claude Code", harness: "claude-code", asksFirst: true, channels: [channel], signedIn: false)])
        let roster = PeopleRoster(thread: thread, members: members, agents: agents, now: now)
        #expect(roster.agents.map(\.signsIn) == ["claude-code", nil])
        #expect(roster.agents.first?.state == .working, "what the thread says of it stays")
    }

    /// The recorded list (`wire-next/company-agents-signed-in`): Antigravity signed out, Claude Code and Codex in; once the stream says
    /// the person signed in (`agent_auth.changed`) the list read again says so, and the row offers nothing.
    @Test func theRecordedListOffersSignInForAntigravityAloneAndTheListReadAgainTakesItAway() throws {
        let body = try Support.goldens.exchange("company-agents-signed-in", in: "wire-next").body
        let agents = try Endpoint<CompanyAgents>.companyAgents.decode(HTTPResponse(status: 200, body: body))
        let channelAgents = [harness("antigravity", "Antigravity CLI"), harness("claude-code", "Claude Code"), harness("codex", "Codex CLI")]
        let roster = PeopleRoster(channel: channelAgents, me: me, agents: agents, now: now)
        #expect(roster.agents.map(\.signsIn) == ["antigravity", nil, nil])
        #expect(roster.agents.map(\.state) == [.signedOut, nil, nil])
        var object = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        object["agents"] = (object["agents"] as? [[String: Any]] ?? []).map { agent in
            var agent = agent
            if agent["harness"] as? String == "antigravity" { (agent["signed_in"], agent["auth_source"]) = (true, "subscription") }
            return agent
        }
        let after = try Endpoint<CompanyAgents>.companyAgents.decode(HTTPResponse(status: 200, body: try JSONSerialization.data(withJSONObject: object)))
        let mended = PeopleRoster(channel: channelAgents, me: me, agents: after, now: now)
        #expect(mended.agents.allSatisfy { $0.signsIn == nil && $0.state == nil }, "no Signed out, no Sign in")
    }

    /// A company agent run on a harness (WIRE.md 4zj, P4, the recorded `channel-members-company-agent-auth` and
    /// `company-agents-harness-auth`): signed in, nothing; whose owner, another person, must sign in, a quiet line naming them and
    /// nothing to press; the person signed out, Sign in for the harness it runs on, named as the list names it; Sail's own, nothing.
    @Test func aHarnessCompanyAgentOffersTheHarnessSignInOrSaysWhoseSignInItWaitsOn() throws {
        let sam = "fde_00000000000000000000000000000001", adaID = "fde_00000000000000000000000000000002"
        let agents = try Endpoint<CompanyAgents>.companyAgents.decode(HTTPResponse(status: 200, body: Support.goldens.exchange("company-agents-harness-auth", in: "wire").body))
        let body = try Support.goldens.exchange("channel-members-company-agent-auth", in: "wire").body
        let members = try Endpoint<MemberList>.members(channel: "c").decode(HTTPResponse(status: 200, body: body)).members
        let ada = Member(channelID: members[0].channelID, kind: .known(.person), id: adaID, name: "Ada", left: false)
        let roster = PeopleRoster(channel: members + [ada], me: sam, agents: agents, now: now)
        let byName = Dictionary(uniqueKeysWithValues: roster.agents.map { ($0.name, $0) })
        #expect(byName["Chief of Staff"]?.signsIn == nil && byName["Chief of Staff"]?.why == nil, "signed in: nothing")
        #expect(byName["Deal Chief"]?.signsIn == nil, "the person is signed in: nothing to press")
        #expect(byName["Deal Chief"]?.why == "Ada needs to sign in to Claude Code")
        #expect(byName["Helios Scout"]?.signsIn == nil && byName["Helios Scout"]?.why == nil, "Sail's own runtime: nothing")
        let unnamed = PeopleRoster(channel: members, me: sam, agents: agents, now: now)
        #expect(unnamed.agents.first { $0.name == "Deal Chief" }?.why == "Its owner needs to sign in to Claude Code")
        let mine = PeopleRoster(channel: members + [ada], me: adaID, agents: agents, now: now)
        #expect(mine.agents.first { $0.name == "Deal Chief" }?.why == nil, "the person's own: their own Sign in, no line")

        var object = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        object["members"] = (object["members"] as? [[String: Any]] ?? []).map { member in
            var member = member
            if member["handle"] as? String == "chief-of-staff" { (member["signed_in"], member["auth_source"]) = (false, nil) }
            return member
        }
        let signedOut = try Endpoint<MemberList>.members(channel: "c").decode(HTTPResponse(status: 200, body: try JSONSerialization.data(withJSONObject: object))).members
        let chief = PeopleRoster(channel: signedOut, me: sam, agents: agents, now: now).agents.first { $0.name == "Chief of Staff" }
        #expect(chief?.signsIn == "claude-code" && chief?.signsInNamed == "Claude Code", "Sign in, for the harness it runs on")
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
        #expect(paused.agents.first?.said(now: now, calendar: calendar) == "Paused" && paused.agents.first?.why == nil)
        #expect(paused.agents.first?.resumable == true && paused.agents.dropFirst().allSatisfy { !$0.resumable })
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

    // MARK: What the members say (WIRE.md 4zh)

    private func chief(_ change: (inout Member) -> Void = { _ in }) -> Member {
        var member = company("r-chief", "Chief of Staff")
        change(&member)
        return member
    }

    private func with(
        _ member: Member, status: CompanyRoutineAgent.Status? = nil, reason: String? = nil, failures: Int? = nil, thread: String? = nil,
        next: Date? = nil, working: Int? = nil, active: Date? = nil
    ) -> Member {
        Member(
            channelID: member.channelID, kind: member.kind, id: member.id, name: member.name, left: member.left, harness: member.harness,
            status: status.map(Open.known), pausedReason: reason, consecutiveFailures: failures, threadID: thread, nextRunAt: next,
            workingThreads: working, lastActiveAt: active
        )
    }

    @Test func aPausedCompanyAgentSaysWhyByTheServersReasonElseItsFailuresAndOffersResume() {
        let said = { (member: Member) -> (String?, String?, Bool) in
            let agent = PeopleRoster(channel: [member], me: me, now: now).agents[0]
            return (agent.said(now: now, calendar: calendar), agent.why, agent.resumable)
        }
        let paused = company("r-eng", "Eng Lead")
        #expect(said(with(paused, status: .paused, reason: "Container failed\nto start", failures: 3)) == ("Paused", "Container failed to start", true))
        #expect(said(with(paused, status: .paused, reason: "  ", failures: 3)) == ("Paused", "3 runs failed in a row", true))
        #expect(said(with(paused, status: .paused, failures: 1)) == ("Paused", "A run failed", true))
        #expect(said(with(paused, status: .paused)) == ("Paused", nil, true))
        #expect(said(with(paused, status: .idle)) == (nil, nil, false))
    }

    @Test func anAgentSaysTheThreadsItWorksInOneOrMany() {
        let one = PeopleRoster(channel: [with(harness("claude-code", "Claude Code"), working: 1)], me: me, now: now).agents[0]
        #expect(one.said(now: now, calendar: calendar) == "Working in 1 thread")
        let two = PeopleRoster(channel: [with(chief(), status: .working, working: 2)], me: me, now: now).agents[0]
        #expect(two.said(now: now, calendar: calendar) == "Working in 2 threads")
        let counted = PeopleRoster(channel: [with(chief(), status: .working)], me: me, now: now).agents[0]
        #expect(counted.said(now: now, calendar: calendar) == "Working", "working with no count says no count")
        let signedOut = CompanyAgents(agents: [CompanyAgent(id: "codex", name: "Codex", harness: "codex", asksFirst: false, channels: [channel], signedIn: false)])
        #expect(PeopleRoster(channel: [with(harness("codex", "Codex"), working: 0)], me: me, agents: signedOut, now: now).agents[0].state == .signedOut, "none: nothing of work said")
    }

    @Test func anIdleCompanyAgentSaysItsNextCheckAsTheChannelsRowDoesAndItsOwnWordWinsOverTheDesksHeld() {
        let at = now.addingTimeInterval(2 * 3600), held = now.addingTimeInterval(5 * 3600)
        let desks = ["r-chief": PeopleRoster.Desk(thread: "t-held", nextRunAt: held)]
        let agent = PeopleRoster(channel: [with(chief(), status: .idle, thread: "t-desk", next: at)], me: me, desks: desks, now: now).agents[0]
        #expect(agent.said(now: now, calendar: calendar) == RoutineWords.nextCheck(at, now: now, calendar: calendar))
        #expect(agent.said(now: now, calendar: calendar) == "Next check at 02:53" && agent.desk == "t-desk")
        let past = PeopleRoster(channel: [with(chief(), status: .idle, next: now)], me: me, now: now).agents[0]
        #expect(past.state == nil, "a next check not ahead says nothing")
    }

    @Test func theNextCheckIsTheEarliestStillAheadWhereverItIsSaid() {
        let past = now.addingTimeInterval(-60), later = now.addingTimeInterval(3600), latest = now.addingTimeInterval(7200)
        let desks = ["r-chief": PeopleRoster.Desk(thread: "t", nextRunAt: latest)]
        let listed = CompanyAgents(agents: [], companyAgents: [CompanyRoutineAgent(id: "r-chief", slug: "c", name: "Chief of Staff", channelID: channel, nextRunAt: later)])
        let agent = PeopleRoster(channel: [with(chief(), status: .idle, next: past)], me: me, desks: desks, agents: listed, now: now).agents[0]
        #expect(agent.state == .nextCheck(later), "a member's next run already past hides none ahead")
        let none = PeopleRoster(channel: [with(chief(), status: .idle, next: past)], me: me, now: now).agents[0]
        #expect(none.state == nil)
    }

    @Test func aCompanyAgentsRowOpensItsDeskThreadUnlessTheSheetIsOverItAndARowWithNoDeskLeadsNowhere() {
        let roster = PeopleRoster(channel: [with(chief(), status: .paused, thread: "t-desk"), harness("codex", "Codex")], me: me, now: now)
        #expect(roster.agents[0].opens(from: nil) == "t-desk" && roster.agents[0].opens(from: "t-other") == "t-desk")
        #expect(roster.agents[0].opens(from: "t-desk") == nil)
        #expect(roster.agents[1].opens(from: nil) == nil)
        let harnessWithThread = PeopleRoster(channel: [with(harness("claude-code", "Claude Code"), thread: "t-x")], me: me, now: now)
        #expect(harnessWithThread.agents[0].opens(from: nil) == nil, "only a company agent keeps a desk")
    }

    // MARK: A person's presence

    @Test func aPersonIsActiveNowWithinTheServersSixMinutesElseSaidAgo() {
        let edge = PeopleWords.activeNowWithin
        #expect(edge == 360, "five minutes between the server's touches, and the minute its truncation loses")
        let said = { (ago: TimeInterval) -> String? in
            PeopleRoster(channel: [with(person("fde-ada", "Ada"), active: now.addingTimeInterval(-ago))], me: me, now: now).people[0].said(now: now)
        }
        #expect(said(0) == "Active now")
        #expect(said(5 * 60 + 59) == "Active now", "one active all along reads up to 5:59 old")
        #expect(said(edge) == "Active now")
        #expect(said(edge + 1) == "Active 6 min ago")
        #expect(said(2 * 3600 + 59) == "Active 2 h ago")
        #expect(said(-90) == "Active now", "a clock put ahead is now")
        #expect(PeopleRoster(channel: [person("fde-ada", "Ada")], me: me, now: now).people[0].said(now: now) == nil)
        let you = PeopleRoster(channel: [with(person(me, "Uday"), active: now.addingTimeInterval(-3600))], me: me, now: now)
        #expect(you.people[0].said(now: now) == PeopleWords.you, "the person is not told when they were active")
    }

    @Test func aThreadsPeopleSayWhenTheyWereActiveFromTheChannelsMembers() {
        let thread = ThreadMembers(people: [.init(id: me, name: "Uday", you: true), .init(id: "fde-ada", name: "Ada Lovelace", directs: false)])
        let members = [with(person("fde-ada", "Ada Lovelace"), active: now.addingTimeInterval(-120))]
        let roster = PeopleRoster(thread: thread, members: members, now: now)
        #expect(roster.people.map { $0.said(now: now) } == [PeopleWords.you, "Active now · " + ThreadWords.comments])
    }

    @Test func aRowIsSpokenAsOneSentence() {
        #expect(PeopleWords.spoken(name: "Eng Lead", kind: PeopleWords.agent, lines: ["Paused", "Container failed to start", nil]) == "Eng Lead, agent, Paused, Container failed to start")
        #expect(PeopleWords.spoken(name: "Ada", kind: PeopleWords.person, lines: [nil]) == "Ada, person")
    }

    // MARK: A thread

    @Test func aThreadListsItsParticipantsAsItSaysThemAndItsAgentsInItsOrder() {
        let thread = ThreadMembers(
            people: [.init(id: me, name: "Uday", you: true, directs: true), .init(id: "fde-ada", name: "Ada Lovelace", directs: false)],
            agents: [.init(id: "codex", name: "Codex", state: .working), .init(id: "r-chief", name: "Chief of Staff", state: .next), .init(id: "claude-code", name: "Claude Code")]
        )
        let agents = CompanyAgents(agents: [CompanyAgent(id: "codex", name: "Codex", harness: "codex", asksFirst: false, channels: [], signedIn: false)])
        let roster = PeopleRoster(thread: thread, members: members, desks: ["r-chief": .init(thread: "t-desk", nextRunAt: nil)], agents: agents, now: now)
        #expect(roster.people.map { $0.said(now: now) } == ["You · " + ThreadWords.directs, ThreadWords.comments])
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
        #expect([0, 9, 99, 100, 128, 1_100].map(PeopleWords.pileCount) == ["0", "9", "99", "99+", "99+", "99+"])
        #expect(PeopleWords.pile(128) == "People and agents, 128", "VoiceOver is told the true count")
    }

    @Test func aThreadsPileShowsThePersonThenItsAgentsThenOthersTwoAtMostBesideMore() {
        let thread = ThreadMembers(
            people: [.init(id: me, name: "Uday", you: true), .init(id: "fde-ada", name: "Ada Lovelace")],
            agents: [.init(id: "r-chief", name: "Chief of Staff"), .init(id: "claude-code", name: "Claude Code")]
        )
        #expect(PeoplePile(thread: thread, members: members) == PeoplePile(faces: [.person("Uday"), .companyAgent("Chief of Staff")], count: 4, shown: 2))
        let four = PeoplePile(thread: thread, members: members, shown: 4)
        #expect(four.faces == [.person("Uday"), .companyAgent("Chief of Staff"), .agent("Claude Code", harness: "claude-code"), .person("Ada Lovelace")])
        let alone = ThreadMembers(people: [.init(id: "fde-ada", name: "Ada Lovelace")])
        #expect(PeoplePile(thread: alone, members: members).faces == [.person("Ada Lovelace")], "one who reads a thread they are not in sees its people")
    }

    @Test func aPileWaitingForItsMembersHoldsItsRoomAndSaysNoCount() {
        let waiting = PeoplePile.waiting()
        #expect(!waiting.known && waiting.faces.isEmpty && waiting.shown == 3)
        #expect(PeoplePile(channel: members, me: me).known && PeoplePile(channel: members, me: me).shown == waiting.shown, "the same room, known or not")
        #expect(PeoplePile.waiting(shown: 2).shown == 2)
        #expect(PileMeasure.room(3) > PileMeasure.room(2) && PileMeasure.room(0) == 0)
        #expect(PileMeasure.room(1) == PileMeasure.side && PileMeasure.room(3) == PileMeasure.side + 2 * (PileMeasure.side - PileMeasure.overlap), "overlapping, a face less the overlap a step")
    }

    // MARK: Adding to a thread

    private func thread(agents: [String]) -> ChannelThread {
        ChannelThread(
            id: "t", channelID: channel, title: "T", visibility: .known(.channel), owner: me, participants: [me],
            last: .init(seq: 1, author: me, text: "", at: now), activity: 1, lastReadSeq: 1, computer: .init(kind: .known(.none), state: .known(.none)),
            createdAt: now, direct: .known(.owner), agent: agents.first.map { .init(id: $0, forPerson: me, direct: .known(.owner), directEffective: .known(.owner)) },
            agents: agents.map { .init(id: $0, forPerson: me, direct: .known(.owner), directEffective: .known(.owner)) }
        )
    }

    @Test func aThreadOffersTheChannelsAgentsNotInItByNameAPausedOneListedNotOffered() {
        let paused = with(company("r-eng", "Eng Lead"), status: .paused)
        let choices = AgentChoices(members: members + [paused], thread: thread(agents: ["claude-code"]))
        #expect(choices.choices.map(\.name) == ["Chief of Staff", "Codex", "Eng Lead"] && !choices.allIn)
        #expect(choices.choices.map(\.paused) == [false, false, true])
        #expect(choices.choices.map(\.face) == [.companyAgent("Chief of Staff"), .agent("Codex", harness: "codex"), .companyAgent("Eng Lead")])
        let full = AgentChoices(members: members, thread: thread(agents: ["claude-code", "codex", "r-chief"]))
        #expect(full.choices.isEmpty && full.allIn)
        let none = AgentChoices(members: [person(me, "Uday")], thread: thread(agents: []))
        #expect(none.choices.isEmpty && !none.allIn)
    }

    @Test func aThreadsFootOffersItsAgentsAndApartItsChannelsPeopleAChannelsOnlyItsPeople() {
        #expect(AddPeoplePage.offered(channel: "c", named: "app", thread: nil).map(\.words) == ["Add people"])
        let fromThread = AddPeoplePage.offered(channel: "c", named: "app", thread: "t")
        #expect(fromThread.map(\.words) == ["Add agents", "Add people to # app"] && fromThread.map(\.thread) == ["t", nil])
        #expect(AddPeoplePage.offered(channel: "c", named: nil, thread: "t").last?.words == "Add people to the channel")
        #expect(AddPeoplePage.offered(channel: nil, named: nil, thread: "t").isEmpty)
    }

    @Test func theDemosChannelOfManyMembersCountsPastTwoDigits() {
        let pile = PeoplePile(channel: ManyMembers.members(of: channel), me: DemoThreads.me)
        #expect(pile.count == ManyMembers.count && PeopleWords.pileCount(pile.count) == "99+" && pile.faces.first == .person("Uday"))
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

    /// Hundreds of members, each saying what the server says of it, make the roster in one pass each: their order and what each says.
    @Test func aRosterOfHundredsSaysEachAsTheServerDoes() {
        let people = (0 ..< 800).map { with(person("fde-\($0)", "Person \($0)"), active: $0.isMultiple(of: 2) ? now.addingTimeInterval(-Double($0)) : nil) }
        let agents = (0 ..< 300).map { index in
            with(company("r-\(index)", "Agent \(index)"), status: index.isMultiple(of: 3) ? .paused : .idle, failures: 3, thread: "t-\(index)", working: index % 5)
        }
        let roster = PeopleRoster(channel: people + agents, me: "fde-500", now: now)
        #expect(roster.count == 1_100 && roster.people.first?.you == true)
        #expect(roster.people.filter { $0.said(now: now) == "Active now" }.count == 181, "within six minutes")
        #expect(roster.agents.filter(\.resumable).count == 100 && roster.agents.allSatisfy { $0.desk != nil })
        #expect(roster.agents.first { $0.id == "r-1" }?.state == .workingIn(1) && roster.agents.first { $0.id == "r-3" }?.why == "3 runs failed in a row")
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
        let next = try #require(members.first { $0.kind == .known(.companyAgent) }?.nextRunAt)
        #expect(roster.agents.map(\.state) == [.nextCheck(next), nil], "Claude Code is signed in; the Chief of Staff says its next check")
        let wire = try Endpoint<CompanyAgents>.companyAgents.decode(HTTPResponse(status: 200, body: Support.goldens.exchange("company-agents").body))
        #expect(PeopleRoster(channel: members, me: nil, agents: wire, now: now).agents.map(\.state) == [.nextCheck(next), .signedOut])
    }

    /// The server's recorded people and agents (WIRE.md 4zh): presence, a count of threads, a next check with its desk and whose
    /// sign-in it waits on (4zj, P4), a pause with its reason and its desk.
    @Test func theRecordedPeopleAndAgentsSayWhatTheServerSays() throws {
        let body = try Support.goldens.exchange("channel-members-people-and-agents", in: "wire-next").body
        let members = try Endpoint<MemberList>.members(channel: "c").decode(HTTPResponse(status: 200, body: body)).members
        let at = try #require(members.first?.lastActiveAt)
        let roster = PeopleRoster(channel: members, me: "fde_00000000000000000000000000000002", now: at.addingTimeInterval(60))
        let at10 = at.addingTimeInterval(60)
        #expect(roster.people.map { $0.said(now: at10) } == [PeopleWords.you, "Active now"])
        #expect(roster.agents.map(\.name) == ["Chief of Staff", "Claude Code", "Codex CLI", "Eng Lead"])
        #expect(roster.agents.map { $0.said(now: at10, calendar: calendar) } == ["Next check at 14:00", "Working in 1 thread", nil, "Paused"])
        #expect(roster.agents.map(\.why) == ["Ada Lovelace needs to sign in to Claude Code", nil, nil, "Container failed to start"], "its owner signed out (P4)")
        #expect(roster.agents.map(\.resumable) == [false, false, false, true])
        #expect(roster.agents.map { $0.opens(from: nil) } == ["00000000-0000-7000-8000-000000000113", nil, nil, "00000000-0000-7000-8000-000000000118"])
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
