import AppKit
import SailLook

/// The one state mark (`StateMarkPaint`, clients/DESIGN.md): wherever no state glyph says it yet
/// (``StatusGlyphView``: a tab, a workspace, an agent speaking), a state said with a shape is this 8 pt square, filled or a hairline inside the same box, a soft ring
/// round it where it needs the person. It stands in the middle of its bounds, which a ringed one
/// needs ``StateMarkPaint/room`` wide; pulsing every 1.2 s while in a window for a state under
/// way, held still while motion is reduced.
package final class StateMark: NSView {
    package var paint: StateMarkPaint? {
        didSet { if paint != oldValue { needsDisplay = true } }
    }

    var pulses = false {
        didSet { pulse() }
    }

    package init(_ paint: StateMarkPaint? = nil) {
        self.paint = paint
        super.init(frame: NSRect(x: 0, y: 0, width: paint?.room ?? StateMarkPaint.side, height: paint?.room ?? StateMarkPaint.side))
        wantsLayer = true
        NotificationCenter.default.addObserver(self, selector: #selector(motionChanged), name: Motion.changed, object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    /// Drawn as `state`'s mark is in `look`.
    package func paint(_ state: RunState, look: Look) {
        paint = StateMarkPaint(state, look: look)
        pulses = state.pulses
    }

    override package func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        pulse()
    }

    @objc private func motionChanged() {
        pulse()
    }

    private func pulse() {
        Motion.pulse(layer, pulses && window != nil)
    }

    override package func draw(_: NSRect) {
        guard let paint else { return }
        let side = StateMarkPaint.side
        Self.draw(paint, at: NSPoint(x: ((bounds.width - side) / 2).rounded(.down), y: ((bounds.height - side) / 2).rounded(.down)))
    }

    /// `paint`'s mark drawn into the current context, its 8 pt box's corner at `origin`: a whole
    /// point, so its hairline fills whole pixels at 1x and at 2x. Its ring reaches past the box.
    package static func draw(_ paint: StateMarkPaint, at origin: NSPoint) {
        let box = NSRect(x: origin.x, y: origin.y, width: StateMarkPaint.side, height: StateMarkPaint.side), radius = StateMarkPaint.radius
        if let ring = paint.ring {
            let reach = StateMarkPaint.ringReach
            NSColor(ring).setFill()
            NSBezierPath(roundedRect: box.insetBy(dx: -reach, dy: -reach), xRadius: radius + reach, yRadius: radius + reach).fill()
        }
        let shape = NSBezierPath(roundedRect: box, xRadius: radius, yRadius: radius)
        if paint.hollow {
            let line = StateMarkPaint.line
            shape.append(NSBezierPath(roundedRect: box.insetBy(dx: line, dy: line), xRadius: radius - line, yRadius: radius - line))
            shape.windingRule = .evenOdd
        }
        NSColor(paint.ink).setFill()
        shape.fill()
    }
}

/// A line icon alone, as large as its bounds, in the secondary ink: a mark that says on hover what
/// it means.
package final class IconMark: NSView {
    package var look: Look {
        didSet { needsDisplay = true }
    }

    package let icon: LineIcon

    package init(_ icon: LineIcon, look: Look) {
        self.icon = icon
        self.look = look
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override package var isFlipped: Bool {
        true
    }

    override package func draw(_: NSRect) {
        Draw.icon(icon, in: bounds, ink: look.textSecondary)
    }
}

extension RunState {
    /// The state in the kit's words where a row says it, set in `style`: the danger colour
    /// when failed, else the tertiary ink; nil while running, the ordinary state.
    package func words(_ style: NSFont.InterfaceStyle, look: Look) -> NSAttributedString? {
        said.map { Draw.text($0, .interface(style), RunPaint(self, look: look).text) }
    }
}

/// A key as a person presses it: mono capitals on the surface, a hairline with a 2 pt foot.
@MainActor
public final class Keycap: NSView {
    public var look: Look {
        didSet { needsDisplay = true }
    }

    private let key: String
    private let mono: LabelFont

    public init(_ key: String, look: Look, mono: LabelFont) {
        self.key = key
        self.look = look
        self.mono = mono
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(key)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override public var isFlipped: Bool {
        true
    }

    private var label: NSAttributedString {
        Draw.text(key, mono.font(.key) as NSFont, look.textSecondary)
    }

    public static let height = KeycapSize.height

    override public var intrinsicContentSize: NSSize {
        NSSize(width: ceil(label.size().width) + 2 * KeycapSize.padding, height: Self.height)
    }

    override public func draw(_: NSRect) {
        let inner = NSRect(x: Look.hairline, y: Look.hairline, width: bounds.width - 2 * Look.hairline, height: bounds.height - Look.hairline - KeycapSize.foot)
        NSColor(Tint(look.surface)).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: Look.Corner.mark, yRadius: Look.Corner.mark).fill()
        let edge = NSBezierPath(roundedRect: bounds, xRadius: Look.Corner.mark, yRadius: Look.Corner.mark)
        edge.append(NSBezierPath(roundedRect: inner, xRadius: Look.Corner.mark - 1, yRadius: Look.Corner.mark - 1))
        edge.windingRule = .evenOdd
        NSColor(look.separatorStrong).setFill()
        edge.fill()
        let label = self.label, points = TextStyle.key.size
        Draw.line(label, x: ((bounds.width - label.size().width) / 2).rounded(), baseline: TextLine.baseline(top: Double(inner.minY), points: points, lineHeight: Double(inner.height)))
    }
}

/// A person's initial in a circle drawn as `mark` (`Look.avatar`, a hairline ring, unless given):
/// 20 pt in a caption, or as large as a header asks in its own face and mark; `letters` 2, their first two words' initials, as
/// the kit's avatar says them at 28 (``Kit/Avatar/initials(_:two:)``).
@MainActor
public final class Initial: NSView {
    public var look: Look {
        didSet { needsDisplay = true }
    }

    public var name: String {
        didSet {
            setAccessibilityLabel(name)
            needsDisplay = true
        }
    }

    private let side: Double
    private let font: NSFont
    private let mark: KeyPath<Look, InkMark>
    private let letters: Int

    public init(
        _ name: String, side: Double = 20, font: NSFont = .interface(.micro.weighted(.semibold)), mark: KeyPath<Look, InkMark> = \.avatar, letters: Int = 1,
        look: Look
    ) {
        self.name = name
        self.look = look
        self.letters = letters
        self.side = side
        self.font = font
        self.mark = mark
        super.init(frame: NSRect(x: 0, y: 0, width: side, height: side))
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(name)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override public var isFlipped: Bool {
        true
    }

    override public var intrinsicContentSize: NSSize {
        NSSize(width: side, height: side)
    }

    /// The mark as it is drawn in its look.
    package var drawn: InkMark {
        look[keyPath: mark]
    }

    override public func draw(_: NSRect) {
        let mark = drawn
        if let fill = mark.fill {
            NSColor(fill).setFill()
            NSBezierPath(ovalIn: bounds).fill()
        }
        if let edge = mark.edge {
            NSColor(edge).setStroke()
            let ring = NSBezierPath(ovalIn: bounds.insetBy(dx: 0.5, dy: 0.5))
            ring.lineWidth = 1
            ring.stroke()
        }
        let letter = Draw.text(letters > 1 ? Kit.Avatar.initials(name, two: true) : String(name.prefix(1)).uppercased(), font, mark.ink)
        letter.draw(at: NSPoint(x: ((bounds.width - letter.size().width) / 2).rounded(), y: ((bounds.height - letter.size().height) / 2).rounded()))
    }
}

extension Initial: Marked {
    package var drawnMarks: [Mark] {
        look.marks(fill: drawn.fill, area: Double(bounds.width * bounds.height))
    }
}
