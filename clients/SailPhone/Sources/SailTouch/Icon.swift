import SailDesign
import UIKit

/// One of the app's line icons, drawn from its strokes in the ink of the words beside it, and as
/// large beside them at every text size: its side grows with the person's text as the words do.
@MainActor
public final class Icon: UIView {
    public var icon: LineIcon {
        didSet {
            (shape.path, solid.path) = Self.paths(icon, side: side)
            paint()
        }
    }

    /// `side` points at the standard text size, as large as the body text is in `traits`.
    public static func scaled(_ side: Double, in traits: UITraitCollection) -> Double {
        Double(UIFontMetrics(forTextStyle: .body).scaledValue(for: side, compatibleWith: traits))
    }

    /// Its side now, at the person's text size.
    public private(set) var side: Double

    public var ink: @Sendable (Look) -> Tint {
        didSet { paint() }
    }

    private let base: Double
    private var wide = NSLayoutConstraint(), tall = NSLayoutConstraint()
    private let shape = CAShapeLayer()
    private let solid = CAShapeLayer()

    public init(_ icon: LineIcon, side: Double, ink: @escaping @Sendable (Look) -> Tint = { $0.textSecondary }) {
        self.icon = icon
        base = side
        self.side = side
        self.ink = ink
        super.init(frame: .zero)
        (wide, tall) = (widthAnchor.constraint(equalToConstant: side), heightAnchor.constraint(equalToConstant: side))
        NSLayoutConstraint.activate([wide, tall])
        translatesAutoresizingMaskIntoConstraints = false
        isUserInteractionEnabled = false
        shape.fillColor = nil
        shape.lineCap = .round
        shape.lineJoin = .round
        layer.addSublayer(shape)
        layer.addSublayer(solid)
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self]) { (icon: Icon, _) in icon.paint() }
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (icon: Icon, _) in icon.size() }
        size()
    }

    private func size() {
        side = Self.scaled(base, in: traitCollection)
        wide.constant = side
        tall.constant = side
        shape.lineWidth = LineIcon.width * side / LineIcon.side
        (shape.path, solid.path) = Self.paths(icon, side: side)
        invalidateIntrinsicContentSize()
        paint()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("Icon is made in code")
    }

    /// Turned a quarter, a disclosure's chevron opening: animated by the caller's own block.
    public var turned = false {
        didSet { transform = turned ? CGAffineTransform(rotationAngle: .pi / 2) : .identity }
    }

    private func paint() {
        let colour = UIColor(ink(traitCollection.look)).cgColor
        shape.strokeColor = colour
        solid.fillColor = colour
        let mirrored = icon.mirrors && effectiveUserInterfaceLayoutDirection == .rightToLeft
        layer.sublayerTransform = mirrored ? CATransform3DMakeAffineTransform(CGAffineTransform(translationX: side, y: 0).scaledBy(x: -1, y: 1)) : CATransform3DIdentity
    }

    /// The icon as a picture the system tints itself: a tab's.
    public static func image(_ icon: LineIcon, side: Double) -> UIImage {
        let (strokes, fills) = paths(icon, side: side)
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { drawing in
            let context = drawing.cgContext
            context.setLineCap(.round)
            context.setLineJoin(.round)
            context.setLineWidth(LineIcon.width * side / LineIcon.side)
            context.addPath(strokes)
            context.strokePath()
            context.addPath(fills)
            context.fillPath()
        }.withRenderingMode(.alwaysTemplate)
    }

    /// The icon's strokes, and what of it is filled (a dot, a block), at `side` points.
    static func paths(_ icon: LineIcon, side: Double) -> (strokes: CGPath, fills: CGPath) {
        let scale = side / LineIcon.side
        let strokes = CGMutablePath(), fills = CGMutablePath()
        func point(_ point: LineIcon.Point) -> CGPoint {
            CGPoint(x: point.x * scale, y: point.y * scale)
        }
        func disc(_ centre: LineIcon.Point, _ reach: Double) -> CGRect {
            CGRect(x: (centre.x - reach) * scale, y: (centre.y - reach) * scale, width: 2 * reach * scale, height: 2 * reach * scale)
        }
        for stroke in icon.strokes {
            switch stroke {
            case let .lines(points, closed):
                strokes.addLines(between: points.map(point))
                if closed { strokes.closeSubpath() }
            case let .circle(centre, reach):
                strokes.addEllipse(in: disc(centre, reach))
            case let .arc(centre, reach, from, to):
                let start = from * .pi / 180
                strokes.move(to: point(LineIcon.Point(centre.x + reach * cos(start), centre.y + reach * sin(start))))
                strokes.addArc(center: point(centre), radius: reach * scale, startAngle: start, endAngle: to * .pi / 180, clockwise: false)
            case let .dot(centre, reach):
                fills.addEllipse(in: disc(centre, reach))
            case let .block(origin, side, corner):
                let block = CGRect(x: origin.x * scale, y: origin.y * scale, width: side * scale, height: side * scale)
                strokes.addRoundedRect(in: block, cornerWidth: corner * scale, cornerHeight: corner * scale)
                fills.addRoundedRect(in: block, cornerWidth: corner * scale, cornerHeight: corner * scale)
            }
        }
        return (strokes, fills)
    }
}
