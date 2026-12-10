import AppKit
import SailLook

/// A thread's header bar over its pane (``ThreadHeaderFacts``, ``ThreadHeaderMeasure``): its title,
/// cut at its end and said whole on hover while it is; after the title a restricted thread's lock,
/// which says on hover who reads the thread; at its end the switch between the thread's parts
/// (``Segments``, the pane's), only where it offers more than one; before that the thread's state
/// (``ThreadStateLabel``) at a place of its own, so it moves with nothing else. A hairline runs
/// along its foot. Laid from its end: the switch, then the state, then the title, which keeps at
/// least ``ThreadHeaderMeasure/titleLeast``; where the state's word would take that, its mark
/// stands alone and says its word on hover (``Fit``). Nothing overlaps down to ``least``.
/// Placed by arithmetic, mirrored right to left.
@MainActor
public final class ThreadHeader: NSView {
    public var look: Look {
        didSet { repaint() }
    }

    public var state: ThreadState {
        didSet {
            guard state != oldValue else { return }
            stateLabel.state = state
            needsLayout = true
        }
    }

    public let facts: ThreadHeaderFacts
    package let title = NSTextField(labelWithString: "")
    package let lock: IconMark?
    package let stateLabel: ThreadStateLabel
    package let parts: Segments<ThreadPart>?

    public init(_ facts: ThreadHeaderFacts, state: ThreadState = .quiet, chosen: ThreadPart = .conversation, look: Look, onChoose: @escaping @MainActor (ThreadPart) -> Void) {
        self.facts = facts
        self.state = state
        self.look = look
        lock = facts.restricted ? IconMark(.lock, look: look) : nil
        stateLabel = ThreadStateLabel(state, style: ThreadHeaderMeasure.state, look: look)
        parts = facts.switches ? Segments(facts.parts, chosen: chosen, height: ThreadHeaderMeasure.parts, look: look, said: \.said) : nil
        super.init(frame: .zero)
        parts?.onChoose = onChoose
        lock?.tip = ThreadWords.restricted
        title.lineBreakMode = .byTruncatingTail
        title.maximumNumberOfLines = 1
        title.tipWhenCut(facts.title)
        for view: NSView in [title, lock, stateLabel, parts].compactMap(\.self) {
            addSubview(view)
        }
        repaint()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override public var isFlipped: Bool {
        true
    }

    override public var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: ThreadHeaderMeasure.height)
    }

    private func repaint() {
        title.attributedStringValue = Draw.text(facts.title, .interface(ThreadHeaderMeasure.title), look.text).cut(.byTruncatingTail)
        lock?.look = look
        stateLabel.look = look
        parts?.look = look
        needsLayout = true
        needsDisplay = true
    }

    /// How the state is said: its word whole, or its mark alone with its word on hover, where the
    /// word would take the title's least.
    package enum Fit: Equatable {
        case word, mark
    }

    /// The room the lock takes after the title, its gap before it; none where the thread is not
    /// restricted.
    private static func lockRoom(_ facts: ThreadHeaderFacts) -> Double {
        facts.restricted ? ThreadHeaderMeasure.lockGap + ThreadHeaderMeasure.lock : 0
    }

    /// The least width at which nothing in it overlaps, whatever its state: the title's least, the
    /// lock, the widest state mark (one with its ring) and the switch, each its gap apart.
    package var least: Double {
        let mark = StateMarkPaint.side + 2 * StateMarkPaint.ringReach, switched = parts.map { ThreadHeaderMeasure.gap + Double($0.fittingSize.width) } ?? 0
        return ThreadHeaderMeasure.leading + ThreadHeaderMeasure.titleLeast + Self.lockRoom(facts) + ThreadHeaderMeasure.gap + mark + switched + ThreadHeaderMeasure.trailing
    }

    /// Where its parts stand from the leading edge, each centred in the bar: the title's room, the
    /// lock, the state, the switch; and how the state is said.
    package var arrangement: (title: NSRect, lock: NSRect, state: NSRect, parts: NSRect, fit: Fit) {
        let width = Double(bounds.width), height = Double(bounds.height), gap = ThreadHeaderMeasure.gap
        func box(_ wide: Double, endingAt end: Double, tall: Double) -> NSRect {
            NSRect(x: end - wide, y: ((height - tall) / 2).rounded(.down), width: wide, height: tall)
        }
        let switched = parts.map { box(Double($0.fittingSize.width), endingAt: width - ThreadHeaderMeasure.trailing, tall: ThreadHeaderMeasure.parts) }
        let stateEnd = switched.map { Double($0.minX) - gap } ?? width - ThreadHeaderMeasure.trailing
        let start = ThreadHeaderMeasure.leading, lockRoom = Self.lockRoom(facts)
        let mark = state.mark(look)?.room ?? 0, word = stateLabel.fittingWidth.rounded(.up)
        let fit: Fit = stateEnd - start - word - gap >= ThreadHeaderMeasure.titleLeast + lockRoom ? .word : .mark
        let said = fit == .word ? word : mark
        let stated = box(said, endingAt: stateEnd, tall: ThreadHeaderMeasure.state.lineHeight)
        let titleEnd = said > 0 ? Double(stated.minX) - gap - lockRoom : stateEnd - lockRoom
        let named = min(Self.fitting(title).width, max(0, titleEnd - start))
        let titled = box(named, endingAt: start + named, tall: Self.fitting(title).height)
        let locked = box(lockRoom > 0 ? ThreadHeaderMeasure.lock : 0, endingAt: Double(titled.maxX) + lockRoom, tall: ThreadHeaderMeasure.lock)
        return (titled, locked, stated, switched ?? .zero, fit)
    }

    /// The size that shows all of `label`'s words on its line, in whole points.
    private static func fitting(_ label: NSTextField) -> (width: Double, height: Double) {
        let size = label.cell?.cellSize ?? .zero
        return (Double(size.width).rounded(.up), Double(size.height).rounded(.up))
    }

    /// `rect`, measured from the leading edge, where it stands in the reading direction.
    private func reading(_ rect: NSRect) -> NSRect {
        guard userInterfaceLayoutDirection == .rightToLeft else { return rect }
        return NSRect(x: Double(bounds.width) - Double(rect.maxX), y: Double(rect.minY), width: Double(rect.width), height: Double(rect.height))
    }

    override public func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        let laid = arrangement
        title.frame = reading(laid.title)
        lock?.frame = reading(laid.lock)
        stateLabel.frame = reading(laid.state)
        let hovered = laid.fit == .mark ? state.said : nil
        if stateLabel.tip != hovered { stateLabel.tip = hovered }
        if let parts { parts.frame = reading(laid.parts) }
    }

    override public func draw(_: NSRect) {
        NSColor(look.separator).setFill()
        NSRect(x: 0, y: Double(bounds.height) - Look.hairline, width: Double(bounds.width), height: Look.hairline).fill()
    }
}
