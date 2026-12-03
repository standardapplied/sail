import SailDesign
import UIKit

/// The one field: its eyebrow, a box as tall as a finger needs holding the system's own text input,
/// and the line under it, which is its help until something is refused: then the refusal's sentence
/// in the error ink and its remedy under that. With the keys its edge is the accent, as its caret.
@MainActor
public final class TouchField: UIView, UITextFieldDelegate {
    public nonisolated static let size = FieldSize.touch

    public let input = UITextField()
    /// The text changed under the person's hands.
    public var onEdit: @MainActor () -> Void = {}
    /// Return, on the keyboard.
    public var onReturn: @MainActor () -> Void = {}

    private let eyebrow: UILabel
    private let box = Box(corner: Look.Corner.control)
    private let sentence: UILabel
    private let under: UILabel

    public init(label: String, placeholder: String, secure: Bool, type: TouchType) {
        eyebrow = type.eyebrow(label)
        sentence = type.words("", .small) { Tint($0.error) }
        under = type.words("", .small) { $0.textSecondary }
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        input.font = type.font(Self.size.text)
        input.adjustsFontForContentSizeCategory = true
        input.textColor = .ink { $0.text }
        input.tintColor = .ground { $0.accent }
        input.attributedPlaceholder = NSAttributedString(string: placeholder, attributes: [.foregroundColor: UIColor.ink { $0.textTertiary }])
        input.isSecureTextEntry = secure
        input.autocapitalizationType = .none
        input.autocorrectionType = .no
        input.spellCheckingType = .no
        input.keyboardType = secure ? .asciiCapable : .URL
        input.returnKeyType = .go
        input.delegate = self
        input.addAction(UIAction { [unowned self] _ in onEdit() }, for: .editingChanged)
        input.translatesAutoresizingMaskIntoConstraints = false
        let holder = UIView()
        holder.translatesAutoresizingMaskIntoConstraints = false
        holder.addSubview(box)
        holder.addSubview(input)
        box.fill(holder)
        let column = UIStackView(arrangedSubviews: [eyebrow, holder, sentence, under])
        column.axis = .vertical
        column.spacing = FieldSize.gap
        addSubview(column)
        column.fill(self)
        NSLayoutConstraint.activate([
            holder.heightAnchor.constraint(greaterThanOrEqualToConstant: Self.size.height),
            input.leadingAnchor.constraint(equalTo: holder.leadingAnchor, constant: Self.size.textInset),
            input.trailingAnchor.constraint(equalTo: holder.trailingAnchor, constant: -Self.size.textInset),
            input.topAnchor.constraint(equalTo: holder.topAnchor), input.bottomAnchor.constraint(equalTo: holder.bottomAnchor),
        ])
        paint()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("TouchField is made in code")
    }

    /// The line under the box while nothing is refused.
    public var help = "" {
        didSet { paint() }
    }

    /// What was refused and what to do, a line each; none while nothing is.
    public var refusal: [String] = [] {
        didSet { paint() }
    }

    public var isEnabled = true {
        didSet { paint() }
    }

    /// With the keys its edge stays as at rest and its caret is the mark, as the chat box: a
    /// field in a card whose edge and one button already say what to do.
    public var quiet = false {
        didSet { paint() }
    }

    /// What it is doing, as the design's states name it.
    public var doing: FieldState {
        FieldState(enabled: isEnabled, editing: input.isFirstResponder && !quiet, failed: !refusal.isEmpty)
    }

    public func textFieldDidBeginEditing(_: UITextField) {
        paint()
    }

    public func textFieldDidEndEditing(_: UITextField) {
        paint()
    }

    public func textFieldShouldReturn(_: UITextField) -> Bool {
        onReturn()
        return false
    }

    private func paint() {
        let state = doing
        box.fill = { FieldPaint(Self.size, state, look: $0).fill }
        box.edge = { FieldPaint(Self.size, state, look: $0).edge }
        box.alpha = FieldPaint(Self.size, state, look: .light).boxOpacity
        eyebrow.textColor = .ink { FieldPaint(Self.size, state, look: $0).eyebrow }
        input.isEnabled = isEnabled
        sentence.text = refusal.first
        sentence.isHidden = refusal.isEmpty
        under.text = refusal.isEmpty ? help : refusal.dropFirst().first
        under.isHidden = (under.text ?? "").isEmpty
    }
}
