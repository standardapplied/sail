import SailDesign
import UIKit

/// The one button: a kind of the design's, painted by `ButtonPaint` in every state, with a box as
/// tall as a finger needs unless it is the small one, which stands in a line of words (a code
/// block's Copy, Jump to Latest) and still takes its touches from as much room as a finger needs.
/// An icon may lead its words. Busy, it keeps its place, shows the spinner before its words and
/// takes no tap.
@MainActor
public final class TouchButton: UIControl {
    public let kind: ButtonKind
    public let size: ButtonSize

    private let box: Box
    private let label: UILabel
    private let spinner = Spinner()
    private let icon: Icon?
    private let type: TouchType

    public init(_ title: String, _ kind: ButtonKind, size: ButtonSize = .touch, icon: LineIcon? = nil, type: TouchType) {
        self.kind = kind
        self.size = size
        self.type = type
        box = Box(corner: size.radius)
        label = type.words(title, size.label) { $0.text }
        self.icon = icon.map { Icon($0, side: ButtonSize.mark) { ButtonPaint(kind, ButtonState(), look: $0).label } }
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        label.numberOfLines = 1
        label.isUserInteractionEnabled = false
        let line = UIStackView(arrangedSubviews: [spinner] + [self.icon].compactMap { $0 } + [label])
        line.spacing = ButtonSize.markGap
        line.alignment = .center
        line.isUserInteractionEnabled = false
        line.translatesAutoresizingMaskIntoConstraints = false
        addSubview(box)
        addSubview(line)
        box.fill(self)
        let snug = heightAnchor.constraint(equalToConstant: size.height), room = size.height < Look.touchTarget ? Look.hairline : Look.Space.s
        /// Just under the words' own resistance to being cut: larger text makes it taller.
        snug.priority = UILayoutPriority(UILayoutPriority.defaultHigh.rawValue - 1)
        NSLayoutConstraint.activate([
            snug, heightAnchor.constraint(greaterThanOrEqualToConstant: size.height),
            line.centerXAnchor.constraint(equalTo: centerXAnchor), line.centerYAnchor.constraint(equalTo: centerYAnchor),
            line.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: size.padding),
            line.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: room),
            line.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -room),
        ])
        paint()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("TouchButton is made in code")
    }

    public var title: String {
        get { label.text ?? "" }
        set {
            label.text = newValue
            invalidateIntrinsicContentSize()
        }
    }

    /// Where nothing stretches it, as wide as its icon, its words and their padding.
    override public var intrinsicContentSize: CGSize {
        let mark = icon == nil ? 0 : ButtonSize.mark + ButtonSize.markGap
        return CGSize(width: mark + label.intrinsicContentSize.width + 2 * size.padding, height: size.height)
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
        let reach = max(0, (Look.touchTarget - bounds.height) / 2)
        return !busy && bounds.insetBy(dx: 0, dy: -reach).contains(point)
    }

    private func paint() {
        let kind = kind, state = doing
        box.fill = { ButtonPaint(kind, state, look: $0).fill }
        box.edge = { ButtonPaint(kind, state, look: $0).edge }
        label.textColor = .ink { ButtonPaint(kind, state, look: $0).label }
        label.font = type.font(ButtonPaint(kind, state, look: .light).strong ? size.label.weighted(.semibold) : size.label)
        alpha = ButtonPaint(kind, state, look: .light).opacity
        spinner.isHidden = !busy
        spinner.inks = { ButtonPaint(kind, state, look: $0).spinner }
    }
}
