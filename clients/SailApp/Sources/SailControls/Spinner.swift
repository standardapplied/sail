import AppKit
import SailLook

/// The one spinner's shape, as the gallery draws it (`sail-plan/design/gallery/index.html`, `spin14`): in a 16-unit box a ring of
/// radius 5.75 with 24 of its 36.2 round drawn, about two thirds, no track under it, in a 1.5 pt line with round ends whatever
/// its side. AppKit's ring and the SwiftUI kit's draw from these numbers.
package enum SpinnerShape {
    package static let box = 16.0, ring = 5.75, drawn = 24.0, open = 12.2, width = 1.5

    /// How much of the ring the arc covers.
    package static let arc = drawn / (drawn + open)

    /// The ring's radius in a spinner `side` points square.
    package static func radius(side: Double) -> Double {
        ring * side / box
    }
}

/// The spinner's layers: an arc of a ring (``SpinnerShape``), 14 pt unless asked otherwise, turning once a period, or holding
/// still while motion is reduced. Its own layers, so it turns about its centre wherever its host lays it.
@MainActor
package final class SpinnerRing {
    package static let size = 14.0

    package let layer = CALayer()
    let arc = CAShapeLayer()
    /// Its work began under ``Look/Timing/skeletonDelay`` ago: it draws nothing yet, so a fast act shows no spinner.
    package private(set) var waiting = false
    private var late: DispatchWorkItem?

    package init(size: Double = SpinnerRing.size) {
        arc.path = Self.arc(size: size)
        arc.fillColor = nil
        arc.lineWidth = SpinnerShape.width
        arc.lineCap = .round
        arc.frame = CGRect(x: 0, y: 0, width: size, height: size)
        layer.addSublayer(arc)
        layer.bounds = CGRect(x: 0, y: 0, width: size, height: size)
    }

    /// The turning arc, its gap at the top of the ring held still.
    package static func arc(size: Double) -> CGPath {
        let arc = CGMutablePath(), open = 2 * Double.pi * (1 - SpinnerShape.arc)
        arc.addArc(
            center: CGPoint(x: size / 2, y: size / 2), radius: SpinnerShape.radius(side: size), startAngle: .pi / 2 - open / 2, endAngle: .pi / 2 + open / 2,
            clockwise: true
        )
        return arc
    }

    package func paint(_ ink: SpinnerInk, opacity: Double = 1) {
        still {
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
        still { arc.isHidden = on }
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
        turn.timingFunction = Motion.linear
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

/// A spinner on its own, in the working ink (``SpinnerInk/working(_:)``), turning only while it can be seen
/// (``LoopWatch``): in a window not covered whole, neither it nor what holds it hidden.
@MainActor
public final class Spinner: NSView {
    public var look: Look {
        didSet { ring.paint(.working(look)) }
    }

    let ring = SpinnerRing()
    private var seen = false
    private(set) lazy var watch = LoopWatch { [weak self] in self?.keepTurning() }

    public init(look: Look) {
        self.look = look
        super.init(frame: NSRect(x: 0, y: 0, width: SpinnerRing.size, height: SpinnerRing.size))
        wantsLayer = true
        layer?.addSublayer(ring.layer)
        ring.paint(.working(look))
        setAccessibilityElement(true)
        setAccessibilityRole(.progressIndicator)
        setAccessibilityLabel("Busy")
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
        watch.watch(window)
    }

    override public func viewDidHide() {
        super.viewDidHide()
        keepTurning()
    }

    override public func viewDidUnhide() {
        super.viewDidUnhide()
        keepTurning()
    }

    /// It turns while it can be seen; each time it comes to stand where it can be (in a window, not hidden) it draws nothing for
    /// ``Look/Timing/skeletonDelay`` first, so work that ends sooner shows no spinner. Its window covered and uncovered, it
    /// stops and turns again without that wait.
    private func keepTurning() {
        let now = window != nil && !isHiddenOrHasHiddenAncestor
        if now != seen { ring.begin(now) }
        seen = now
        ring.turn(watch.shows(self))
    }
}
