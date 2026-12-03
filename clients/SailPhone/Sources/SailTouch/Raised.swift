import SailDesign
import UIKit

/// One of the two shadows (`Look.Shadow`) cast by a rounded box: set behind what is lifted off the
/// page, with its frame, it draws each layer of the look's shadow and takes no touch. The phone's
/// one maker of a shadow, as `ShadowView` is the Mac's.
@MainActor
public final class Raised: UIView {
    public let depth: Look.Shadow
    private let radius: Double

    /// The shadow of a box in `radius` corners.
    public init(_ depth: Look.Shadow = .raised, radius: Double) {
        self.depth = depth
        self.radius = radius
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        isUserInteractionEnabled = false
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self]) { (raised: Raised, _) in raised.setNeedsLayout() }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("Raised is made in code")
    }

    /// The layers as drawn, one per layer of the look's shadow.
    public var cast: [CALayer] {
        layer.sublayers ?? []
    }

    override public func layoutSubviews() {
        super.layoutSubviews()
        let shadows = depth.layers(traitCollection.look)
        while cast.count < shadows.count {
            layer.addSublayer(CALayer())
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (shadow, cast) in zip(shadows, cast) {
            cast.frame = bounds
            let box = bounds.insetBy(dx: -shadow.spread, dy: -shadow.spread), corner = min(radius + shadow.spread, Look.Corner.full(Double(min(box.width, box.height))))
            cast.shadowPath = CGPath(roundedRect: box, cornerWidth: corner, cornerHeight: corner, transform: nil)
            cast.shadowColor = UIColor(Tint(shadow.color.rgb)).cgColor
            cast.shadowOpacity = Float(shadow.color.alpha)
            cast.shadowRadius = shadow.blur / 2
            cast.shadowOffset = CGSize(width: 0, height: shadow.y)
        }
        CATransaction.commit()
    }
}
