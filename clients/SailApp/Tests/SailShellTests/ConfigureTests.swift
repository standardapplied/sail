import Foundation
import SailAPI
import SailControls
import SailKitTestSupport
@testable import SailShell
import Testing

/// Configure as a destination, with no window: its pages and the one chosen kept on this Mac, its lists read as their pages show,
/// the rows each says, and the window's place, Back, the jump field and the keys as it is entered. The lists' bodies are typed by
/// hand from the server's views (no recorded example exists, BACKEND-GAPS.md I12).
@MainActor
@Suite(.timeLimit(.minutes(1))) struct ConfigureTests {
    static func body(_ json: String) -> HTTPResponse {
        HTTPResponse(status: 200, body: Data(json.utf8))
    }

    static let runners = body(#"{"schema_version":1,"runners":[{"id":"n1","name":"cloud-1","kind":"cloud_incus","status":"online","capabilities":[],"active_computers":3,"max_computers":8,"created_at":"2026-12-01T00:00:00.000Z"}]}"#)

    /// Company at first; a page chosen is told and kept, and a model made again opens on it; a page no longer listed is Company.
    @Test func thePageChosenIsKept() {
        let defaults = Support.defaults()
        let model = ConfigureModel(defaults: defaults)
        var told: [ConfigurePage] = []
        model.onChoose = { told.append($0) }
        #expect(model.chosen == .company && model.pages == [.company, .routines, .skills, .integrations, .environments, .computers])
        model.choose(.skills)
        model.show(.computers)
        #expect(model.chosen == .computers && told == [.skills] && ConfigureModel(defaults: defaults).chosen == .computers)
        defaults.set("agents", forKey: ConfigureModel.pageKey)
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
        asked.answer(Self.runners)
        await read.reading?.value
        guard case let .read(body, failed: nil) = read.shows else { Issue.record("not read: \(read.shows)"); return }
        #expect(body.runners.map(\.id) == ["n1"] && desk.requests.withLock { $0 } == ["GET /v1/runners"])
        read.read()
        asked = try #require(await desk.asked.next())
        asked.answer(CompanyTests.refused(500, "internal", "The control plane failed."))
        await read.reading?.value
        #expect(read.shows == .read(body, failed: .refused(Refusal(code: .known(.internal), message: "The control plane failed."))))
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

    /// Configure, entered on the rail, shows the page chosen last and gives its list the keys; a page chosen reads its list and is a
    /// place of the window, which Back returns from; each page is a place the jump field offers; an Environment chosen opens in its
    /// channel; signed out, no page of it can be gone back to.
    @Test func configureIsAPlaceOfTheWindow() async throws {
        let (shell, _) = try await CompanyTests.reading(as: AccountPaneTests.someone, server: "Harbor Works")
        let reads = StreamDesk(), pages = shell.channels.configurePages
        pages.reach = { SailClient(transport: reads, token: "test") }
        shell.showWork()
        shell.settle()
        shell.choose(destination: .configure)
        #expect(shell.model.chosen == .configure && shell.model.showsSidePanel && shell.currentPlace == .configure(.company))
        #expect(shell.words(of: .configure(.company)) == ["Configure", "Company"] && shell.channels.configure.keysAsked == 1)
        shell.settle()
        shell.channels.configure.choose(.computers)
        let reading = try #require(pages.computers.reading)
        let asked = try #require(await reads.asked.next())
        #expect(asked.line == "GET /v1/runners")
        asked.answer(Self.runners)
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
        let shell = try await CompanyTests.read(as: AccountPaneTests.someone, server: nil)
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
