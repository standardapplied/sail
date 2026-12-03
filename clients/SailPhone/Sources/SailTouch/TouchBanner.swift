import SailDesign
import UIKit

/// Something said while the page still works (DESIGN.md's Banner): a box in its tone's paint, the
/// tone's mark, the words, and at most one thing to do about it. Information is quiet on the
/// surface; a warning or an error wears its tone. Hidden until it has something to say.
@MainActor
public final class TouchBanner: UIView {
    public let words: UILabel
    /// What it offers, while it offers anything.
    public let button: TouchButton
    private let box = Box(corner: Look.Corner.panel)
    private let mark = Icon(BannerTone.info.icon, side: LineIcon.side)
    private var pressed: @MainActor () -> Void = {}

    public init(type: TouchType) {
        words = type.words("", .label) { $0.text }
        button = TouchButton("", .secondary, size: .small, type: type)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        isHidden = true
        let line = UIStackView(arrangedSubviews: [mark, words, button])
        line.spacing = Look.Space.s
        line.alignment = .center
        words.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.addAction(UIAction { [unowned self] _ in pressed() }, for: .touchUpInside)
        addSubview(box)
        addSubview(line)
        box.fill(self)
        line.fill(self, inset: Look.Space.m)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("TouchBanner is made in code")
    }

    /// What it says now, nil while hidden.
    public var said: String? {
        isHidden ? nil : words.text
    }

    /// Says `text` in `tone`, offering `offer` when given, which runs `pressed`.
    public func show(_ text: String, tone: BannerTone = .info, offer: String? = nil, pressed: @escaping @MainActor () -> Void = {}) {
        let paint: @Sendable (Look) -> BannerPaint = { tone == .info ? BannerPaint(quiet: $0) : BannerPaint(tone, look: $0) }
        box.fill = { Tint(paint($0).fill) }
        box.edge = { paint($0).edge }
        mark.icon = tone.icon
        mark.ink = { paint($0).mark }
        words.text = text
        button.title = offer ?? ""
        button.isHidden = offer == nil
        self.pressed = pressed
        isHidden = false
    }

    public func hide() {
        isHidden = true
    }
}
