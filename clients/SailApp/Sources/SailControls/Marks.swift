import AppKit
import SailLook

/// A state's square, a workspace row's in the left panel and a shell's on this Mac's pages: filled,
/// or a 1 pt square outline for a running one; pulsing every 1.2 s while in a window for a state under
/// way, held still while motion is reduced.
package final class StateSquare: NSView {
    package private(set) var ink = Tint(0) {
        didSet { needsDisplay = true }
    }

    package private(set) var hollow = false {
        didSet { needsDisplay = true }
    }

    var pulses = false {
        didSet { pulse() }
    }

    package init() {
        super.init(frame: .zero)
        wantsLayer = true
        NotificationCenter.default.addObserver(self, selector: #selector(motionChanged), name: Motion.changed, object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    /// Drawn as `state`'s square is in `look`.
    package func paint(_ state: RunState, look: Look) {
        let paint = RunPaint(state, look: look)
        ink = paint.square
        hollow = paint.hollow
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
        guard hollow else {
            NSColor(ink).setFill()
            return NSBezierPath(rect: bounds).fill()
        }
        NSColor(ink).setStroke()
        let edge = NSBezierPath(rect: bounds.insetBy(dx: 0.5, dy: 0.5))
        edge.lineWidth = 1
        edge.stroke()
    }
}

extension RunState {
    /// The state in the kit's words where a row says it, set in `style`: crimson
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
/// 20 pt in a caption, or as large as a header asks in its own face and mark.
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

    public init(
        _ name: String, side: Double = 20, font: NSFont = .interface(.micro.weighted(.semibold)), mark: KeyPath<Look, InkMark> = \.avatar, look: Look
    ) {
        self.name = name
        self.look = look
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
        let letter = Draw.text(String(name.prefix(1)).uppercased(), font, mark.ink)
        letter.draw(at: NSPoint(x: ((bounds.width - letter.size().width) / 2).rounded(), y: ((bounds.height - letter.size().height) / 2).rounded()))
    }
}

extension Initial: Marked {
    package var drawnMarks: [Mark] {
        look.marks(fill: drawn.fill, area: Double(bounds.width * bounds.height))
    }
}
