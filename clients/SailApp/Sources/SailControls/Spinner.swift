import AppKit
import SailLook

/// The spinner's layers: a ring, 14 pt at 1.5 pt unless asked otherwise, with a quarter arc
/// turning once a period, or holding still while motion is reduced. Its own layers, so it turns
/// about its centre wherever its host lays it.
@MainActor
package final class SpinnerRing {
    package static let size = 14.0, width = 1.5

    package let layer = CALayer()
    let arc = CAShapeLayer()
    let track = CAShapeLayer()
    /// Its work began under ``Look/Timing/skeletonDelay`` ago: it draws nothing yet, so a fast act shows no spinner.
    package private(set) var waiting = false
    private var late: DispatchWorkItem?

    package init(size: Double = SpinnerRing.size, width: Double = SpinnerRing.width) {
        let circle = CGPath(ellipseIn: CGRect(x: 0, y: 0, width: size, height: size).insetBy(dx: width / 2, dy: width / 2), transform: nil)
        for (shape, path) in [(track, circle), (arc, Self.quarter(size: size, width: width))] {
            shape.path = path
            shape.fillColor = nil
            shape.lineWidth = width
            shape.frame = CGRect(x: 0, y: 0, width: size, height: size)
            layer.addSublayer(shape)
        }
        layer.bounds = CGRect(x: 0, y: 0, width: size, height: size)
    }

    /// The turning quarter, at the top of the ring held still.
    package static func quarter(size: Double, width: Double) -> CGPath {
        let quarter = CGMutablePath()
        quarter.addArc(center: CGPoint(x: size / 2, y: size / 2), radius: (size - width) / 2, startAngle: .pi / 4, endAngle: 3 * .pi / 4, clockwise: false)
        return quarter
    }

    package func paint(_ ink: SpinnerInk, opacity: Double = 1) {
        still {
            track.strokeColor = NSColor(ink.track).cgColor
            arc.strokeColor = NSColor(ink.arc).cgColor
            layer.opacity = Float(opacity)
        }
    }

    /// Centred on `point` of its host's layer, upright whether or not the host is flipped, so the
    /// arc held still is at the top and it turns clockwise.
    package func place(at point: CGPoint, hidden: Bool) {
        still {
            layer.position = point
            layer.isHidden = hidden
            layer.isGeometryFlipped = false
            layer.isGeometryFlipped = layer.contentsAreFlipped()
        }
    }

    /// Its work began now: nothing drawn for ``Look/Timing/skeletonDelay``, then the ring; `false`, it drew at once again, as its
    /// work ended.
    package func begin(_ working: Bool) {
        late?.cancel()
        late = nil
        if working {
            let shown = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated { self?.wait(false) }
            }
            late = shown
            DispatchQueue.main.asyncAfter(deadline: .now() + Look.Timing.skeletonDelay, execute: shown)
        }
        wait(working)
    }

    private func wait(_ on: Bool) {
        waiting = on
        still {
            track.isHidden = on
            arc.isHidden = on
        }
    }

    package var isTurning: Bool {
        arc.animation(forKey: Self.turnKey) != nil
    }

    package func turn(_ on: Bool) {
        guard on, !Motion.shared.reduced else { return arc.removeAnimation(forKey: Self.turnKey) }
        guard !isTurning else { return }
        let turn = CABasicAnimation(keyPath: "transform.rotation.z")
        turn.fromValue = 0
        turn.toValue = -2 * Double.pi
        turn.duration = Look.Timing.turn
        turn.repeatCount = .infinity
        arc.add(turn, forKey: Self.turnKey)
    }

    private func still(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }

    static let turnKey = "turn"
}

/// A spinner on its own, in the working ink (``SpinnerInk/working(_:)``), turning only while it can be seen: in a window, neither it
/// nor what holds it hidden.
@MainActor
public final class Spinner: NSView {
    public var look: Look {
        didSet { ring.paint(.working(look)) }
    }

    let ring = SpinnerRing()
    private var seen = false

    public init(look: Look) {
        self.look = look
        super.init(frame: NSRect(x: 0, y: 0, width: SpinnerRing.size, height: SpinnerRing.size))
        wantsLayer = true
        layer?.addSublayer(ring.layer)
        ring.paint(.working(look))
        setAccessibilityElement(true)
        setAccessibilityRole(.progressIndicator)
        setAccessibilityLabel("Busy")
        NotificationCenter.default.addObserver(self, selector: #selector(motionChanged), name: Motion.changed, object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override public var intrinsicContentSize: NSSize {
        NSSize(width: SpinnerRing.size, height: SpinnerRing.size)
    }

    override public func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        ring.place(at: CGPoint(x: bounds.midX, y: bounds.midY), hidden: false)
    }

    override public func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        keepTurning()
    }

    override public func viewDidHide() {
        super.viewDidHide()
        keepTurning()
    }

    override public func viewDidUnhide() {
        super.viewDidUnhide()
        keepTurning()
    }

    @objc private func motionChanged() {
        keepTurning()
    }

    /// It turns while it can be seen: in a window, neither it nor what holds it hidden; each time it comes into sight it draws
    /// nothing for ``Look/Timing/skeletonDelay`` first, so work that ends sooner shows no spinner.
    private func keepTurning() {
        let now = window != nil && !isHiddenOrHasHiddenAncestor
        if now != seen { ring.begin(now) }
        seen = now
        ring.turn(now)
    }
}
