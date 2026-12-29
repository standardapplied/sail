import AppKit
import SailLook

/// A thread as a task on its channel's board (`BoardCardFacts`, drawn as `BoardCardPaint` and
/// `BoardCardMeasure` say): its title on up to two lines, cut at the end of the second and said
/// whole on hover while it is, and at its trailing top, where its agent has a state, that state's
/// glyph (``StatusGlyphView``: working, needs you, waits, paused; its column says its stage), its
/// word on hover and to VoiceOver, the title's lines ending before it; at its foot who claimed it,
/// cut at its end. It answers the
/// pointer as a pointer button: the hover fill under it, the pressed fill while a click holds it,
/// and its action on release; chosen, it stands on the chosen tile. Disabled, its move waits for
/// the server: dimmed, answering neither. Mirrored right to left.
@MainActor
public final class BoardCard: PointerButton {
    public var look: Look {
        didSet { repaint() }
    }

    /// Where the person is on the board; the keys move it, as in a list.
    public var chosen = false {
        didSet { if chosen != oldValue { needsDisplay = true } }
    }

    public let facts: BoardCardFacts
    package let glyph: StatusGlyphView

    public init(_ facts: BoardCardFacts, look: Look, motion: Motion = .shared, target: AnyObject?, action: Selector?) {
        self.facts = facts
        self.look = look
        glyph = StatusGlyphView(facts.status, named: nil, look: look, motion: motion)
        super.init(frame: .zero)
        self.target = target
        self.action = action
        isBordered = false
        title = ""
        focusRingType = .none
        setAccessibilityValue(facts.status?.said)
        addSubview(glyph)
        repaint()
    }

    override public var isFlipped: Bool {
        true
    }

    override public var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric)
    }

    package var drawnState: BoardCardState {
        BoardCardState(chosen: chosen, hovered: hovered, pressed: isHighlighted, pending: !isEnabled)
    }

    package var paint: BoardCardPaint {
        BoardCardPaint(drawnState, look: look)
    }

    /// Its hover and pressed fills come at once and leave over ``Look/Timing/fade`` (``Motion/redraw(_:leaving:)``).
    override public func pointerChanged() {
        let now = (hovered, isHighlighted)
        glyph.alphaValue = paint.opacity
        Motion.redraw(self, leaving: lit.hovered && !now.0 || lit.pressed && !now.1)
        lit = now
    }

    /// Whether it stood under the pointer and pressed when it was last drawn.
    private var lit = (hovered: false, pressed: false)

    private func repaint() {
        glyph.look = look
        pointerChanged()
    }

    /// Its height `width` wide: its padding inside its hairline round the title's lines, the gap,
    /// and its foot's line.
    public func height(at width: Double) -> Double {
        let inner = Self.inset
        return 2 * inner + Double(titleLines(width: titleWidth(width))) * BoardCardMeasure.title.lineHeight + BoardCardMeasure.between + BoardCardMeasure.foot.lineHeight
    }

    /// The width its title's lines take in a card `width` wide: inside its padding, and before its glyph where it shows one.
    package func titleWidth(_ width: Double) -> Double {
        width - 2 * Self.inset - glyphRoom
    }

    /// What its glyph takes at its trailing top with the gap before it; 0 where it shows none. Its ⋯ stands before it.
    package var glyphRoom: Double {
        facts.status == nil ? 0 : StatusGlyph.side + BoardCardMeasure.glyphGap
    }

    /// How far inside its box its words stand: the padding inside its hairline.
    private static let inset = BoardCardMeasure.padding + Look.hairline

    private var titleSetting: TextSetting {
        .interface(paint.strong ? BoardCardMeasure.title.weighted(.semibold) : BoardCardMeasure.title)
    }

    private var titleWords: NSAttributedString {
        let lines = titleSetting.lines(rightToLeft ? .right : .left)
        lines.lineBreakMode = .byWordWrapping
        var attributes = titleSetting.attributes(look.text)
        attributes[.paragraphStyle] = lines
        return NSAttributedString(string: facts.title, attributes: attributes)
    }

    /// How many lines its title takes `width` wide, at most `BoardCardMeasure.titleLines`.
    package func titleLines(width: Double) -> Int {
        min(BoardCardMeasure.titleLines, wrappedLines(width: width))
    }

    /// Its title is longer than its lines hold.
    package var titleCut: Bool {
        wrappedLines(width: titleWidth(Double(bounds.width))) > BoardCardMeasure.titleLines
    }

    private func wrappedLines(width: Double) -> Int {
        let tall = Double(titleWords.boundingRect(with: NSSize(width: max(width, 1), height: .greatestFiniteMagnitude), options: .usesLineFragmentOrigin).height)
        return max(1, Int((tall / BoardCardMeasure.title.lineHeight).rounded()))
    }

    private var rightToLeft: Bool {
        userInterfaceLayoutDirection == .rightToLeft
    }

    private func reading(_ rect: NSRect) -> NSRect {
        guard rightToLeft else { return rect }
        return NSRect(x: Double(bounds.width) - Double(rect.maxX), y: Double(rect.minY), width: Double(rect.width), height: Double(rect.height))
    }

    private var footTop: Double {
        Double(bounds.height) - Self.inset - BoardCardMeasure.foot.lineHeight
    }

    /// Its claim as drawn: whole, or cut at its end at its padding.
    package var fittedClaim: NSAttributedString {
        let ink = facts.claimant == nil ? look.textTertiary : look.textSecondary
        return Draw.text(facts.claim, .interface(BoardCardMeasure.foot), ink).cut(to: Double(bounds.width) - 2 * Self.inset, .byTruncatingTail)
    }

    override public func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        tip = titleCut ? facts.title : nil
    }

    override public func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        let side = StatusGlyph.side, top = Self.inset + ((BoardCardMeasure.title.lineHeight - side) / 2).rounded(.down)
        glyph.frame = reading(NSRect(x: Double(bounds.width) - Self.inset - side, y: top, width: side, height: side))
    }

    override public func draw(_: NSRect) {
        let paint = self.paint, context = NSGraphicsContext.current?.cgContext
        context?.saveGState()
        context?.setAlpha(paint.opacity)
        context?.beginTransparencyLayer(auxiliaryInfo: nil)
        Draw.box(bounds, radius: BoardCardMeasure.radius, fill: paint.fill, edge: paint.edge)
        let inner = titleWidth(Double(bounds.width)), lines = titleLines(width: inner)
        let box = reading(NSRect(x: Self.inset, y: Self.inset - titleSetting.drop, width: inner, height: Double(lines) * BoardCardMeasure.title.lineHeight))
        titleWords.draw(with: box, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        let claim = fittedClaim, baseline = TwoLineRowCell.baseline(top: footTop, BoardCardMeasure.foot)
        Draw.line(claim, x: Double(reading(NSRect(x: Self.inset, y: 0, width: Double(claim.size().width), height: 0)).minX), baseline: baseline)
        context?.endTransparencyLayer()
        context?.restoreGState()
    }
}
