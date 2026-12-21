import SailDesign
import SailSurface
import SailTouchLook
import UIKit

/// The row over the phone's keyboard in a terminal: the keys a terminal needs and that keyboard lacks (Esc, Tab, Ctrl, the
/// arrows), then Paste and the key that puts the keyboard away. Every key is as tall as a finger needs and as wide, where the
/// phone is wide enough for nine of them; narrower, they share its width evenly, so each stays where the thumb learned it. An
/// arrow presses when the finger lands, so it can go on pressing under it; the others when it lifts. Ctrl shows that it is held
/// in the chosen fill, and with an ink edge once it is locked. Its words and drawings stay the size the keys were made for,
/// whatever the person's text size, as the keyboard's own keys do.
@MainActor
public final class KeyRow: UIInputView, UIInputViewAudioFeedback {
    /// A key went down, or an arrow pressed again under a resting finger's first touch.
    public var onKey: @MainActor (RowKey) -> Void = { _ in }
    /// The finger left the arrow it rested on.
    public var onRelease: @MainActor (RowKey) -> Void = { _ in }
    public var onPaste: @MainActor () -> Void = {}
    public var onHide: @MainActor () -> Void = {}

    public let keys: [RowKey: KeyCap]
    public let paste: KeyCap
    public let hide: KeyCap

    /// How Ctrl is held, as its key shows it.
    public var control = StickyControl.Hold.off {
        didSet { keys[.control]?.held = control }
    }

    /// The row's height: a finger's.
    public static let height = Look.Size.bar

    public init() {
        keys = Dictionary(uniqueKeysWithValues: RowKey.allCases.map { ($0, KeyCap(Self.faces[$0] ?? .word("")) )})
        hide = KeyCap(.symbol("keyboard.chevron.compact.down", "Hide the keyboard"))
        paste = KeyCap(.symbol("doc.on.clipboard", "Paste"))
        super.init(frame: CGRect(x: 0, y: 0, width: 0, height: Self.height), inputViewStyle: .keyboard)
        let typed = UIStackView(arrangedSubviews: RowKey.allCases.compactMap { keys[$0] }), system = UIStackView(arrangedSubviews: [paste, hide])
        let line = UIStackView(arrangedSubviews: [typed, UIView(), system])
        line.translatesAutoresizingMaskIntoConstraints = false
        autoresizingMask = .flexibleWidth
        allowsSelfSizing = true
        maximumContentSizeCategory = .large
        addSubview(line)
        let caps: [UIView] = typed.arrangedSubviews + system.arrangedSubviews, first = caps[0]
        let whole = first.widthAnchor.constraint(equalToConstant: Self.height)
        whole.priority = .defaultHigh
        NSLayoutConstraint.activate(
            [
                line.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor), line.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor),
                line.topAnchor.constraint(equalTo: topAnchor), line.heightAnchor.constraint(equalToConstant: Self.height),
                first.widthAnchor.constraint(lessThanOrEqualToConstant: Self.height), whole,
            ] + caps.dropFirst().map { $0.widthAnchor.constraint(equalTo: first.widthAnchor) }
        )
        wire()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("KeyRow is made in code")
    }

    override public var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: Self.height)
    }

    public var enableInputClicksWhenVisible: Bool {
        true
    }

    private static let faces: [RowKey: KeyCap.Face] = [
        .escape: .word("esc"), .tab: .word("tab"), .control: .word("ctrl"),
        .left: .symbol("arrow.left", "Left"), .down: .symbol("arrow.down", "Down"), .up: .symbol("arrow.up", "Up"), .right: .symbol("arrow.right", "Right"),
    ]

    private func wire() {
        for (key, cap) in keys {
            cap.addAction(UIAction { [unowned self] _ in press(key) }, for: key.repeats ? .touchDown : .touchUpInside)
            guard key.repeats else { continue }
            cap.addAction(UIAction { [unowned self] _ in onRelease(key) }, for: [.touchUpInside, .touchUpOutside, .touchCancel])
        }
        paste.addAction(UIAction { [unowned self] _ in onPaste() }, for: .touchUpInside)
        hide.addAction(UIAction { [unowned self] _ in onHide() }, for: .touchUpInside)
    }

    private func press(_ key: RowKey) {
        UIDevice.current.playInputClick()
        onKey(key)
    }
}

/// One key of the row: a box of the secondary button's kind at rest and pressed, its word or drawing in ink, and the chosen fill
/// over it while it is held.
@MainActor
public final class KeyCap: UIControl {
    /// What a key shows.
    enum Face {
        case word(String)
        case symbol(String, String)
    }

    /// The box's height, inside a row as tall as a finger needs.
    static let height = Look.Size.controlLarge + 4

    /// Ctrl held for one key, or locked: nothing on any other key.
    public var held = StickyControl.Hold.off {
        didSet { paint() }
    }

    private let box = UIView()
    private let on = UIView()

    init(_ face: Face) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        let mark: UIView
        switch face {
        case let .word(word):
            let label = UILabel()
            label.text = word
            label.font = TouchFont.ui(TouchFont.mono(.key.weighted(.medium), size: TextStyle<TextFace.Sans>.body.size))
            label.textColor = .look(\.text)
            mark = label
            accessibilityLabel = word == "esc" ? "Escape" : word == "ctrl" ? "Control" : word.capitalized
        case let .symbol(name, label):
            let image = UIImageView(image: UIImage(systemName: name, withConfiguration: TouchFont.symbolConfiguration(.l, weight: .medium)))
            image.tintColor = .look(\.text)
            mark = image
            accessibilityLabel = label
        }
        isAccessibilityElement = true
        accessibilityTraits = .keyboardKey
        mark.isUserInteractionEnabled = false
        mark.translatesAutoresizingMaskIntoConstraints = false
        for layer in [box, on] {
            layer.isUserInteractionEnabled = false
            layer.translatesAutoresizingMaskIntoConstraints = false
            layer.layer.cornerRadius = Look.Corner.control
            layer.layer.cornerCurve = .continuous
            layer.layer.borderWidth = 0
        }
        [box, on, mark].forEach(addSubview)
        let apart = Look.controlRoom / 2
        NSLayoutConstraint.activate([
            box.leadingAnchor.constraint(equalTo: leadingAnchor, constant: apart), box.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -apart),
            box.centerYAnchor.constraint(equalTo: centerYAnchor), box.heightAnchor.constraint(equalToConstant: Self.height),
            on.leadingAnchor.constraint(equalTo: box.leadingAnchor), on.trailingAnchor.constraint(equalTo: box.trailingAnchor),
            on.topAnchor.constraint(equalTo: box.topAnchor), on.bottomAnchor.constraint(equalTo: box.bottomAnchor),
            mark.centerXAnchor.constraint(equalTo: centerXAnchor), mark.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        paint()
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self]) { (cap: KeyCap, _) in cap.paint() }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("KeyCap is made in code")
    }

    override public var isHighlighted: Bool {
        didSet { paint() }
    }

    private func paint() {
        let look = Look.current(traitCollection), pressed = isHighlighted, held = held
        box.backgroundColor = UIColor(pressed ? look.fillPressed : look.fillWell)
        box.layer.borderColor = UIColor(look.separatorStrong).cgColor
        box.layer.borderWidth = 0.5
        on.backgroundColor = held == .off ? .clear : UIColor(look.fillChosen)
        on.layer.borderColor = UIColor(look.text).cgColor
        on.layer.borderWidth = held == .locked ? 1.5 : 0
    }
}
