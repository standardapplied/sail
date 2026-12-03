import SailDesign
import UIKit

/// The one link: a line of words in ink over the accent's 1 pt underline, which says they lead
/// somewhere. One line, so it is as wide as its words wherever it stands in a row.
/// Its touches are taken from as much room as a finger needs, whatever its words measure.
@MainActor
public final class TouchLink: UIControl {
    private let label: UILabel

    public init(_ words: String, type: TouchType, tapped: @escaping @MainActor () -> Void) {
        label = type.words(words, .small.weighted(.medium)) { $0.text }
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        addAction(UIAction { _ in tapped() }, for: .touchUpInside)
        label.isUserInteractionEnabled = false
        label.numberOfLines = 1
        label.setContentHuggingPriority(.required, for: .horizontal)
        let underline = UIView()
        underline.backgroundColor = .ground { $0.accent }
        underline.isUserInteractionEnabled = false
        underline.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        addSubview(underline)
        label.fill(self)
        NSLayoutConstraint.activate([
            underline.leadingAnchor.constraint(equalTo: leadingAnchor), underline.trailingAnchor.constraint(equalTo: trailingAnchor),
            underline.topAnchor.constraint(equalTo: label.bottomAnchor), underline.heightAnchor.constraint(equalToConstant: Look.hairline),
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("TouchLink is made in code")
    }

    public var words: String {
        label.text ?? ""
    }

    override public var isHighlighted: Bool {
        didSet { alpha = isHighlighted ? Look.dim : 1 }
    }

    override public func point(inside point: CGPoint, with _: UIEvent?) -> Bool {
        let reach = max(0, (Look.touchTarget - bounds.height) / 2)
        return bounds.insetBy(dx: -reach, dy: -reach).contains(point)
    }
}
