import SailDesign
import UIKit

/// The one button: a kind of the design's, painted by `ButtonPaint` in every state, with a box as
/// tall as a finger needs. Busy, it keeps its place, shows the spinner before its words and takes
/// no tap.
@MainActor
public final class TouchButton: UIControl {
    public let kind: ButtonKind
    public nonisolated static let size = ButtonSize.touch

    private let box = Box(corner: size.radius)
    private let label: UILabel
    private let spinner = Spinner()
    private let type: TouchType

    public init(_ title: String, _ kind: ButtonKind, type: TouchType) {
        self.kind = kind
        self.type = type
        label = type.words(title, Self.size.label) { $0.text }
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        label.numberOfLines = 1
        label.isUserInteractionEnabled = false
        let line = UIStackView(arrangedSubviews: [spinner, label])
        line.spacing = ButtonSize.markGap
        line.alignment = .center
        line.isUserInteractionEnabled = false
        line.translatesAutoresizingMaskIntoConstraints = false
        addSubview(box)
        addSubview(line)
        box.fill(self)
        let snug = heightAnchor.constraint(equalToConstant: Self.size.height)
        /// Just under the words' own resistance to being cut: larger text makes it taller.
        snug.priority = UILayoutPriority(UILayoutPriority.defaultHigh.rawValue - 1)
        NSLayoutConstraint.activate([
            snug, heightAnchor.constraint(greaterThanOrEqualToConstant: Self.size.height),
            line.centerXAnchor.constraint(equalTo: centerXAnchor), line.centerYAnchor.constraint(equalTo: centerYAnchor),
            line.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: Self.size.padding),
            line.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: Look.Space.s),
            line.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -Look.Space.s),
        ])
        paint()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("TouchButton is made in code")
    }

    public var title: String {
        get { label.text ?? "" }
        set { label.text = newValue }
    }

    /// Something this button began is under way.
    public var busy = false {
        didSet { paint() }
    }

    override public var isHighlighted: Bool {
        didSet { paint() }
    }

    override public var isEnabled: Bool {
        didSet { paint() }
    }

    /// What it is doing, as the design's states name it.
    public var doing: ButtonState {
        ButtonState(enabled: isEnabled, pressed: isHighlighted, busy: busy)
    }

    override public func point(inside point: CGPoint, with _: UIEvent?) -> Bool {
        !busy && bounds.contains(point)
    }

    private func paint() {
        let kind = kind, state = doing
        box.fill = { ButtonPaint(kind, state, look: $0).fill }
        box.edge = { ButtonPaint(kind, state, look: $0).edge }
        label.textColor = .ink { ButtonPaint(kind, state, look: $0).label }
        label.font = type.font(ButtonPaint(kind, state, look: .light).strong ? Self.size.label.weighted(.semibold) : Self.size.label)
        alpha = ButtonPaint(kind, state, look: .light).opacity
        spinner.isHidden = !busy
        spinner.inks = { ButtonPaint(kind, state, look: $0).spinner }
    }
}
