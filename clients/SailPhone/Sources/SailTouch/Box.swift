import SailDesign
import UIKit

/// A rounded box with a 1 pt edge: what a button, a field and a list's frame are drawn on. Its fill
/// and edge are tokens, read again when the look changes, as a layer's edge keeps no token.
@MainActor
public final class Box: UIView {
    public var fill: (@Sendable (Look) -> Tint?) = { _ in nil } {
        didSet { paint() }
    }

    public var edge: (@Sendable (Look) -> Tint?) = { _ in nil } {
        didSet { paint() }
    }

    public init(corner: Double) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        isUserInteractionEnabled = false
        layer.cornerRadius = corner
        layer.cornerCurve = .continuous
        layer.borderWidth = Look.hairline
        layer.masksToBounds = true
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self]) { (box: Box, _) in box.paint() }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("Box is made in code")
    }

    private func paint() {
        let look = traitCollection.look
        backgroundColor = fill(look).map(UIColor.init) ?? .clear
        layer.borderColor = (edge(look).map(UIColor.init) ?? .clear).cgColor
    }
}

public extension UIView {
    /// This view in a row of its own, at the row's leading edge and no wider than it needs: no
    /// empty view pads the row, whose size nothing would decide.
    func atLeading() -> UIStackView {
        let row = UIStackView(arrangedSubviews: [self])
        row.axis = .vertical
        row.alignment = .leading
        return row
    }

    /// Centres this view in `guide`, as wide as it and never wider than words read comfortably.
    func keepReadable(in guide: UILayoutGuide) {
        let whole = widthAnchor.constraint(equalTo: guide.widthAnchor)
        whole.priority = UILayoutPriority(UILayoutPriority.required.rawValue - 1)
        NSLayoutConstraint.activate([centerXAnchor.constraint(equalTo: guide.centerXAnchor), widthAnchor.constraint(lessThanOrEqualToConstant: Look.readableWidth), whole])
    }

    /// Pins this view to `other`'s edges, `inset` in on every side.
    func fill(_ other: UIView, inset: Double = 0) {
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            leadingAnchor.constraint(equalTo: other.leadingAnchor, constant: inset), trailingAnchor.constraint(equalTo: other.trailingAnchor, constant: -inset),
            topAnchor.constraint(equalTo: other.topAnchor, constant: inset), bottomAnchor.constraint(equalTo: other.bottomAnchor, constant: -inset),
        ])
    }
}
