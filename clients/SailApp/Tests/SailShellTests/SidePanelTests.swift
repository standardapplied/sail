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

/// The side panel beside the canvas over the store, the store over a desk the test answers, in a window never ordered in: its
/// navigation rows, its Channels section and its rows' words and order, New Thread at its title's end and why it is off, and the
/// one empty state the canvas shows while the person has no channel.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SidePanelTests {
    typealias Bench = ChannelsViewTests.Bench

    static let web = "00000000-0000-7000-8000-000000000008"
    static let webChannel: [String: Any] = ["id": web, "name": "web", "agents_paused": true, "unread": false]

    /// The panel's entries as words: a head its words and `+` where it holds the button `plus`, a row its id, the words VoiceOver
    /// hears and its height where it sets one.
    static func said(_ sidebar: ChannelsSidebar, plus: NSView) -> [String] {
        sidebar.list.entries.map { entry in
            switch entry {
            case let .head(words, _, _, action, _): "\(words)\(action === plus ? " +" : "")"
            case let .item(item): "\(item.id): \(item.voice)\(item.height.map { " · \(Int($0)) pt" } ?? "")"
            }
        }
    }

    /// The panel lists the Inbox, counting its open items, and Terminals, each a 30 pt navigation row, then the Channels head with
    /// New Channel and each channel the server lists, in its order, saying its agents paused; the channel shown is chosen.
    @Test func theNavigationRowsThenTheChannels() async throws {
        let bench = try Bench()
        bench.store.start()
        try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 0) { me in
            me["channels"] = [ChannelsViewTests.app, Self.webChannel]
            me["inbox_open"] = 3
        })
        let opened = try #require(await bench.desk.opened.next())
        opened.write(Wire.hello(), Wire.live(cursor: 0))
        await bench.until { bench.store.connection == .live && bench.view.sidebar.inboxOpen == 3 }
        let sidebar = bench.view.sidebar
        #expect(ShellMeasure.navRow == 30)
        #expect(Self.said(sidebar, plus: sidebar.newChannel) == [
            "\(ChannelsSidebar.inbox): Inbox, 3 open · 30 pt", "\(ChannelsSidebar.terminals): Terminals · 30 pt", "Channels +",
            "\(Wire.channel): app", "\(Self.web): web, Agents paused",
        ])
        #expect(sidebar.section == .channels(bench.store.sidebar()) && sidebar.list.chosen == Wire.channel)
    }

    /// New Thread, at the panel title's end, is off saying why while the store does not ask the server, and while no channel is
    /// chosen; on, it says what it does.
    @Test func newThreadIsOffSayingWhy() async throws {
        let bench = try Bench()
        let compose = bench.view.sidebar.compose
        #expect(!compose.isEnabled && compose.why == "Sail is not reaching your control plane." && compose.tip == "Sail is not reaching your control plane.")
        try await bench.launch()
        #expect(compose.isEnabled && compose.why == nil && compose.tip == ChannelWords.newThread)
        let none = try Bench()
        try await none.launch(channels: [])
        #expect(!none.view.sidebar.compose.isEnabled && none.view.sidebar.compose.why == "Choose a channel first.")
    }

    /// New Thread pressed while the Inbox shows writes the new thread in the chosen channel's threads, shown in the Inbox's place.
    @Test func newThreadFromTheInboxShowsTheChannelsThreads() async throws {
        let bench = try Bench()
        try await bench.launch()
        try await bench.answerChannel()
        bench.view.showInbox()
        try #require(bench.view.inboxChosen)
        Support.press(bench.view.sidebar.compose)
        #expect(!bench.view.inboxChosen && bench.view.part == .threads && !bench.view.threads.isHidden && bench.view.inbox.isHidden)
        #expect(bench.view.pane.showing == .composing(channel: Wire.channel, sent: nil) && bench.view.sidebar.list.chosen == Wire.channel)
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
