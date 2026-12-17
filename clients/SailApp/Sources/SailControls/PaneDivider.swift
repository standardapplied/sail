import AppKit
import SailLook

/// The divider every pane is resized by (DESIGN-SYSTEM.md section 4.5): a crisp 1 pt line in the separator ink down its middle, or
/// none where the pane beside it draws its own (`lined` off), on an invisible strip ``DividerMeasure/hit`` wide that takes the
/// pointer and shows the left-right resize cursor. Its owner lays it centred on the pane's edge and says where the pane stands now
/// (``width``); a drag from there hands the owner the width the pointer makes (``onResize``), live, from the drag's start
/// (``PaneWidth/dragged(from:by:edge:rightToLeft:)``), mirrored right to left, and keeps it for this person on this Mac as the drag
/// ends; a double-click forgets it and hands back the standard. Its line is its layer's colour, so a change of look paints nothing
/// and lays nothing out. VoiceOver reads it as a splitter whose value is the pane's width, and its increment and decrement nudge it;
/// it never takes the keys, so a click on it leaves them where they were, and the arrow keys do not move it.
@MainActor
public final class PaneDivider: NSView {
    /// Leaving with its pane (``Motion/show(_:_:leaving:)``), it takes no pointer: the room it stood on is its neighbour's already.
    override public func hitTest(_ point: NSPoint) -> NSView? {
        Motion.isLeaving(self) ? nil : super.hitTest(point)
    }

    public let remembered: RememberedWidth
    public let edge: PaneWidth.Edge
    /// Where the pane stands now, which a drag starts from.
    public var width: @MainActor () -> Double = { 0 }
    /// The width a drag, a nudge or a double-click makes: the owner takes it and lays itself again.
    public var onResize: @MainActor (Double) -> Void = { _ in }
    public var look: Look {
        didSet { line.layer?.backgroundColor = NSColor(look.separator).cgColor }
    }

    private let line = NSView()
    private var drag: (start: Double, from: Double, now: Double)?

    public init(_ remembered: RememberedWidth, edge: PaneWidth.Edge, lined: Bool = true, label: String, look: Look) {
        self.remembered = remembered
        self.edge = edge
        self.look = look
        super.init(frame: .zero)
        line.wantsLayer = true
        line.layer?.backgroundColor = NSColor(look.separator).cgColor
        line.isHidden = !lined
        addSubview(line)
        setAccessibilityElement(true)
        setAccessibilityRole(.splitter)
        setAccessibilityLabel(label)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        nil
    }

    override public var isFlipped: Bool {
        true
    }

    /// The strip it takes the pointer over: `x`, where its line stands, the strip centred on it, `height` tall.
    public static func strip(at x: Double, height: Double) -> NSRect {
        NSRect(x: x - DividerMeasure.hit / 2, y: 0, width: DividerMeasure.hit, height: height)
    }

    override public func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        let laid = NSRect(x: (Double(bounds.width) - DividerMeasure.line) / 2, y: 0, width: DividerMeasure.line, height: Double(bounds.height))
        if line.frame != laid { line.frame = laid }
    }

    override public func resetCursorRects() {
        addCursorRect(bounds, cursor: .resizeLeftRight)
    }

    /// It moves no window, standing in none's title bar.
    override public var mouseDownCanMoveWindow: Bool {
        false
    }

    override public func mouseDown(with event: NSEvent) {
        guard event.clickCount < 2 else { return reset() }
        let from = width()
        drag = (Double(event.locationInWindow.x), from, from)
    }

    override public func mouseDragged(with event: NSEvent) {
        guard let held = drag else { return }
        let now = remembered.span.dragged(from: held.from, by: Double(event.locationInWindow.x) - held.start, edge: edge, rightToLeft: userInterfaceLayoutDirection == .rightToLeft)
        drag?.now = now
        if now != held.now { onResize(now) }
    }

    override public func mouseUp(with _: NSEvent) {
        guard let held = drag else { return }
        drag = nil
        if held.now != held.from { remembered.keep(held.now) }
    }

    /// The double-click: nothing remembered, the standard handed back.
    public func reset() {
        drag = nil
        remembered.forget()
        onResize(remembered.span.standard)
    }

    /// `steps` nudges, kept as a drag's end is.
    public func nudge(_ steps: Int) {
        let now = remembered.span.nudged(from: width(), steps: steps)
        remembered.keep(now)
        onResize(now)
    }

    override public func accessibilityValue() -> Any? {
        NSNumber(value: width())
    }

    override public func accessibilityPerformIncrement() -> Bool {
        nudge(1)
        return true
    }

    override public func accessibilityPerformDecrement() -> Bool {
        nudge(-1)
        return true
    }
}
