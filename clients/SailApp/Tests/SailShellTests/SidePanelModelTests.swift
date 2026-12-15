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

/// The side panels' models fed from the store, the store over a desk the test answers, in a window never ordered in: Home's rows and
/// their order, no destination among them, why New thread is off, the side panel each destination lays and ⌘\, and the one empty
/// state the main surface shows while the person has no channel.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SidePanelModelTests {
    typealias Bench = ChannelsViewTests.Bench

    static let web = "00000000-0000-7000-8000-000000000008"
    static let webChannel: [String: Any] = ["id": web, "name": "web", "agents_paused": true, "unread": false]

    /// Home's panel lists each channel the server lists, in its order, saying its agents paused, and no Inbox or Terminals among
    /// them: they are the rail's; the channel shown is chosen, and New channel and New thread act.
    @Test func theChannelsAndNoDestinations() async throws {
        let bench = try Bench()
        bench.store.start()
        try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 0) { me in
            me["channels"] = [ChannelsViewTests.app, Self.webChannel]
            me["inbox_open"] = 3
        })
        let opened = try #require(await bench.desk.opened.next())
        opened.write(Wire.hello(), Wire.live(cursor: 0))
        await bench.until { bench.store.connection == .live && bench.view.channelsPanel.rows.count == 2 }
        let panel = bench.view.channelsPanel
        #expect(panel.rows.map(\.id) == [Wire.channel, Self.web] && panel.rows.map(\.row.said) == ["app", "web, Agents paused"])
        #expect(panel.chosen == Wire.channel && panel.createsChannels && panel.newThreadOff == nil)
    }

    /// Each destination's side panel: Home's and Terminals', each its own; none for the Inbox, which takes the card, nor while the
    /// welcome shows; the one shown is the only one not hidden, and ⌘\ puts it away and back.
    @Test func eachDestinationLaysItsOwnSidePanel() async throws {
        let bench = try Bench()
        try await bench.launch()
        let view = bench.view, model = view.shell
        for destination in Destination.allCases {
            view.show(destination)
            #expect(view.destination == destination && model.sidePanel == (destination == .inbox ? nil : destination) && model.showsSidePanel == (destination != .inbox), "\(destination)")
        }
        view.show(.terminals)
        model.toggleSidePanel(sheet: false)
        #expect(!model.showsSidePanel && model.sidePanelHidden && model.sidePanel == .terminals)
        model.toggleSidePanel(sheet: false)
        #expect(model.showsSidePanel)
        view.show(.home)
        view.signedOut = true
        #expect(view.welcomes && model.sidePanel == nil && !model.showsSidePanel)
    }

    /// New Thread, at the panel title's end, is off saying why while the store does not ask the server, and while no channel is
    /// chosen; on, it says what it does.
    @Test func newThreadIsOffSayingWhy() async throws {
        let bench = try Bench()
        let panel = bench.view.channelsPanel
        #expect(panel.newThreadOff == PanelWords.notReached && !panel.createsChannels)
        try await bench.launch()
        #expect(panel.newThreadOff == nil && panel.createsChannels)
        let none = try Bench()
        try await none.launch(channels: [])
        #expect(none.view.channelsPanel.newThreadOff == PanelWords.chooseAChannel)
    }

    /// New Thread pressed while the Inbox shows writes the new thread in the chosen channel's threads, shown in the Inbox's place.
    @Test func newThreadFromTheInboxShowsTheChannelsThreads() async throws {
        let bench = try Bench()
        try await bench.launch()
        try await bench.answerChannel()
        bench.view.showInbox()
        try #require(bench.view.inboxChosen)
        bench.view.channelsPanel.onNewThread()
        #expect(!bench.view.inboxChosen && bench.view.part == .threads && !bench.view.threads.isHidden && bench.view.inbox.isHidden)
        #expect(bench.view.pane.showing == .composing(channel: Wire.channel, sent: nil) && bench.view.channelsPanel.chosen == Wire.channel)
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
