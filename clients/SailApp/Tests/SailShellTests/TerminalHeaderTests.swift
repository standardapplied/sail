import AppKit
import Foundation
import SailControls
import SailDesign
import SailKitTestSupport
@testable import SailShell
import Testing

/// The Terminals place's header row (``TerminalsHeader``) over a host of this Mac's that ``FakeRunnerDoor`` plays: for one of this
/// Mac's terminals Split Right, Split Down and Close beside Files, each the command its key and the menu bar's item are; a
/// double-click on its title renames the terminal.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) struct TerminalHeaderTests {
    init() {
        ExitWatch.install()
    }

    /// With no terminal shown the header offers none of them; with one of this Mac's, it offers the splits and Close, and its
    /// title renames.
    @Test func aThisMacTerminalsHeaderOffersSplitsAndCloseAndItsTitleRenames() async throws {
        let bench = try TerminalsPlaceTests.Bench()
        try await bench.listed()
        let header = bench.view.header
        #expect(!header.splits && !header.renames && header.files == nil)
        _ = try await bench.opened()
        #expect(header.splits && header.renames && header.files == false && !header.opensThread)
    }

    /// Split Right and Split Down in the header are the Window menu's and the keys' command: the focused terminal halved, a new one
    /// taking the new half and the focus.
    @Test func theHeadersSplitsAreTheCommandsOfTheKeys() async throws {
        let bench = try TerminalsPlaceTests.Bench()
        bench.view.settleWait = {}
        try await bench.listed()
        let first = try await bench.opened()
        bench.window.layoutIfNeeded()
        bench.view.header.onSplitRight()
        let second = try #require(bench.view.model.terminals.last).session
        #expect(bench.view.model.terminals.count == 2 && bench.view.model.chosen == second && bench.view.model.shownSplit?.sessions == [first, second])
        bench.window.layoutIfNeeded()
        let left = try #require(bench.view.panes[first]).frame
        let right = try #require(bench.view.panes[second]).frame
        #expect(right.minX >= left.maxX && right.minY == left.minY, "Split Right put the new half to the right")
        bench.window.layoutIfNeeded()
        bench.view.header.onSplitDown()
        let third = try #require(bench.view.model.terminals.last).session
        #expect(bench.view.model.terminals.count == 3 && bench.view.model.chosen == third)
        bench.window.layoutIfNeeded()
        let above = try #require(bench.view.panes[second]).frame
        let under = try #require(bench.view.panes[third]).frame
        #expect(under.minX == above.minX && (under.minY >= above.maxY || under.maxY <= above.minY), "Split Down put the new half under")
    }

    /// Close in the header is ⌘W's: the terminal focused ends, asking first where its program may still run.
    @Test func theHeadersCloseIsCommandW() async throws {
        let bench = try TerminalsPlaceTests.Bench()
        try await bench.listed()
        let first = try await bench.opened()
        let pane = try #require(bench.view.panes[first])
        try #require(await Support.until(10) { pane.attachedOnce }, "the terminal never attached")
        bench.view.header.onClose()
        let sheet = try #require(bench.window.attachedSheet, "Close asked nothing")
        #expect(ThreadFilesTests.says("Close this terminal?", in: sheet.contentView))
        try #require(ThreadFilesTests.button("Close", in: sheet.contentView)).performClick(nil)
        #expect(await Support.until(10) { bench.view.model.terminals.isEmpty }, "the terminal never went: \(bench.view.model.terminals)")
    }

    /// A double-click on the header's title begins the rename of the terminal shown, as the side panel's row's does.
    @Test func aDoubleClickOnTheTitleAsksForTheRename() async throws {
        let bench = try TerminalsPlaceTests.Bench()
        var asked = 0
        bench.view.onRenameShown = { asked += 1 }
        try await bench.listed()
        _ = try await bench.opened()
        bench.view.header.onRename()
        #expect(asked == 1)
    }

    /// Each icon says what it is on the app's tooltip, and the keys it shows are the registry's.
    @Test func theHeadersIconsSayWhatTheyAre() async throws {
        let bench = try TerminalsPlaceTests.Bench()
        try await bench.listed()
        _ = try await bench.opened()
        let icons = [TerminalsWords.splitRight, TerminalsWords.splitDown, PlaceWords.show(.files), TerminalsWords.closeTip]
        let said = {
            bench.window.layoutIfNeeded()
            bench.view.header.layoutSubtreeIfNeeded()
            return ShellTooltipTests.said(under: bench.view.header)
        }
        let all = await Support.until { said().filter(icons.contains).sorted() == icons.sorted() }
        #expect(all, "the header's tooltips say \(said())")
        #expect(Keys.said(.splitRight, in: [.terminals]) == "⌘D" && Keys.said(.splitDown, in: [.terminals]) == "⇧⌘D" && Keys.said(.closeTab) == "⌘W")
    }
}
