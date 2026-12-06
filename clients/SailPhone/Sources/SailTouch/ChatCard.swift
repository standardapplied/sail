import SailAPI
import SailChat
import SailDesign
import UIKit

/// A request that waits for the person, as a card in the conversation's corner: the one state
/// mark and what the agent asks over it; a permission's words, what it acts on and what Always
/// Allow keeps, folded until tapped; a question's choices, each a row with a check, Other opening
/// a line to type in; a plan as the agent wrote it. Its buttons stand one under another at its
/// foot, as wide as the card, where the thumb is, so no text size cuts one. While it waits its
/// edge is the accent: the action to take.
@MainActor
public final class ChatCard: UIView {
    public struct Content: Equatable {
        public let request: ChatModel.Request
        public let eyebrow: String
        public let draft: QuestionDraft
        /// What Always Allow keeps is open.
        public let disclosed: Bool

        public init(_ request: ChatModel.Request, eyebrow: String, draft: QuestionDraft, disclosed: Bool) {
            self.request = request
            self.eyebrow = eyebrow
            self.draft = draft
            self.disclosed = disclosed
        }
    }

    /// A button at its foot was pressed.
    public var onPress: @MainActor (ChatDecision) -> Void = { _ in }
    /// The person chose or typed on a question.
    public var onDraft: @MainActor ((inout QuestionDraft) -> Void) -> Void = { _ in }
    /// The fold of what Always Allow keeps was tapped.
    public var onDisclose: @MainActor () -> Void = {}

    public private(set) var content: Content?
    public private(set) var buttons: [(card: CardButton, button: TouchButton)] = []
    /// A question's rows, in order, Other the last of each question.
    public private(set) var choices: [TouchRow] = []
    /// Other's own words, by question.
    public private(set) var own: [Int: TouchField] = [:]
    public private(set) var fold: TouchRow?
    public let mark = NeedsYouMark()

    private let box = Box(corner: Look.Corner.surface)
    private let eyebrow: UILabel
    private let parts = UIStackView()
    private let refusal: UILabel
    private let foot = UIStackView()
    private let type: TouchType
    private var asking = ""
    /// The height of the eyebrow's first line, which the mark stands in the middle of however
    /// many lines the eyebrow wraps to.
    private var line = NSLayoutConstraint()

    public init(type: TouchType) {
        self.type = type
        eyebrow = type.eyebrow()
        refusal = type.words("", .small) { Tint($0.error) }
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        box.fill = { Tint($0.surface) }
        let level = UIView()
        level.translatesAutoresizingMaskIntoConstraints = false
        level.addSubview(mark)
        line = level.heightAnchor.constraint(equalToConstant: type.font(.eyebrow, in: traitCollection).lineHeight)
        NSLayoutConstraint.activate([line, level.widthAnchor.constraint(equalTo: mark.widthAnchor), mark.centerXAnchor.constraint(equalTo: level.centerXAnchor), mark.centerYAnchor.constraint(equalTo: level.centerYAnchor)])
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (card: ChatCard, _) in card.line.constant = card.type.font(.eyebrow, in: card.traitCollection).lineHeight }
        let head = UIStackView(arrangedSubviews: [level, eyebrow])
        head.spacing = Look.Space.s
        head.alignment = .top
        for stack in [parts, foot] {
            stack.axis = .vertical
            stack.spacing = Look.Space.s
        }
        let column = UIStackView(arrangedSubviews: [head, parts, refusal, foot])
        column.axis = .vertical
        column.spacing = Look.Space.m
        addSubview(box)
        addSubview(column)
        box.fill(self)
        column.fill(self, inset: Look.Space.m)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("ChatCard is made in code")
    }

    /// Everything it says, top to bottom, as a drive reads it.
    public var said: [String] {
        ([asking] + Self.labels(in: parts).map(\.text) + [refusal.isHidden ? nil : refusal.text] + buttons.map(\.button.title)).compactMap { $0 }.filter { !$0.isEmpty }
    }

    private static func labels(in view: UIView) -> [UILabel] {
        view.subviews.flatMap { ($0 as? UILabel).map { [$0] } ?? labels(in: $0) }
    }

    /// `content` as it is now; nil, nothing: the card is spare. Its parts are made again when what
    /// is asked, chosen or folded changed, never while the person only types Other's words, so the
    /// field keeps the keyboard.
    public func show(_ content: Content?) {
        let before = self.content
        self.content = content
        guard let content else { return clear() }
        if before.map({ Self.shape($0) != Self.shape(content) }) ?? true { build(content) }
        let open = content.request.closed == nil
        asking = open ? content.eyebrow : ChatWords.needsYou
        TouchType.setEyebrow(asking, on: eyebrow)
        mark.isHidden = !open
        box.edge = { open ? Tint($0.accent) : $0.separatorStrong }
        let words = content.request.refusal.flatMap(ChatWords.refusal)
        refusal.text = words
        refusal.isHidden = words == nil
        foot.isHidden = !open
        for (card, button) in buttons {
            button.busy = content.request.sending?.decision == card.decision
            button.isEnabled = content.request.offers(card, draft: content.draft)
        }
    }

    /// What decides its parts: the request, the fold, and which rows are chosen.
    private struct Shape: Equatable {
        let request: ChatModel.Request, disclosed: Bool, chosen: [Bool]
    }

    private static func shape(_ content: Content) -> Shape {
        var chosen: [Bool] = []
        if case let .question(question) = content.request.asked {
            for (index, asked) in question.questions.enumerated() {
                chosen += (asked.choices.map(\.label) + [nil]).map { content.draft.chose($0, in: index) }
            }
        }
        return Shape(request: content.request, disclosed: content.disclosed, chosen: chosen)
    }

    private func clear() {
        (parts.arrangedSubviews + foot.arrangedSubviews).forEach { $0.removeFromSuperview() }
        (buttons, choices, own, fold) = ([], [], [:], nil)
    }

    private func build(_ content: Content) {
        let typing = own.first { $0.value.input.isFirstResponder }?.key
        clear()
        let answerable = content.request.closed == nil && content.request.sending == nil
        switch content.request.asked {
        case let .permission(permission): build(permission, disclosed: content.disclosed)
        case let .question(question): build(question, draft: content.draft, answerable: answerable)
        case let .plan(plan): parts.addArrangedSubview(MessageBody(MessageBlocks(plan.plan).blocks, type: type))
        case .unreadable: break
        }
        buttons = content.request.buttons.map { card in
            let button = TouchButton(card.title, card.kind, type: type)
            button.addAction(UIAction { [unowned self] _ in onPress(card.decision) }, for: .touchUpInside)
            foot.addArrangedSubview(button)
            return (card, button)
        }
        if let typing, answerable { own[typing]?.input.becomeFirstResponder() }
    }

    private func build(_ permission: ChatItem.Permission, disclosed: Bool) {
        parts.addArrangedSubview(type.words(permission.words ?? "", .body.weighted(.semibold)) { $0.text })
        let lines = ChatWords.detail(permission.detail)
        if !lines.isEmpty { parts.addArrangedSubview(detail(lines.joined(separator: "\n"))) }
        if let reason = permission.reason { parts.addArrangedSubview(type.words(reason, .label) { $0.textSecondary }) }
        guard let sentences = ChatWords.always(permission) else { return }
        var keeps = TouchRow.Content(name: ChatWords.alwaysKeeps)
        keeps.lead = .disclosure(open: disclosed)
        let row = TouchRow(keeps, type: type) { [unowned self] in onDisclose() }
        fold = row
        parts.addArrangedSubview(row)
        if disclosed { parts.addArrangedSubview(type.words(sentences, .small) { $0.textTertiary }) }
    }

    /// What a call acts on, in the code face on the page's ground, wrapped: nothing of a command
    /// is out of sight on the card that asks to run it.
    private func detail(_ lines: String) -> UIView {
        let well = Box(corner: Look.Corner.panel), code = type.code(lines) { $0.text }
        well.fill = { Tint($0.canvas) }
        well.edge = { $0.separator }
        code.lineBreakMode = .byCharWrapping
        let holder = UIView()
        holder.addSubview(well)
        holder.addSubview(code)
        well.fill(holder)
        code.fill(holder, inset: Look.Space.s)
        return holder
    }

    private func build(_ question: ChatItem.Question, draft: QuestionDraft, answerable: Bool) {
        for (index, asked) in question.questions.enumerated() {
            if let header = asked.header, header != asked.question { parts.addArrangedSubview(type.words(header, .small.weighted(.semibold)) { $0.textSecondary }) }
            if let words = asked.question { parts.addArrangedSubview(type.words(words, .body.weighted(.semibold)) { $0.text }) }
            for choice in asked.choices.map({ (label: $0.label, about: $0.about) }) + [(label: nil, about: nil)] {
                var row = TouchRow.Content(name: choice.label ?? ChatWords.other)
                row.detail = choice.about
                row.checked = draft.chose(choice.label, in: index)
                let chosen = row.checked, label = choice.label, multiple = asked.multiSelect
                var tapped: (@MainActor () -> Void)?
                if answerable {
                    tapped = { [unowned self] in
                        onDraft { $0.choose(label, in: index, multiple: multiple) }
                        if label == nil, !chosen { own[index]?.input.becomeFirstResponder() }
                    }
                }
                let made = TouchRow(row, type: type, tapped: tapped)
                choices.append(made)
                parts.addArrangedSubview(made)
            }
            guard draft.chose(nil, in: index) else { continue }
            let field = TouchField(label: "", placeholder: ChatWords.ownAnswer, secure: false, type: type)
            field.input.text = draft.words(in: index)
            field.input.keyboardType = .default
            field.input.autocapitalizationType = .sentences
            field.input.autocorrectionType = .default
            field.input.returnKeyType = .done
            field.isEnabled = answerable
            field.quiet = true
            let multiple = asked.multiSelect
            field.onEdit = { [unowned self, unowned field] in
                let words = field.input.text ?? ""
                onDraft { $0.write(words, in: index, multiple: multiple) }
            }
            field.onReturn = { [unowned field] in _ = field.input.resignFirstResponder() }
            own[index] = field
            parts.addArrangedSubview(field)
        }
    }
}
