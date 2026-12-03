import SailDesign
import SailRenderer
import SailSurface
import SailTerminal
@testable import SailTouch
import SailVT
import Synchronization
import Testing
import UIKit

/// What a terminal view takes from, played over a real screen: what the view asks of its session
/// is kept in order.
final class RecordingLink: TerminalLink {
    enum Asked: Hashable, Sendable {
        case resize(GridSize), cell(Int, Int), scroll(Int), palette(Bool)
    }

    let screen: Screen
    let events: AsyncStream<SessionEvent>
    let tell: AsyncStream<SessionEvent>.Continuation
    private let asked = Mutex<[Asked]>([])
    private let taken = Mutex<(keys: [KeyInput], bytes: [UInt8], focus: [Bool])>(([], [], []))
    private let listener = Mutex<(@Sendable (ContinuousClock.Instant) -> Void)?>(nil)

    init() throws {
        screen = try Screen(size: GridSize(columns: 80, rows: 24), scrollbackBytes: 1 << 20, palette: .dark)
        (events, tell) = AsyncStream.makeStream(of: SessionEvent.self)
    }

    var all: [Asked] { asked.withLock { $0 } }
    /// The keys the view sent, the bytes they and its pastes encode to, and each focus it told.
    var keys: [KeyInput] { taken.withLock { $0.keys } }
    var bytes: [UInt8] { taken.withLock { $0.bytes } }
    var focus: [Bool] { taken.withLock { $0.focus } }
    var listened: Bool { listener.withLock { $0 != nil } }

    func output(_ text: String) {
        _ = screen.feed(Array(text.utf8))
        listener.withLock { $0 }?(.now)
    }

    func onScreenChange(_ listener: (@Sendable (ContinuousClock.Instant) -> Void)?) { self.listener.withLock { $0 = listener } }
    func send(_ key: KeyInput) {
        let encoded = screen.encode(key)
        taken.withLock {
            $0.keys.append(key)
            $0.bytes += encoded
        }
    }

    func paste(_ text: String, confirmed: Bool) -> PasteOutcome {
        let outcome = screen.paste(text, confirmed: confirmed)
        if case let .send(bytes) = outcome { taken.withLock { $0.bytes += bytes } }
        return outcome
    }

    func send(_: MouseInput) {}
    func scroll(lines: Int, x: Double, y: Double) {
        _ = screen.scroll(lines: lines, x: x, y: y)
        asked.withLock { $0.append(.scroll(lines)) }
    }

    func setFocused(_ focused: Bool) { taken.withLock { $0.focus.append(focused) } }
    func setPalette(_ palette: Palette) throws(ScreenError) {
        _ = try screen.setPalette(palette)
        asked.withLock { $0.append(.palette(palette.isDark)) }
    }

    func resize(_ size: GridSize) throws(ScreenError) {
        _ = try screen.resize(size)
        asked.withLock { $0.append(.resize(size)) }
    }

    func setCellPixels(width: Int, height: Int) throws(ScreenError) { asked.withLock { $0.append(.cell(width, height)) } }
}

@MainActor
final class HeldClock: FrameClock {
    var isPaused = true
    var ended = false
    func invalidate() { ended = true }
}

@MainActor
final class Standing {
    var inFront = true
}

/// A view, the link it draws and the window it stands in, made and let go inside one test on the
/// main thread: UIKit's objects are never released from the thread a suite's value is dropped on.
@MainActor
final class TerminalBench {
    let view: TerminalView
    let link: RecordingLink
    let clock = HeldClock()
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 600))

    init() throws {
        view = try TerminalView(fonts: TerminalFonts(directory: TouchTests.fonts))
        link = try RecordingLink()
        view.makeClock = { [clock] _ in clock }
        view.inFront = { true }
        view.translatesAutoresizingMaskIntoConstraints = true
    }

    /// The view in the window at `size`, laid out, what it asked of the session carried out.
    func show(_ size: CGSize) {
        view.frame = CGRect(origin: .zero, size: size)
        if view.superview == nil { window.addSubview(view) }
        view.layoutIfNeeded()
        view.input.sync {}
    }

    /// The whole cells of the view's font that fit `size`, worked out here and not by the view:
    /// its pixels, less the padding on both sides, divided by a cell's.
    func cells(in size: CGSize) -> GridSize {
        let metrics = view.metrics
        let across = Int((Double(size.width) * metrics.scale).rounded()) - 2 * metrics.padding.width
        let down = Int((Double(size.height) * metrics.scale).rounded()) - 2 * metrics.padding.height
        return GridSize(columns: across / metrics.width, rows: down / metrics.height)
    }

    func post(_ name: Notification.Name) {
        NotificationCenter.default.post(name: name, object: nil)
    }
}

/// The phone's terminal view without a display: what it asks of its session as its size changes
/// and a finger moves, and when it draws at all. What it draws is the goldens' and the drive's.
@MainActor
@Suite struct TerminalViewTests {
    @Test func theSessionIsToldTheCellAndTheGridThatFits() throws {
        let bench = try TerminalBench()
        bench.show(CGSize(width: 390, height: 600))
        bench.view.attach(bench.link)
        bench.view.input.sync {}
        let grid = bench.cells(in: CGSize(width: 390, height: 600))
        #expect(bench.link.all.first == .cell(bench.view.metrics.width, bench.view.metrics.height))
        #expect(Set(bench.link.all.dropFirst()) == [.resize(grid)])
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

    @Test func whatCameWhileTheAppWasBehindIsDrawnOnceTheAppIsActiveAndNotBefore() throws {
        let bench = try TerminalBench()
        let app = Standing()
        bench.view.inFront = { app.inFront }
        bench.show(CGSize(width: 390, height: 600))
        bench.view.attach(bench.link)
        bench.view.input.sync {}
        bench.link.output("in front\r\n")
        bench.view.refresh()
        try #require(bench.view.framesDrawn == 1 && bench.view.visibleText.contains("in front"), "the view was given nothing to draw on")
        app.inFront = false
        bench.post(UIApplication.didEnterBackgroundNotification)
        #expect(bench.clock.isPaused)
        bench.link.output("behind\r\n")
        bench.view.refresh()
        #expect(bench.clock.isPaused && bench.view.framesDrawn == 1 && !bench.view.visibleText.contains("behind"))
        bench.post(UIApplication.willEnterForegroundNotification)
        #expect(bench.clock.isPaused, "about to come forward the app is still behind")
        app.inFront = true
        bench.post(UIApplication.didBecomeActiveNotification)
        #expect(!bench.clock.isPaused)
        bench.view.refresh()
        #expect(bench.view.framesDrawn == 2 && bench.view.visibleText.contains("behind"))
    }

    @Test func outputThatComesWhileTheHistoryIsUnderAFingerDoesNotMoveWhatIsShown() throws {
        let bench = try TerminalBench()
        bench.show(CGSize(width: 390, height: 600))
        bench.view.attach(bench.link)
        bench.view.input.sync {}
        bench.link.output((1 ... 100).map { "line \($0)" }.joined(separator: "\r\n"))
        let line = Double(bench.view.metrics.height) / bench.view.metrics.scale
        bench.view.finger.contentOffset.y -= 10.5 * line
        bench.view.input.sync {}
        bench.view.refresh()
        let held = bench.view.visibleText
        try #require(held.contains("line 80") && !held.contains("line 100"), "the view was given nothing to draw on, or the history did not scroll")
        bench.link.output("\r\nwritten meanwhile")
        bench.view.refresh()
        #expect(bench.view.visibleText == held)
        bench.view.finger.contentOffset.y += 12 * line
        bench.view.input.sync {}
        bench.view.refresh()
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
}

/// The banner: quiet for what is under way, in its tone for what is wrong, one thing to press.
@MainActor
@Suite struct TouchBannerTests {
    @Test func itSaysOneLineInItsToneAndOffersOneThing() throws {
        let banner = TouchBanner(type: try TouchType(directory: TouchTests.fonts))
        #expect(banner.said == nil && banner.isHidden)
        var pressed = 0
        banner.show("Reconnecting to harbor · dock…", offer: "Reconnect Now") { pressed += 1 }
        #expect(banner.said == "Reconnecting to harbor · dock…" && banner.button.title == "Reconnect Now" && !banner.button.isHidden)
        banner.button.sendActions(for: .touchUpInside)
        #expect(pressed == 1)
        banner.show("The workspace stopped.", tone: .warning)
        banner.button.sendActions(for: .touchUpInside)
        #expect(pressed == 1 && banner.button.isHidden && banner.said == "The workspace stopped.")
        banner.hide()
        #expect(banner.said == nil)
    }
}
