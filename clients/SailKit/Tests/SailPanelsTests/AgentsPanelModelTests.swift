import Foundation
import SailAPI
import SailKitTestSupport
import SailPanels
import SailSession
import Testing

/// The Agents page drawn from the recorded wire: grouped by what matters now (needs you, working, scheduled, paused, idle, then the
/// coding agents), capped past a group's first rows, with the acts the person may take and none they may not; and one agent's page:
/// its schedule in plain words, its runs, its spend, Run now's words.
@Suite struct AgentsPanelModelTests {
    private let sam = "fde_00000000000000000000000000000001", ada = "fde_00000000000000000000000000000002"
    private let chief = "00000000-0000-7000-8000-000000000128"
    private static let instant = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    private static func read<Value>(_ endpoint: Endpoint<Value>, _ name: String, _ change: (inout [String: Any]) -> Void = { _ in }) throws -> Value {
        let exchange = try Exchange(name, in: "wire")
        var body = try JSONSerialization.jsonObject(with: exchange.body) as? [String: Any] ?? [:]
        change(&body)
        return try endpoint.decode(HTTPResponse(status: 200, body: try JSONSerialization.data(withJSONObject: body)))
    }

    /// The recorded agents (Chief of Staff, Deal Chief, Helios Scout; Claude Code and Codex) as `change` leaves each company agent.
    private func facts(me person: String? = nil, admin: Bool = false, held: Bool = false, _ change: @escaping (inout [String: Any]) -> Void = { _ in }) throws -> AgentsFacts {
        var facts = AgentsFacts()
        facts.agents = try Self.read(.companyAgents, "company-agents-harness-auth") { body in
            body["company_agents"] = (body["company_agents"] as? [[String: Any]] ?? []).map { agent in
                var agent = agent
                change(&agent)
                return agent
            }
        }
        facts.me = try Self.read(.me, "me-server-paused-and-spend") { body in
            if let person { body["person"] = ["id": person, "name": "Sam"] }
            var server = body["server"] as? [String: Any] ?? [:]
            server["agents_paused"] = held ? true : nil
            body["server"] = server
        }
        facts.admin = admin
        facts.now = try Self.instant.parse("2026-11-30T06:00:00.000Z")
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        calendar.locale = Locale(identifier: "en_GB")
        facts.calendar = calendar
        facts.locale = Locale(identifier: "en_US")
        return facts
    }

    private func groups(_ panel: AgentsPanelModel) -> [AgentsPanelModel.Group: [String]] {
        Dictionary(uniqueKeysWithValues: panel.sections.map { ($0.group, $0.rows.map(\.name)) })
    }

    @Test func theAgentsAreGroupedByWhatMattersNowAndTheCodingAgentsApart() throws {
        let panel = AgentsPanelModel(try facts(me: sam) { agent in
            if agent["name"] as? String == "Helios Scout" { agent["status"] = "working" }
        })
        #expect(panel.state == .listed)
        #expect(panel.sections.map(\.group) == [.working, .scheduled, .coding])
        #expect(groups(panel)[.working] == ["Helios Scout"])
        #expect(groups(panel)[.scheduled] == ["Chief of Staff", "Deal Chief"])
        #expect(groups(panel)[.coding] == ["Claude Code", "Codex CLI"])
        let codex = try #require(panel.sections.last?.rows.last)
        #expect(codex.detail == "Signed out" && codex.offer == .signIn(harness: "codex", named: "Codex CLI") && !codex.opens)
        let claude = try #require(panel.sections.last?.rows.first)
        #expect(claude.detail == "Signed in · API key" && claude.offer == nil)
        let next = try #require(panel.sections[1].rows.first)
        #expect(next.trailing == "in 2 h" && next.face == .company("CS"))
    }

    @Test func anAgentWhoseRunsWaitOnThePersonsSignInNeedsThem() throws {
        let panel = AgentsPanelModel(try facts(me: ada))
        let row = try #require(panel.sections.first { $0.group == .needsYou }?.rows.first)
        #expect(row.name == "Deal Chief")
        #expect(row.detail == "Needs your Claude Code sign-in")
        #expect(row.offer == .signIn(harness: "claude-code", named: "Claude Code"))
    }

    @Test func aPausedAgentOffersResumeOnlyToOneWhoMay() throws {
        let pausing: (inout [String: Any]) -> Void = { agent in
            guard agent["name"] as? String == "Chief of Staff" else { return }
            (agent["status"], agent["enabled"], agent["consecutive_failures"], agent["paused_reason"]) = ("paused", false, 3, "Container failed to start")
        }
        let member = AgentsPanelModel(try facts(me: ada, pausing))
        let seen = try #require(member.sections.first { $0.group == .paused }?.rows.first)
        #expect(seen.detail == "Container failed to start" && seen.offer == nil, "a member who is not its owner may not resume it")
        let admin = AgentsPanelModel(try facts(me: ada, admin: true, pausing))
        let needs = try #require(admin.sections.first { $0.group == .needsYou }?.rows.first { $0.name == "Chief of Staff" })
        #expect(needs.offer == .resume(channel: "00000000-0000-7000-8000-000000000129"), "paused by failures, it needs one who may resume it")
    }

    /// Anyone who writes may make a new agent, in a channel of theirs; a viewer, one whose standing is not read, or one in no channel
    /// may not.
    @Test func aNewAgentIsOfferedToAnyoneWhoWritesInAChannel() throws {
        #expect(AgentsPanelModel(try facts(me: ada)).adds)
        var viewer = try facts(me: ada)
        viewer.writes = false
        #expect(!AgentsPanelModel(viewer).adds)
        var unread = try facts(me: ada)
        unread.standingUnread = "Not reachable."
        #expect(!AgentsPanelModel(unread).adds)
        var alone = try facts(me: ada)
        alone.me = try Self.read(.me, "me") { $0["channels"] = [Any]() }
        #expect(!AgentsPanelModel(alone).adds)
    }

    @Test func aHeldCompanySaysSoOnceWithResumeAllForAnAdminAlone() throws {
        #expect(AgentsPanelModel(try facts(me: ada, held: true)).banner == AgentsPanelModel.Banner(resumes: false, busy: false, refusal: nil))
        #expect(AgentsPanelModel(try facts(me: ada, admin: true, held: true)).banner?.resumes == true)
        var viewer = try facts(me: ada, admin: true, held: true)
        viewer.writes = false
        #expect(AgentsPanelModel(viewer).banner?.resumes == false)
        #expect(!AgentsPanelModel(try facts(me: ada, admin: true, held: true)).pausesAll, "held already, nothing to hold")
        #expect(AgentsPanelModel(try facts(me: ada)).banner == nil)
    }

    @Test func aCompanyOfHundredsShowsAGroupsFirstRowsAndShowAll() throws {
        var facts = try facts(me: sam)
        let template = try #require(facts.agents?.companyAgents?.last)
        let many = (0 ..< 300).map { index in
            CompanyRoutineAgent(id: "agent-\(index)", slug: "a\(index)", name: String(format: "Agent %03d", index), channelID: template.channelID, runtimeKind: "helios")
        }
        facts.agents = CompanyAgents(agents: [], companyAgents: many)
        let capped = AgentsPanelModel(facts)
        let idle = try #require(capped.sections.first)
        #expect(idle.group == .idle && idle.rows.count == AgentsPanelModel.cap && idle.count == 300 && idle.capped)
        #expect(idle.rows.first?.name == "Agent 000")
        #expect(AgentsPanelModel(facts, whole: [.idle]).sections.first?.rows.count == 300)
    }

    @Test func noAgentsReadingAndFailingAreTheirOwnStates() throws {
        var facts = try facts()
        let coding = try #require(facts.agents?.agents)
        facts.agents = CompanyAgents(agents: coding)
        #expect(AgentsPanelModel(facts).state == .listed && AgentsPanelModel(facts).companyEmpty)
        facts.agents = CompanyAgents(agents: [])
        #expect(AgentsPanelModel(facts).state == .empty)
        facts.agents = nil
        #expect(AgentsPanelModel(facts).state == .reading)
        facts.agentsFailed = .unreachable("The server is out of reach.")
        guard case .failed(_, mayTryAgain: true) = AgentsPanelModel(facts).state else { Issue.record("not said failed"); return }
    }

    @Test func oneAgentsPageSaysItsScheduleRunsAndSpendAndWhatMayBeDone() throws {
        var facts = try facts(me: sam)
        facts.routines = try Self.read(.routines, "routines-with-triggers-and-spend") { body in
            body["routines"] = (body["routines"] as? [[String: Any]] ?? []).map { routine in
                var routine = routine
                routine["id"] = "00000000-0000-7000-8000-000000000128"
                return routine
            }
        }.routines
        let runs = try Self.read(.runs(ofRoutine: chief, limit: 2), "routine-runs-quiet")
        let page = AgentPageModel(chief, facts: facts, runs: RunsShown(routine: chief, limit: 2, read: .read(runs.runs)))
        #expect(page.state == .shown && page.kind == "Company agent · Claude Code")
        #expect(page.schedule == [
            .words("Weekdays at 08:00"), .words("Weekdays at 08:30"), .words("When a thread starts in # acme"), .words("When mentioned in a thread"),
        ])
        #expect(page.spend == "$3.42 of $20.00")
        #expect(page.primary == nil && page.acts == [.runNow, .pause], "its owner may run and pause it")
        #expect(page.mayEdit, "its owner may edit it")
        guard case let .listed(rows, more) = page.runs else { Issue.record("no runs"); return }
        #expect(rows.map(\.title) == ["Skipped", "Nothing to report"] && more)
        #expect(rows.first?.detail == "Skipped precheck: no new tickets")
        #expect(rows.first?.facts == "On Friday at 09:00 · 1 s", "no cost where no API key paid")
        #expect(page.runNowSaid == "It runs on your Claude Code API key, $3.42 spent today. It starts a new thread.")

        var member = facts
        member.me = try Self.read(.me, "me") { $0["person"] = ["id": "fde_someone_else", "name": "Bo"] }
        let others = AgentPageModel(chief, facts: member, runs: nil)
        #expect(others.acts.isEmpty && !others.mayEdit, "a member who is not its owner takes no act and edits nothing")
        let gone = AgentPageModel("gone", facts: facts, runs: nil)
        #expect(gone.state == .gone && !gone.mayEdit)
    }

    @Test func aScheduledAgentStaysScheduledWhenItsRunFallsDueAndSaysSo() throws {
        var facts = try facts(me: sam)
        let before = AgentsPanelModel(facts)
        facts.now = facts.now.addingTimeInterval(4 * 3600)
        let due = AgentsPanelModel(facts)
        #expect(due.sections.map(\.group) == before.sections.map(\.group), "no row moves for the time alone")
        let chief = try #require(due.sections.first { $0.group == .scheduled }?.rows.first { $0.name == "Chief of Staff" })
        #expect(chief.trailing == "Due now")
        let held = AgentsPanelModel(try self.facts(me: sam, held: true))
        let waiting = try #require(held.sections.first { $0.group == .scheduled }?.rows.first { $0.name == "Chief of Staff" })
        #expect(waiting.detail == "Paused with the company" && waiting.trailing == nil)
    }

    @Test func anAgentWaitingOnAnothersSignInSaysWhoseAndStaysInItsSection() throws {
        var facts = try facts(me: sam)
        let unnamed = AgentsPanelModel(facts)
        let deal = try #require(unnamed.sections.first { $0.group == .scheduled }?.rows.first { $0.name == "Deal Chief" })
        #expect(deal.detail == "Next run at 09:00", "the row keeps its own line")
        #expect(deal.mark == AgentsPanelModel.Mark(glyph: .failed, said: "Its owner needs to sign in to Claude Code") && deal.offer == nil)
        #expect(deal.said.contains("Its owner needs to sign in to Claude Code"))
        facts.names = [ada: "Ada"]
        let named = try #require(AgentsPanelModel(facts).sections.first { $0.group == .scheduled }?.rows.first { $0.name == "Deal Chief" })
        #expect(named.mark?.said == "Ada needs to sign in to Claude Code")
        let working = try #require(AgentsPanelModel(try self.facts(me: sam) { agent in
            if agent["name"] as? String == "Deal Chief" { agent["status"] = "working" }
        }).sections.first { $0.group == .working }?.rows.first)
        #expect(working.detail == "Working")
        #expect(working.mark?.glyph == .failed, "a working row keeps its line and shows the need at its end")
        #expect(AgentsPanelModel(facts).sections.first { $0.group == .needsYou } == nil, "only one who can fix it is needed")
    }

    @Test func runNowIsNotOfferedWhereTheServerWouldCancelOrRefuseIt() throws {
        var facts = try facts(me: sam, admin: true)
        let open = AgentPageModel(chief, facts: facts, runs: nil)
        #expect(open.acts == [.runNow, .pause] && open.runNowBlocked == nil)
        let held = AgentPageModel(chief, facts: try self.facts(me: sam, admin: true, held: true), runs: nil)
        #expect(held.acts == [.pause] && held.runNowBlocked == "Company agents are paused")
        let working = AgentPageModel(chief, facts: try self.facts(me: sam, admin: true) { agent in
            if agent["name"] as? String == "Chief of Staff" { agent["status"] = "working" }
        }, runs: nil)
        #expect(working.acts == [.pause] && working.runNowBlocked == "Already running")
        facts.me = try Self.read(.me, "me") { body in
            body["channels"] = [["id": "00000000-0000-7000-8000-000000000129", "name": "ops", "agents_paused": true, "unread": false]]
        }
        let channel = AgentPageModel(chief, facts: facts, runs: nil)
        #expect(channel.runNowBlocked == "Agents in # ops are paused" && channel.acts == [.pause])
    }

    @Test func aPauseAllThatDidNotTakeSaysSoWhereItsButtonIs() throws {
        var facts = try facts(me: sam, admin: true)
        facts.companyHold = CompanyHold(paused: true, failed: nil)
        #expect(AgentsPanelModel(facts).pauseAll == AgentsPanelModel.PauseAll(busy: true, refusal: nil))
        #expect(AgentsPanelModel(facts).banner == nil, "the banner shows only what the server confirmed")
        facts.companyHold = CompanyHold(paused: true, failed: .unreachable("The server is out of reach."))
        #expect(AgentsPanelModel(facts).pauseAll?.refusal != nil && AgentsPanelModel(facts).pauseAll?.busy == false)
    }

    @Test func aFailedRoutinesReadIsSaidAndActsFallBackToAnAdminsOwn() throws {
        var facts = try facts(me: sam)
        facts.routinesFailed = .unreachable("lost")
        let page = AgentPageModel(chief, facts: facts, runs: nil)
        #expect(page.routinesUnread == "Sail can’t read its owner, schedule or spend." && page.acts.isEmpty)
        #expect(AgentsPanelModel(facts).routinesUnread == SailError.unreachable("lost").description)
        facts.standingUnread = "Sail can’t check what you may change."
        facts.admin = true
        #expect(AgentPageModel(chief, facts: facts, runs: nil).acts.isEmpty, "what the person may do unread, nothing is offered")
    }

    @Test func moneyIsSaidInTheLocalesWay() {
        #expect(AgentWords.money(342, locale: Locale(identifier: "en_US")) == "$3.42")
        #expect(AgentWords.money(123_456, locale: Locale(identifier: "de_DE")).contains("1.234,56"))
    }

    /// The one reading both apps draw from: a page's desks are of the agents that keep one and work, or of the agent whose page shows,
    /// from their own channel's threads; the people waited on are named from that channel's members, never the person themself.
    @Test func theFactsBothAppsReadLookUpOnlyTheDesksAndNamesAPageDraws() throws {
        let company = try #require(try facts(me: sam).agents?.companyAgents)
        let deal = "00000000-0000-7000-8000-000000000130", desk = "00000000-0000-7000-8000-000000000131", channel = "00000000-0000-7000-8000-000000000126"
        let at = Date(timeIntervalSince1970: 0)
        let thread = ChannelThread(
            id: desk, channelID: channel, title: "Deal desk", visibility: .known(.channel), owner: sam, participants: [sam],
            last: .init(seq: 1, author: sam, text: "Hi", at: at), lastReadSeq: 1, computer: ChannelThread.Computer(kind: .known(.none), state: .known(.none)), createdAt: at
        )
        let threads = [channel: [thread]]
        #expect(AgentsFacts.desks(of: company, in: threads, page: nil).isEmpty, "an idle agent's desk is not looked up for the list")
        #expect(AgentsFacts.desks(of: company, in: threads, page: deal) == [desk: thread], "its own page looks it up")
        #expect(AgentsFacts.desks(of: company, in: [:], page: deal).isEmpty, "a desk not held is not guessed")
        let tom = Member(channelID: channel, kind: .known(.person), id: ada, name: "Tom", left: false)
        #expect(AgentsFacts.waitedOn(company, me: sam, members: [channel: [tom]]) == [ada: "Tom"])
        #expect(AgentsFacts.waitedOn(company, me: ada, members: [channel: [tom]]).isEmpty, "the person's own wait is theirs to answer")
        #expect(AgentsFacts.waitedOn(company, me: sam, members: [:]).isEmpty)
    }

    /// The person's standing as their sign-in says it, and why it could not be read in the page's words.
    @Test func standingIsTheSignInsCapabilitiesAndItsUnreadWords() {
        let admin = Whoami(role: .known(.admin), capabilities: [.known(.read), .known(.write), .known(.admin)])
        #expect(AgentsStanding(admin) == AgentsStanding(admin: true, writes: true) && AgentsStanding(admin).unreadSaid == nil)
        #expect(AgentsStanding(Whoami(role: .known(.viewer), capabilities: [.known(.read)])) == AgentsStanding(admin: false, writes: false))
        #expect(AgentsStanding.unread("Not reachable.").unreadSaid == "Sail can’t check what you may change. Not reachable.")
    }
}
