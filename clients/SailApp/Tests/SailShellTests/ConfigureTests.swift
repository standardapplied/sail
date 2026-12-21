import Foundation
import SailAPI
import SailControls
import SailKitTestSupport
import SailPanels
import SailSession
@testable import SailShell
import Testing

/// Configure as a destination, with no window: its pages and the one chosen kept on this Mac, its lists read as their pages show
/// and again as the stream tells them changed, the rows each says, and the window's place, Back, the jump field and the keys as it is
/// entered. The lists' answers are the server's recorded ones.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct ConfigureTests {
    static var runners: HTTPResponse {
        get throws { try Wire.answer("runners", seq: 9) }
    }

    static let cloud = "run_00000000000070008000000000000001"

    /// Company at first; a page chosen is told and kept, and a model made again opens on it; a page no longer listed is Company.
    @Test func thePageChosenIsKept() {
        let defaults = Support.defaults()
        let model = ConfigureModel(defaults: defaults)
        var told: [ConfigurePage] = []
        model.onChoose = { told.append($0) }
        #expect(model.chosen == .company && model.pages == [.company, .agents, .routines, .skills, .integrations, .environments, .computers])
        model.choose(.skills)
        model.show(.computers)
        #expect(model.chosen == .computers && told == [.skills] && ConfigureModel(defaults: defaults).chosen == .computers)
        defaults.set("portals", forKey: ConfigureModel.pageKey)
        #expect(ConfigureModel(defaults: defaults).chosen == .company)
        model.takeKeys()
        model.takeKeys()
        #expect(model.keysAsked == 2)
    }

    /// A list is read once at a time; what it held stays while it is read again, a later failure said over it; a first read that
    /// fails says so; no one signed in is a failure at once; another person's read forgets it, and its late answer is let go.
    @Test func aListIsReadAsItsPageShows() async throws {
        let desk = StreamDesk()
        let read = ConfigureRead(Endpoint.runners)
        read.read()
        #expect(read.shows == .failed(.signIn(.signedOut)) && read.reading == nil)
        read.reach = { SailClient(transport: desk, token: "test") }
        read.read()
        read.read()
        var asked = try #require(await desk.asked.next())
        #expect(asked.line == "GET /v1/runners")
        asked.answer(try Self.runners)
        await read.reading?.value
        guard case let .read(body, failed: nil) = read.shows else { Issue.record("not read: \(read.shows)"); return }
        #expect(body.runners.first?.id == Self.cloud && desk.requests.withLock { $0 } == ["GET /v1/runners"])
        read.read()
        asked = try #require(await desk.asked.next())
        asked.answer(CompanyTests.refused(500, "internal", "The server failed."))
        await read.reading?.value
        #expect(read.shows == .read(body, failed: .refused(Refusal(code: .known(.internal), message: "The server failed."))))
        read.forget()
        #expect(read.shows == .reading)
        read.read()
        let late = try #require(read.reading)
        _ = try #require(await desk.asked.next())
        read.forget()
        await late.value
        #expect(read.shows == .reading && read.reading == nil)
        read.read()
        asked = try #require(await desk.asked.next())
        asked.answer(CompanyTests.refused(403, "forbidden", "Not yours."))
        await read.reading?.value
        #expect(read.shows == .failed(.refused(Refusal(code: .known(.forbidden), message: "Not yours."))))
    }

    /// While its page shows, a list is read again when the stream tells it changed, or the connection (a break may have missed a
    /// change): a change told while a read is under way, which the server may have answered before it, reads it once more after
    /// that read answers; a change of another list, or of a list whose page does not show, reads nothing.
    @Test func aListShownIsReadAgainWhenTheStreamTellsItChanged() async throws {
        let desk = StreamDesk()
        let pages = ConfigurePages(company: CompanyPageModel(server: CompanyServer()))
        pages.reach = { SailClient(transport: desk, token: "test") }
        let asked = { desk.requests.withLock { $0 } }
        pages.told([.skills, .integrations, .runners, .people], shown: .routines)
        pages.told([.routines, .runners], shown: .company)
        pages.told([.routines, .connection], shown: .environments)
        #expect(asked().isEmpty && pages.routines.reading == nil)
        pages.told(.routines, shown: .routines)
        let first = try #require(await desk.asked.next())
        pages.told(.routines, shown: .routines)
        pages.told(.routines, shown: .routines)
        #expect(asked() == ["GET /v1/routines"], "one read at a time")
        first.answer(try Wire.answer("routines-empty", seq: 9))
        let again = try #require(await desk.asked.next())
        #expect(again.line == "GET /v1/routines" && asked().count == 2, "read once more, for the change told while the first was on its way")
        again.answer(try Wire.answer("routines", seq: 10))
        await pages.routines.reading?.value
        guard case let .read(body, failed: nil) = pages.routines.shows else { Issue.record("not read: \(pages.routines.shows)"); return }
        #expect(body.routines.count == 2 && asked().count == 2 && pages.routines.reading == nil)
        for (change, page, line) in [
            (SessionStore.Changed.skills, ConfigurePage.skills, "GET /v1/skills"), (.integrations, .integrations, "GET /v1/integrations"), (.connection, .computers, "GET /v1/runners"),
            (.people, .company, "GET /v1/people"),
        ] {
            pages.told(change, shown: page)
            let read = try #require(await desk.asked.next())
            #expect(read.line == line)
            read.answer(try Wire.answer(String(line.dropFirst("GET /v1/".count)), seq: 11))
        }
    }

    /// A change told while a read is under way that another person's sign-in then lets go reads nothing more.
    @Test func aChangeToldBeforeAnotherSignInReadsNothingMore() async throws {
        let desk = StreamDesk()
        let read = ConfigureRead(Endpoint.skills)
        read.reach = { SailClient(transport: desk, token: "test") }
        read.changed()
        let late = try #require(read.reading)
        _ = try #require(await desk.asked.next())
        read.changed()
        read.forget()
        await late.value
        #expect(read.reading == nil && desk.requests.withLock { $0 } == ["GET /v1/skills"])
        read.read()
        let next = try #require(await desk.asked.next())
        next.answer(try Wire.answer("skills", seq: 9))
        await read.reading?.value
        #expect(read.reading == nil && desk.requests.withLock { $0 }.count == 2, "the change before the sign-in is not read again")
    }

    /// Company lists the company's people as the server reads them, each by name with their handle and role, a role a newer server
    /// sends in its own word; read as the page shows, and again when one joins, leaves or changes role (`person.changed`), one who
    /// left gone with that read.
    @Test func companyListsThePeopleAndFollowsTheirChanges() async throws {
        let desk = StreamDesk()
        let pages = ConfigurePages(company: CompanyPageModel(server: CompanyServer()))
        pages.reach = { SailClient(transport: desk, token: "test") }
        pages.shown(.company)
        var asked = try #require(await desk.asked.next())
        #expect(asked.line == "GET /v1/people")
        asked.answer(try Wire.answer("people", seq: 0))
        await pages.people.reading?.value
        guard case let .read(body, failed: nil) = pages.people.shows else { Issue.record("not read: \(pages.people.shows)"); return }
        #expect(ConfigureRows.people(body) == [
            PageRowFacts(id: "fde_00000000000000000000000000000001", title: "Ada Lovelace", detail: "ada", note: "Admin"),
            PageRowFacts(id: "fde_00000000000000000000000000000002", title: "Bob", detail: "bob", note: "Member"),
            PageRowFacts(id: "fde_00000000000000000000000000000003", title: "Carol", detail: "carol", note: "Viewer"),
        ])
        pages.told(.people, shown: .company)
        asked = try #require(await desk.asked.next())
        asked.answer(try Wire.answer("people", seq: 1) { body in
            body["people"] = (body["people"] as? [[String: Any]])?.filter { $0["handle"] as? String != "carol" }
        })
        await pages.people.reading?.value
        guard case let .read(left, failed: nil) = pages.people.shows else { Issue.record("not read: \(pages.people.shows)"); return }
        #expect(left.people.map(\.handle) == ["ada", "bob"])
        pages.forget()
        #expect(pages.people.shows == .reading)
    }

    /// Agents lists the agents the company offers, each by name with its harness and the channels that offer it by the person's
    /// names for them (one not theirs left out), Asks first where it asks before it acts; read as the page shows, again when an
    /// agent's offer changes (`foundations.changed` of kind `agent`) and again after a break.
    @Test func agentsListsWhatTheCompanyOffersAndWhere() async throws {
        let desk = StreamDesk()
        let pages = ConfigurePages(company: CompanyPageModel(server: CompanyServer()))
        pages.reach = { SailClient(transport: desk, token: "test") }
        pages.told(Me(person: .init(id: "p", name: "P"), server: .init(id: "s"), channels: [Channel(id: "00000000-0000-7000-8000-000000000053", name: "ops", agentsPaused: false, unread: nil)], inboxOpen: 0))
        pages.shown(.agents)
        var asked = try #require(await desk.asked.next())
        #expect(asked.line == "GET /v1/company/agents")
        asked.answer(try Wire.answer("company-agents", seq: 4))
        await pages.agents.reading?.value
        guard case let .read(body, failed: nil) = pages.agents.shows else { Issue.record("not read: \(pages.agents.shows)"); return }
        #expect(ConfigureRows.agents(body, channel: pages.channelName) == [
            PageRowFacts(id: "claude-code", title: "Claude Code", detail: "claude-code · # ops", note: "Asks first"),
            PageRowFacts(id: "codex", title: "Codex CLI", detail: "codex · # ops"),
        ])
        pages.told([.routines, .skills, .integrations, .runners, .people, .me], shown: .agents)
        #expect(pages.agents.reading == nil && desk.requests.withLock { $0 }.count == 1)
        pages.told(.agents, shown: .routines)
        #expect(pages.agents.reading == nil && desk.requests.withLock { $0 }.count == 1, "a page not shown reads nothing")
        pages.told(.agents, shown: .agents)
        asked = try #require(await desk.asked.next())
        #expect(asked.line == "GET /v1/company/agents")
        asked.answer(try Wire.answer("company-agents", seq: 5))
        await pages.agents.reading?.value
        pages.told(.connection, shown: .agents)
        asked = try #require(await desk.asked.next())
        #expect(asked.line == "GET /v1/company/agents")
        asked.answer(try Wire.answer("company-agents", seq: 6))
        await pages.agents.reading?.value
    }

    @Test func eachListSaysWhatItsRowsAre() {
        let routines = Routines(routines: [
            Routine(id: "r1", name: "Chief of Staff", channelID: "c1", trigger: .known(.schedule), schedule: "30 8 * * 1-5", timezone: "Europe/London", enabled: true),
            Routine(id: "r2", name: "Deploy hook", channelID: "gone", trigger: .known(.webhook), enabled: false),
            Routine(id: "r3", name: "Sweep", channelID: "c1", trigger: .known(.manual), enabled: true),
            Routine(id: "r4", name: "Later", channelID: "c1", trigger: .unknown("on_merge"), enabled: true),
        ])
        #expect(ConfigureRows.routines(routines) { $0 == "c1" ? "ops" : nil } == [
            PageRowFacts(id: "r1", title: "Chief of Staff", detail: "# ops · On a schedule, 30 8 * * 1-5, Europe/London"),
            PageRowFacts(id: "r2", title: "Deploy hook", detail: "When its webhook is called", note: "Off"),
            PageRowFacts(id: "r3", title: "Sweep", detail: "# ops · When run by hand"),
            PageRowFacts(id: "r4", title: "Later", detail: "# ops · on_merge"),
        ])
        #expect(ConfigureRows.skills(Skills(skills: [
            Skill(id: "s1", slug: "style", name: "House style", description: "How we write.", autoAttach: true), Skill(id: "s2", slug: "r", name: "Release", autoAttach: false),
        ])) == [PageRowFacts(id: "s1", title: "House style", detail: "How we write.", note: "Every channel"), PageRowFacts(id: "s2", title: "Release")])
        #expect(ConfigureRows.integrations(Integrations(integrations: [
            Integration(id: "i1", slug: "l", name: "Linear", kind: .known(.mcpHTTP), enabled: true), Integration(id: "i2", slug: "f", name: "Files", kind: .known(.mcpStdio), enabled: false),
        ])) == [
            PageRowFacts(id: "i1", title: "Linear", detail: "MCP, over HTTP"), PageRowFacts(id: "i2", title: "Files", detail: "MCP, a command its computer runs", note: "Off"),
        ])
        #expect(ConfigureRows.computers(Runners(runners: [
            CompanyRunner(id: "n1", name: "cloud-1", kind: .known(.cloud), status: .known(.online), activeComputers: 3, maxComputers: 8),
            CompanyRunner(id: "n2", name: "Uday's Mac", kind: .known(.mac), status: .known(.offline), activeComputers: 0, maxComputers: 2),
        ])) == [
            PageRowFacts(id: "n1", title: "cloud-1", detail: "Cloud · 3 of 8 computers running", note: "Online"),
            PageRowFacts(id: "n2", title: "Uday's Mac", detail: "Your Mac · 0 of 2 computers running", note: "Offline"),
        ])
        #expect(ConfigureRows.environments([Channel(id: "c1", name: "ops", agentsPaused: false, unread: nil)]) == [PageRowFacts(id: "c1", title: "# ops", detail: "Environment")])
    }

    /// Configure, entered on the rail, shows the page chosen last (Company, which reads the people) and gives its list the keys; a
    /// page chosen reads its list and is a
    /// place of the window, which Back returns from; each page is a place the jump field offers; an Environment chosen opens in its
    /// channel; signed out, no page of it can be gone back to.
    @Test func configureIsAPlaceOfTheWindow() async throws {
        let (shell, _) = try await CompanyTests.reading(as: AccountModelTests.someone, server: "Harbor Works")
        let reads = StreamDesk(), pages = shell.channels.configurePages
        pages.reach = { SailClient(transport: reads, token: "test") }
        shell.showWork()
        shell.settle()
        shell.choose(destination: .configure)
        #expect(shell.model.chosen == .configure && shell.model.showsSidePanel && shell.currentPlace == .configure(.company))
        #expect(shell.words(of: .configure(.company)) == ["Configure", "Company"] && shell.channels.configure.keysAsked == 1)
        let people = try #require(await reads.asked.next())
        #expect(people.line == "GET /v1/people", "Company reads the company's people")
        people.answer(try Wire.answer("people", seq: 0))
        shell.settle()
        shell.channels.configure.choose(.computers)
        let reading = try #require(pages.computers.reading)
        let asked = try #require(await reads.asked.next())
        #expect(asked.line == "GET /v1/runners")
        asked.answer(try Self.runners)
        await reading.value
        #expect(shell.currentPlace == .configure(.computers))
        if case .read = pages.computers.shows {} else { Issue.record("the computers were not read: \(pages.computers.shows)") }
        shell.settle()
        shell.goBack(nil)
        #expect(shell.currentPlace == .configure(.company) && shell.channels.configure.chosen == .company)
        #expect(shell.jumpTargets().contains(JumpTarget(.channel, "Skills", context: "Configure", place: .configure(.skills))))
        let channel = try #require(pages.channels.first?.id)
        pages.onEnvironment(channel)
        #expect(shell.currentPlace == .channel(channel, part: .environment, thread: nil) && shell.model.chosen == .home)
        shell.flow.show(nil)
        #expect(shell.restorable(.configure(.company)) == nil && pages.channels.isEmpty)
    }

    /// Entering any destination gives what it shows the keys, by the one mechanism: Home's, Terminals' with no terminal, and
    /// Configure's lists theirs, again each time; the Inbox's and Tasks' as before.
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
        shell.choose(destination: .configure)
        #expect(channels.inboxPanel.keysAsked == 1 && channels.tasks.keysAsked == 1 && channels.configure.keysAsked == 1)
    }
}
