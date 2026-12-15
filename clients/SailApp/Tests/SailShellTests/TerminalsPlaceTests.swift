import AppKit
import Foundation
import SailAPI
import SailControls
import SailKitTestSupport
import SailLook
@testable import SailShell
import SailTerminal
import SailTerminalView
import Testing

/// The Terminals place (``TerminalsView``) over a host of this Mac's that ``FakeRunnerDoor`` plays, in a window never ordered in:
/// what it says before it has a terminal, New terminal, the rows the side panel lists and their words, the chosen terminal shown
/// alone under its header line, and Close's question.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) struct TerminalsPlaceTests {
    init() {
        ExitWatch.install()
    }

    /// The home the place's terminals open in: no folder is read there.
    static let home = "/Users/uday"

    /// The place on a host at `door`, in a window of its own never ordered in, its kept terminals in defaults of its own.
    @MainActor final class Bench {
        let door: FakeRunnerDoor
        let view: TerminalsView
        let window: NSWindow
        /// Where the place keeps its terminals between launches.
        let defaults = Support.defaults()

        init() throws {
            door = try FakeRunnerDoor(thisMac: true)
            view = try ChannelsViewTests.terminals(.light, host: TerminalsPlaceTests.host(at: door), defaults: defaults, home: TerminalsPlaceTests.home)
            window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = view
        }

        /// The host listed, as at launch.
        func listed() async throws {
            view.restore()
            try #require(await Support.until(10) { view.listing == .listed }, "the host was never listed: \(view.listing)")
        }

        /// A terminal opened by New terminal, once the place lists it: its session.
        @discardableResult
        func opened() async throws -> String {
            let before = view.model.terminals.count
            view.newTerminal()
            try #require(await Support.until(10) { view.model.terminals.count == before + 1 }, "New terminal opened none")
            return try #require(view.model.terminals.last).session
        }
    }

    /// A host of this Mac's at `door`'s port, never started by the app: what the door plays.
    static func host(at door: FakeRunnerDoor) -> LocalHost {
        let folder = FileManager.default.temporaryDirectory.appending(path: "sail-terminals-\(UUID().uuidString.prefix(8))")
        return LocalHost(binary: nil, address: .tcp(host: "127.0.0.1", port: door.port), log: folder.appending(path: "host.log").path, copies: folder)
    }

    /// The header line over the chosen terminal.
    static func header(_ view: TerminalsView) throws -> TerminalsHeader {
        try #require(Support.found(TerminalsHeader.self, in: view).first)
    }

    /// Listed with no terminal, the place says so in one empty state and offers New terminal, its header line hidden; New terminal
    /// opens one in the home folder, chosen and shown, and the empty state goes.
    @Test func noTerminalSaysSoAndNewTerminalOpensOne() async throws {
        let bench = try Bench()
        try await bench.listed()
        let saying = try #require(bench.view.saying)
        let button = try #require(saying.button)
        #expect(saying.title == "No terminals on this Mac" && button.title == TerminalsWords.newTerminal)
        let header = try Self.header(bench.view)
        #expect(bench.view.rows.isEmpty && bench.view.chosen == nil && header.isHidden)
        Support.press(button)
        try #require(await Support.until(10) { bench.view.model.terminals.count == 1 }, "New terminal opened none")
        let session = try #require(bench.view.model.chosen)
        #expect(session.hasPrefix(Place.thisMacSessions) && bench.view.model.terminals == [LocalTerminals.Terminal(session: session, folder: Self.home)])
        #expect(bench.view.rows == [LocalTerminals.Row(session: session, title: LocalWords.home, detail: LocalWords.homeFolder)])
        #expect(bench.view.saying == nil && bench.view.chosen === bench.view.panes[session] && bench.view.chosen?.isHidden == false)
    }

    /// A host no one serves, and that this build cannot start, says why the place cannot reach it, and offers Try again.
    @Test func anUnreachedHostSaysWhyAndOffersTryAgain() async throws {
        let view = try ChannelsViewTests.terminals(.light)
        view.restore()
        try #require(await Support.until(10) { if case .failed = view.listing { true } else { false } }, "the listing never failed: \(view.listing)")
        #expect(view.listing == .failed("Nothing runs this Mac's terminals, and this build of Sail has nothing to start them with.", command: nil))
        let saying = try #require(view.saying)
        #expect(saying.title == "Sail can’t reach this Mac’s terminals" && saying.button?.title == "Try again")
        view.layoutSubtreeIfNeeded()
        #expect(view.failure?.said.string.contains("Nothing runs this Mac's terminals") == true && view.failure?.said.command == nil)
    }

    /// Each terminal is its row, in the order opened, titled by its folder's name and numbered after the first of the same title;
    /// choosing a row shows its terminal and hides every other; Show Next and Show Previous step along the rows, round the ends;
    /// the header line says the chosen terminal's title and where it is.
    @Test func choosingARowShowsItsTerminalAlone() async throws {
        let bench = try Bench()
        try await bench.listed()
        let first = try await bench.opened(), second = try await bench.opened()
        #expect(bench.view.rows.map(\.title) == [LocalWords.home, "\(LocalWords.home) 2"] && bench.view.rows.map(\.session) == [first, second])
        #expect(bench.view.model.chosen == second && bench.view.panes[first]?.isHidden == true && bench.view.panes[second]?.isHidden == false)
        let header = try Self.header(bench.view)
        #expect(!header.isHidden && header.words?.title == "\(LocalWords.home) 2" && header.words?.detail == LocalWords.homeFolder)
        #expect(header.said.string == "\(LocalWords.home) 2 · \(LocalWords.homeFolder)")
        bench.view.choose(first)
        #expect(bench.view.model.chosen == first && bench.view.panes[first]?.isHidden == false && bench.view.panes[second]?.isHidden == true)
        #expect(header.words?.title == LocalWords.home)
        bench.view.step(1)
        #expect(bench.view.model.chosen == second)
        bench.view.step(1)
        #expect(bench.view.model.chosen == first, "Show Next did not go round the end")
        bench.view.step(-1)
        #expect(bench.view.model.chosen == second, "Show Previous did not go round the start")
    }

    /// Close on a terminal whose program may still run asks first, naming it where it is not the one shown: Cancel keeps it; Close
    /// ends its session at the host and it goes, the one after it chosen.
    @Test func closeAsksFirstAndNamesATerminalNotShown() async throws {
        let bench = try Bench()
        try await bench.listed()
        let first = try await bench.opened(), second = try await bench.opened()
        let pane = try #require(bench.view.panes[second])
        try #require(await Support.until(10) { pane.attachedOnce }, "the terminal never attached")
        try #require(pane.mayEndAProgram)
        bench.view.close(first)
        let sheet = try #require(bench.window.attachedSheet, "Close asked nothing")
        #expect(ThreadFilesTests.says("Close \(LocalWords.home)?", in: sheet.contentView))
        #expect(ThreadFilesTests.says("The program running in it will end. Quitting Sail instead leaves every terminal running.", in: sheet.contentView))
        try #require(ThreadFilesTests.button("Cancel", in: sheet.contentView)).performClick(nil)
        #expect(await Support.until { bench.window.attachedSheet == nil } && bench.view.model.terminals.count == 2)
        bench.view.close(second)
        let again = try #require(bench.window.attachedSheet, "Close asked nothing")
        #expect(ThreadFilesTests.says("Close this terminal?", in: again.contentView))
        try #require(ThreadFilesTests.button("Close", in: again.contentView)).performClick(nil)
        #expect(await Support.until(10) { bench.view.model.terminals.map(\.session) == [first] }, "the terminal never went: \(bench.view.model.terminals)")
        #expect(bench.view.model.chosen == first && bench.view.panes[second] == nil && bench.view.panes[first]?.isHidden == false)
    }

    /// The place's terminals are listed in the side panel in the channels' place, under this Mac's name with New terminal at its
    /// head, each a two-line row in their order, saying its title and where it is, its row chosen; the panel's `+` opens another.
    @Test func theSidePanelListsTheTerminals() async throws {
        let place = try Bench()
        let view = ChannelsView(
            look: .light, mono: try LabelFont(directory: LookTests.fonts), titleFont: try TitleFont(directory: LookTests.fonts), terminals: place.view,
            defaults: Support.defaults()
        )
        place.window.contentView = view
        try await place.listed()
        view.showTerminals()
        let first = try await place.opened()
        #expect(view.sidebar.section == .terminals(TerminalsWords.mac, place.view.rows) && view.sidebar.list.chosen == first)
        Support.press(view.sidebar.newTerminal)
        try #require(await Support.until(10) { place.view.model.terminals.count == 2 }, "the panel's + opened none")
        let second = try #require(place.view.model.chosen)
        let entries = view.sidebar.list.entries.map { entry -> String in
            switch entry {
            case let .head(words, _, _, action, _): "\(words) \(action === view.sidebar.newTerminal ? "+" : "")"
            case let .item(item): "\(item.id): \(item.voice)"
            }
        }
        #expect(entries == [
            "\(ChannelsSidebar.inbox): \(InboxWords.inbox)", "\(ChannelsSidebar.terminals): \(TerminalsWords.terminals)", "\(TerminalsWords.mac) +",
            "\(first): \(LocalWords.home), \(LocalWords.homeFolder)", "\(second): \(LocalWords.home) 2, \(LocalWords.homeFolder)",
        ])
        #expect(view.sidebar.list.chosen == second && view.place == .terminals(second))
        view.sidebar.list.choose(first)
        #expect(place.view.model.chosen == first && view.place == .terminals(first) && view.terminalsChosen)
    }

    /// On Terminals the band's trailing group is New terminal alone, which opens one as the side panel's `+` does; in a channel it
    /// is the thread's, and none there while no thread is open.
    @Test func theBandOffersNewTerminalOnTerminals() async throws {
        let place = try Bench()
        let view = ChannelsView(
            look: .light, mono: try LabelFont(directory: LookTests.fonts), titleFont: try TitleFont(directory: LookTests.fonts), terminals: place.view,
            defaults: Support.defaults()
        )
        place.window.contentView = view
        try await place.listed()
        #expect(view.bandButtons.isEmpty, "a channel's place with no thread open offers \(view.bandButtons.map(\.title))")
        view.showTerminals()
        #expect(view.bandButtons == [place.view.adds] && place.view.adds.title == TerminalsWords.newTerminal && place.view.adds.isEnabled)
        Support.press(place.view.adds)
        try #require(await Support.until(10) { place.view.model.terminals.count == 1 }, "the band's New terminal opened none")
        #expect(view.place == .terminals(place.view.model.terminals.first?.session))
    }

    /// The side panel over the place on `bench`.
    static func panel(over bench: Bench) throws -> ChannelsView {
        let view = ChannelsView(
            look: .light, mono: try LabelFont(directory: LookTests.fonts), titleFont: try TitleFont(directory: LookTests.fonts), terminals: bench.view,
            defaults: Support.defaults()
        )
        bench.window.contentView = view
        return view
    }

    /// The Terminals row chosen while a terminal shows leaves that terminal's row chosen, as it shows.
    @Test func theTerminalsRowWhileATerminalShowsKeepsItsRowChosen() async throws {
        let place = try Bench()
        let view = try Self.panel(over: place)
        try await place.listed()
        view.showTerminals()
        let first = try await place.opened()
        try #require(view.sidebar.list.chosen == first)
        view.sidebar.list.choose(ChannelsSidebar.terminals)
        #expect(view.terminalsChosen && view.sidebar.list.chosen == first, "the row chosen is \(String(describing: view.sidebar.list.chosen))")
    }

    /// A terminal's row reached by the arrow keys shows it and leaves the keys with the list, so the next arrow moves on; chosen by
    /// a click, it takes the keys.
    @Test func theArrowKeysLeaveTheKeysWithTheList() async throws {
        let place = try Bench()
        let view = try Self.panel(over: place)
        try await place.listed()
        view.showTerminals()
        let first = try await place.opened(), second = try await place.opened()
        place.window.makeFirstResponder(view.sidebar.list)
        view.sidebar.byKeys = { true }
        view.sidebar.list.choose(first)
        #expect(place.view.model.chosen == first && place.window.firstResponder === view.sidebar.list, "the keys went to \(String(describing: place.window.firstResponder))")
        view.sidebar.byKeys = { false }
        view.sidebar.list.choose(second)
        #expect(place.view.model.chosen == second && place.window.firstResponder === place.view.panes[second]?.terminal)
    }

    /// A side panel's width remembered as no number it can take is its standard width.
    @Test func aWidthRememberedAsNoNumberIsTheStandard() {
        let defaults = Support.defaults()
        defaults.set(Double.nan, forKey: ChannelsSidebar.remembered)
        #expect(SidePanel(title: "", remembered: ChannelsSidebar.remembered, look: .light, defaults: defaults).chosenWidth == SidePanel.width.standard)
    }
}
