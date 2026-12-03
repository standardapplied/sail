import SailChat
import SailDesign
import UIKit

/// The chat box, at the conversation's foot, riding the keyboard: the messages that wait for the
/// open turn over it; a field that grows with its words to a few lines, then scrolls; under the
/// field the mode in force, which opens the modes, then Stop while a turn is open and the one
/// button that sends, or queues while a turn is open. That button is the accent's while there are
/// words to send and no card waits; the caret is the accent: where input goes. It stands on the
/// page's ground, so the conversation ends above it. On a keyboard with keys Return sends and
/// Shift-Return makes a line, as the Mac's; on the keyboard on the screen Return makes a line.
@MainActor
public final class ChatBox: UIView, UITextViewDelegate {
    /// The most lines the field shows before it scrolls.
    public static let lines = 6

    public let field = ChatField()
    public let send: TouchButton
    public let stop: TouchButton
    public let mode: TouchButton
    public let hint: UILabel
    public private(set) var chips: [QueuedChip] = []
    /// The words changed under the person's hands.
    public var onDraft: @MainActor (String) -> Void = { _ in }
    public var onSend: @MainActor (String) -> Void = { _ in }
    public var onStop: @MainActor () -> Void = {}
    public var onMode: @MainActor () -> Void = {}

    private let box = Box(corner: Look.Corner.surface)
    private let raised = Raised(radius: Look.Corner.surface)
    private let queue = UIStackView()
    private let column = UIStackView()
    private let tall: NSLayoutConstraint
    private let type: TouchType
    private var shown: ComposerBox?

    public init(type: TouchType) {
        self.type = type
        send = TouchButton("", .secondary, icon: .up, type: type)
        stop = TouchButton("", .secondary, icon: .stop, type: type)
        mode = TouchButton("", .quiet, size: .small, icon: .down, type: type)
        hint = type.words("", .body) { $0.textTertiary }
        tall = field.heightAnchor.constraint(equalToConstant: 0)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        backgroundColor = .ground { $0.canvas }
        box.fill = { Tint($0.surface) }
        box.edge = { $0.separatorStrong }
        field.backgroundColor = .clear
        field.font = type.font(.body)
        field.adjustsFontForContentSizeCategory = true
        field.textColor = .ink { $0.text }
        field.tintColor = .ground { $0.accent }
        field.textContainerInset = .zero
        field.textContainer.lineFragmentPadding = 0
        field.delegate = self
        field.onReturn = { [unowned self] shift in
            guard ComposerBox.returnSends(hardware: true, shift: shift, composing: field.markedTextRange != nil) else { return false }
            if send.isEnabled { onSend(text) }
            return true
        }
        field.translatesAutoresizingMaskIntoConstraints = false
        hint.isUserInteractionEnabled = false
        queue.axis = .vertical
        queue.spacing = Look.Space.s
        let foot = UIView()
        for control in [mode, stop, send] {
            foot.addSubview(control)
            control.centerYAnchor.constraint(equalTo: foot.centerYAnchor).isActive = true
        }
        let inner = UIStackView(arrangedSubviews: [field, foot])
        inner.axis = .vertical
        inner.spacing = Look.Space.s
        let holder = UIView()
        holder.addSubview(raised)
        holder.addSubview(box)
        holder.addSubview(inner)
        holder.addSubview(hint)
        raised.fill(holder)
        box.fill(holder)
        inner.fill(holder, inset: Look.Space.m)
        [queue, holder].forEach(column.addArrangedSubview)
        column.axis = .vertical
        column.spacing = Look.Space.s
        column.translatesAutoresizingMaskIntoConstraints = false
        addSubview(column)
        let whole = column.widthAnchor.constraint(equalTo: widthAnchor, constant: -2 * ChatColumn.narrowMargin)
        whole.priority = UILayoutPriority(UILayoutPriority.required.rawValue - 1)
        NSLayoutConstraint.activate([
            column.topAnchor.constraint(equalTo: topAnchor, constant: Look.Space.s), column.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Look.Space.s),
            column.centerXAnchor.constraint(equalTo: centerXAnchor), column.widthAnchor.constraint(lessThanOrEqualToConstant: Look.readableWidth), whole, tall,
            foot.heightAnchor.constraint(equalTo: send.heightAnchor), mode.leadingAnchor.constraint(equalTo: foot.leadingAnchor), send.trailingAnchor.constraint(equalTo: foot.trailingAnchor),
            stop.trailingAnchor.constraint(equalTo: send.leadingAnchor, constant: -Look.Space.s), mode.trailingAnchor.constraint(lessThanOrEqualTo: stop.leadingAnchor, constant: -Look.Space.s),
            hint.topAnchor.constraint(equalTo: field.topAnchor), hint.leadingAnchor.constraint(equalTo: field.leadingAnchor), hint.trailingAnchor.constraint(equalTo: field.trailingAnchor),
        ])
        send.addAction(UIAction { [unowned self] _ in onSend(text) }, for: .touchUpInside)
        stop.addAction(UIAction { [unowned self] _ in onStop() }, for: .touchUpInside)
        mode.addAction(UIAction { [unowned self] _ in onMode() }, for: .touchUpInside)
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (box: ChatBox, _) in box.setNeedsLayout() }
        offer()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("ChatBox is made in code")
    }

    public var text: String {
        get { field.text ?? "" }
        set {
            guard newValue != field.text else { return }
            field.text = newValue
            offer()
        }
    }

    /// What it offers now, and the mode control beside it; nothing of it shows once the chat has
    /// ended, which the conversation says.
    public func show(_ composer: ComposerBox, mode control: ModeControl) {
        shown = composer
        isHidden = composer.ended != nil
        if isHidden { field.resignFirstResponder() }
        hint.text = composer.placeholder
        stop.isHidden = composer.offers.stop == nil
        stop.busy = composer.offers.stop == .stopping
        send.glyph = composer.offers.verb == .queue ? .queue : .up
        mode.isHidden = !control.shows
        mode.title = control.title
        if composer.queued != chips.map(\.said) {
            chips.forEach { $0.removeFromSuperview() }
            chips = composer.queued.map { QueuedChip($0, type: type) }
            chips.forEach(queue.addArrangedSubview)
        }
        queue.isHidden = chips.isEmpty
        offer()
    }

    /// Send takes a press only while the composer lets a message go and there are words; then it
    /// is the one primary, unless a card waits.
    private func offer() {
        hint.isHidden = !text.isEmpty
        send.isEnabled = shown?.verb(for: text) != nil
        send.kind = shown?.primary(for: text) == true ? .primary : .secondary
        setNeedsLayout()
    }

    public func textViewDidChange(_: UITextView) {
        offer()
        onDraft(text)
    }

    /// As tall as its words, or its placeholder's, to ``lines`` lines; past that it scrolls.
    override public func layoutSubviews() {
        super.layoutSubviews()
        column.layoutIfNeeded()
        guard field.bounds.width > 0, let font = field.font else { return }
        let room = CGSize(width: field.bounds.width, height: .greatestFiniteMagnitude)
        let wanted = max(field.sizeThatFits(room).height, hint.sizeThatFits(room).height, font.lineHeight), most = font.lineHeight * Double(Self.lines)
        field.isScrollEnabled = wanted > most
        if tall.constant != min(wanted, most) { tall.constant = min(wanted, most) }
    }
}

/// The chat box's field: Return pressed on a keyboard with keys is asked of ``onReturn`` before it
/// makes a line. The keyboard on the screen sends no key press, so its Return is always a line.
@MainActor
public final class ChatField: UITextView {
    /// Return was pressed, with Shift or not: true, it was taken and makes no line.
    public var onReturn: @MainActor (_ shift: Bool) -> Bool = { _ in false }

    override public func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard let key = presses.compactMap(\.key).first(where: { $0.keyCode == .keyboardReturnOrEnter }), onReturn(key.modifierFlags.contains(.shift)) else {
            return super.pressesBegan(presses, with: event)
        }
    }
}

/// A message queued while a turn is open: its words on one line, and that it waits, in a box over
/// the chat box until its turn takes it.
@MainActor
public final class QueuedChip: UIView {
    public let said: String

    public init(_ said: String, type: TouchType) {
        self.said = said
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        let box = Box(corner: Look.Corner.control)
        box.fill = { Tint($0.surface) }
        box.edge = { $0.separatorStrong }
        let words = type.words(ChatWords.queued(said), .small) { $0.textSecondary }, waits = type.words(ChatWords.queued, .small) { $0.textTertiary }
        words.numberOfLines = 1
        words.lineBreakMode = .byTruncatingTail
        words.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        waits.setContentHuggingPriority(.required, for: .horizontal)
        waits.setContentCompressionResistancePriority(.required, for: .horizontal)
        let line = UIStackView(arrangedSubviews: [words, waits])
        line.spacing = Look.Space.s
        addSubview(box)
        addSubview(line)
        box.fill(self)
        line.fill(self, inset: Look.Space.s)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("QueuedChip is made in code")
    }
}
