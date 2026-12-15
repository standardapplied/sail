import AppKit
import Foundation
import SailAPI
import SailControls
import SailDesign
import SailKitTestSupport
import SailLook
import SailSession
@testable import SailShell
import Testing

/// Home's side panel beside the canvas over the store, the store over a desk the test answers, in a window never ordered in: its
/// Channels section and its rows' words and order, no destination among its rows, New Thread at its title's end and why it is off,
/// and the one empty state the canvas shows while the person has no channel; and the side panel each destination lays.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SidePanelTests {
    typealias Bench = ChannelsViewTests.Bench

    static let web = "00000000-0000-7000-8000-000000000008"
    static let webChannel: [String: Any] = ["id": web, "name": "web", "agents_paused": true, "unread": false]

    /// The panel's entries as words: a head its words and `+` where it holds the button `plus`, a row its id, the words VoiceOver
    /// hears and its height where it sets one.
    static func said(_ panel: SidePanel, plus: NSView?) -> [String] {
        panel.list.entries.map { entry in
            switch entry {
            case let .head(words, _, _, action, _): "\(words)\(action != nil && action === plus ? " +" : "")"
            case let .item(item): "\(item.id): \(item.voice)\(item.height.map { " · \(Int($0)) pt" } ?? "")"
            }
        }
    }

    /// Home's panel lists the Channels head with New Channel and each channel the server lists, in its order, saying its agents
    /// paused, and no Inbox or Terminals among them: they are the rail's; the channel shown is chosen.
    @Test func theChannelsAndNoDestinations() async throws {
        let bench = try Bench()
        bench.store.start()
        try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 0) { me in
            me["channels"] = [ChannelsViewTests.app, Self.webChannel]
            me["inbox_open"] = 3
        })
        let opened = try #require(await bench.desk.opened.next())
        opened.write(Wire.hello(), Wire.live(cursor: 0))
        await bench.until { bench.store.connection == .live && bench.view.homePanel.rows.count == 2 }
        let panel = bench.view.homePanel
        #expect(Self.said(panel, plus: panel.newChannel) == ["Channels +", "\(Wire.channel): app", "\(Self.web): web, Agents paused"])
        #expect(panel.list.chosen == Wire.channel && panel.action === panel.compose && panel.heading.stringValue == Company.unnamed.name)
    }

    /// Each destination's side panel: Home's and Terminals', each its own; none for the Inbox, which takes the card, nor while the
    /// welcome shows; the one shown is the only one not hidden, and ⌘\ puts it away and back.
    @Test func eachDestinationLaysItsOwnSidePanel() async throws {
        let bench = try Bench()
        try await bench.launch()
        let view = bench.view
        #expect(view.panel(of: .home) === view.homePanel && view.panel(of: .terminals) === view.terminalsPanel && view.panel(of: .inbox) == nil)
        for destination in Destination.allCases {
            view.show(destination)
            view.layoutSubtreeIfNeeded()
            let shown = [view.homePanel, view.terminalsPanel].filter { !$0.isHidden }.map(ObjectIdentifier.init)
            #expect(view.destination == destination && shown == [view.sidePanel].compactMap { $0.map(ObjectIdentifier.init) }, "\(destination)")
            let start = destination == .inbox ? view.inbox.frame.minX : view.sidePanel.map { $0.frame.minX } ?? -1
            #expect(start == 0 && (destination != .inbox || near(view.inbox.frame.width, view.bounds.width)), "\(destination) at \(start)")
        }
        view.show(.terminals)
        view.toggleSidebar()
        #expect(view.terminalsPanel.isHidden && view.tucked)
        view.toggleSidebar()
        #expect(!view.terminalsPanel.isHidden && !view.tucked)
        view.signedOut = true
        #expect(view.welcomes && view.sidePanel == nil && view.homePanel.isHidden && view.terminalsPanel.isHidden)
    }

    /// Keys held in a side panel go to what shows when the panel is put away, by any path (View ▸ Show Inbox, ⌘\, the rail):
    /// nothing hidden holds them.
    @Test func aPanelPutAwayGivesUpItsKeys() async throws {
        let bench = try Bench()
        try await bench.launch()
        try await bench.answerChannel()
        let view = bench.view
        bench.window.makeFirstResponder(view.homePanel.list)
        try #require(bench.window.firstResponder === view.homePanel.list)
        view.showInbox(movingKeys: false)
        #expect(bench.window.firstResponder === view.inbox.inbox.list, "the keys stayed with \(String(describing: bench.window.firstResponder))")
        view.show(.home)
        bench.window.makeFirstResponder(view.homePanel.list)
        view.toggleSidebar()
        #expect(bench.window.firstResponder === view.threads.list)
        view.toggleSidebar()
    }

    /// The card holds what it is given inside its edge along its top and its leading side, and its corner stands at its top-leading
    /// corner, a panel's corner square, taking no click; right to left, both at its right.
    @Test(arguments: [NSUserInterfaceLayoutDirection.leftToRight, .rightToLeft])
    func theCardHoldsItsWorkInsideItsEdge(_ direction: NSUserInterfaceLayoutDirection) {
        let card = ShellCard(look: .light), held = NSView()
        card.hold(held)
        card.userInterfaceLayoutDirection = direction
        card.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
        card.layoutSubtreeIfNeeded()
        let rightToLeft = direction == .rightToLeft, edge = Look.hairline, side = Look.Corner.panel
        #expect(held.frame == NSRect(x: rightToLeft ? 0 : edge, y: edge, width: 400 - edge, height: 300 - edge))
        #expect(card.corner.frame == NSRect(x: rightToLeft ? 400 - side : 0, y: 0, width: side, height: side) && card.subviews.last === card.corner)
        #expect(card.corner.hitTest(NSPoint(x: 1, y: 1)) == nil)
    }

    /// Home's panel says the company the server names, and offers Name this company in its title's place while it is offered.
    @Test func homeSaysTheCompanyAndOffersItsName() throws {
        let panel = HomePanel(look: .light, mono: try LabelFont(directory: LookTests.fonts), defaults: Support.defaults())
        #expect(panel.heading.stringValue == "Sail" && !panel.heading.isHidden && panel.nameCompany.isHidden)
        panel.company = Company.named("Harbor Works")
        #expect(panel.heading.stringValue == "Harbor Works")
        panel.namesCompany = true
        #expect(panel.heading.isHidden && !panel.nameCompany.isHidden && panel.nameCompany.title == CompanyWords.nameCompany)
        panel.frame = NSRect(x: 0, y: 0, width: SidePanel.width.standard, height: 400)
        panel.layoutSubtreeIfNeeded()
        let name = panel.nameCompany.alignmentRect(forFrame: panel.nameCompany.frame)
        #expect(near(name.minX, RowStyle.sidebarHead) && name.maxX <= panel.compose.frame.minX, "Name this company at \(name)")
        var asked = 0
        panel.onNameCompany = { asked += 1 }
        Support.press(panel.nameCompany)
        #expect(asked == 1)
    }

    /// Terminals' panel is titled Terminals, New terminal its action, and lists this Mac's name as a head with no `+`, then a
    /// two-line row a terminal.
    @Test func terminalsSaysItsTitleItsActionAndTheMacsTerminals() throws {
        let panel = TerminalsPanel(look: .light, mono: try LabelFont(directory: LookTests.fonts), defaults: Support.defaults())
        var added = 0
        panel.onNewTerminal = { added += 1 }
        panel.show(mac: "Ada’s Mac", [LocalTerminals.Row(session: "s1", title: "zsh", detail: "~/app")], chosen: "s1")
        #expect(panel.heading.stringValue == TerminalsWords.terminals && panel.newTerminal === panel.action && panel.newTerminal.title == TerminalsWords.newTerminal)
        #expect(SidePanelTests.said(panel, plus: panel.newTerminal) == ["Ada’s Mac", "s1: zsh, ~/app · 44 pt"] && panel.list.chosen == "s1")
        Support.press(panel.newTerminal)
        #expect(added == 1)
    }

    /// New Thread, at the panel title's end, is off saying why while the store does not ask the server, and while no channel is
    /// chosen; on, it says what it does.
    @Test func newThreadIsOffSayingWhy() async throws {
        let bench = try Bench()
        let compose = bench.view.homePanel.compose
        #expect(!compose.isEnabled && compose.why == "Sail is not reaching your control plane." && compose.tip == "Sail is not reaching your control plane.")
        try await bench.launch()
        #expect(compose.isEnabled && compose.why == nil && compose.tip == ChannelWords.newThread)
        let none = try Bench()
        try await none.launch(channels: [])
        #expect(!none.view.homePanel.compose.isEnabled && none.view.homePanel.compose.why == "Choose a channel first.")
    }

    /// New Thread pressed while the Inbox shows writes the new thread in the chosen channel's threads, shown in the Inbox's place.
    @Test func newThreadFromTheInboxShowsTheChannelsThreads() async throws {
        let bench = try Bench()
        try await bench.launch()
        try await bench.answerChannel()
        bench.view.showInbox()
        try #require(bench.view.inboxChosen)
        Support.press(bench.view.homePanel.compose)
        #expect(!bench.view.inboxChosen && bench.view.part == .threads && !bench.view.threads.isHidden && bench.view.inbox.isHidden)
        #expect(bench.view.pane.showing == .composing(channel: Wire.channel, sent: nil) && bench.view.homePanel.list.chosen == Wire.channel)
    }

    /// With no channel of the person's, the canvas shows one empty state, in place of the threads and the thread, saying so and
    /// offering Create a channel, which asks for its name; the Inbox and Terminals show in its place.
    @Test func noChannelsIsOneEmptyStateThatCreatesAChannel() async throws {
        let bench = try Bench()
        try await bench.launch(channels: [])
        let state = try #require(bench.view.noChannels)
        #expect(state.title.stringValue == ChannelWords.noChannels && state.body.stringValue == ChannelWords.noChannelsBody)
        #expect(state.actions.map(\.title) == [ChannelWords.createAChannel] && ChannelWords.createAChannel == "Create a channel")
        #expect(bench.view.threads.isHidden && bench.view.pane.isHidden && bench.view.header == nil)
        let shown = Support.found(EmptyState.self, in: bench.view).filter { !$0.isHiddenOrHasHiddenAncestor }
        #expect(shown.count == 1 && shown.first === state, "the canvas shows \(shown.map(\.title.stringValue))")
        Support.press(try #require(state.actions.first))
        #expect(bench.view.newChannel != nil && bench.window.attachedSheet != nil, "Create a channel asked for no name")
        bench.view.newChannel?.withdraw()
        bench.view.showInbox()
        #expect(bench.view.noChannels == nil && !bench.view.inbox.isHidden)
        bench.view.showTerminals()
        #expect(bench.view.noChannels == nil && !bench.view.terminals.isHidden)
    }

    /// A person with a channel sees no such empty state.
    @Test func aChannelLeavesNoEmptyState() async throws {
        let bench = try Bench()
        try await bench.launch()
        try await bench.answerChannel()
        #expect(bench.view.noChannels == nil && !bench.view.threads.isHidden && !bench.view.pane.isHidden)
    }
}
