import Foundation
import SailAPI
import SailControls
import SailDesign
import SailKitTestSupport
import SailPanels
import SailSession
@testable import SailShell
import Testing

/// Configure, with no window: its pages in the phone's order and the one chosen kept on this Mac, a row of Agents
/// or Skills opened over its list and gone back from; each page drawn from the store and the kit's shared models (the foundations held
/// while their page shows and let go as it goes, the agents and their runs, a skill), the company's people read apart; the writes of
/// the agents' pages, Run now and Pause all agents asked first. The window it stands in is ``SettingsTests``'. The answers are the server's recorded ones.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct ConfigureTests {
    static let cloud = "run_00000000000070008000000000000001"
    static let chief = "00000000-0000-7000-8000-000000000128"

    /// A store over a desk, started and the person read, and Configure's pages over it, told of every change, the person an admin.
    @MainActor
    final class Bench {
        let desk = StreamDesk()
        let clock = HeldClock()
        let store: SessionStore
        let pages = ConfigurePages(company: CompanyPageModel(server: CompanyServer()))
        private let changes = WaitQueue<Int>()
        /// What the pages asked first, and the answer they are given.
        var asked: [ConfigureAsk] = []
        var confirms = true
        /// Answers held, not given, while the test answers them itself.
        var holdsAnswers = false
        var held: [@MainActor (Bool) -> Void] = []

        init(admin: Bool = true) async throws {
            let clock = clock
            store = SessionStore(client: SailClient(transport: desk, token: "tok"), sleep: { try await clock.sleep($0) }, uptime: { clock.now })
            store.onChange = { [weak self] changed in
                self?.pages.told(changed)
                self?.changes.put(0)
            }
            let capabilities: [Open<Capability>] = admin ? [.known(.read), .known(.write), .known(.admin)] : [.known(.read)]
            pages.standing = { AgentsStanding(Whoami(role: .known(admin ? .admin : .viewer), capabilities: capabilities)) }
            pages.asks.shows = { [weak self] ask, answer in
                guard let self else { return false }
                asked.append(ask)
                if holdsAnswers { held.append(answer) } else { answer(confirms) }
                return true
            }
            store.start()
            try await answer("GET /v1/me", "me-server-paused-and-spend") { $0["server"] = ["id": "s1", "daily_budget_cents": 10000, "daily_spent_cents": 342] }
            await until { self.store.me != nil }
            pages.use(store)
        }

        /// The next request that is not the stream's, answered with the golden `name` as `change` leaves it.
        func answer(_ line: String, _ name: String, seq: Int = 1, sourceLocation: SourceLocation = #_sourceLocation, _ change: (inout [String: Any]) -> Void = { _ in }) async throws {
            let asked = try await self.asked(line, sourceLocation: sourceLocation)
            asked.answer(try Wire.answer(name, seq: seq, change))
        }

        /// The requests asked that no test took yet, in the order they came.
        private var waiting: [StreamDesk.Asked] = []

        /// The request the desk is asked that is `line`, whenever it came: the store asks what a page shows in no set order.
        func asked(_ line: String, sourceLocation: SourceLocation = #_sourceLocation) async throws -> StreamDesk.Asked {
            if let at = waiting.firstIndex(where: { $0.line == line }) { return waiting.remove(at: at) }
            while true {
                let next = try #require(await desk.asked.next(), sourceLocation: sourceLocation)
                if next.line == line { return next }
                waiting.append(next)
            }
        }

        func until(_ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async {
            while !condition() {
                guard await changes.next() != nil else {
                    Issue.record("what the test waited for never happened", sourceLocation: sourceLocation)
                    return
                }
            }
        }

        var lines: [String] {
            desk.requests.withLock { $0 }
        }
    }

    /// Environments, kept as the page shown last by a version that had it, is no page now: Settings opens on Company, lists no such
    /// page, and keeps the next page chosen over it.
    @Test func aKeptPageThatIsGoneOpensOnCompany() {
        let defaults = Support.defaults()
        defaults.set("environments", forKey: ConfigureModel.pageKey)
        let model = ConfigureModel(defaults: defaults)
        #expect(ConfigurePage(rawValue: "environments") == nil && model.chosen == .company && model.opened == nil)
        #expect(!model.pages.map(\.rawValue).contains("environments"))
        model.choose(.templates)
        #expect(defaults.string(forKey: ConfigureModel.pageKey) == "templates" && ConfigureModel(defaults: defaults).chosen == .templates)
    }

    /// Company at first, the pages in the phone's order; a page chosen is told and kept, a model made again opens on it, a page no
    /// longer listed is Company; a row of Agents, Skills or Compute opens over the list and goes back to it, as Compute's form for a
    /// new machine does; a page opens nothing it has no page for.
    @Test func thePageChosenIsKeptAndARowOpensOverItsList() {
        let defaults = Support.defaults()
        let model = ConfigureModel(defaults: defaults)
        var told: [ConfigurePage] = []
        model.onChoose = { told.append($0) }
        #expect(model.chosen == .company && model.pages == [.company, .agents, .skills, .connectors, .templates, .compute, .account])
        #expect(model.pages.map(\.title) == ["Company", "Agents", "Skills", "Connectors", "Templates", "Compute", "Account"])
        #expect(model.pages.map(\.icon) == [.symbol(.company), .symbol(.agent), .symbol(.skill), .symbol(.connector), .symbol(.slides), .symbol(.computer), .symbol(.person)])
        #expect(model.pages.map(\.foundation) == [nil, nil, .skills, .connectors, nil, .compute, nil])
        model.choose(.skills)
        model.show(.compute)
        #expect(model.chosen == .compute && told == [.skills] && ConfigureModel(defaults: defaults).chosen == .compute)
        model.open(.edit("n1"))
        #expect(model.opened == nil && told == [.skills], "a machine has no form that edits it")
        model.open(.new)
        #expect(model.opened == .new && told == [.skills, .compute], "Compute's form for a new machine opens over its list")
        model.open(.row("n1"))
        #expect(model.opened == .row("n1") && ConfigureOpened.row("n1").id == "n1" && ConfigureOpened.new.id == nil)
        model.show(.connectors, open: .new)
        #expect(model.chosen == .connectors && model.opened == .new, "Connectors' catalog opens over its list")
        model.show(.account, open: .new)
        #expect(model.chosen == .account && model.opened == nil, "Account opens nothing")
        model.show(.compute)
        defaults.set("routines", forKey: ConfigureModel.pageKey)
        #expect(ConfigureModel(defaults: defaults).chosen == .company, "a page no longer listed is Company")
        model.show(.agents, open: .row("a1"))
        #expect(model.chosen == .agents && model.opened == .row("a1"))
        model.show(.company, open: .row("a1"))
        #expect(model.opened == nil, "Company opens no row")
        model.choose(.agents)
        model.open(.row("a2"))
        #expect(model.opened == .row("a2") && told.last == .agents)
        let asked = model.pageKeysAsked
        #expect(model.backToList() && model.opened == nil && model.pageKeysAsked == asked + 1 && !model.backToList())
        model.choose(.agents)
        model.open(.row("a2"))
        model.choose(.agents)
        #expect(model.opened == nil, "choosing the page in the side panel shows its list")
        model.takeKeys()
        model.giveListKeys()
        model.givePageKeys()
        #expect(model.keysAsked == 2 && model.pageKeysAsked == asked + 2)
    }

    /// A list is read once at a time; what it held stays while it is read again, a later failure said over it; a first read that
    /// fails says so; no one signed in is a failure at once; another person's read forgets it, and its late answer is let go.
    @Test func thePeopleAreReadOnceAtATime() async throws {
        let desk = StreamDesk()
        let read = ConfigureRead(Endpoint.people)
        read.read()
        #expect(read.shows == .failed(.signIn(.signedOut)) && read.reading == nil)
        read.reach = { SailClient(transport: desk, token: "test") }
        read.read()
        read.read()
        var asked = try #require(await desk.asked.next())
        #expect(asked.line == "GET /v1/people")
        asked.answer(try Wire.answer("people", seq: 0))
        await read.reading?.value
        guard case let .read(body, failed: nil) = read.shows else { Issue.record("not read: \(read.shows)"); return }
        #expect(body.people.count == 3 && desk.requests.withLock { $0 } == ["GET /v1/people"])
        read.read()
        asked = try #require(await desk.asked.next())
        asked.answer(CompanyTests.refused(500, "internal", "The server failed."))
        await read.reading?.value
        #expect(read.shows == .read(body, failed: .refused(Refusal(code: .known(.internal), message: "The server failed."))))
        read.changed()
        let late = try #require(read.reading)
        _ = try #require(await desk.asked.next())
        read.changed()
        read.forget()
        await late.value
        #expect(read.shows == .reading && read.reading == nil, "the change told before another sign-in reads nothing more")
        read.read()
        asked = try #require(await desk.asked.next())
        asked.answer(CompanyTests.refused(403, "forbidden", "Not yours."))
        await read.reading?.value
        #expect(read.shows == .failed(.refused(Refusal(code: .known(.forbidden), message: "Not yours."))))
    }

    /// A change told while a read is under way, which the server may have answered before it, reads it once more after that read.
    @Test func aChangeToldDuringAReadReadsOnceMore() async throws {
        let desk = StreamDesk()
        let read = ConfigureRead(Endpoint.people)
        read.reach = { SailClient(transport: desk, token: "test") }
        read.changed()
        let first = try #require(await desk.asked.next())
        read.changed()
        read.changed()
        first.answer(try Wire.answer("people", seq: 0))
        let again = try #require(await desk.asked.next())
        again.answer(try Wire.answer("people", seq: 1))
        await read.reading?.value
        #expect(desk.requests.withLock { $0 }.count == 2 && read.reading == nil)
    }

    /// Company lists the company's people, each by name with their handle and role, a role a newer server sends in its own word; read
    /// as the page shows, and again when one joins, leaves or changes role (`person.changed`) or the stream comes back; another page
    /// shown reads none.
    @Test func companyListsThePeopleAndFollowsTheirChanges() async throws {
        let bench = try await Bench()
        let people = StreamDesk()
        bench.pages.reach = { SailClient(transport: people, token: "test") }
        bench.pages.show(.company)
        var asked = try #require(await people.asked.next())
        #expect(asked.line == "GET /v1/people")
        asked.answer(try Wire.answer("people", seq: 0))
        await bench.pages.people.reading?.value
        guard case let .read(body, failed: nil) = bench.pages.people.shows else { Issue.record("not read"); return }
        #expect(PeopleSection.rows(body) == [
            PageRowFacts(id: "fde_00000000000000000000000000000001", title: "Ada Lovelace", detail: "ada", note: "Admin"),
            PageRowFacts(id: "fde_00000000000000000000000000000002", title: "Bob", detail: "bob", note: "Member"),
            PageRowFacts(id: "fde_00000000000000000000000000000003", title: "Carol", detail: "carol", note: "Viewer"),
        ])
        bench.pages.told(.people)
        asked = try #require(await people.asked.next())
        asked.answer(try Wire.answer("people", seq: 1) { $0["people"] = ($0["people"] as? [[String: Any]])?.filter { $0["handle"] as? String != "carol" } })
        await bench.pages.people.reading?.value
        bench.pages.told(.connection)
        asked = try #require(await people.asked.next())
        asked.answer(try Wire.answer("people", seq: 2))
        await bench.pages.people.reading?.value
        bench.pages.show(.account)
        bench.pages.told(.people)
        #expect(bench.pages.people.reading == nil && people.requests.withLock { $0 }.count == 3, "a page that lists no people reads none")
        #expect(ConfigureWords.role("VIEWER") == "Viewer" && ConfigureWords.cannotRead("People") == "People could not be read")
    }

    /// Compute holds the store's runners while it shows, drawn by the kit's page: Cloud then Your Macs, each with how many of its
    /// sandboxes run and its status in words, each opening its page; another page shown lets them go; Configure left holds nothing and draws no page.
    @Test func computeIsTheKitsPageHeldWhileItShows() async throws {
        let bench = try await Bench()
        bench.pages.show(.compute)
        try await bench.answer("GET /v1/runners", "runners")
        await bench.until { bench.pages.foundation?.state == .listed }
        let page = try #require(bench.pages.foundation)
        #expect(page.sections.map(\.title) == ["Cloud", "Your Macs"])
        #expect(page.sections.first?.rows.first?.detail == "0 of 16 sandboxes running" && page.sections.first?.rows.first?.note == "Offline")
        #expect(page == FoundationPage.compute(bench.store.foundations.runners, opens: true), "the Mac draws what the phone draws")
        let opens = page.sections.flatMap(\.rows).map(\.opens)
        #expect(!opens.contains(false))
        bench.pages.show(nil)
        #expect(bench.pages.foundation == nil && bench.pages.shown == nil)
        bench.pages.told(.runners)
        #expect(bench.pages.foundation == nil, "Configure left draws nothing")
        bench.pages.show(.compute)
        #expect(bench.pages.foundation?.state == .listed, "shown again, what was read paints at once")
    }

    /// Skills: the person's own under Yours then the company's, each opening its page; a skill's page says what the kit says of it, its
    /// name the place's; one gone says so. Connectors: the person's own, the company's, then its channels', a lapsed one needing the
    /// person in words.
    @Test func skillsAndConnectorsAreTheKitsPages() async throws {
        let bench = try await Bench()
        bench.pages.show(.skills)
        try await bench.answer("GET /v1/skills", "skills")
        try await bench.answer("GET /v1/me/skills", "me-skills")
        await bench.until { bench.pages.foundation?.state == .listed }
        let skills = try #require(bench.pages.foundation)
        #expect(skills.sections.map(\.title) == ["Yours", "Company"] && skills.sections.flatMap(\.rows).allSatisfy(\.opens))
        let id = "00000000-0000-7000-8000-000000000057"
        bench.pages.show(.skills, open: .row(id))
        let page = try #require(bench.pages.skill)
        #expect(page.state == .shown && page.name == "Release Notes" && page.auto && page.content?.hasPrefix("# Release Notes") == true)
        #expect(bench.pages.title(of: .skills, open: .row(id)) == "Release Notes" && bench.pages.title(of: .skills, open: .row("gone")) == nil)
        bench.pages.show(.skills, open: .row("gone"))
        #expect(bench.pages.skill?.state == .gone)
        bench.pages.show(.connectors)
        #expect(bench.pages.skill == nil)
        try await bench.answer("GET /v1/connectors", "connectors-list") { body in
            var list = body["connectors"] as? [[String: Any]] ?? []
            list.append(["id": "k9", "slug": "mail", "name": "Mail", "provider": "google_workspace", "scope": "company", "status": "needs_reauth"])
            body["connectors"] = list
        }
        try await bench.answer("GET /v1/me/connectors", "me-connectors")
        await bench.until { bench.pages.foundation?.state == .listed }
        let connectors = try #require(bench.pages.foundation)
        #expect(connectors.sections.map(\.title) == ["Yours", "Company", "Channels"], "the person's own above the company's, as their skills")
        let company = try #require(connectors.sections.first { $0.title == "Company" })
        let lapsed = try #require(company.rows.first { $0.id == "k9" })
        #expect(FoundationRowView.accessory(lapsed) == .needsYou("Needs you") && lapsed.detail == "Google Workspace · Its sign-in ended")
        let stripe = try #require(company.rows.first { $0.id != "k9" })
        #expect(FoundationRowView.accessory(stripe) == .none)
        #expect(bench.pages.title(of: .connectors, open: .row("k9")) == "Mail" && bench.pages.title(of: .connectors, open: .row("gone")) == nil)
    }

    /// A page whose list could not be read says so in the server's words; Try again reads it again through the store.
    @Test func aPageThatCouldNotBeReadReadsAgain() async throws {
        let bench = try await Bench()
        bench.pages.show(.compute)
        let asked = try await bench.asked("GET /v1/runners")
        asked.answer(CompanyTests.refused(500, "internal", "The server failed."))
        await bench.until { if case .failed = bench.pages.foundation?.state { true } else { false } }
        #expect(bench.pages.foundation?.state == .failed("The server failed.", mayTryAgain: true))
        bench.pages.readAgain()
        bench.clock.advance(by: SessionStore.agentsFloor)
        try await bench.answer("GET /v1/runners", "runners-empty")
        await bench.until { bench.pages.foundation?.state == .empty(FoundationWords.noCompute) }
        #expect(ConfigurePanelModel.Page.compute.emptySaid == FoundationWords.noComputeSaid)
    }

    /// Agents holds the store's agents and routines while it shows and draws the phone's page from them; an agent's page holds its
    /// runs too, and going back to the list lets them go; Configure left lets everything go.
    @Test func agentsAreThePhonesPagesHeldWhileTheyShow() async throws {
        let bench = try await Bench()
        bench.pages.show(.agents)
        try await bench.answer("GET /v1/company/agents", "company-agents-harness-auth")
        try await bench.answer("GET /v1/routines", "routines-with-triggers-and-spend") { body in
            var routines = body["routines"] as? [[String: Any]] ?? []
            if !routines.isEmpty { routines[0]["id"] = Self.chief }
            body["routines"] = routines
        }
        await bench.until { bench.pages.agents.panel.state == .listed && bench.store.routines?.value != nil }
        let panel = bench.pages.agents.panel
        #expect(panel.sections.map(\.group) == [.scheduled, .idle, .coding])
        let standing = AgentsPageView.standing(panel)
        #expect(standing.map(\.first) == ["scheduled", "idle", "coding"] && standing.map { Array($0.dropFirst()) } == panel.sections.map { $0.rows.map(\.id) }, "the list fades for more than a row coming or going: \(standing)")
        #expect(panel.pausesAll && bench.pages.agents.company.running?.hold.act == .pauseAll)
        let spend = try #require(bench.pages.agents.company.spend)
        #expect(spend.said.contains("3.42") && spend.share != nil)
        #expect(bench.pages.title(of: .agents, open: .row(Self.chief)) == "Chief of Staff")
        bench.pages.show(.agents, open: .row(Self.chief))
        let runs = try await bench.asked("GET /v1/routines/\(Self.chief)/runs?limit=20")
        runs.answer(try Wire.answer("routine-runs-quiet", seq: 2))
        await bench.until { if case .listed? = bench.pages.agents.agent?.runs { true } else { false } }
        let page = try #require(bench.pages.agents.agent)
        #expect(page.state == .shown && page.name == "Chief of Staff" && page.acts == [.runNow, .pause])
        #expect(!page.schedule.isEmpty && page.spend != nil, "its routine is found by its id: what wakes it and what it spent are said")
        #expect(bench.pages.agents.page == Self.chief && bench.store.routineRuns[Self.chief] != nil)
        bench.pages.show(.agents)
        #expect(bench.pages.agents.agent == nil && bench.store.routineRuns[Self.chief] == nil, "back on the list, its runs are let go")
        bench.pages.show(.compute)
        #expect(!bench.pages.agents.shows && bench.store.companyAgents == nil && bench.store.routines == nil, "another page lets the agents go")
    }

    /// The writes of the agents' pages go through the store: Run now asked first with what it costs and where it writes, sent only
    /// when confirmed; Pause and Resume at once; Pause all agents asked first, Resume all at once; a refusal said in the server's words.
    @Test func theAgentsWritesAreAskedFirstWhereTheyCostOrHold() async throws {
        let bench = try await Bench()
        bench.pages.show(.agents, open: .row(Self.chief))
        try await bench.answer("GET /v1/company/agents", "company-agents-harness-auth")
        try await bench.answer("GET /v1/routines", "routines-with-triggers-and-spend")
        try await bench.answer("GET /v1/routines/\(Self.chief)/runs?limit=20", "routine-runs-quiet") { body in
            let one = (body["runs"] as? [[String: Any]])?.first ?? [:]
            body["runs"] = (0 ..< ConfigureAgents.firstRuns).map { index in one.merging(["id": "run-\(index)"]) { _, new in new } }
        }
        await bench.until { bench.pages.agents.agent?.acts == [.runNow, .pause] }
        let agents = bench.pages.agents
        bench.confirms = false
        agents.askRunNow()
        let said = try #require(agents.agent?.runNowSaid)
        let asked = ConfigureAsk(title: AgentWords.runNowAsk("Chief of Staff"), body: said, confirm: AgentWords.runNow)
        #expect(bench.asked == [asked] && !bench.lines.contains { $0.hasSuffix(":run") }, "not confirmed, nothing goes")
        bench.confirms = true
        agents.askRunNow()
        let run = try await bench.asked("POST /v1/routines/\(Self.chief):run")
        run.answer(CompanyTests.refused(409, "conflict", "A run of it is open."))
        await bench.until { agents.agent?.refusal != nil }
        #expect(agents.agent?.refusal == "A run of it is open.")
        agents.letGoRefusal(Self.chief)
        await bench.until { agents.agent?.refusal == nil }
        agents.pause(Self.chief)
        let pause = try await bench.asked("PUT /v1/routines/\(Self.chief)")
        await bench.until { agents.agent?.busy == .pause }
        pause.answer(HTTPResponse(status: 204, body: Data()))
        agents.holdAll(true)
        #expect(bench.asked.last == ConfigureAsk(title: AgentWords.pauseAll + "?", body: AgentWords.pauseAllSaid, confirm: AgentWords.pause))
        try await bench.answer("PATCH /v1/server", "server-paused-and-spend")
        await bench.until { bench.store.companyHold == nil }
        agents.holdAll(false)
        #expect(bench.asked.count == 3, "Resume all is not asked")
        let resume = try await bench.asked("PATCH /v1/server")
        let sent = try #require(try JSONSerialization.jsonObject(with: resume.request.body ?? Data()) as? [String: Any])
        #expect(sent["agents_paused"] as? Bool == false, "Resume all lets every agent go")
        agents.letGoHold()
        #expect(bench.store.companyHold?.failed == nil)
        var opened: [String] = []
        agents.onThread = { channel, thread in opened.append(channel + "/" + thread) }
        agents.open(thread: "t1")
        #expect(opened == ["00000000-0000-7000-8000-000000000129/t1"], "a thread opens in the agent's channel")
        agents.moreRuns()
        #expect(agents.runs == ConfigureAgents.firstRuns + ConfigureAgents.moreRuns)
        bench.clock.advance(by: SessionStore.agentsFloor)
        _ = try await bench.asked("GET /v1/routines/\(Self.chief)/runs?limit=50")
        agents.moreRuns()
        #expect(agents.runs == ConfigureAgents.firstRuns + ConfigureAgents.moreRuns, "while that read is out, a second press asks nothing more")
    }

    /// What is confirmed goes only to the store it was asked of: another person signed in before the answer sends nothing.
    @Test func aConfirmAfterAnotherSignInSendsNothing() async throws {
        let bench = try await Bench()
        bench.pages.show(.agents, open: .row(Self.chief))
        try await bench.answer("GET /v1/company/agents", "company-agents-harness-auth")
        try await bench.answer("GET /v1/routines", "routines-with-triggers-and-spend")
        await bench.until { bench.pages.agents.agent?.acts == [.runNow, .pause] }
        bench.holdsAnswers = true
        bench.pages.agents.askRunNow()
        bench.pages.agents.holdAll(true)
        try #require(bench.held.count == 2)
        bench.pages.use(nil)
        for answer in bench.held { answer(true) }
        #expect(!bench.lines.contains { $0.hasSuffix(":run") || $0 == "PATCH /v1/server" }, "neither went to a store no longer the person's")
    }

    /// Another store over Agents and an agent's page gives back every hold of the last one; a quick switch from one agent to another
    /// lets the first one's runs go, its late answer held nowhere.
    @Test func anotherStoreAndAnotherAgentGiveBackWhatTheLastHeld() async throws {
        let bench = try await Bench()
        let deal = "00000000-0000-7000-8000-000000000130"
        bench.pages.show(.agents, open: .row(Self.chief))
        try await bench.answer("GET /v1/company/agents", "company-agents-harness-auth")
        try await bench.answer("GET /v1/routines", "routines-with-triggers-and-spend")
        let first = try await bench.asked("GET /v1/routines/\(Self.chief)/runs?limit=20")
        bench.pages.show(.agents, open: .row(deal))
        #expect(bench.store.routineRuns[Self.chief] == nil && bench.store.routineRuns[deal] != nil)
        first.answer(try Wire.answer("routine-runs-quiet", seq: 2))
        try await bench.answer("GET /v1/routines/\(deal)/runs?limit=20", "routine-runs-quiet")
        await bench.until { if case .listed? = bench.pages.agents.agent?.runs { true } else { false } }
        #expect(bench.store.routineRuns[Self.chief] == nil && bench.pages.agents.agent?.id == deal, "the first agent's late runs are held nowhere")
        bench.pages.use(nil)
        #expect(bench.store.companyAgents == nil && bench.store.routines == nil && bench.store.routineRuns.isEmpty, "the old store holds nothing")
        #expect(bench.pages.shown == nil && !bench.pages.agents.shows)
    }

    /// The person's standing is read again when the company's people change, and when the stream comes back after a break, as the
    /// phone does; then the pages draw again.
    @Test func theStandingIsReadAgainWhenThePeopleChange() async throws {
        let bench = try await Bench()
        var refreshed = 0
        bench.pages.agents.refreshStanding = { refreshed += 1 }
        bench.pages.show(.agents)
        bench.pages.agents.told(.people)
        for _ in 0 ..< 1000 where refreshed == 0 { await Task.yield() }
        #expect(refreshed == 1)
    }

    /// A viewer is offered no write; a group of many shows its first rows and Show all; a change of threads alone draws nothing when
    /// no desk drawn changed; a change of the agents draws again.
    @Test func aViewerIsOfferedNothingAndOnlyWhatChangedDrawsAgain() async throws {
        let bench = try await Bench(admin: false)
        bench.pages.show(.agents, open: .row(Self.chief))
        try await bench.answer("GET /v1/company/agents", "company-agents-harness-auth")
        try await bench.answer("GET /v1/routines", "routines-with-triggers-and-spend")
        await bench.until { bench.pages.agents.agent?.state == .shown }
        let agents = bench.pages.agents
        #expect(agents.agent?.acts == [] && agents.agent?.primary == nil && agents.company.running?.hold.act == nil)
        let builds = agents.builds
        agents.told(.threads)
        #expect(agents.builds == builds, "no desk drawn changed")
        agents.told([.threads, .messages, .spoken])
        #expect(agents.builds == builds, "a message beside the threads draws nothing either: only the kinds the pages are drawn from count")
        agents.told(.terminals)
        #expect(agents.builds == builds, "a kind the pages are not drawn from draws nothing")
        agents.told(.agents)
        #expect(agents.builds == builds + 1)
        agents.showWhole(.coding)
        #expect(agents.whole == [.coding])
    }

    /// Entering any destination gives what it shows the keys, by the one mechanism: Home's and Terminals' with no terminal
    /// their lists, again each time; the Inbox's and Tasks' as before.
    @Test func enteringADestinationGivesItsListTheKeys() async throws {
        let shell = try await CompanyTests.read(as: AccountModelTests.someone, server: nil)
        let channels = shell.channels
        shell.showWork()
        shell.choose(destination: .home)
        shell.choose(destination: .home)
        #expect(channels.channelsPanel.keysAsked == 2)
        shell.choose(destination: .terminals)
        #expect(channels.terminalsPanel.keysAsked == 1)
        shell.choose(destination: .inbox)
        shell.choose(destination: .tasks)
        #expect(channels.inboxPanel.keysAsked == 1 && channels.tasks.keysAsked == 1)
    }
}
