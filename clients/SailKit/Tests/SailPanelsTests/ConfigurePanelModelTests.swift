import Foundation
import SailAPI
import SailKitTestSupport
import SailPanels
import SailSession
import Testing

/// Configure on the phone drawn from the recorded wire: how many each page of the company lists, once read; the day's spend against
/// its cap; whether the company's agents run, how many and how many work, and the hold an admin may ask, busy while it is on its way
/// and refused in the server's words.
@Suite struct ConfigurePanelModelTests {
    static func read<Value>(_ endpoint: Endpoint<Value>, _ name: String, in folder: String = "wire", _ change: (inout [String: Any]) -> Void = { _ in }) throws -> Value {
        let exchange = try Exchange(name, in: folder)
        var body = try JSONSerialization.jsonObject(with: exchange.body) as? [String: Any] ?? [:]
        change(&body)
        return try endpoint.decode(HTTPResponse(status: 200, body: try JSONSerialization.data(withJSONObject: body)))
    }

    /// The recorded person and server, every agent held where `held`, with the day's cap `budget` (none for nil).
    private func facts(held: Bool = false, budget: Int? = 10000, admin: Bool = true) throws -> ConfigureFacts {
        var facts = ConfigureFacts()
        facts.me = try Self.read(.me, "me-server-paused-and-spend") { body in
            var server = body["server"] as? [String: Any] ?? [:]
            server["agents_paused"] = held ? true : nil
            server["daily_budget_cents"] = budget
            body["server"] = server
        }
        facts.admin = admin
        facts.locale = Locale(identifier: "en_US")
        return facts
    }

    @Test func eachRowSaysHowManyOnceItsListIsRead() throws {
        var facts = try facts()
        #expect(ConfigurePanelModel(facts).rows.map(\.count) == [nil, nil, nil], "nothing is said until a list is read")
        facts.foundations = Foundations(runners: .read(try Self.read(.runners, "runners").runners), skills: .read(try Self.read(.skills, "skills").skills))
        #expect(ConfigurePanelModel(facts).rows.map(\.count) == ["Offline", nil, nil], "Skills counts two lists, once both are read")
        facts.foundations.personalSkills = .read(try Self.read(.personalSkills, "me-skills").skills)
        facts.foundations.connectors = .read(try Self.read(.connectors, "connectors-list").connectors)
        #expect(ConfigurePanelModel(facts).rows.last?.count == nil, "Connectors counts two lists, once both are read")
        facts.foundations.personalConnectors = .read(try Self.read(.personalConnectors, "me-connectors").connectors)
        let panel = ConfigurePanelModel(facts)
        #expect(panel.rows.map(\.page) == [.compute, .skills, .connectors])
        #expect(panel.rows.map(\.count) == ["Offline", "2", "3"], "both recorded machines are offline; a skill of each, three connectors")
        #expect(panel.rows.map(\.said) == ["Compute, Offline", "Skills, 2", "Connectors, 3"])
        facts.foundations.runners = .read(try Self.read(.runners, "runners") { body in
            body["runners"] = (body["runners"] as? [[String: Any]] ?? []).map { runner in
                var runner = runner
                runner["status"] = "online"
                return runner
            }
        }.runners)
        #expect(ConfigurePanelModel(facts).rows.first?.count == "2 online")
        facts.foundations.skills = .failed(.unreachable("down"))
        #expect(ConfigurePanelModel(facts).rows.map(\.count) == ["2 online", "1", "3"], "one of two lists unread, the other's count is said")
        facts.foundations.personalSkills = .failed(.unreachable("down"))
        facts.foundations.connectors = .reading
        #expect(ConfigurePanelModel(facts).rows.map(\.count) == ["2 online", nil, nil], "both unread, or the one list still read, no count")
        facts.foundations.connectors = .failed(.unreachable("down"))
        facts.foundations.personalConnectors = .failed(.unreachable("down"))
        #expect(ConfigurePanelModel(facts).rows.last?.count == nil, "connectors unread: no count")
        #expect(ConfigurePanelModel.Page.skills.foundations == [.skills, .personalSkills] && ConfigurePanelModel.Page.skills.changed == .skills)
        #expect(ConfigurePanelModel.Page.connectors.foundations == [.connectors, .personalConnectors] && ConfigurePanelModel.Page.connectors.changed == .connectors)
        #expect(ConfigurePanelModel.Page.compute.foundations == [.runners] && ConfigurePanelModel.Page.compute.changed == .runners)
        #expect(ConfigurePanelModel.Page.allCases.map(\.title) == ["Compute", "Skills", "Connectors"])
        #expect(ConfigurePanelModel.Page.allCases.map(\.listed) == ["machines", "skills", "connectors"], "what a page's loader and failure name")
        #expect(ConfigurePanelModel.Page.allCases.map(\.symbol) == [.computer, .skill, .connector])
        #expect(ConfigurePanelModel.Page.allCases.map(\.emptySaid) == [FoundationWords.noComputeSaid, FoundationWords.noSkillsSaid, FoundationWords.noConnectorsSaid])
    }

    @Test func theDaysSpendIsSaidAgainstItsCapWithTheShareSpent() throws {
        let capped = try #require(ConfigurePanelModel(try facts()).spend)
        #expect(capped.said == "$3.42 of $100.00")
        #expect(capped.share == 0.0342)
        let open = try #require(ConfigurePanelModel(try facts(budget: nil)).spend)
        #expect(open.said == "$3.42" && open.share == nil, "no cap set reads as the amount alone, and draws no line")
        #expect(ConfigurePanelModel(try facts(budget: 100)).spend?.share == 1, "a share past the cap is drawn full")
        var unsaid = try facts(budget: nil)
        unsaid.me = unsaid.me.map { Me(person: $0.person, server: Me.Server(id: $0.server.id), channels: $0.channels, inboxOpen: 0) }
        #expect(ConfigurePanelModel(unsaid).spend == nil, "neither a spend nor a budget: no row, never a default $0.00")
        unsaid.me = nil
        #expect(ConfigurePanelModel(unsaid).spend == nil && ConfigurePanelModel(unsaid).running == nil, "the person not read: nothing said")
    }

    @Test func whetherTheAgentsRunSaysHowManyWorkAndOffersAnAdminTheHold() throws {
        var facts = try facts()
        facts.agents = .read(try Self.read(.companyAgents, "company-agents-harness-auth") { body in
            var agents = body["company_agents"] as? [[String: Any]] ?? []
            if !agents.isEmpty { agents[0]["status"] = "working" }
            body["company_agents"] = agents
        })
        let running = try #require(ConfigurePanelModel(facts).running)
        #expect(running.title == "Agents are running" && running.detail == "3 agents · 1 working now" && running.glyph == .working)
        #expect(running.hold == CompanyHoldOffer(held: false, hold: nil, offers: true))
        #expect(running.hold.act == .pauseAll && !running.hold.busy && running.hold.refusal == nil)
        facts.admin = false
        #expect(ConfigurePanelModel(facts).running?.hold.act == nil, "one who is no admin is offered nothing")
        facts.admin = true
        facts.standingUnread = "Sail can’t check what you may change."
        #expect(ConfigurePanelModel(facts).running?.hold.act == nil && ConfigurePanelModel(facts).standingUnread != nil)
        facts.agents = nil
        facts.standingUnread = nil
        #expect(ConfigurePanelModel(facts).running == nil, "nothing is said of the agents until they are read")
    }

    @Test func everyAgentHeldSaysSoAndOffersResumeAllBusyAndRefused() throws {
        var facts = try facts(held: true)
        facts.agents = .read(try Self.read(.companyAgents, "company-agents-harness-auth"))
        var running = try #require(ConfigurePanelModel(facts).running)
        #expect(running.title == "All agents are paused" && running.glyph == .paused && running.detail == "3 agents")
        #expect(running.hold.act == .resumeAll && !running.hold.busy)
        facts.companyHold = CompanyHold(paused: false)
        running = try #require(ConfigurePanelModel(facts).running)
        #expect(running.hold.busy && running.hold.refusal == nil, "Resume all on its way")
        facts.companyHold = CompanyHold(paused: false, failed: .unreachable("down"))
        running = try #require(ConfigurePanelModel(facts).running)
        #expect(!running.hold.busy && running.hold.refusal == SailError.unreachable("down").description)
        facts.companyHold = CompanyHold(paused: true)
        #expect(ConfigurePanelModel(facts).running?.hold.busy == false, "a hold already made is not under way")
    }
}
