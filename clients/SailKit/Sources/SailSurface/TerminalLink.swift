import SailTerminal
import SailVT

/// What a terminal view draws from and types into: a ``TerminalSession``, or in tests a fake that
/// encodes through a real screen. Input calls may block while the host is slow to read, so the
/// view makes them on a queue of its own, never on the main thread.
public protocol TerminalLink: AnyObject, Sendable {
    var screen: Screen { get }
    /// Tells `listener`, on the thread that changed the screen, each time it changed, with when it
    /// took the output; nil stops new calls, while a call already begun may still finish.
    func onScreenChange(_ listener: (@Sendable (ContinuousClock.Instant) -> Void)?)
    var events: AsyncStream<SessionEvent> { get }
    /// How many outputs the screen has taken, a replay's and live alike (``SessionState/outputs``): what the first show counts by.
    var outputs: Int { get }
    func send(_ key: KeyInput)
    func paste(_ text: String, confirmed: Bool) -> PasteOutcome
    func send(_ mouse: MouseInput)
    func scroll(lines: Int, x: Double, y: Double)
    func setFocused(_ focused: Bool)
    func setPalette(_ palette: Palette) throws(ScreenError)
    func resize(_ size: GridSize) throws(ScreenError)
    func setCellPixels(width: Int, height: Int) throws(ScreenError)
}

extension TerminalSession: TerminalLink {
    public var outputs: Int {
        state.outputs
    }
}

extension CellMetrics {
    /// The grid a view of `pixels` asks its session for: what fits, and never more than a session
    /// takes (``TerminalSession/largestGrid``).
    public func sessionGrid(fitting pixels: PixelSize) -> GridSize {
        let fitted = grid(fitting: pixels)
        return GridSize(columns: min(fitted.columns, TerminalSession.largestGrid.columns), rows: min(fitted.rows, TerminalSession.largestGrid.rows))
    }
}

extension ScreenFrame {
    /// Whether a view that drew `last` owes the display this frame: its cells, cursor, colours or
    /// size are not `last`'s.
    public func isChanged(since last: ScreenFrame?) -> Bool {
        changed != .nothing || cursor != last?.cursor || colors != last?.colors || size != last?.size
    }
}
