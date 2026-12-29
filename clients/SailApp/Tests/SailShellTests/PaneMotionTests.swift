import AppKit
import Foundation
import SailControls
import SailDesign
import SailKitTestSupport
@testable import SailShell
import SailTerminal
import SailTerminalWire
import Testing

/// Panes moving beside this Mac's terminal (DESIGN-SYSTEM.md section 3.6, "Panels: lay out once, then move"), over a host the fake
/// door plays, in a window never ordered in whose motion is told it is seen: the Files coming and going, and the side panel moving the
/// main surface, each change the terminal's grid once, at the start of the motion, and the host hears one size for it; the panes move
/// by transforms on their layers, never by their frames.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) struct PaneMotionTests {
    typealias Bench = TerminalsPlaceTests.Bench

    /// Motion as a person sees it, not reduced.
    static func seen() -> Motion {
        let motion = Motion(reduced: false)
        motion.sees = { _ in true }
        return motion
    }

    /// The sizes the door has heard for `session` past the first `count`, the session's hold on a size passed on the test's clock.
    /// A key typed after the size arrived marks that every size sent before it has: the door reads a connection's frames in order.
    static func heard(_ bench: Bench, _ session: String, _ clock: HeldClock, after count: Int) async throws -> [TerminalSize] {
        let door = bench.door, pane = try #require(bench.view.panes[session])
        try #require(
            await Support.until(5) {
                clock.advance(by: TerminalSession.resizeHold)
                return door.resizes(of: session).count > count
            }, "no size was told"
        )
        let typed = door.typed(into: session).count
        pane.terminal.insertText(".", replacementRange: NSRange(location: NSNotFound, length: 0))
        try #require(await Support.until(5) { door.typed(into: session).count > typed }, "the key never arrived")
        return Array(door.resizes(of: session).dropFirst(count))
    }

    /// Files shown beside the terminal narrow it once, at once, and slide and fade in; put away, they widen it once, at once, and
    /// stay drawn lifted over it while they fade; each time the host hears one size, the terminal's.
    @Test func theFilesComingAndGoingResizeTheTerminalOnceEach() async throws {
        let bench = try Bench(), clock = HeldClock()
        bench.view.reconnectWait = { try await clock.sleep($0) }
        let session = try await TerminalsLifeTests.opened(1, in: bench)[0]
        let pane = try #require(bench.view.panes[session]), terminal = pane.terminal
        bench.view.wantsLayer = true
        bench.view.motion = Self.seen()
        if bench.view.filesShown { bench.view.toggleFiles() }
        bench.view.layoutSubtreeIfNeeded()
        _ = try await Self.heard(bench, session, clock, after: 0)
        let wide = try #require(terminal.grid), before = (grids: terminal.gridChanges, sizes: bench.door.resizes(of: session).count)

        bench.view.toggleFiles()
        let files = try #require(bench.view.macFiles)
        #expect(terminal.gridChanges == before.grids + 1, "the grid changed \(terminal.gridChanges - before.grids) times as the Files came")
        #expect(files.layer?.animation(forKey: Motion.slideKey) != nil && files.layer?.animation(forKey: Motion.fadeKey) != nil, "the Files did not slide in")
        let narrow = try #require(terminal.grid)
        #expect(narrow.columns < wide.columns)
        let first = try await Self.heard(bench, session, clock, after: before.sizes)
        #expect(first == [TerminalSize(columns: Int32(narrow.columns), rows: Int32(narrow.rows))], "the door heard \(first) for \(narrow)")

        let sizes = bench.door.resizes(of: session).count, grids = terminal.gridChanges
        bench.view.toggleFiles()
        #expect(terminal.gridChanges == grids + 1 && terminal.grid == wide, "the grid changed \(terminal.gridChanges - grids) times as the Files went")
        #expect(!bench.view.filesBeside && !files.isHidden && Motion.isLeaving(files) && files.layer?.zPosition == Motion.lifted, "the Files did not stay drawn as they left")
        let second = try await Self.heard(bench, session, clock, after: sizes)
        #expect(second == [TerminalSize(columns: Int32(wide.columns), rows: Int32(wide.rows))], "the door heard \(second) for \(wide)")

        bench.view.toggleFiles()
        #expect(!Motion.isLeaving(files) && !files.isHidden, "the Files shown again mid-leaving were left leaving")
    }

    /// ⌘\ moving the side panel lays the main surface out once at its new place, so the terminal's grid changes once, and its body
    /// glides from where it stood by the distance it moved, its header's leading group with it, while the header stands; the host
    /// hears one size.
    @Test func theSidePanelMovingResizesTheTerminalOnce() async throws {
        let bench = try Bench(), clock = HeldClock()
        bench.view.reconnectWait = { try await clock.sleep($0) }
        let session = try await TerminalsLifeTests.opened(1, in: bench)[0]
        let pane = try #require(bench.view.panes[session]), terminal = pane.terminal
        if bench.view.filesShown { bench.view.toggleFiles() }
        let panes = HostedPanes([bench.view]), window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 1000, height: 600))
        window.contentView = content
        content.addSubview(panes)
        panes.frame = NSRect(x: 232, y: 0, width: 768, height: 600)
        panes.layoutSubtreeIfNeeded()
        _ = try await Self.heard(bench, session, clock, after: 0)
        let narrow = try #require(terminal.grid), before = (grids: terminal.gridChanges, sizes: bench.door.resizes(of: session).count)
        let header = try TerminalsPlaceTests.header(bench.view), turns = header.leadGlide.turn

        panes.glideNext(opening: false, motion: Self.seen())
        panes.frame = NSRect(x: 0, y: 0, width: 1000, height: 600)
        panes.layoutSubtreeIfNeeded()
        let wide = try #require(terminal.grid)
        #expect(terminal.gridChanges == before.grids + 1 && wide.columns > narrow.columns, "the grid changed \(terminal.gridChanges - before.grids) times")
        let glide = try #require(pane.layer?.animation(forKey: Motion.slideKey) as? CABasicAnimation, "the body did not glide")
        #expect(glide.fromValue as? Double == 232 && glide.toValue as? Double == 0 && glide.duration == Look.Pane.sidePanel.exit)
        #expect(header.layer?.animation(forKey: Motion.slideKey) == nil && header.leadGlide.turn == turns + 1 && header.leadGlide.from == 232, "the header moved, or its lead stood")
        let heard = try await Self.heard(bench, session, clock, after: before.sizes)
        #expect(heard == [TerminalSize(columns: Int32(wide.columns), rows: Int32(wide.rows))], "the door heard \(heard) for \(wide)")
    }
}
