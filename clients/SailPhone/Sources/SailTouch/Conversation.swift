import SailChat
import SailDesign
import UIKit

public extension TouchType {
    /// `words` in `font` and `ink`, its lines as tall as `style` says: how the conversation sets
    /// every line it says.
    func said<Face>(_ words: String, _ font: UIFont, _ ink: @escaping @Sendable (Look) -> Tint, in style: TextStyle<Face>) -> NSMutableAttributedString {
        NSMutableAttributedString(string: words, attributes: [.font: font, .foregroundColor: UIColor.ink(ink), .paragraphStyle: Self.lines(font, in: style)])
    }

    /// Lines of `font` as tall for its size as `style`'s line is for the style's, as a multiple of
    /// the face's own line: it holds at every text size the person chooses.
    static func lines<Face>(_ font: UIFont, in style: TextStyle<Face>) -> NSMutableParagraphStyle {
        let lines = NSMutableParagraphStyle()
        lines.lineHeightMultiple = style.lineHeight / style.size * font.pointSize / font.lineHeight
        return lines
    }

    /// The ink a line in `tone` is said in.
    static func ink(_ tone: ChatWords.Tone) -> @Sendable (Look) -> Tint {
        { look in
            switch tone {
            case .error: Tint(look.error)
            case .needsYou: look.text
            case .secondary: look.textSecondary
            case .tertiary: look.textTertiary
            }
        }
    }
}

/// A person's message: its words as typed, on a quiet card in the conversation's corner at the
/// trailing side, at most its share of the column wide. Dim while it is sent and not yet in the
/// chat's log. A long press copies its words. It says other words in place: the next message's,
/// when the conversation shows that one in it.
@MainActor
public final class MessageBubble: UIView, UIContextMenuInteractionDelegate {
    public private(set) var words = ""
    /// Its menu is up: the conversation keeps it where it is until the menu has gone.
    public private(set) var menuUp = false
    private let box = Box(corner: Look.Corner.surface)
    private let label = UILabel()
    private let type: TouchType

    public init(_ words: String = "", pending: Bool = false, type: TouchType) {
        self.type = type
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        box.fill = { $0.fillHover }
        box.edge = { $0.separator }
        box.alpha = pending ? Look.dim : 1
        label.numberOfLines = 0
        label.adjustsFontForContentSizeCategory = true
        show(words)
        label.translatesAutoresizingMaskIntoConstraints = false
        label.setContentHuggingPriority(.required, for: .horizontal)
        label.alpha = box.alpha
        addSubview(box)
        addSubview(label)
        let padding = ConversationMeasure.saidPadding
        NSLayoutConstraint.activate([
            box.trailingAnchor.constraint(equalTo: trailingAnchor), box.topAnchor.constraint(equalTo: topAnchor), box.bottomAnchor.constraint(equalTo: bottomAnchor),
            box.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor), box.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, multiplier: ConversationMeasure.saidShare),
            label.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: padding.x), label.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -padding.x),
            label.topAnchor.constraint(equalTo: box.topAnchor, constant: padding.y), label.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -padding.y),
        ])
        addInteraction(UIContextMenuInteraction(delegate: self))
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("MessageBubble is made in code")
    }

    /// Its words, and under them the names of the files sent with it, one a line.
    public func show(_ words: String, attached: [String] = []) {
        self.words = words
        let said = type.said(words, type.font(.body), { $0.text }, in: TextStyle.body)
        if !attached.isEmpty {
            let names = (words.isEmpty ? "" : "\n") + attached.joined(separator: "\n")
            said.append(type.said(names, type.font(.small), { $0.textSecondary }, in: TextStyle.small))
        }
        label.attributedText = said
    }

    /// Where the card is drawn, in the bubble's own bounds.
    public var drawn: CGRect {
        box.frame
    }

    public func contextMenuInteraction(_: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        guard box.frame.contains(location) else { return nil }
        let words = words
        return UIContextMenuConfiguration(actionProvider: { _ in UIMenu(children: [UIAction(title: ChatWords.copy) { _ in UIPasteboard.general.string = words }]) })
    }

    public func contextMenuInteraction(_: UIContextMenuInteraction, willDisplayMenuFor _: UIContextMenuConfiguration, animator _: (any UIContextMenuInteractionAnimating)?) {
        menuUp = true
    }

    public func contextMenuInteraction(_: UIContextMenuInteraction, willEndFor _: UIContextMenuConfiguration, animator: (any UIContextMenuInteractionAnimating)?) {
        guard let animator else { return menuGone() }
        animator.addCompletion { [weak self] in self?.menuGone() }
    }

    private func menuGone() {
        menuUp = false
        sequence(first: superview, next: { $0?.superview }).prefix { $0 != nil }.forEach { $0?.setNeedsLayout() }
    }
}

/// One quiet line of the conversation: a note, a request folded, a state. Its first words may be
/// in an ink of their own.
@MainActor
public final class QuietLine: UILabel {
    private let type: TouchType

    public init(_ line: ChatLine = ChatLine(words: "", tone: .tertiary), type: TouchType) {
        self.type = type
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        numberOfLines = 0
        adjustsFontForContentSizeCategory = true
        show(line)
    }

    public func show(_ line: ChatLine) {
        let said = type.said(line.words, type.font(.small), TouchType.ink(line.tone), in: TextStyle.small)
        said.addAttribute(.foregroundColor, value: UIColor.ink(TouchType.ink(line.leadTone)), range: NSRange(location: 0, length: (line.lead as NSString).length))
        attributedText = said
    }

    public convenience init(_ words: String, _ tone: ChatWords.Tone, type: TouchType) {
        self.init(ChatLine(words: words, tone: tone), type: type)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("QuietLine is made in code")
    }
}

/// One tool call on one line: its words, what it acted on in mono, cut at its tail where the line
/// is short, and how it ended. As tall as the rows it lists with.
@MainActor
public final class ToolLine: UIStackView {
    private let said: UILabel, acted: UILabel, ended: UILabel

    public init(words: String = "", target: String = "", outcome: String = "", failed: Bool = false, type: TouchType) {
        said = type.words("", .small.weighted(.medium)) { $0.text }
        acted = type.code { $0.textSecondary }
        ended = type.code { $0.textTertiary }
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        spacing = Look.Space.s
        alignment = .center
        for label in [said, acted, ended] {
            label.numberOfLines = 1
            addArrangedSubview(label)
        }
        said.setContentHuggingPriority(.required, for: .horizontal)
        ended.setContentHuggingPriority(.required, for: .horizontal)
        ended.setContentCompressionResistancePriority(.required, for: .horizontal)
        acted.lineBreakMode = .byTruncatingTail
        acted.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        show(words: words, target: target, outcome: outcome, failed: failed)
        let snug = heightAnchor.constraint(equalToConstant: ConversationMeasure.listedRow)
        /// Just under the words' own resistance to being cut: larger text makes it taller.
        snug.priority = UILayoutPriority(UILayoutPriority.defaultHigh.rawValue - 1)
        NSLayoutConstraint.activate([snug, heightAnchor.constraint(greaterThanOrEqualToConstant: ConversationMeasure.listedRow)])
    }

    @available(*, unavailable)
    required init(coder _: NSCoder) {
        fatalError("ToolLine is made in code")
    }

    /// Another call in its place, or the same one ended: nothing of what it said before stays.
    public func show(words: String, target: String, outcome: String, failed: Bool) {
        said.text = words
        acted.text = target
        ended.text = outcome
        ended.textColor = .ink { failed ? Tint($0.error) : $0.textTertiary }
        ended.isHidden = outcome.isEmpty
    }
}

/// What the turn is doing now, under the last row: the spinner, the open step in its words, what
/// it acts on in mono, and how long it has run.
@MainActor
public final class WorkingLine: UIStackView {
    private let words: UILabel, target: UILabel, time: UILabel

    public init(type: TouchType) {
        words = type.words("", .small) { $0.textSecondary }
        target = type.code { $0.textSecondary }
        time = type.code { $0.textTertiary }
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        spacing = Look.Space.s
        alignment = .center
        addArrangedSubview(Spinner())
        for label in [words, target, time] {
            label.numberOfLines = 1
            addArrangedSubview(label)
        }
        words.setContentHuggingPriority(.required, for: .horizontal)
        target.lineBreakMode = .byTruncatingTail
        target.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        target.setContentHuggingPriority(.required, for: .horizontal)
        time.setContentCompressionResistancePriority(.required, for: .horizontal)
        let snug = heightAnchor.constraint(equalToConstant: ConversationMeasure.listedRow)
        /// Just under the words' own resistance to being cut: larger text makes it taller.
        snug.priority = UILayoutPriority(UILayoutPriority.defaultHigh.rawValue - 1)
        NSLayoutConstraint.activate([snug, heightAnchor.constraint(greaterThanOrEqualToConstant: ConversationMeasure.listedRow)])
    }

    @available(*, unavailable)
    required init(coder _: NSCoder) {
        fatalError("WorkingLine is made in code")
    }

    /// Everything it says now, in order.
    public var said: [String] {
        [words, target, time].filter { !$0.isHidden }.compactMap(\.text)
    }

    public func show(words: String, target: String, time: String) {
        self.words.text = words
        self.target.text = target
        self.target.isHidden = target.isEmpty
        self.time.text = time
    }
}
