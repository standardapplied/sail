import SailKitTestSupport
import SailDesign
import SailRenderer
import SailSurface
import SailTerminal
@testable import SailTouchTerminal
import SailVT
import Testing
import UIKit

/// The phone's terminal view without a display: what it asks of its session as its size changes and a finger moves, and when it
/// draws at all. What it draws is the goldens' and the drive's.
@MainActor
@Suite(.serialized) struct TerminalViewTests {
    @Test func theSessionIsToldTheCellAndTheGridThatFits() throws {
        let bench = try TerminalBench()
        bench.show(CGSize(width: 390, height: 600))
        bench.view.attach(bench.link)
        bench.view.input.sync {}
        let grid = bench.cells(in: CGSize(width: 390, height: 600))
        #expect(bench.link.all.first == .cell(bench.view.metrics.width, bench.view.metrics.height))
        #expect(bench.link.all.contains(.resize(grid)))
        #expect(bench.view.grid == grid && bench.view.fits == grid)
        #expect((44 ... 50).contains(grid.columns) && (28 ... 40).contains(grid.rows), "13 pt cells in 390 by 600 points: \(grid)")
        #expect(bench.link.listened)
    }

    @Test func aSizeThatChangesIsToldEachTimeSoTheSessionsHoldCountsFromTheLast() throws {
        let bench = try TerminalBench()
        bench.show(CGSize(width: 390, height: 600))
        bench.view.attach(bench.link)
        bench.view.input.sync {}
        let before = bench.link.all.count
        bench.view.setNeedsLayout()
        bench.show(CGSize(width: 390, height: 600))
        bench.show(CGSize(width: 600, height: 390))
        let upright = bench.cells(in: CGSize(width: 390, height: 600)), side = bench.cells(in: CGSize(width: 600, height: 390))
        #expect(bench.link.all.dropFirst(before) == [.resize(upright), .resize(side)])
        #expect(side.columns > upright.columns && side.rows < upright.rows && bench.view.grid == side)
    }

    /// The keyboard moves under a view that keeps its size: the layer keeps its drawable size, the grid is fitted once, from the
    /// keyboard's end frame, and the session is told that one size; the keyboard put away gives the first grid back.
    @Test func aKeyboardTransitionResizesNoLayerAndFitsTheGridOnceAboveTheKeyboard() throws {
        let bench = try TerminalBench()
        bench.show(CGSize(width: 390, height: 600))
        bench.view.attach(bench.link)
        bench.view.input.sync {}
        let full = bench.view.grid
        let (sets, resizes, told) = (bench.view.drawableSizeSets, bench.view.gridResizes, bench.link.all.count)
        bench.view.keyboardTop = { _ in 350 }
        bench.view.setNeedsLayout()
        bench.view.layoutIfNeeded()
        bench.view.input.sync {}
        let above = bench.cells(in: CGSize(width: 390, height: 350))
        #expect(bench.view.drawableSizeSets == sets, "the keyboard resized the layer")
        #expect(bench.view.gridResizes - resizes <= 1 && bench.view.grid == above && above.rows < full?.rows ?? 0)
        #expect(bench.link.all.dropFirst(told).filter { if case .resize = $0 { true } else { false } } == [.resize(above)])
        #expect(bench.view.covered == 250 && bench.view.bounds.height == 600)
        bench.view.keyboardTop = { _ in 600 }
        bench.view.setNeedsLayout()
        bench.view.layoutIfNeeded()
        #expect(bench.view.grid == full && bench.view.drawableSizeSets == sets)
    }

    @Test func aKeyboardAskedForEarlyIsTakenAsSoonAsTheViewStandsInAWindowWithASession() throws {
        let bench = try TerminalBench()
        bench.view.takesKeysOnceAble = true
        bench.show(CGSize(width: 390, height: 600))
        #expect(!bench.view.isFirstResponder, "it has no session to type into yet")
        bench.view.attach(bench.link)
        #expect(bench.view.isFirstResponder && !bench.view.takesKeysOnceAble)
        _ = bench.view.resignFirstResponder()
        bench.view.attach(bench.link)
        #expect(!bench.view.isFirstResponder, "the keyboard is owed once")
    }

    @Test func aBellIsFeltOnlyOnScreenAndNoCloserThanItsRestToTheLastFelt() {
        var bell = BellRule()
        let rest = Look.Timing.bellRest
        let felt = [(10.0, false), (10, true), (10.4, true), (10 + rest - 0.01, true), (10 + rest, true), (11.5, false), (12, true)].map { bell.rings(at: $0.0, shown: $0.1) }
        #expect(felt == [false, true, false, false, true, false, true], "none behind another page; one on screen; a program ringing over and over, once in a rest")
        #expect(bell.felt == 12, "one not felt does not push the next away")
    }

    /// The system saying where the keyboard will end is what fits the grid: the view lays itself out for it, with the keys; and a
    /// keyboard up for another view (a composer elsewhere, while this terminal is kept) covers none of this one's cells.
    @Test func theKeyboardSayingWhereItEndsFitsTheGridOnlyWhileTheViewHasTheKeys() throws {
        let bench = try TerminalBench()
        bench.show(CGSize(width: 390, height: 600))
        bench.view.attach(bench.link)
        bench.view.input.sync {}
        let full = try #require(bench.view.grid), screen = try #require(bench.view.window?.screen)
        let top = bench.view.convert(CGPoint(x: 0, y: 350), to: screen.coordinateSpace).y
        let end = CGRect(x: 0, y: top, width: screen.bounds.width, height: screen.bounds.height - top)
        let moves = { NotificationCenter.default.post(name: UIResponder.keyboardWillChangeFrameNotification, object: nil, userInfo: [UIResponder.keyboardFrameEndUserInfoKey: NSValue(cgRect: end)]) }
        moves()
        bench.view.layoutIfNeeded()
        #expect(bench.view.covered == 0 && bench.view.grid == full, "another view's keyboard covered this one's cells")
        try #require(bench.view.becomeFirstResponder(), "the view did not take the keys")
        moves()
        bench.view.layoutIfNeeded()
        bench.view.input.sync {}
        #expect(bench.view.covered == 250 && bench.view.grid == bench.cells(in: CGSize(width: 390, height: 350)), "covered \(bench.view.covered)")
        _ = bench.view.resignFirstResponder()
        bench.view.layoutIfNeeded()
        bench.view.input.sync {}
        #expect(bench.view.covered == 0 && bench.view.grid == full)
    }

    /// The keyboard's bar of suggested words comes and goes as words are slid or picked, a little taller, then back (seen on a phone,
    /// 22 Dec: 345 to 372 points and back within three seconds). The grid takes the taller keyboard once and keeps it, so the program
    /// is not told a new size with every word; a keyboard that goes, or shrinks by a row of keys or more, gives the rows back.
    @Test func aKeyboardALittleShorterWhereItStandsKeepsTheGrid() throws {
        let bench = try TerminalBench()
        bench.show(CGSize(width: 390, height: 600))
        bench.view.attach(bench.link)
        bench.view.input.sync {}
        let screen = try #require(bench.view.window?.screen)
        let moves = { (viewTop: CGFloat) in
            let top = bench.view.convert(CGPoint(x: 0, y: viewTop), to: screen.coordinateSpace).y
            let end = CGRect(x: 0, y: top, width: screen.bounds.width, height: screen.bounds.height - top)
            NotificationCenter.default.post(name: UIResponder.keyboardWillChangeFrameNotification, object: nil, userInfo: [UIResponder.keyboardFrameEndUserInfoKey: NSValue(cgRect: end)])
            bench.view.layoutIfNeeded()
            bench.view.input.sync {}
        }
        try #require(bench.view.becomeFirstResponder(), "the view did not take the keys")
        moves(350)
        #expect(bench.view.covered == 250)
        moves(323)
        let withBar = try #require(bench.view.grid)
        #expect(bench.view.covered == 277 && withBar == bench.cells(in: CGSize(width: 390, height: 323)), "the bar's rows were not given up")
        let resizes = bench.view.gridResizes
        moves(350)
        moves(323)
        moves(350)
        #expect(bench.view.covered == 277 && bench.view.grid == withBar && bench.view.gridResizes == resizes, "the grid followed the bar")
        moves(323 + 2 * KeyRow.height)
        #expect(abs(bench.view.covered - (277 - 2 * KeyRow.height)) < 0.5, "a keyboard two rows of keys shorter kept its rows: covered \(bench.view.covered)")
        moves(600)
        #expect(bench.view.covered == 0)
    }

    /// Without a keyboard, or with a hardware keyboard that shows nothing, the guide is at the view's foot and the whole view is the
    /// grid; with only the key row it is the row's top, and the cursor's row is above it.
    @Test func aKeyRowAloneCoversOnlyItsOwnHeight() throws {
        let bench = try TerminalBench()
        bench.show(CGSize(width: 390, height: 600))
        bench.view.attach(bench.link)
        bench.view.input.sync {}
        #expect(bench.view.covered == 0)
        bench.view.keyboardTop = { _ in 556 }
        bench.view.setNeedsLayout()
        bench.view.layoutIfNeeded()
        #expect(bench.view.covered == 44 && bench.view.grid == bench.cells(in: CGSize(width: 390, height: 556)))
    }

    /// A size the layer really changes to (a rotation) is drawn for in the layout pass that changes it, in its transaction, on a
    /// drawable of the new size: no pixel the layer holds is scaled, and it never eases its bounds, position or contents.
    @Test func aRotationDrawsOneFrameInTheTransactionThatChangesTheLayer() async throws {
        let bench = try TerminalBench()
        bench.show(CGSize(width: 390, height: 600))
        bench.view.attach(bench.link)
        bench.link.output("hello")
        await bench.tick()
        #expect(await Turns.until { bench.view.renderer.isIdle }, "the renderer never finished")
        let layer = bench.view.layer
        #expect(layer.contentsGravity == .topLeft)
        for key in ["bounds", "position", "contents"] { #expect(bench.view.action(for: layer, forKey: key) is NSNull, "\(key) eases") }
        let (frames, sets, thrown) = (bench.view.framesDrawn, bench.view.drawableSizeSets, bench.view.drawablesThrownForSize)
        bench.show(CGSize(width: 600, height: 390))
        let metalLayer = try #require(layer as? CAMetalLayer)
        #expect(bench.view.drawableSizeSets == sets + 1 && bench.view.transactionFrames == 1)
        #expect(bench.view.framesDrawn == frames + 1 && bench.view.drawablesThrownForSize == thrown)
        #expect(!metalLayer.presentsWithTransaction && bench.view.transactionWait < 1)
        bench.show(CGSize(width: 390, height: 600))
        #expect(bench.view.transactionFrames == 1, "a second size change before a refresh drew in a transaction too")
    }

    /// Main never waits for a drawable: with an ask for one under way (its thread held here), a new size draws nothing in its
    /// transaction and the frame is owed to the next refresh.
    @Test func aSizeChangeWhileADrawableIsAskedForDrawsNothingAndWaitsForNothing() async throws {
        let bench = try TerminalBench()
        bench.show(CGSize(width: 390, height: 600))
        bench.view.attach(bench.link)
        bench.link.output("hello")
        await bench.tick()
        #expect(await Turns.until { bench.view.renderer.isIdle }, "the renderer never finished")
        let gate = DispatchSemaphore(value: 0)
        bench.view.nextDrawable = { layer in
            gate.wait()
            return layer.nextDrawable()
        }
        bench.view.needFrame()
        bench.view.refresh()
        #expect(bench.view.isAwaitingDrawable)
        let frames = bench.view.framesDrawn
        bench.show(CGSize(width: 600, height: 390))
        #expect(bench.view.transactionFrames == 0 && bench.view.framesDrawn == frames)
        await withCheckedContinuation { continuation in
            bench.view.onArrival = { continuation.resume() }
            gate.signal()
        }
        bench.view.onArrival = nil
    }

    @Test func aFingerScrollsWholeLinesTheWayItMoves() throws {
        let bench = try TerminalBench()
        bench.show(CGSize(width: 390, height: 600))
        bench.view.attach(bench.link)
        bench.view.input.sync {}
        let line = Double(bench.view.metrics.height) / bench.view.metrics.scale, before = bench.link.all.count
        bench.view.finger.contentOffset.y -= 0.6 * line
        bench.view.input.sync {}
        #expect(bench.link.all.count == before)
        bench.view.finger.contentOffset.y -= 2.6 * line
        bench.view.input.sync {}
        #expect(bench.link.all.dropFirst(before) == [.scroll(-3)])
        bench.view.finger.contentOffset.y += 4.3 * line
        bench.view.input.sync {}
        #expect(bench.link.all.dropFirst(before) == [.scroll(-3), .scroll(4)])
    }

    @Test func theFingersScrollRestsInTheMiddleOfItsReachAndTellsNothingByResting() throws {
        let bench = try TerminalBench()
        bench.show(CGSize(width: 390, height: 600))
        bench.view.attach(bench.link)
        bench.view.input.sync {}
        let before = bench.link.all.count
        bench.view.finger.contentOffset.y -= 500
        bench.view.scrollViewDidEndDecelerating(bench.view.finger)
        bench.view.input.sync {}
        #expect(bench.view.finger.contentOffset.y == TerminalView.reach && bench.view.finger.frame == bench.view.bounds)
        #expect(bench.link.all.dropFirst(before).count == 1)
        #expect(!bench.view.finger.bounces && !bench.view.finger.scrollsToTop && !bench.view.finger.showsVerticalScrollIndicator)
        #expect(bench.view.finger.keyboardDismissMode == .none, "a finger on the history never drags the keyboard: the program would hear a size for every pause on the way")
    }

    @Test func whatCameWhileTheAppWasBehindIsDrawnOnceTheAppIsActiveAndNotBefore() async throws {
        let bench = try TerminalBench()
        let app = Standing()
        bench.view.inFront = { app.inFront }
        bench.show(CGSize(width: 390, height: 600))
        bench.view.attach(bench.link)
        bench.view.input.sync {}
        bench.link.output("in front\r\n")
        await bench.tick()
        try #require(bench.view.framesDrawn == 1 && bench.view.visibleText.contains("in front"), "the view was given nothing to draw on")
        app.inFront = false
        bench.post(UIApplication.didEnterBackgroundNotification)
        #expect(bench.clock.isPaused)
        bench.link.output("behind\r\n")
        await bench.tick()
        #expect(bench.clock.isPaused && bench.view.framesDrawn == 1 && !bench.view.visibleText.contains("behind"))
        bench.post(UIApplication.willEnterForegroundNotification)
        #expect(bench.clock.isPaused, "about to come forward the app is still behind")
        app.inFront = true
        bench.post(UIApplication.didBecomeActiveNotification)
        #expect(!bench.clock.isPaused)
        await bench.tick()
        #expect(bench.view.framesDrawn == 2 && bench.view.visibleText.contains("behind"))
    }

    @Test func outputThatComesWhileTheHistoryIsUnderAFingerDoesNotMoveWhatIsShown() async throws {
        let bench = try TerminalBench()
        bench.show(CGSize(width: 390, height: 600))
        bench.view.attach(bench.link)
        bench.view.input.sync {}
        bench.link.output((1 ... 100).map { "line \($0)" }.joined(separator: "\r\n"))
        let line = Double(bench.view.metrics.height) / bench.view.metrics.scale
        bench.view.finger.contentOffset.y -= 10.5 * line
        await bench.tick()
        let held = bench.view.visibleText
        try #require(held.contains("line 80") && !held.contains("line 100"), "the view was given nothing to draw on, or the history did not scroll")
        bench.link.output("\r\nwritten meanwhile")
        await bench.tick()
        #expect(bench.view.visibleText == held)
        bench.view.finger.contentOffset.y += 12 * line
        await bench.tick()
        #expect(bench.view.visibleText.contains("written meanwhile"))
    }

    @Test func outOfAWindowItsClockIsEnded() throws {
        let bench = try TerminalBench()
        bench.show(CGSize(width: 390, height: 600))
        #expect(!bench.clock.ended)
        bench.view.removeFromSuperview()
        #expect(bench.clock.ended && bench.view.pacer.records.map(\.change) == [.start, .stop] && bench.view.pacer.records.allSatisfy(\.onMainThread))
    }

    @Test func aLookChangeRecoloursTheScreenAndALinkLetGoIsNoLongerHeard() throws {
        let bench = try TerminalBench()
        bench.show(CGSize(width: 390, height: 600))
        bench.view.attach(bench.link)
        bench.view.recolour(Look.light.palette)
        bench.view.input.sync {}
        #expect(bench.link.all.last == .palette(false))
        bench.view.detach()
        #expect(!bench.link.listened)
    }

    @Test func anOldViewLettingGoDoesNotSilenceTheViewThatCameToTheSameLink() throws {
        let bench = try TerminalBench()
        bench.show(CGSize(width: 390, height: 600))
        bench.view.attach(bench.link)
        let newer = try TerminalView(fonts: TerminalFonts(directory: Fixtures.fonts))
        newer.makeClock = { [clock = bench.clock] _ in clock }
        newer.inFront = { true }
        newer.attach(bench.link)
        bench.view.detach()
        #expect(bench.link.listened, "the newer view still hears the screen")
        newer.detach()
        #expect(!bench.link.listened, "and lets go of it when it is the one to")
    }

    @Test func attachingPutsTheScreenInTheLooksColoursFirst() throws {
        let bench = try TerminalBench()
        bench.window.overrideUserInterfaceStyle = .light
        bench.show(CGSize(width: 390, height: 600))
        bench.view.attach(bench.link)
        bench.view.input.sync {}
        #expect(bench.link.all.contains(.palette(false)))
    }

    /// A pinch steps the ladder one size at a time, never past its ends, and tells its owner so the size is kept.
    @Test func theFontStepsThroughTheLadderAndTheSessionIsToldTheNewCell() throws {
        let bench = try TerminalBench()
        bench.show(CGSize(width: 390, height: 600))
        bench.view.attach(bench.link)
        bench.view.input.sync {}
        var told: [Double] = []
        bench.view.onFontSize = { told.append($0) }
        let before = bench.view.grid, cell = bench.view.metrics.width
        bench.view.setFontSize(FontLadder.larger(than: bench.view.fontPoints))
        bench.view.layoutIfNeeded()
        bench.view.input.sync {}
        #expect(bench.view.fontPoints == 14 && bench.view.metrics.width > cell)
        #expect(bench.link.all.contains(.cell(bench.view.metrics.width, bench.view.metrics.height)))
        #expect(try #require(bench.view.grid).columns < #require(before).columns)
        bench.view.setFontSize(1000)
        #expect(bench.view.fontPoints == FontLadder.sizes.last)
        bench.view.setFontSize(1)
        #expect(bench.view.fontPoints == FontLadder.sizes.first && told.isEmpty, "only a pinch tells its owner")
    }

    @Test func aTapOnAWebAddressOpensItAndAnyOtherTapTakesTheKeys() async throws {
        let bench = try TerminalBench()
        bench.show(CGSize(width: 390, height: 600))
        bench.view.attach(bench.link)
        bench.view.input.sync {}
        bench.link.output("docs: https://sail.example/guide.\r\nplain words")
        await bench.tick()
        var opened: [URL] = [], taps = 0
        bench.view.openURL = { opened.append($0) }
        bench.view.onTap = { taps += 1 }
        let link = try #require(bench.view.cellOrigin(of: CellPoint(x: 12, y: 0)))
        bench.view.tap(at: link)
        #expect(opened == [URL(string: "https://sail.example/guide")!] && taps == 0)
        bench.view.tap(at: try #require(bench.view.cellOrigin(of: CellPoint(x: 2, y: 1))))
        #expect(opened.count == 1 && taps == 1)
    }

    @Test func aProgramsBellAndClipboardWriteReachThePhone() async throws {
        let bench = try TerminalBench()
        bench.show(CGSize(width: 390, height: 600))
        bench.view.pasteboard = UIPasteboard.withUniqueName()
        let (seen, tell) = AsyncStream.makeStream(of: SessionEvent.self)
        bench.view.onEvent = { tell.yield($0) }
        bench.view.attach(bench.link)
        bench.link.tell.yield(.screen(.clipboardWrite("copied by the program")))
        bench.link.tell.yield(.phase(.attached))
        var events = seen.makeAsyncIterator()
        let told = [await events.next(), await events.next()]
        #expect(bench.view.pasteboard.string == "copied by the program")
        #expect(told == [.screen(.clipboardWrite("copied by the program")), .phase(.attached)])
    }
}

extension TerminalView {
    /// The middle of a cell, in the view's points.
    func cellOrigin(of cell: CellPoint) -> CGPoint? {
        let origin = metrics.origin(of: cell)
        return CGPoint(x: (Double(origin.x) + Double(metrics.width) / 2) / metrics.scale, y: (Double(origin.y) + Double(metrics.height) / 2) / metrics.scale)
    }
}
