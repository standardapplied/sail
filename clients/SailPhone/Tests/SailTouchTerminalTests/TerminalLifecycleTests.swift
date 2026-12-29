import SailKitTestSupport
import SailSurface
@testable import SailTouchTerminal
import SailVT
import Synchronization
import Testing
import UIKit

/// The cursor's blink, what a hidden view lets go, and when a tap may open a link.
@MainActor
@Suite(.serialized) struct TerminalLifecycleTests {
    /// A shown view holding the keys, a blinking block cursor drawn once.
    private func focused(_ cursor: String = "\u{1b}[1 q") async throws -> TerminalBench {
        let bench = try TerminalBench()
        bench.show(CGSize(width: 390, height: 600))
        bench.view.attach(bench.link)
        bench.view.input.sync {}
        bench.view.holdsKeys = true
        bench.view.blinkPeriod = 3600
        bench.link.output("prompt$ " + cursor)
        await bench.tick()
        return bench
    }

    @Test func aFocusedViewWithABlinkingCursorBlinksAndAnIdleBlinkWakesNoDisplayLink() async throws {
        let bench = try await focused()
        let view = bench.view
        try #require(view.framesDrawn == 1)
        view.updateBlink()
        #expect(view.isBlinking && view.cursorOn)
        await bench.settle()
        await bench.tick()
        let resumes = bench.clock.isPaused, drawn = view.framesDrawn
        try #require(resumes && view.pacer.isIdle)
        view.blinked()
        await bench.settle()
        await bench.tick()
        #expect(!view.cursorOn && view.isBlinking, "the next half is scheduled")
        #expect(bench.clock.isPaused == resumes && view.pacer.isIdle, "a blink draws one frame and leaves the link paused")
        #expect(view.framesDrawn >= drawn + 1)
    }

    @Test func reduceMotionASteadyCursorAndNoFocusAllStopTheBlinkWithTheCursorShown() async throws {
        let bench = try await focused()
        let view = bench.view
        view.updateBlink()
        view.blinked()
        try #require(!view.cursorOn)
        view.reduceMotion = { true }
        view.updateBlink()
        #expect(!view.isBlinking && view.cursorOn)
        view.reduceMotion = { false }
        view.updateBlink()
        #expect(view.isBlinking)
        view.holdsKeys = false
        view.updateBlink()
        #expect(!view.isBlinking && view.cursorOn)
        let steady = try await focused("\u{1b}[2 q")
        steady.view.updateBlink()
        #expect(!steady.view.isBlinking, "the program asked for a steady cursor")
    }

    @Test func composedTextAndAnEndedSessionStopTheBlink() async throws {
        let bench = try await focused()
        let view = bench.view
        view.updateBlink()
        view.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0))
        view.updateBlink()
        #expect(!view.isBlinking)
        view.unmarkText()
        view.inert = true
        view.updateBlink()
        #expect(!view.isBlinking)
    }

    @Test func aViewOutOfItsWindowLetsItsDrawingGoAfterAWhileAndMakesItAgainWhenShown() async throws {
        let bench = try await focused()
        let view = bench.view
        view.whileHidden.wait = { _ in }
        view.removeFromSuperview()
        #expect(await Turns.until { view.drawingLetGo }, "the drawing was never let go")
        #expect(view.drawingLetGo && !view.renderer.holdsAtlases && !view.isBlinking)
        bench.window.addSubview(view)
        view.layoutIfNeeded()
        #expect(!view.drawingLetGo)
        await bench.tick()
        #expect(view.renderer.holdsAtlases && view.visibleText.contains("prompt$"))
    }

    /// The wait is the test's to end: ended after the view shows again, it finds itself cancelled, so what it held off never runs.
    @Test func aViewShownAgainBeforeTheWaitIsOverKeepsItsDrawing() async throws {
        let bench = try await focused()
        let view = bench.view, waits = HeldWaits(), begun = Mutex(false), ended = Mutex<Bool?>(nil)
        view.whileHidden.wait = { length in
            begun.withLock { $0 = true }
            await waits.sleep(length)
            ended.withLock { $0 = Task.isCancelled }
        }
        view.removeFromSuperview()
        #expect(await Turns.until { begun.withLock { $0 } }, "hidden, it began no wait")
        bench.window.addSubview(view)
        await waits.end(KeptTerminals.drawingKept)
        #expect(await Turns.until { ended.withLock { $0 } != nil })
        await bench.settle()
        #expect(ended.withLock { $0 } == true, "shown again, its wait was not cancelled")
        #expect(!view.drawingLetGo && view.renderer.holdsAtlases)
    }

    @Test func anAppInTheBackgroundIsHiddenAndComesBackDrawingAtOnce() async throws {
        let bench = try await focused()
        let view = bench.view, app = Standing()
        view.inFront = { app.inFront }
        view.whileHidden.wait = { _ in }
        app.inFront = false
        bench.post(UIApplication.didEnterBackgroundNotification)
        #expect(await Turns.until { view.drawingLetGo }, "the drawing was never let go")
        #expect(view.drawingLetGo && bench.clock.isPaused && !view.isBlinking)
        bench.link.output("\r\nwhile away")
        app.inFront = true
        bench.post(UIApplication.didBecomeActiveNotification)
        #expect(!view.drawingLetGo && !bench.clock.isPaused)
        await bench.tick()
        #expect(view.visibleText.contains("while away"))
    }

    // MARK: Links

    private func linked() async throws -> (TerminalBench, CGPoint) {
        let bench = try TerminalBench()
        bench.show(CGSize(width: 390, height: 600))
        bench.view.attach(bench.link)
        bench.view.input.sync {}
        bench.link.output("see https://sail.example/a now")
        await bench.tick()
        return (bench, try #require(bench.view.cellOrigin(of: CellPoint(x: 10, y: 0))))
    }

    @Test func aTapOpensALinkOnlyOnceTheHistoryHasSettled() async throws {
        let (bench, point) = try await linked()
        let view = bench.view
        var opened: [URL] = [], clock = 100.0
        view.openURL = { opened.append($0) }
        view.now = { clock }
        view.finger.contentOffset.y -= 40
        view.tap(at: point)
        #expect(opened.isEmpty, "the tap is the finger stopping the scroll")
        clock = 100.2
        view.tap(at: point)
        #expect(opened.isEmpty)
        clock = 100.5
        view.tap(at: point)
        #expect(opened == [URL(string: "https://sail.example/a")!])
    }

    @Test func aTapWhileASelectionIsHeldOnlyLetsItGo() async throws {
        let (bench, point) = try await linked()
        let view = bench.view
        var opened: [URL] = []
        view.openURL = { opened.append($0) }
        #expect(bench.link.screen.select(.word(at: CellPoint(x: 1, y: 0))))
        view.tap(at: point)
        #expect(opened.isEmpty && !bench.link.screen.hasSelection)
        view.tap(at: point)
        #expect(opened.count == 1)
    }
}
