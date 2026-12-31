import AppKit
import Foundation
import SailAPI
import SailControls
import SailDesign
import SailKitTestSupport
import SailPanels
import SailSession
@testable import SailShell
import Testing

/// A channel's setup in the Channels section over the store, in a window never ordered in: the menu entry and the header's tab that
/// show it, the Environment it opens and which stands under its tab; what it holds, read as it shows and let go as it goes; one write
/// at a time, every other off meanwhile; and its rows and offers, which open Settings, a new agent and a new connector begun as the
/// channel's, never over something typed there. It sets the application's assistive flag, which it puts back, so it runs alone.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) struct ChannelSetupPlaceTests {
    typealias Bench = ChannelsViewTests.Bench
    static let setup = "GET /v1/channels/\(Wire.channel)/setup", templates = "GET /v1/templates", skills = "GET /v1/skills"
    static let runbook = "00000000-0000-7000-8000-000000000208", checklist = "00000000-0000-7000-8000-000000000212"

    /// The section launched as Bob, an admin, his channel's setup chosen from its row's menu.
    static func launched(_ bench: Bench) async throws {
        bench.view.setup.standing = { AgentsStanding(admin: true, writes: true) }
        try await ThreadPaneTests.launch(bench)
        #expect(bench.view.setup.model == nil && bench.store.channelSetups.isEmpty, "nothing of the setup is held before it shows")
        bench.view.channelsPanel.act(.setup, on: Wire.channel)
    }

    /// What the page reads as it shows answered: the setup, the templates and the company's skills, one of them to attach.
    static func answered(_ bench: Bench, at cursor: Int = 5) async throws {
        let asked = try await bench.asked(together: [skills, setup])
        asked[skills]?.answer(try Wire.answer("skills", seq: cursor) { body in
            var skill = (body["skills"] as? [[String: Any]])?.first ?? [:]
            (skill["id"], skill["name"], skill["auto_attach"]) = (checklist, "Release Checklist", false)
            body["skills"] = [skill]
        })
        asked[setup]?.answer(try Wire.answer("channel-setup", in: "wire-next", seq: cursor) { $0["channel_id"] = Wire.channel })
        try await bench.asked(templates).answer(try Wire.answer("templates", in: "wire-next", seq: cursor))
        await bench.until { bench.view.setup.model?.page.skills.offer != nil && bench.view.setup.model?.page.template.offer != nil }
    }

    /// The menu's Channel setup shows it under its tab; Open Environment shows the Environment under the same tab, which the tab goes
    /// back from; the keys that step the views step the tabs from either.
    @Test func theMenuShowsItAndItOpensTheEnvironmentUnderItsTab() async throws {
        let bench = try Bench(), view = bench.view
        try await Self.launched(bench)
        let model = try #require(view.setup.model)
        #expect(view.part == .setup && view.header?.model.chosen == .setup && !view.setupPane.isHidden && view.pane.isHidden && model.channel == Wire.channel)
        #expect(ChannelPart.tabs.map(\.said) == ["Threads", "Board", ChannelSetupWords.title])
        model.onEnvironment(Wire.channel)
        #expect(view.part == .environment && view.part.tab == .setup && !view.environment.isHidden && view.setupPane.isHidden && view.setup.model == nil)
        #expect(view.place == .channel(Wire.channel, part: .environment, thread: nil))
        #expect(view.pick(.setup) && view.setup.model != nil && view.environment.isHidden)
        #expect(ShellApp.stepped(ChannelPart.environment.tab, by: 1, among: ChannelPart.tabs) == .threads)
        #expect(ShellApp.stepped(ChannelPart.threads, by: -1, among: ChannelPart.tabs) == .setup)
    }

    /// The keys the header's tab moves to the setup wait for its page, which appears after, and are taken once; shown from its
    /// channel's menu, whose list holds them, it is given none.
    @Test func theKeysWaitForThePageThatIsStillToAppear() async throws {
        let bench = try Bench(), view = bench.view
        try await Self.launched(bench)
        #expect(view.pick(.threads) && bench.window.makeFirstResponder(nil))
        #expect(view.pick(.setup) && view.setup.takeAsked() && !view.setup.takeAsked())
        view.setup.model?.onEnvironment(Wire.channel)
        #expect(view.pick(.setup) && view.setup.takeAsked())
        view.giveKeys()
        #expect(view.pick(.threads) && bench.window.makeFirstResponder(bench.elsewhere))
        view.channelsPanel.act(.setup, on: Wire.channel)
        #expect(view.part == .setup && !view.setup.takeAsked(), "the menu's way gives it none, nor what a page before it never took")
        #expect(bench.window.firstResponder === bench.elsewhere)
    }

    /// It is read once as it shows and drawn as the store tells it; its window off screen, or another view chosen, lets it go, and it
    /// is read again when it shows again.
    @Test func itIsHeldOnlyWhileItShows() async throws {
        let bench = try Bench(), view = bench.view
        try await Self.launched(bench)
        #expect(view.setup.model?.page.state == .reading)
        try await Self.answered(bench)
        let page = try #require(view.setup.model?.page)
        #expect(page.state == .shown && page.agents.content?.count == 2 && bench.store.channelSetups[Wire.channel] != nil)
        view.away(true)
        #expect(view.setup.model == nil && bench.store.channelSetups.isEmpty)
        view.away(false)
        #expect(view.setup.model?.page.state == .reading && bench.store.channelSetups[Wire.channel] != nil)
        #expect(view.pick(.threads) && view.setup.model == nil && bench.store.channelSetups.isEmpty)
    }

    /// What the person may do changed: the page offers what they may do now.
    @Test func whatItOffersFollowsTheStanding() async throws {
        let bench = try Bench(), setup = bench.view.setup
        try await Self.launched(bench)
        try await Self.answered(bench)
        #expect(setup.model?.page.agents.offer == ChannelSetupWords.newAgent)
        setup.standing = { AgentsStanding(admin: false, writes: false) }
        setup.heard()
        #expect(setup.model?.page.agents.offer == nil && setup.model?.page.template.offer == nil && setup.model?.page.skills.content?.contains(where: \.detaches) == false)
    }

    /// Where what the person may do could not be read, the page says why, though the channel holds nothing and nothing is offered.
    @Test func anEmptySetupSaysWhyNothingIsOffered() async throws {
        let bench = try Bench()
        try await Self.launched(bench)
        bench.view.setup.standing = { .unread("Sail can’t read what you may do.") }
        let asked = try await bench.asked(together: [Self.skills, Self.setup])
        asked[Self.skills]?.answer(try Wire.answer("skills-empty", seq: 5))
        asked[Self.setup]?.answer(try Wire.answer("channel-setup", in: "wire-next", seq: 5) { body in
            for list in ["agents", "skills", "auto_attached_skills", "connectors"] { body[list] = [Any]() }
            var environment = body["environment"] as? [String: Any] ?? [:]
            for part in ["template", "computer"] { environment[part] = nil }
            (environment["set_up"], environment["repositories"]) = (false, [Any]())
            (body["channel_id"], body["template"], body["environment"]) = (Wire.channel, nil, environment)
        })
        await bench.until { bench.view.setup.model?.page.isEmpty == true }
        NSApp.accessibilitySetValue(true, forAttribute: ShellIDs.assistive)
        defer { NSApp.accessibilitySetValue(false, forAttribute: ShellIDs.assistive) }
        #expect(await Support.until {
            bench.window.displayIfNeeded()
            return ShellIDs.element(ChannelSetupIDs.standing, in: bench.window) != nil
        })
    }

    /// Detach pressed says so in place and turns every other write off until it is answered; what only opens something stays on.
    @Test func everyOtherWriteIsOffWhileOneIsUnderWay() async throws {
        let bench = try Bench()
        try await Self.launched(bench)
        try await Self.answered(bench)
        NSApp.accessibilitySetValue(true, forAttribute: ShellIDs.assistive)
        defer { NSApp.accessibilitySetValue(false, forAttribute: ShellIDs.assistive) }
        let element = { (id: String) -> AnyObject? in
            bench.window.displayIfNeeded()
            return ShellIDs.element(id, in: bench.window)
        }
        let on = { (id: String) in element(id)?.isAccessibilityEnabled?() == true }
        let template = ChannelSetupIDs.offer(ChannelSetupIDs.template), attach = ChannelSetupIDs.offer(ChannelSetupIDs.section(.skills)), detach = ChannelSetupIDs.detach(Self.runbook)
        #expect(await Support.until { on(template) && on(attach) && on(detach) })
        let sections = [ChannelSetupIDs.template] + [ConfigurePage.agents, .skills, .connectors].map(ChannelSetupIDs.section)
        #expect(sections.filter { element($0) == nil } == [], "the page lacks these")
        #expect(element(ChannelSetupIDs.row(Self.runbook))?.accessibilityLabel?() == "Incident Runbook, Escalation checklist.")
        #expect(element(detach)?.accessibilityPerformPress?() == true && bench.view.setup.model?.busy == .detach(Self.runbook))
        #expect(await Support.until { !on(template) && !on(attach) && element(detach)?.accessibilityLabel?() == ChannelSetupWords.underWay(.detach(Self.runbook)) })
        #expect(on(ChannelSetupIDs.environment) && on(ChannelSetupIDs.offer(ChannelSetupIDs.section(.agents))))
        try await bench.asked("DELETE /v1/channels/\(Wire.channel)/skills/\(Self.runbook)").answer(HTTPResponse(status: 204, headers: ["seq": "6"], body: Data()))
        await bench.until { bench.view.setup.model?.busy == nil }
        #expect(await Support.until { on(template) && on(attach) && element(detach) == nil })
    }

    /// A row opens its own page in Settings, and New agent the form of one at home in the channel, which holds nothing to lose; with
    /// something typed in it, New agent brings it forward as it stands, and a row asks first: kept, it stays.
    @Test func rowsAndNewAgentOpenSettingsNeverOverSomethingTyped() async throws {
        let (shell, brought) = try await SettingsWindowTests.shell(), settings = shell.settings
        let channel = try #require(settings.pages.channels.first?.id)
        shell.show(.channel(channel, part: .setup, thread: nil))
        shell.settle()
        let model = try #require(shell.channels.setup.model), edit = settings.pages.agents.editing
        model.onSkill("s1")
        #expect(settings.model.place == ConfigurePlace(.skills, open: .row("s1")) && brought.windows == [true])
        model.onConnector("k1")
        #expect(settings.model.place == ConfigurePlace(.connectors, open: .row("k1")))
        model.onAgent("a1")
        #expect(settings.model.place == ConfigurePlace(.agents, open: .row("a1")))
        model.onNewAgent(channel)
        #expect(settings.model.place == ConfigurePlace(.agents, open: .new) && edit.values.channelID == channel && edit.leaving == nil)
        edit.values.name = "Deal desk"
        model.onNewAgent("another")
        #expect(edit.values.name == "Deal desk" && edit.values.channelID == channel, "what was typed stands")
        model.onSkill("s1")
        #expect(settings.model.place == ConfigurePlace(.agents, open: .new))
        try await SettingsWindowTests.answer(FormWords.keepEditing, in: shell)
        #expect(settings.model.place == ConfigurePlace(.agents, open: .new) && edit.values.name == "Deal desk")
        model.onNewConnector(channel)
        try await SettingsWindowTests.answer(FormWords.discard, in: shell)
        #expect(settings.model.place == ConfigurePlace(.connectors, open: .new) && edit.form == nil)
        #expect(shell.currentPlace == .channel(channel, part: .setup, thread: nil), "the main window stays where it is")
    }

    /// A connector added from a channel's setup starts as that channel's, by its form and by its sign-in, with nothing yet to lose;
    /// one added from the list starts as the company's.
    @Test func aConnectorAddedFromTheSetupIsTheChannels() async throws {
        let desk = try await ConfigureConnectorTests.Desk(), connectors = desk.connectors
        try await desk.list()
        try await desk.catalog()
        desk.bench.pages.begin(.connectors, in: Wire.channel)
        desk.configure.open(.adding("github"))
        #expect(connectors.form.draft?.whose == .channel(Wire.channel) && connectors.form.leaving == nil)
        desk.configure.open(.adding("google-workspace"))
        #expect(connectors.setup?.whose == .channel(Wire.channel))
        desk.configure.backToList()
        desk.configure.open(.new)
        desk.configure.open(.adding("github"))
        #expect(connectors.form.draft?.whose == .company)
    }
}
