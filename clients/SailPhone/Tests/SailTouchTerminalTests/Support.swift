import Foundation
import SailRenderer
import SailSurface
import SailTerminal
@testable import SailTouchTerminal
import SailVT
import Synchronization
import UIKit

enum Fixtures {
    /// The app's own fonts, where `ci/bundle` copies them from.
    static let fonts = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "SailApp/Fonts")
}

/// What a terminal view takes from, played over a real screen: what the view asks of its session is kept in order.
final class RecordingLink: TerminalLink {
    enum Asked: Hashable, Sendable {
        case resize(GridSize), cell(Int, Int), scroll(Int), palette(Bool)
    }

    let screen: Screen
    let events: AsyncStream<SessionEvent>
    let tell: AsyncStream<SessionEvent>.Continuation
    private let asked = Mutex<[Asked]>([])
    private let taken = Mutex<(keys: [KeyInput], bytes: [UInt8], focus: [Bool])>(([], [], []))
    private let listener = Relay<ContinuousClock.Instant>()
    private let fed = Mutex(0)

    init() throws {
        screen = try Screen(size: GridSize(columns: 80, rows: 24), scrollbackBytes: 1 << 20, palette: .dark)
        (events, tell) = AsyncStream.makeStream(of: SessionEvent.self)
    }

    var all: [Asked] { asked.withLock { $0 } }
    /// The keys the view sent, the bytes they and its pastes encode to, and each focus it told.
    var keys: [KeyInput] { taken.withLock { $0.keys } }
    var bytes: [UInt8] { taken.withLock { $0.bytes } }
    var focus: [Bool] { taken.withLock { $0.focus } }
    var listened: Bool { listener.isSet }

    var outputs: Int { fed.withLock { $0 } }

    func output(_ text: String) {
        _ = screen.feed(Array(text.utf8))
        fed.withLock { $0 += 1 }
        listener(.now)
    }

    func onScreenChange(_ listener: (@Sendable (ContinuousClock.Instant) -> Void)?) { self.listener.set(listener) }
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

/// A view, the link it draws and the window it stands in, made and let go inside one test on the main thread: UIKit's objects are
/// never released from the thread a suite's value is dropped on.
@MainActor
final class TerminalBench {
    let view: TerminalView
    let link: RecordingLink
    let clock = HeldClock()
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 600))

    init() throws {
        view = try TerminalView(fonts: TerminalFonts(directory: Fixtures.fonts))
        link = try RecordingLink()
        view.makeClock = { [clock] _ in clock }
        view.inFront = { true }
    }

    /// The view in the window at `size`, laid out, what it asked of the session carried out.
    func show(_ size: CGSize) {
        view.frame = CGRect(origin: .zero, size: size)
        if view.superview == nil { window.addSubview(view) }
        view.layoutIfNeeded()
        view.input.sync {}
    }

    /// The whole cells of the view's font that fit `size`, worked out here and not by the view: its pixels, less the padding on
    /// both sides, divided by a cell's.
    func cells(in size: CGSize) -> GridSize {
        let metrics = view.metrics
        let across = Int((Double(size.width) * metrics.scale).rounded()) - 2 * metrics.padding.width
        let down = Int((Double(size.height) * metrics.scale).rounded()) - 2 * metrics.padding.height
        return GridSize(columns: across / metrics.width, rows: down / metrics.height)
    }

    func post(_ name: Notification.Name) {
        NotificationCenter.default.post(name: name, object: nil)
    }

    /// One display refresh, and the frame drawn on the arrival of the drawable it asked for off the main thread. It waits for the
    /// arrival itself, not for a time: the main queue may be busy with other suites for as long as they take.
    func tick() async {
        view.input.sync {}
        view.refresh()
        while view.isAwaitingDrawable {
            await withCheckedContinuation { continuation in view.onArrival = { continuation.resume() } }
        }
        view.onArrival = nil
    }

    /// Waits for every hop the view made to the main actor from its input queue.
    func settle() async {
        view.input.sync {}
        await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
    }
}
