import AppKit
import SailLook

/// A state's glyph (``StatusGlyph``) at its 16 pt in the middle of its bounds, in the look's inks: the secondary for its lines, the
/// separator for a turn's track, the accent where it needs the person, and its cut-outs letting what it stands on show through.
/// Nothing while it is given no state. Working, its arc turns once every ``StatusGlyph/turn``, clockwise about its middle, on a layer
/// of its own while it is in a window; held still, drawn with the rest, while motion is reduced (``Motion``) or it is in none.
/// VoiceOver hears an image named ``ThreadWords/status`` whose value is the state's word, which its tooltip says too.
@MainActor
public final class StatusGlyphView: NSView {
    public var look: Look {
        didSet { repaint() }
    }

    public var status: ThreadStatus? {
        didSet { if status != oldValue { say() } }
    }

    /// The turning arc, while it turns.
    package let arc = CAShapeLayer()
    private let motion: Motion

    public init(_ status: ThreadStatus? = nil, look: Look, motion: Motion = .shared) {
        self.status = status
        self.look = look
        self.motion = motion
        super.init(frame: .zero)
        wantsLayer = true
        arc.fillColor = nil
        arc.lineCap = .round
        arc.isHidden = true
        layer?.addSublayer(arc)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel(ThreadWords.status)
        NotificationCenter.default.addObserver(self, selector: #selector(motionChanged), name: Motion.changed, object: motion)
        say()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override public var isFlipped: Bool {
        true
    }

    override public var intrinsicContentSize: NSSize {
        NSSize(width: StatusGlyph.side, height: StatusGlyph.side)
    }

    /// Whether its arc turns now: working, in a window, and motion not reduced.
    package var turning: Bool {
        status?.glyph.turns == true && window != nil && !motion.reduced
    }

    /// Where it is drawn: its side, in the middle of its bounds on whole points.
    package var face: NSRect {
        let side = StatusGlyph.side
        return NSRect(x: ((Double(bounds.width) - side) / 2).rounded(.down), y: ((Double(bounds.height) - side) / 2).rounded(.down), width: side, height: side)
    }

    /// Its state said: on hover, to VoiceOver, and drawn; hidden while it has none.
    private func say() {
        tip = status?.said
        setAccessibilityValue(status?.said)
        isHidden = status == nil
        repaint()
    }

    private func repaint() {
        turn()
        needsDisplay = true
    }

    /// The arc put on its own layer and turned while it turns, else taken away: it is then drawn with the rest.
    private func turn() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        guard turning, let status, let part = status.glyph.parts.first(where: { if case .arc = $0.shape { true } else { false } }), case let .arc(radius, from, to) = part.shape else {
            arc.removeAnimation(forKey: Self.turnKey)
            arc.isHidden = true
            return
        }
        let face = face, scale = face.width / StatusGlyph.box
        arc.frame = face
        arc.isGeometryFlipped = false
        arc.isGeometryFlipped = arc.contentsAreFlipped()
        let path = CGMutablePath(), middle = CGPoint(x: face.width / 2, y: face.height / 2)
        path.addArc(center: middle, radius: radius * scale, startAngle: -from * .pi / 180, endAngle: -to * .pi / 180, clockwise: true)
        arc.path = path
        arc.lineWidth = StatusGlyph.width * scale
        arc.strokeColor = NSColor(Draw.ink(part.ink, look)).cgColor
        arc.isHidden = false
        guard arc.animation(forKey: Self.turnKey) == nil else { return }
        let turn = CABasicAnimation(keyPath: "transform.rotation.z")
        turn.fromValue = 0
        turn.toValue = -2 * Double.pi
        turn.duration = StatusGlyph.turn
        turn.repeatCount = .infinity
        arc.add(turn, forKey: Self.turnKey)
    }

    package static let turnKey = "turn"

    package var isTurning: Bool {
        arc.animation(forKey: Self.turnKey) != nil
    }

    override public func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        repaint()
    }

    override public func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        if turning { turn() }
    }

    @objc private func motionChanged() {
        repaint()
    }

    override public func draw(_: NSRect) {
        guard let status else { return }
        Draw.status(status.glyph, in: face, look: look, turning: turning)
    }
}

extension Draw {
    /// A status glyph's ink in `look`; a cut-out's is none.
    package static func ink(_ ink: StatusGlyph.Ink, _ look: Look) -> Tint {
        switch ink {
        case .line: look.textSecondary
        case .track: look.separator
        case .accent: Tint(look.accent)
        case .cut: Tint(look.surface, alpha: 0)
        }
    }

    /// `glyph` filling `rect`, its 24-unit box scaled with it, its parts in order in one layer so each cut-out takes away only what
    /// the glyph drew; its arc left out while `turning`, which its own layer draws.
    package static func status(_ glyph: StatusGlyph, in rect: NSRect, look: Look, turning: Bool = false) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let scale = Double(rect.width) / StatusGlyph.box, down = NSGraphicsContext.current?.isFlipped ?? true
        func at(_ point: LineIcon.Point) -> CGPoint {
            CGPoint(x: Double(rect.minX) + point.x * scale, y: down ? Double(rect.minY) + point.y * scale : Double(rect.maxY) - point.y * scale)
        }
        let middle = at(LineIcon.Point(StatusGlyph.box / 2, StatusGlyph.box / 2))
        func angle(_ degrees: Double) -> Double {
            (down ? degrees : -degrees) * .pi / 180
        }
        context.saveGState()
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        for part in glyph.parts {
            if turning, case .arc = part.shape { continue }
            let colour = NSColor(ink(part.ink, look)).cgColor
            context.setBlendMode(part.ink == .cut ? .clear : .normal)
            context.setStrokeColor(colour)
            context.setFillColor(colour)
            context.setLineWidth(StatusGlyph.width * scale)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            context.setLineDash(phase: 0, lengths: [])
            switch part.shape {
            case let .ring(radius, dashes):
                if let dashes {
                    let span = 2 * .pi * radius * scale / Double(dashes)
                    context.setLineCap(.butt)
                    context.setLineDash(phase: 0, lengths: [span * StatusGlyph.dashShare, span * (1 - StatusGlyph.dashShare)])
                }
                context.strokeEllipse(in: CGRect(x: middle.x - radius * scale, y: middle.y - radius * scale, width: 2 * radius * scale, height: 2 * radius * scale))
            case let .arc(radius, from, to):
                context.addArc(center: middle, radius: radius * scale, startAngle: angle(from), endAngle: angle(to), clockwise: !down)
                context.strokePath()
            case let .disc(radius):
                context.fillEllipse(in: CGRect(x: middle.x - radius * scale, y: middle.y - radius * scale, width: 2 * radius * scale, height: 2 * radius * scale))
            case let .sector(radius, share):
                context.move(to: middle)
                context.addArc(center: middle, radius: radius * scale, startAngle: angle(-90), endAngle: angle(-90 + 360 * share), clockwise: !down)
                context.closePath()
                context.fillPath()
            case let .lines(points, width):
                context.setLineWidth(width * scale)
                context.addLines(between: points.map(at))
                context.strokePath()
            case let .dot(centre, radius):
                let point = at(centre)
                context.fillEllipse(in: CGRect(x: point.x - radius * scale, y: point.y - radius * scale, width: 2 * radius * scale, height: 2 * radius * scale))
            }
        }
        context.endTransparencyLayer()
        context.restoreGState()
    }
}
