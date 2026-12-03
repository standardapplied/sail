import SailDesign
import UIKit

/// Work under way: a ring with an arc that turns once every `Look.Timing.turn`, still under Reduce
/// Motion. Its inks are the caller's: the working ink on paper, a filled button's own on its fill.
@MainActor
public final class Spinner: UIView {
    public static let side = ButtonSize.mark

    public var inks: @Sendable (Look) -> SpinnerInk = SpinnerInk.working {
        didSet { paint() }
    }

    private let track = CAShapeLayer(), arc = CAShapeLayer()

    public init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        isUserInteractionEnabled = false
        let ring = CGRect(x: 0, y: 0, width: Self.side, height: Self.side).insetBy(dx: Look.hairline, dy: Look.hairline)
        for (layer, end) in [(track, 1.0), (arc, 0.3)] {
            layer.frame = CGRect(x: 0, y: 0, width: Self.side, height: Self.side)
            layer.path = CGPath(ellipseIn: ring, transform: nil)
            layer.fillColor = nil
            layer.lineWidth = 2 * Look.hairline
            layer.lineCap = .round
            layer.strokeEnd = end
            self.layer.addSublayer(layer)
        }
        NSLayoutConstraint.activate([widthAnchor.constraint(equalToConstant: Self.side), heightAnchor.constraint(equalToConstant: Self.side)])
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self]) { (spinner: Spinner, _) in spinner.paint() }
        paint()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("Spinner is made in code")
    }

    override public func didMoveToWindow() {
        super.didMoveToWindow()
        arc.removeAnimation(forKey: "turn")
        guard window != nil, !UIAccessibility.isReduceMotionEnabled else { return }
        let turn = CABasicAnimation(keyPath: "transform.rotation.z")
        turn.fromValue = 0
        turn.toValue = 2 * Double.pi
        turn.duration = Look.Timing.turn
        turn.repeatCount = .infinity
        arc.add(turn, forKey: "turn")
    }

    private func paint() {
        let ink = inks(traitCollection.look)
        track.strokeColor = UIColor(ink.track).cgColor
        arc.strokeColor = UIColor(ink.arc).cgColor
    }
}
