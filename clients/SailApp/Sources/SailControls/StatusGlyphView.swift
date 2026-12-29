import AppKit
import SailLook
import SwiftUI

/// A state's glyph (``StatusGlyph``) at its 16 pt in the middle of its bounds, in the look's inks: the secondary for its lines, the
/// separator for a turn's track, the full ink where it needs the person, the danger's where it failed, and its cut-outs letting what it
/// stands on show through. Nothing while it is given no state. Drawn into whatever layer holds it, as a row's words are: a list's
/// row is one layer, and a still glyph adds none.
///
/// Working, its arc turns once every ``StatusGlyph/turn``, clockwise about its middle, on a layer of its own, only while it can be
/// seen: in a window that is on screen and not covered whole, neither it nor a view holding it hidden, and motion not reduced
/// (``Motion``, followed as the person changes it). It stops as it leaves its window (a row scrolled away, a list let go), is hidden
/// with its tab, or its window goes out of sight, and starts again as it comes back; its layer goes with its turn. Every turning arc
/// turns in step, on the one clock, so a list of working rows turns as one. Held still it is drawn with the rest.
///
/// VoiceOver hears an image named `named` (``ThreadWords/status`` unless given) whose value is the state's word, which its tooltip
/// says too; named nil, it is no element of its own, as in a row or a card that speaks its word with its own.
@MainActor
public final class StatusGlyphView: NSView {
    public var look: Look {
        didSet { repaint() }
    }

    public var status: Status? {
        didSet { if status != oldValue { say() } }
    }

    /// The turning arc, while it turns.
    package let arc = CAShapeLayer()
    private let motion: Motion
    /// Whether `window` shows on screen now; what a view under test is told in place of a window's occlusion, as ``Motion`` is.
    package var windowShows: @MainActor (NSWindow) -> Bool = { $0.occlusionState.contains(.visible) } {
        didSet { repaint() }
    }

    /// The window whose going out of sight and back it follows.
    private weak var watched: NSWindow?

    public init(_ status: Status? = nil, named: String? = ThreadWords.status, look: Look, motion: Motion = .shared) {
        self.status = status
        self.look = look
        self.motion = motion
        super.init(frame: .zero)
        arc.fillColor = nil
        arc.lineCap = .round
        setAccessibilityElement(named != nil)
        setAccessibilityRole(.image)
        setAccessibilityLabel(named)
        NotificationCenter.default.addObserver(self, selector: #selector(seenChanged), name: Motion.changed, object: motion)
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

    /// Whether its arc turns now: working, where it can be seen, and motion not reduced.
    package var turning: Bool {
        guard status?.glyph.turns == true, !motion.reduced, !isHiddenOrHasHiddenAncestor, let window else { return false }
        return windowShows(window)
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

    /// The arc put on a layer of its own and turned while it turns, else taken away with that layer: it is then drawn with the rest.
    private func turn() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        guard turning, let status, let part = status.glyph.parts.first(where: { if case .arc = $0.shape { true } else { false } }), case let .arc(radius, from, to) = part.shape else {
            arc.removeAnimation(forKey: Self.turnKey)
            arc.removeFromSuperlayer()
            layered(false)
            return
        }
        layered(true)
        if arc.superlayer !== layer { layer?.addSublayer(arc) }
        let face = face, scale = face.width / StatusGlyph.box
        arc.frame = face
        arc.isGeometryFlipped = false
        arc.isGeometryFlipped = arc.contentsAreFlipped()
        let path = CGMutablePath(), middle = CGPoint(x: face.width / 2, y: face.height / 2)
        path.addArc(center: middle, radius: radius * scale, startAngle: -from * .pi / 180, endAngle: -to * .pi / 180, clockwise: true)
        arc.path = path
        arc.lineWidth = StatusGlyph.width * scale
        arc.strokeColor = NSColor(Draw.ink(part.ink, look)).cgColor
        guard arc.animation(forKey: Self.turnKey) == nil else { return }
        let turn = CABasicAnimation(keyPath: "transform.rotation.z")
        turn.fromValue = 0
        turn.toValue = -2 * Double.pi
        turn.duration = StatusGlyph.turn
        turn.repeatCount = .infinity
        turn.timingFunction = Motion.linear
        turn.timeOffset = Self.phase(at: CACurrentMediaTime())
        arc.add(turn, forKey: Self.turnKey)
    }

    package static let turnKey = "turn"

    /// A layer of its own while it turns, else none, drawn into the layer that holds it (a list's row is one): what that layer
    /// drew of it before is drawn again, so a still arc never stays under a turning one, nor a turning one's place left bare.
    private func layered(_ own: Bool) {
        guard wantsLayer != own else { return }
        wantsLayer = own
        superview?.setNeedsDisplay(frame)
        needsDisplay = true
    }

    /// How far into a turn every arc is at `time`: a turn started now begins there, so all turn in step.
    package static func phase(at time: CFTimeInterval) -> CFTimeInterval {
        time.truncatingRemainder(dividingBy: StatusGlyph.turn)
    }

    package var isTurning: Bool {
        arc.superlayer != nil && arc.animation(forKey: Self.turnKey) != nil
    }

    override public func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if watched !== window {
            if let watched { NotificationCenter.default.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: watched) }
            watched = window
            if let window { NotificationCenter.default.addObserver(self, selector: #selector(seenChanged), name: NSWindow.didChangeOcclusionStateNotification, object: window) }
        }
        repaint()
    }

    override public func viewDidHide() {
        super.viewDidHide()
        turn()
    }

    override public func viewDidUnhide() {
        super.viewDidUnhide()
        turn()
    }

    override public func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        if turning { turn() }
    }

    @objc private func seenChanged() {
        repaint()
    }

    override public func draw(_: NSRect) {
        guard let status else { return }
        Draw.status(status.glyph, in: face, look: look, turning: isTurning)
    }
}

package extension StatusGlyph {
    /// Drawn in the accent, flare: `Needs you` alone (DESIGN-SYSTEM.md section 3.2).
    var drawsInAccent: Bool {
        self == .needsYou
    }
}

extension Draw {
    /// A status glyph's ink in `look`; a cut-out's is none.
    package static func ink(_ ink: StatusGlyph.Ink, _ look: Look) -> Tint {
        switch ink {
        case .line: look.textSecondary
        case .track: look.separator
        case .strong: look.text
        case .error: Tint(look.error)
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
            let colour = NSColor(glyph.drawsInAccent && part.ink != .cut && part.ink != .track ? Tint(look.accent) : ink(part.ink, look)).cgColor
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
            case let .path(steps, width):
                context.setLineWidth(width * scale)
                for step in steps {
                    switch step {
                    case let .to(point):
                        if context.isPathEmpty { context.move(to: at(point)) } else { context.addLine(to: at(point)) }
                    case let .arc(centre, radius, from, to):
                        context.addArc(center: at(centre), radius: radius * scale, startAngle: angle(from), endAngle: angle(to), clockwise: (to > from) != down)
                    }
                }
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

/// A state's glyph in a SwiftUI view (DESIGN.md, "The state glyphs"), `side` points square: drawn by the one ``Draw/status(_:in:look:turning:)``
/// in the look in force, its inks the glyph's own, still (a SwiftUI row's working glyph does not turn). Its word is its host's to say:
/// it is no accessibility element.
public struct GlyphView: View {
    let glyph: StatusGlyph
    let side: Double
    let ink: Tint?
    @Environment(\.look) private var look

    /// `ink`, where given, draws the whole glyph in one ink (a sub-head's in `ink-3`).
    public init(_ glyph: StatusGlyph, side: Double, ink: Tint? = nil) {
        self.glyph = glyph
        self.side = side
        self.ink = ink
    }

    public var body: some View {
        Group {
            if let ink {
                Rectangle().fill(Color(ink)).mask(drawn)
            } else {
                drawn
            }
        }
        .frame(width: side, height: side)
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityHidden(true)
    }

    private var drawn: some View {
        Canvas { context, size in
            context.withCGContext { cg in
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: true)
                Draw.status(glyph, in: NSRect(origin: .zero, size: size), look: look)
                NSGraphicsContext.restoreGraphicsState()
            }
        }
    }
}
