import AppKit
import Foundation
import SailAPI
import SailControls
import SailDesign
import SailKitTestSupport
@testable import SailShell
import SailTerminal
import SailTerminalView
import Testing

/// This Mac's terminals split in Terminals (``TerminalsView``), over a host ``FakeRunnerDoor`` plays, in a window never ordered in:
/// a split opens a terminal in the focused one's folder and lays both out as the model says, the others washed; the list keeps a
/// row each, together, the focused one chosen; a terminal that took the keys is chosen; one that goes gives its sibling its room;
/// zoom shows one; a split too small is refused with the beep; the split is kept once it settles and comes back for live sessions.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) struct TerminalSplitsTests {
    init() {
        ExitWatch.install()
    }

    typealias Bench = TerminalsPlaceTests.Bench

    /// A bench listed with one terminal open, its window laid out, the split's beeps counted and its settling held to the next turn.
    static func bench() async throws -> (Bench, String, Beeps) {
        let bench = try Bench()
        let beeps = Beeps()
        bench.view.beep = { beeps.count += 1 }
        bench.view.settleWait = {}
        try await bench.listed()
        let first = try await bench.opened()
        bench.window.layoutIfNeeded()
        return (bench, first, beeps)
    }

    @MainActor final class Beeps {
        var count = 0
    }

    /// The new terminal of a split, once it is listed: its session.
    static func split(_ bench: Bench, _ axis: SplitLayout.Axis) async throws -> String {
        let before = bench.view.model.terminals.count
        bench.view.split(axis)
        try #require(bench.view.model.terminals.count == before + 1, "the split opened no terminal")
        bench.window.layoutIfNeeded()
        return try #require(bench.view.model.terminals.last).session
    }

    /// Each pane's frame against the model's, in the terminals' room.
    static func framesMatch(_ view: TerminalsView) throws -> Bool {
        let split = try #require(view.model.shownSplit)
        let room = view.terminalRoom
        let scale = Double(view.window?.backingScaleFactor ?? 2)
        let frames = split.frames(in: SplitLayout.Size(width: Double(room.width), height: Double(room.height)), scale: scale).panes
        return try frames.allSatisfy { session, frame in
            let pane = try #require(view.panes[session])
            return pane.frame == NSRect(x: Double(room.minX) + frame.x, y: Double(room.minY) + frame.y, width: frame.width, height: frame.height) && !pane.isHidden
        }
    }

    @Test func aSplitOpensBesideInTheFocusedFolderAndTheOthersAreWashed() async throws {
        let (bench, first, beeps) = try await Self.bench()
        try #require(bench.view.panes[first]).onEvent(try #require(bench.view.panes[first]), .screen(.workingDirectory("file://\(TerminalsView.hostName)/private/tmp")))
        bench.view.isFolder = { $0 == "/private/tmp" }
        let right = try await Self.split(bench, .sideBySide)
        let view = bench.view
        #expect(view.model.terminal(right)?.folder == "/private/tmp" && view.model.chosen == right)
        #expect(view.model.shownSplit?.sessions == [first, right] && view.shownSessions == [first, right])
        #expect(try Self.framesMatch(view))
        #expect(view.panes[first]?.dimmed == true && view.panes[right]?.dimmed == false)
        let below = try await Self.split(bench, .stacked)
        #expect(view.model.shownSplit?.sessions == [first, right, below] && view.model.chosen == below)
        #expect(try Self.framesMatch(view))
        #expect(view.panes.filter { $0.value.dimmed }.keys.sorted() == [first, right].sorted())
        #expect(Support.found(SplitDivider.self, in: view).count == 2 && beeps.count == 0)
        #expect(view.splitShown == .mac(panes: 3))
    }

    @Test func eachSplitKeepsItsRowTogetherAndTheFocusedOneIsChosen() async throws {
        let (bench, first, _) = try await Self.bench()
        let alone = try await bench.opened()
        bench.view.choose(first)
        let right = try await Self.split(bench, .sideBySide)
        #expect(bench.view.rows.map(\.session) == [first, right, alone])
        #expect(bench.view.shownID == right)
        bench.view.choose(first)
        #expect(bench.view.model.shownSplit?.focused == first && bench.view.shownSessions == [first, right])
        bench.view.choose(alone)
        #expect(bench.view.shownSessions == [alone] && bench.view.panes[first]?.isHidden == true && bench.view.panes[alone]?.dimmed == false)
        #expect(bench.view.model.splits.view(holding: first)?.sessions == [first, right], "the split is kept while another terminal shows")
        bench.view.step(1)
        #expect(bench.view.model.chosen == first && bench.view.shownSessions == [first, right])
        bench.view.step(1)
        #expect(bench.view.model.chosen == right)
    }

    @Test func aTerminalThatTakesTheKeysIsChosen() async throws {
        let (bench, first, _) = try await Self.bench()
        let right = try await Self.split(bench, .sideBySide)
        var told = 0
        bench.view.onChange = { told += 1 }
        let pane = try #require(bench.view.panes[first])
        bench.window.makeFirstResponder(pane.terminal)
        #expect(await Support.until(5) { bench.view.model.chosen == first }, "the terminal that took the keys was not chosen")
        #expect(told >= 1 && bench.view.panes[right]?.dimmed == true && pane.dimmed == false)
    }

    @Test func aTerminalThatGoesGivesItsSiblingItsRoomAndTheFocusGoesToTheMostRecent() async throws {
        let (bench, first, _) = try await Self.bench()
        let right = try await Self.split(bench, .sideBySide)
        let below = try await Self.split(bench, .stacked)
        bench.view.choose(first)
        bench.door.exit(first, saying: "exited(0)")
        #expect(await Support.until(10) { bench.view.panes[first] == nil }, "the exited shell's terminal stayed")
        #expect(bench.view.model.chosen == below && bench.view.model.shownSplit?.sessions == [right, below])
        bench.window.layoutIfNeeded()
        #expect(try Self.framesMatch(bench.view))
        bench.door.exit(right, saying: "exited(0)")
        #expect(await Support.until(10) { bench.view.panes[right] == nil }, "the exited shell's terminal stayed")
        bench.window.layoutIfNeeded()
        #expect(bench.view.model.splits.isEmpty && bench.view.shownSessions == [below])
        #expect(bench.view.panes[below]?.frame == bench.view.terminalRoom && bench.view.panes[below]?.dimmed == false)
        #expect(Support.found(SplitDivider.self, in: bench.view).isEmpty)
    }

    @Test func zoomShowsTheFocusedAloneAndTheKeysMoveFocusAndDividers() async throws {
        let (bench, first, beeps) = try await Self.bench()
        let right = try await Self.split(bench, .sideBySide)
        bench.view.zoomSplit()
        bench.window.layoutIfNeeded()
        #expect(bench.view.shownSessions == [right] && bench.view.panes[first]?.isHidden == true && bench.view.panes[right]?.frame == bench.view.terminalRoom)
        bench.view.zoomSplit()
        #expect(bench.view.shownSessions == [first, right])
        bench.view.selectSplit(.left)
        #expect(bench.view.model.chosen == first && beeps.count == 0)
        bench.view.selectSplit(.left)
        #expect(bench.view.model.chosen == first && beeps.count == 1)
        bench.window.layoutIfNeeded()
        let before = try #require(bench.view.panes[first]).frame.width
        bench.view.moveDivider(.right)
        bench.window.layoutIfNeeded()
        #expect(try #require(bench.view.panes[first]).frame.width == before + TerminalsView.dividerStep)
        bench.view.equalizeSplits()
        bench.window.layoutIfNeeded()
        #expect(try #require(bench.view.panes[first]).frame.width == before)
    }

    @Test func aSplitTooSmallIsRefusedWithTheBeepAndOnCloudOrAloneTheCommandsAreOff() async throws {
        let (bench, first, beeps) = try await Self.bench()
        bench.window.setContentSize(NSSize(width: 150, height: 600))
        bench.window.layoutIfNeeded()
        let before = bench.view.model
        bench.view.split(.sideBySide)
        #expect(beeps.count == 1 && bench.view.model == before && bench.view.panes.keys.sorted() == [first])
        #expect(bench.view.splitShown == .mac(panes: 1) && SplitCommand.zoom.off(bench.view.splitShown) == SplitCommand.aloneReason)
        bench.view.zoomSplit()
        #expect(beeps.count == 2)
    }

    @Test func theTerminalsMenuOffersSplitsAndZoomOnlyInASplit() async throws {
        let (bench, first, _) = try await Self.bench()
        let titles = { (session: String) in bench.view.menu(for: session).items.map { $0.isSeparatorItem ? "-" : $0.title } }
        #expect(titles(first) == ["Copy", "Paste", "Select all", "-", "Split right", "Split down", "-", "Close"])
        let right = try await Self.split(bench, .sideBySide)
        #expect(titles(first) == ["Copy", "Paste", "Select all", "-", "Split right", "Split down", "Zoom split", "-", "Close"])
        let menu = bench.view.menu(for: first)
        let down = try #require(menu.items.first { $0.title == TerminalsWords.splitDown })
        menu.performActionForItem(at: try #require(menu.items.firstIndex(of: down)))
        #expect(bench.view.model.shownSplit?.sessions.count == 3 && bench.view.model.shownSplit?.sessions.prefix(1) == [first])
        #expect(bench.view.model.shownSplit?.holds(right) == true)
    }

    @Test func theSplitIsKeptOnceItSettlesAndComesBackForLiveSessionsOnly() async throws {
        let (bench, first, _) = try await Self.bench()
        let right = try await Self.split(bench, .sideBySide)
        let below = try await Self.split(bench, .stacked)
        bench.view.choose(first)
        #expect(await Support.until(5) { TerminalsView.stored(in: bench.defaults)?.splits?.count == 1 }, "the split was never kept")
        let kept = try #require(TerminalsView.stored(in: bench.defaults))
        #expect(kept.chosen == first && kept.splits?.first?.layout.sessions == [first, right, below])
        let back = LocalTerminals.restored(kept, live: [first, below], home: TerminalsPlaceTests.home)
        #expect(back.chosen == first && back.splits.view(holding: first)?.sessions == [first, below] && back.order == [first, below])
        let none = LocalTerminals.restored(kept, live: [right], home: TerminalsPlaceTests.home)
        #expect(none.splits.isEmpty && none.chosen == right)
    }

    @Test func aRoomTooSmallFitsTheSplitWithoutChangingItsShares() async throws {
        let (bench, first, _) = try await Self.bench()
        _ = try await Self.split(bench, .sideBySide)
        bench.view.moveDivider(.right)
        bench.view.moveDivider(.right)
        let shares = try #require(bench.view.model.shownSplit).layout
        bench.window.setContentSize(NSSize(width: 230, height: 600))
        bench.window.layoutIfNeeded()
        #expect(bench.view.model.shownSplit?.layout == shares, "a small room changed the kept shares")
        let narrow = try #require(bench.view.panes[first]).frame.width
        bench.window.setContentSize(NSSize(width: 800, height: 600))
        bench.window.layoutIfNeeded()
        #expect(bench.view.model.shownSplit?.layout == shares && (bench.view.panes[first]?.frame.width ?? 0) > narrow)
        #expect(try Self.framesMatch(bench.view))
    }

    @Test func aKeptValueFromBeforeSplitsReadsAsNone() throws {
        let old = #"{"terminals":[{"session":"mac-a","folder":"/Users/uday","title":"","reported":""}],"chosen":"mac-a"}"#
        let kept = try JSONDecoder().decode(LocalTerminals.Kept.self, from: Data(old.utf8))
        #expect(kept.splits == nil && LocalTerminals.restored(kept, live: ["mac-a"], home: "/Users/uday").splits.isEmpty)
        let written = try String(decoding: JSONEncoder().encode(LocalTerminals.restored(kept, live: ["mac-a"], home: "/Users/uday").kept), as: UTF8.self)
        #expect(!written.contains("splits"))
    }

    @Test func theFilesBesideASplitLeaveItsLeastAcross() {
        let one = SplitLayout.pane("a"), two = SplitLayout.split(.sideBySide, ratio: 0.5, .pane("a"), .pane("b"))
        let three = SplitLayout.split(.sideBySide, ratio: 0.5, .pane("a"), .split(.sideBySide, ratio: 0.5, .pane("b"), .pane("c")))
        #expect(TerminalsView.splitLeast(one, least: 100) == ThreadDrawers.terminal.least)
        #expect(TerminalsView.splitLeast(three, least: 200) == 602 && TerminalsView.splitLeast(two, least: 400) == 801)
        #expect(TerminalsView.filesLaid(width: 900, chosen: 300, least: 801).floats)
    }
}
