import AppKit
import SailLook

/// Sail's mark, Mast's number for number and where Mast draws it (`icons.tsx` `Logo`,
/// `Loading.tsx`): in a 100-unit box the sigma at 15 with round caps and joins, and the short line
/// over it at 7, in flare at its full strength (``Look/flare``) still or drawing, the mark's own (DESIGN-SYSTEM.md section 3.2).
/// Still, that box stands 25 units in on its 150-unit tile (34-unit corners) turned over to ink, as the welcome draws it.
/// Drawing, the box is the mark's side, as Mast's loader's is; it has no tile and stands for a wait that owns a view or a card:
/// the sigma in secondary ink draws itself and leaves while the line flares, Mast's loading mark (`Look.Timing.draw`,
/// ``BrandCycle``), as the iPhone's `DrawingMark` draws it, with an optional label under it in the eyebrow face that is also
/// what VoiceOver says. A button keeps its spinner; a row, `Spinner`. It draws only while it can be seen
/// (``LoopWatch``); under Reduce Motion the drawing mark holds still, whole, following `Motion` live.
@MainActor
public final class BrandMark: NSView {
    public enum Presentation: Equatable, Sendable {
        case still
        case drawing(label: String?)
    }

    public static let side = BrandGlyph.side
    static let box = BrandGlyph.box, sigmaStroke = BrandGlyph.sigmaStroke, lineStroke = BrandGlyph.lineStroke, tileBox = BrandGlyph.tileBox, tileRadius = BrandGlyph.tileRadius
    static let sigmaPoints = BrandGlyph.sigma.map { CGPoint(x: $0.x, y: $0.y) }
    static let linePoints = BrandGlyph.line.map { CGPoint(x: $0.x, y: $0.y) }
    static let drawKey = "draw"

    public var look: Look {
        didSet { repaint() }
    }

    public let presentation: Presentation
    public let markSide: Double
    /// Shows the drawing mark held at this fraction of its cycle, whatever the motion: the kit's
    /// shots of its frames.
    package var held: Double? {
        didSet { move() }
    }

    private let mono: LabelFont?
    let glyph = NSView()
    let stage = CALayer()
    let tile = CAShapeLayer()
    let sigma = CAShapeLayer()
    let line = CAShapeLayer()
    private(set) lazy var watch = LoopWatch { [weak self] in self?.move() }

    /// The still mark's tile's corner, the mark `side` points square.
    static func tileCorner(side: Double) -> CGSize {
        let corner = tileRadius * side / tileBox
        return CGSize(width: corner, height: corner)
    }

    /// `mono`: the face of its label; with none it draws no label.
    public init(_ presentation: Presentation, side: Double = BrandMark.side, look: Look, mono: LabelFont? = nil) {
        self.presentation = presentation
        markSide = side
        self.look = look
        self.mono = mono
        super.init(frame: NSRect(x: 0, y: 0, width: side, height: side))
        glyph.wantsLayer = true
        addSubview(glyph)
        glyph.layer?.addSublayer(stage)
        let unit = side / (presentation == .still ? Self.tileBox : Self.box), inset = presentation == .still ? (Self.tileBox - Self.box) / 2 : 0
        let scale = CGAffineTransform(scaleX: unit, y: unit).translatedBy(x: inset, y: inset), corner = Self.tileCorner(side: side)
        tile.path = CGPath(roundedRect: CGRect(x: 0, y: 0, width: side, height: side), cornerWidth: corner.width, cornerHeight: corner.height, transform: nil)
        let sigmaPath = CGMutablePath(), linePath = CGMutablePath()
        sigmaPath.addLines(between: Self.sigmaPoints, transform: scale)
        linePath.addLines(between: Self.linePoints, transform: scale)
        sigma.path = sigmaPath
        line.path = linePath
        for (shape, width) in [(sigma, Self.sigmaStroke), (line, Self.lineStroke)] {
            shape.fillColor = nil
            shape.lineWidth = width * unit
            shape.lineCap = .round
            shape.lineJoin = .round
        }
        for shape in [tile, sigma, line] {
            shape.frame = CGRect(x: 0, y: 0, width: side, height: side)
            stage.addSublayer(shape)
        }
        tile.isHidden = presentation != .still
        setAccessibilityElement(true)
        switch presentation {
        case .still:
            setAccessibilityRole(.image)
            setAccessibilityLabel("Sail")
        case let .drawing(label):
            setAccessibilityRole(.progressIndicator)
            setAccessibilityLabel(label ?? "Busy")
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

    /// What the label says, as drawn: the eyebrow's capitals.
    var labelText: NSAttributedString? {
        guard case let .drawing(label?) = presentation, let mono else { return nil }
        return Draw.eyebrow(label, mono: mono, ink: look.textTertiary)
    }

    private var labelHeight: Double {
        let points = TextStyle.eyebrow.size
        return (TextLine.monoAscent * points).rounded() + (TextLine.monoDescent * points).rounded()
    }

    override public var intrinsicContentSize: NSSize {
        guard let labelText else { return NSSize(width: markSide, height: markSide) }
        return NSSize(width: max(markSide, Double(ceil(labelText.size().width))), height: markSide + Look.Space.l + labelHeight)
    }

    override public func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsLayout = true
    }

    override public func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        glyph.frame = backingAlignedRect(NSRect(x: (Double(bounds.width) - markSide) / 2, y: 0, width: markSide, height: markSide), options: .alignAllEdgesNearest)
        still {
            stage.frame = glyph.bounds
            stage.isGeometryFlipped = false
            stage.isGeometryFlipped = !stage.contentsAreFlipped()
        }
    }

    /// The label is centred by its glyphs' outlines, not its advance, which ends in the letter-spacing
    /// after the last capital.
    override public func draw(_: NSRect) {
        guard let labelText else { return }
        let ink = CTLineGetBoundsWithOptions(CTLineCreateWithAttributedString(labelText), .useGlyphPathBounds)
        Draw.line(labelText, x: (Double(bounds.width) - Double(ink.width)) / 2 - Double(ink.minX), baseline: TextLine.baseline(top: markSide + Look.Space.l, points: TextStyle.eyebrow.size))
    }

    override public func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        watch.watch(window)
    }

    override public func viewDidHide() {
        super.viewDidHide()
        move()
    }

    override public func viewDidUnhide() {
        super.viewDidUnhide()
        move()
    }

    /// Whether the mark is drawing itself now: one held at a point of its cycle stands still.
    package var isDrawing: Bool {
        [sigma, line].contains { $0.animation(forKey: Self.drawKey).map { $0.speed != 0 } ?? false }
    }

    /// The mark draws itself only where it can be seen: in a window not covered whole, not hidden nor under a hidden
    /// view, motion not reduced (or held, for the kit's shots).
    private func move() {
        guard presentation != .still, watch.shows(self), held != nil || !Motion.shared.reduced else {
            sigma.removeAnimation(forKey: Self.drawKey)
            line.removeAnimation(forKey: Self.drawKey)
            return
        }
        guard held != nil || !isDrawing else { return }
        let (draw, flare) = Self.cycle(heldAt: held)
        sigma.add(draw, forKey: Self.drawKey)
        line.add(flare, forKey: Self.drawKey)
    }

    /// One cycle of the mark, repeating, the design's numbers (``BrandCycle``), which the iPhone draws too:
    /// each step eases in and out (``BrandCycle/ease``), as Mast's keyframes do. Held at a fraction, it runs at speed 0
    /// from that point.
    static func cycle(heldAt fraction: Double?) -> (draw: CAAnimationGroup, flare: CAKeyframeAnimation) {
        let draw = CAAnimationGroup(), times = BrandCycle.sigmaTimes
        draw.animations = [
            keyframes("strokeEnd", BrandCycle.strokeEnd, at: times), keyframes("strokeStart", BrandCycle.strokeStart, at: times),
            keyframes("opacity", BrandCycle.sigmaOpacity, at: times),
        ]
        let flare = keyframes("opacity", BrandCycle.lineOpacity, at: BrandCycle.lineTimes)
        for animation in [draw, flare] as [CAAnimation] {
            animation.duration = Look.Timing.draw
            animation.repeatCount = .infinity
            if let fraction {
                animation.speed = 0
                animation.timeOffset = fraction * Look.Timing.draw
            }
        }
        return (draw, flare)
    }

    private static func keyframes(_ path: String, _ values: [Double], at times: [Double]) -> CAKeyframeAnimation {
        let animation = CAKeyframeAnimation(keyPath: path)
        animation.values = values
        animation.keyTimes = times.map { NSNumber(value: $0) }
        animation.timingFunctions = Array(repeating: Motion.draw, count: values.count - 1)
        animation.duration = Look.Timing.draw
        return animation
    }

    private func repaint() {
        still {
            tile.fillColor = NSColor(Tint(look.inverse)).cgColor
            sigma.strokeColor = presentation == .still ? NSColor(Tint(look.onInverse)).cgColor : NSColor(look.textSecondary).cgColor
            line.strokeColor = NSColor(Tint(Look.flare)).cgColor
        }
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    private func still(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }
}
