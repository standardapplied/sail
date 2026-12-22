import SailSurface
import SailTerminal
import SailVT
import Synchronization

/// A session link whose events the app reads for as long as it holds the session, whatever shows it: a session's events are one stream
/// that one reader takes, and the terminal view that draws it is not that reader (it comes and goes with the screen). So this reads
/// them, tells `heard` each in order (the phase a connection reaches, the program in front, the folder), and gives the view that
/// attaches its own stream of the same, so a screen that returns to a kept session already knows where its connection stands, with no
/// polling.
final class ObservedLink: SessionLink, @unchecked Sendable {
    private let base: any SessionLink
    private let viewer = Mutex<AsyncStream<SessionEvent>.Continuation?>(nil)
    private var pump: Task<Void, Never>?

    init(_ base: any SessionLink, heard: @escaping @MainActor @Sendable (SessionEvent) -> Void) {
        self.base = base
        let events = base.events
        pump = Task.detached { [weak self] in
            for await event in events {
                await heard(event)
                _ = self?.viewer.withLock { $0?.yield(event) }
            }
            self?.viewer.withLock { $0?.finish() }
        }
    }

    deinit {
        pump?.cancel()
    }

    var events: AsyncStream<SessionEvent> {
        let (stream, continuation) = AsyncStream.makeStream(of: SessionEvent.self, bufferingPolicy: .bufferingNewest(64))
        viewer.withLock { held in
            held?.finish()
            held = continuation
        }
        return stream
    }

    var screen: Screen { base.screen }
    var phase: SessionPhase { base.phase }
    var outputs: Int { base.outputs }
    func start() { base.start() }
    func setShown(_ shown: Bool) { base.setShown(shown) }
    func reconnectNow() { base.reconnectNow() }
    func detach() { base.detach() }
    func endAtHost() async -> EndOutcome { await base.endAtHost() }
    func onScreenChange(_ listener: (@Sendable (ContinuousClock.Instant) -> Void)?) { base.onScreenChange(listener) }
    func send(_ key: KeyInput) { base.send(key) }
    func paste(_ text: String, confirmed: Bool) -> PasteOutcome { base.paste(text, confirmed: confirmed) }
    func send(_ mouse: MouseInput) { base.send(mouse) }
    func scroll(lines: Int, x: Double, y: Double) { base.scroll(lines: lines, x: x, y: y) }
    func setFocused(_ focused: Bool) { base.setFocused(focused) }
    func setPalette(_ palette: Palette) throws(ScreenError) { try base.setPalette(palette) }
    func resize(_ size: GridSize) throws(ScreenError) { try base.resize(size) }
    func setCellPixels(width: Int, height: Int) throws(ScreenError) { try base.setCellPixels(width: width, height: height) }
}
