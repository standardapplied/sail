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
    private func facts(me person: String? = nil, admin: Bool = false, _ change: @escaping (inout [String: Any]) -> Void = { _ in }) throws -> AgentsFacts {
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

    @Test func aHeldCompanySaysSoOnceWithResumeAllForAnAdminAlone() throws {
        #expect(AgentsPanelModel(try facts(me: ada)).banner == AgentsPanelModel.Banner(resumes: false, busy: false, refusal: nil))
        #expect(AgentsPanelModel(try facts(me: ada, admin: true)).banner?.resumes == true)
        var viewer = try facts(me: ada, admin: true)
        viewer.writes = false
        #expect(AgentsPanelModel(viewer).banner?.resumes == false)
        #expect(!AgentsPanelModel(try facts(me: ada, admin: true)).pausesAll, "held already, nothing to hold")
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
        guard case let .listed(rows, more) = page.runs else { Issue.record("no runs"); return }
        #expect(rows.map(\.title) == ["Skipped", "Nothing to report"] && more)
        #expect(rows.first?.detail == "Skipped precheck: no new tickets")
        #expect(rows.first?.facts == "On Friday at 09:00 · 1 s", "no cost where no API key paid")
        #expect(page.runNowSaid == "It runs on your Claude Code API key, $3.42 spent today. It starts a new thread.")

        var member = facts
        member.me = try Self.read(.me, "me-server-paused-and-spend") { $0["person"] = ["id": "fde_someone_else", "name": "Bo"] }
        #expect(AgentPageModel(chief, facts: member, runs: nil).acts.isEmpty, "a member who is not its owner takes no act")
        #expect(AgentPageModel("gone", facts: facts, runs: nil).state == .gone)
    }

    @Test func aCronIsSaidPlainlyOrShownAsItIs() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/London") ?? .current
        calendar.locale = Locale(identifier: "en_GB")
        #expect(ScheduleWords.schedule("30 8 * * 1-5", zone: "Europe/London", calendar: calendar) == .words("Weekdays at 08:30"))
        #expect(ScheduleWords.schedule("0 9 * * *", zone: "Europe/London", calendar: calendar) == .words("Every day at 09:00"))
        #expect(ScheduleWords.schedule("0 9 * * 1,4", zone: "Europe/London", calendar: calendar) == .words("Mondays and Thursdays at 09:00"))
        #expect(ScheduleWords.schedule("0 10 * * 0,6", zone: "Europe/London", calendar: calendar) == .words("Weekends at 10:00"))
        #expect(ScheduleWords.schedule("*/15 * * * *", zone: "UTC", calendar: calendar) == .words("Every 15 minutes"))
        #expect(ScheduleWords.schedule("0 */2 * * *", zone: "UTC", calendar: calendar) == .words("Every 2 hours"))
        #expect(ScheduleWords.schedule("0 8 * * 1-5", zone: "UTC", calendar: calendar) == .words("Weekdays at 08:00 UTC"))
        #expect(ScheduleWords.schedule("0 8 1 * *", zone: "UTC", calendar: calendar) == .cron("0 8 1 * *", zone: "UTC"))
    }

    @Test func moneyIsSaidInTheLocalesWay() {
        #expect(AgentWords.money(342, locale: Locale(identifier: "en_US")) == "$3.42")
        #expect(AgentWords.money(123_456, locale: Locale(identifier: "de_DE")).contains("1.234,56"))
    }
}
