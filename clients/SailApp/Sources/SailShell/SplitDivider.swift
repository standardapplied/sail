import AppKit
import SailControls
import SailDesign
import SailTerminal

/// The line between two of a split's terminals (``SplitLayout/Divider``): a 1 pt hairline in `line`, taken by the pointer over
/// ``SplitLayout/dividerHitWidth`` centred on it, with the resize cursor of its axis, as the Files' divider (``PaneDivider``). A
/// drag moves it live, as far as the split's minimum allows (``SplitView/drag(_:to:in:minimum:scale:)``); a double-click gives the
/// split's terminals equal shares. VoiceOver finds it as a splitter and nudges it.
@MainActor
final class SplitDivider: NSView {
    /// The split's divider it stands for, in the terminals' room, and that room's place in the Terminals view.
    private(set) var divider: SplitLayout.Divider
    private var origin = NSPoint.zero
    /// A drag put the line at this point along its axis, from the room's top left.
    var onDrag: @MainActor ([SplitLayout.Side], Double) -> Void = { _, _ in }
    /// A drag ended.
    var onDragEnd: @MainActor () -> Void = {}
    /// A double-click: equal shares.
    var onEqualize: @MainActor () -> Void = {}
    /// VoiceOver's increment (1) or decrement (-1).
    var onNudge: @MainActor ([SplitLayout.Side], Int) -> Void = { _, _ in }
    var look: Look {
        didSet { paint() }
    }

    private let line = NSView()
    private var grip: (offset: Double, moved: Bool)?

    init(_ divider: SplitLayout.Divider, look: Look) {
        self.divider = divider
        self.look = look
        super.init(frame: .zero)
        line.wantsLayer = true
        addSubview(line)
        setAccessibilityElement(true)
        setAccessibilityRole(.splitter)
        paint()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        nil
    }

    override var isFlipped: Bool {
        true
    }

    /// Placed for `divider`, the terminals' room standing at `origin` in its superview.
    func place(_ divider: SplitLayout.Divider, at origin: NSPoint) {
        self.divider = divider
        self.origin = origin
        let hit = divider.hitArea
        let framed = NSRect(x: Double(origin.x) + hit.x, y: Double(origin.y) + hit.y, width: hit.width, height: hit.height)
        if frame != framed { frame = framed }
        setAccessibilityLabel(divider.axis == .sideBySide ? TerminalsWords.splitDividerSideBySide : TerminalsWords.splitDividerStacked)
        setAccessibilityOrientation(divider.axis == .sideBySide ? .vertical : .horizontal)
        needsLayout = true
        window?.invalidateCursorRects(for: self)
    }

    override func layout() {
        super.layout()
        let width = SplitLayout.dividerWidth
        let laid = divider.axis == .sideBySide
            ? NSRect(x: (Double(bounds.width) - width) / 2, y: 0, width: width, height: Double(bounds.height))
            : NSRect(x: 0, y: (Double(bounds.height) - width) / 2, width: Double(bounds.width), height: width)
        if line.frame != laid { line.frame = laid }
    }

    private func paint() {
        line.layer?.backgroundColor = NSColor(look.separator).cgColor
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: divider.axis == .sideBySide ? .resizeLeftRight : .resizeUpDown)
    }

    override var mouseDownCanMoveWindow: Bool {
        false
    }

    /// Where `event` is along the divider's axis, from the room's top left.
    private func along(_ event: NSEvent) -> Double {
        guard let superview else { return 0 }
        let point = superview.convert(event.locationInWindow, from: nil)
        return divider.axis == .sideBySide ? Double(point.x - origin.x) : Double(point.y - origin.y)
    }

    private var position: Double {
        divider.axis == .sideBySide ? divider.line.minX : divider.line.minY
    }

    override func mouseDown(with event: NSEvent) {
        guard event.clickCount < 2 else {
            grip = nil
            return onEqualize()
        }
        grip = (along(event) - position, false)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let held = grip else { return }
        grip?.moved = true
        onDrag(divider.path, along(event) - held.offset)
    }

    override func mouseUp(with _: NSEvent) {
        guard let held = grip else { return }
        grip = nil
        if held.moved { onDragEnd() }
    }

    override func accessibilityValue() -> Any? {
        let room = divider.axis == .sideBySide ? divider.split.width : divider.split.height
        let start = divider.axis == .sideBySide ? divider.split.minX : divider.split.minY
        return NSNumber(value: room > 0 ? (position - start) / room : 0)
    }

    override func accessibilityPerformIncrement() -> Bool {
        onNudge(divider.path, 1)
        return true
    }

    override func accessibilityPerformDecrement() -> Bool {
        onNudge(divider.path, -1)
        return true
    }
}
