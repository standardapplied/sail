import SailDesign
import UIKit

/// Sail's mark, still, on its tile turned over to ink: the welcome's.
@MainActor
public final class Mark: UIView {
    private let tile = CAShapeLayer(), sigma = CAShapeLayer(), line = CAShapeLayer()

    public init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        isUserInteractionEnabled = false
        let side = BrandGlyph.side, unit = side / BrandGlyph.tileBox, inset = (BrandGlyph.tileBox - BrandGlyph.box) / 2
        let corner = BrandGlyph.tileRadius * unit
        tile.path = CGPath(roundedRect: CGRect(x: 0, y: 0, width: side, height: side), cornerWidth: corner, cornerHeight: corner, transform: nil)
        for (shape, points, width) in [(sigma, BrandGlyph.sigma, BrandGlyph.sigmaStroke), (line, BrandGlyph.line, BrandGlyph.lineStroke)] {
            let path = CGMutablePath()
            path.addLines(between: points.map { CGPoint(x: ($0.x + inset) * unit, y: ($0.y + inset) * unit) })
            shape.path = path
            shape.fillColor = nil
            shape.lineWidth = width * unit
            shape.lineCap = .round
            shape.lineJoin = .round
        }
        [tile, sigma, line].forEach(layer.addSublayer)
        NSLayoutConstraint.activate([widthAnchor.constraint(equalToConstant: side), heightAnchor.constraint(equalToConstant: side)])
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self]) { (mark: Mark, _) in mark.paint() }
        paint()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("Mark is made in code")
    }

    private func paint() {
        let look = traitCollection.look
        tile.fillColor = UIColor(Tint(look.inverse)).cgColor
        sigma.strokeColor = UIColor(Tint(look.onInverse)).cgColor
        line.strokeColor = UIColor(Tint(look.accent)).cgColor
    }
}
