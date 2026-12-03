import SailDesign
import SailSurface
import UIKit

/// The row over the phone's keyboard in a terminal: the keys a terminal needs and that keyboard
/// lacks (Esc, Tab, Ctrl, the arrows), then Paste and the key that puts the keyboard away. Every
/// key is as tall as a finger needs and as wide, where the phone is wide enough for nine of
/// them; narrower, they share its width evenly, so each stays where the thumb learned it. An
/// arrow presses when the finger lands, so it can go on pressing under it; the others when it
/// lifts. Ctrl shows that it is held in the neutral fill of what is on, and with an ink edge
/// once it is locked. Its words and drawings stay the size the keys were made for, whatever the
/// person's text size, as the keyboard's own keys do.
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

    public init(type: TouchType) {
        keys = Dictionary(uniqueKeysWithValues: RowKey.allCases.map { ($0, KeyCap($0.word, icon: Self.icons[$0], type: type)) })
        hide = KeyCap(nil, icon: .keyboardDown, type: type)
        paste = KeyCap(nil, icon: .paste, type: type)
        super.init(frame: CGRect(x: 0, y: 0, width: 0, height: Look.touchTarget), inputViewStyle: .keyboard)
        let typed = UIStackView(arrangedSubviews: RowKey.allCases.compactMap { keys[$0] }), system = UIStackView(arrangedSubviews: [paste, hide])
        let line = UIStackView(arrangedSubviews: [typed, UIView(), system])
        line.translatesAutoresizingMaskIntoConstraints = false
        autoresizingMask = .flexibleWidth
        maximumContentSizeCategory = .large
        addSubview(line)
        let caps: [UIView] = typed.arrangedSubviews + system.arrangedSubviews, first = caps[0]
        let whole = first.widthAnchor.constraint(equalToConstant: Look.touchTarget)
        whole.priority = .defaultHigh
        NSLayoutConstraint.activate(
            [
                line.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor), line.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor),
                line.topAnchor.constraint(equalTo: topAnchor), line.heightAnchor.constraint(equalToConstant: Look.touchTarget),
                first.widthAnchor.constraint(lessThanOrEqualToConstant: Look.touchTarget), whole,
            ] + caps.dropFirst().map { $0.widthAnchor.constraint(equalTo: first.widthAnchor) }
        )
        wire()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("KeyRow is made in code")
    }

    public var enableInputClicksWhenVisible: Bool {
        true
    }

    private static let icons: [RowKey: LineIcon] = [.left: .arrowLeft, .down: .arrowDown, .up: .up, .right: .arrowRight]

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

/// One key of the row: a box as the one button's secondary kind paints it, at rest and pressed,
/// its word or its drawing in ink, and a neutral fill over it while it is held.
@MainActor
public final class KeyCap: UIControl {
    /// The box's height, inside a row as tall as a finger needs.
    static let height = ButtonSize.regular.height

    /// Ctrl held for one key, or locked: nothing on any other key.
    public var held = StickyControl.Hold.off {
        didSet { paint() }
    }

    private let box = Box(corner: ButtonSize.regular.radius)
    private let on = Box(corner: ButtonSize.regular.radius)

    init(_ word: String?, icon: LineIcon?, type: TouchType) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        let mark: UIView = icon.map { Icon($0, side: ButtonSize.mark) { $0.text } } ?? type.words(word ?? "", .small) { $0.text }
        mark.isUserInteractionEnabled = false
        mark.translatesAutoresizingMaskIntoConstraints = false
        for layer in [box, on, mark] {
            addSubview(layer)
        }
        let apart = Look.controlRoom / 2
        NSLayoutConstraint.activate([
            box.leadingAnchor.constraint(equalTo: leadingAnchor, constant: apart), box.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -apart),
            box.centerYAnchor.constraint(equalTo: centerYAnchor), box.heightAnchor.constraint(equalToConstant: Self.height),
            mark.centerXAnchor.constraint(equalTo: centerXAnchor), mark.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        on.fill(box)
        paint()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("KeyCap is made in code")
    }

    override public var isHighlighted: Bool {
        didSet { paint() }
    }

    private func paint() {
        let state = ButtonState(pressed: isHighlighted), held = held
        box.fill = { ButtonPaint(.secondary, state, look: $0).fill }
        box.edge = { ButtonPaint(.secondary, state, look: $0).edge }
        on.fill = { held == .off ? nil : $0.fillChosen }
        on.edge = { held == .locked ? $0.text : nil }
    }
}
