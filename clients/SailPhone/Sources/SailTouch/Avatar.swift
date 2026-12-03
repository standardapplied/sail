import SailDesign
import UIKit

/// The person's initial on a disc turned over to ink: their account, in a bar. The disc is drawn at
/// its own size, as a bar's items keep theirs at every text size; a finger has the whole target.
@MainActor
public final class Avatar: UIControl {
    private let disc = CAShapeLayer()
    private let letter = UILabel()

    public init(_ initial: String, type: TouchType, tapped: @escaping @MainActor () -> Void) {
        super.init(frame: CGRect(x: 0, y: 0, width: Look.touchTarget, height: Look.touchTarget))
        translatesAutoresizingMaskIntoConstraints = false
        addAction(UIAction { _ in tapped() }, for: .touchUpInside)
        let inset = (Look.touchTarget - Look.avatarSide) / 2
        disc.path = CGPath(ellipseIn: CGRect(x: inset, y: inset, width: Look.avatarSide, height: Look.avatarSide), transform: nil)
        layer.addSublayer(disc)
        letter.text = initial
        letter.font = type.font(.small.weighted(.semibold), in: UITraitCollection(preferredContentSizeCategory: .large))
        letter.textAlignment = .center
        letter.isUserInteractionEnabled = false
        addSubview(letter)
        letter.fill(self)
        NSLayoutConstraint.activate([widthAnchor.constraint(equalToConstant: Look.touchTarget), heightAnchor.constraint(equalToConstant: Look.touchTarget)])
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self]) { (avatar: Avatar, _) in avatar.paint() }
        paint()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("Avatar is made in code")
    }

    public var initial: String {
        letter.text ?? ""
    }

    /// Where the disc is drawn, in the avatar's own bounds.
    public var drawn: CGRect {
        disc.path?.boundingBox ?? .zero
    }

    override public var isHighlighted: Bool {
        didSet { alpha = isHighlighted ? Look.dim : 1 }
    }

    private func paint() {
        let mark = traitCollection.look.menuAvatar
        disc.fillColor = mark.fill.map(UIColor.init)?.cgColor
        letter.textColor = UIColor(mark.ink)
    }
}
