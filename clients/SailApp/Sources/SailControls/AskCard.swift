import AppKit
import SailAPI
import SailChat
import SailLook

/// An agent's ask in its thread (`AskFacts`, drawn as `AskCardPaint` and `AskCardMeasure` say): the
/// conversation's card shape on the neutral well, its eyebrow saying who asks for whom and what for, on one
/// line cut at its end and said whole on hover while it is; then what it asks: a permission's or a
/// plan's words, which wrap whole and can be copied, or a question's questions, each its header
/// and its words over its choices (``ChoiceRow``): one, several, or the person's own words, alone
/// where it offers no choices. While it is open, the buttons its answer may press, small, the
/// leading ones from the start and the trailing ones at the end, wrapping onto lines of their own
/// where the card is too narrow; Answer only once every question has an answer; over them, in
/// the error's ink, why the server did not take this Mac's last answer. A press gives
/// `onAnswer` its answer. While this Mac's answer is on its way, its button stays down and neither
/// the others nor a choice take a press; once answered or withdrawn, the buttons and the choices go
/// and its sentence says what came of it. Mirrored right to left.
@MainActor
public final class AskCard: NSView {
    public var look: Look {
        didSet {
            makeBody()
            show()
        }
    }

    public private(set) var facts: AskFacts
    package let question: SaidText
    package let sentence: SaidText
    package let refusal: SaidText
    package private(set) var buttons: [SailButton] = []
    /// A question's headers and words, in order.
    package private(set) var asked: [SaidText] = []
    package private(set) var choices: [ChoiceRow] = []
    /// What each choice answers: its question's place.
    private var choiceOf: [Int] = []
    /// The body's parts in order, each with its room above it, and the words of those that say.
    private var parts: [(view: NSView, room: Double)] = []
    private var lines: [(words: String, style: NSFont.InterfaceStyle, ink: KeyPath<Look, Tint>)] = []
    private var draft = QuestionDraft()
    private let onAnswer: @MainActor (ChatAnswer) -> Void
    private let mono: LabelFont

    public init(_ facts: AskFacts, look: Look, mono: LabelFont, onAnswer: @escaping @MainActor (ChatAnswer) -> Void) {
        self.facts = facts
        self.look = look
        self.mono = mono
        self.onAnswer = onAnswer
        question = SaidText(look: look, mono: mono)
        sentence = SaidText(look: look, mono: mono)
        refusal = SaidText(look: look, mono: mono)
        super.init(frame: .zero)
        addSubview(question)
        addSubview(sentence)
        addSubview(refusal)
        buttons = facts.buttons.map { card in
            let button = SailButton(card.title, kind: card.kind, size: .small, look: look, target: self, action: #selector(pressed(_:)))
            button.identifier = NSUserInterfaceItemIdentifier(card.decision.rawValue)
            addSubview(button)
            return button
        }
        makeBody()
        show()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override public var isFlipped: Bool {
        true
    }

    /// Its words are aligned to the reading direction's start.
    override public var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection {
        didSet {
            guard userInterfaceLayoutDirection != oldValue else { return }
            choices.forEach { $0.userInterfaceLayoutDirection = userInterfaceLayoutDirection }
            show()
        }
    }

    /// Drawn as `state` says, where it stands: an ask answered or withdrawn on the server, or this
    /// Mac's answer sent; `refused`, why the server did not take this Mac's last answer.
    public func show(_ state: AskState, refused: String? = nil) {
        show(AskFacts(about: facts.about, body: facts.body, buttons: facts.buttons, state: state, refused: refused, answerable: facts.answerable))
    }

    /// Drawn as `facts` say, which ask what it asks (``AskFacts/asks(as:)``): where it stands, its
    /// refusal and whether it can be answered now, what the person chose on it kept.
    public func show(_ facts: AskFacts) {
        self.facts = facts
        show()
    }

    /// The questions it asks; none for a permission or a plan.
    private var questions: [ChatItem.Asked] {
        if case let .questions(questions) = facts.body { questions } else { [] }
    }

    /// Its body's parts made for the look: the words alone, or each question's header and words
    /// and its choices, which keep what the person chose.
    private func makeBody() {
        (asked as [NSView] + choices).forEach { $0.removeFromSuperview() }
        (asked, choices, choiceOf, lines) = ([], [], [], [])
        guard !questions.isEmpty else {
            parts = [(question, 0)]
            return
        }
        parts = []
        let ink = ChatInk(look: look, mono: mono)
        for (index, one) in questions.enumerated() {
            var room = index == 0 ? 0 : AskCardMeasure.questionGap
            if let header = one.header, header != one.question {
                say(header, AskCardMeasure.header, \.textSecondary, room: room)
                room = AskCardMeasure.headerGap
            }
            if let words = one.question { say(words, AskCardMeasure.question, \.text, room: room) }
            let rows = one.choices.map { ChoiceRow(label: $0.label, about: $0.about, multiple: one.multiSelect, ink: ink) }
                + [ChoiceRow(label: nil, about: nil, multiple: one.multiSelect, ink: ink, alone: one.choices.isEmpty)]
            for (at, row) in rows.enumerated() {
                let label = row.label, multiple = one.multiSelect
                row.userInterfaceLayoutDirection = userInterfaceLayoutDirection
                row.onChoose = { [weak self] in self?.change { $0.choose(label, in: index, multiple: multiple) } }
                row.onWords = { [weak self] words in self?.change { $0.write(words, in: index, multiple: multiple) } }
                parts.append((row, at == 0 ? AskCardMeasure.choicesGap : AskCardMeasure.choiceGap))
                addSubview(row)
            }
            choices += rows
            choiceOf += rows.map { _ in index }
        }
    }

    /// One more line of words in the body, `room` under the part before it.
    private func say(_ words: String, _ style: NSFont.InterfaceStyle, _ ink: KeyPath<Look, Tint>, room: Double) {
        let text = SaidText(look: look, mono: mono)
        asked.append(text)
        lines.append((words, style, ink))
        parts.append((text, room))
        addSubview(text)
    }

    private func change(_ edit: (inout QuestionDraft) -> Void) {
        edit(&draft)
        show()
    }

    private func show() {
        let alignment: NSTextAlignment = userInterfaceLayoutDirection == .rightToLeft ? .right : .left
        for text in [question, sentence, refusal] + asked {
            text.look = look
        }
        refusal.show(TextSetting.interface(AskCardMeasure.said).said(refused ?? "", Tint(look.error), alignment: alignment))
        refusal.isHidden = refused == nil
        if case let .words(words) = facts.body { question.show(TextSetting.interface(AskCardMeasure.question).said(words, look.text, alignment: alignment)) }
        question.isHidden = !questions.isEmpty
        for (text, line) in zip(asked, lines) {
            text.show(TextSetting.interface(line.style).said(line.words, look[keyPath: line.ink], alignment: alignment))
        }
        sentence.show(TextSetting.interface(AskCardMeasure.said).said(closedWords ?? "", look.textSecondary, alignment: alignment))
        sentence.isHidden = closedWords == nil
        showButtons()
        showChoices()
        needsLayout = true
        needsDisplay = true
    }

    /// Each button shown while it is open: the one being sent held, the others then off; Answer on
    /// only once every question has an answer.
    private func showButtons() {
        let sending: ChatDecision? = if case let .sending(decision) = facts.state { decision } else { nil }
        for (button, card) in zip(buttons, facts.buttons) {
            button.look = look
            button.isHidden = !facts.state.open
            button.held = sending == card.decision
            button.isEnabled = sending.map { $0 == card.decision } ?? (facts.answerable && (card.decision != .answer || draft.answer(questions) != nil))
        }
    }

    /// Each choice as the person left it, taking a press only while the ask waits for one; gone
    /// once it is closed. A choice's field that held the keys gives them up when it stops taking them.
    private func showChoices() {
        let answerable = facts.state == .open && facts.answerable
        for (row, index) in zip(choices, choiceOf) {
            row.isHidden = !facts.state.open
            row.show(chosen: draft.chose(row.label, in: index), words: draft.words(in: index))
            if !answerable, let field = row.field, field.currentEditor() != nil { window?.makeFirstResponder(nil) }
            row.isEnabled = answerable
        }
    }

    /// Why it takes no answer: the server's refusal of this Mac's last, or, while it is open, its
    /// questions worded the same (``QuestionDraft/repeats(_:)``).
    private var refused: String? {
        facts.refused ?? (facts.state.open && QuestionDraft.repeats(questions) ? ChatWords.repeatedQuestions : nil)
    }

    /// What came of it, once it is closed.
    private var closedWords: String? {
        switch facts.state {
        case .open, .sending: nil
        case let .answered(words), let .withdrawn(words): words
        }
    }

    @objc private func pressed(_ button: SailButton) {
        guard facts.state == .open, facts.answerable, let decision = button.identifier.flatMap({ ChatDecision(rawValue: $0.rawValue) }), let answer = answer(decision) else { return }
        onAnswer(answer)
    }

    /// The answer a press of `decision` gives: a question's, from what the person chose, only once
    /// every question has one.
    private func answer(_ decision: ChatDecision) -> ChatAnswer? {
        switch decision {
        case .allow: .allow
        case .allowAlways: .allowAlways
        case .deny: .deny(nil)
        case .answer: draft.answer(questions)
        }
    }

    /// Its height `width` wide.
    public func height(at width: Double) -> Double {
        arrangement(width: width).height
    }

    /// Where its parts stand `width` wide, from the leading edge, and its height: the eyebrow's line
    /// under the head's top, the body the head's gap under it, each part its room under the one
    /// before, the refusal under them, then its buttons or its sentence, and the padding under them.
    private func arrangement(width: Double) -> (parts: [NSRect], refusal: NSRect, sentence: NSRect, buttons: [NSRect], height: Double) {
        let pad = AskCardMeasure.padding + Look.hairline, inner = max(1, width - 2 * pad)
        var bottom = AskCardMeasure.head.top + TextStyle.eyebrow.lineHeight + AskCardMeasure.head.gap, first = true
        let laid = parts.map { view, room -> NSRect in
            guard !view.isHidden else { return .zero }
            bottom += first ? 0 : room
            first = false
            let rect = NSRect(x: pad, y: bottom, width: inner, height: Self.height(of: view, inner))
            bottom = Double(rect.maxY)
            return rect
        }
        var said = NSRect.zero, boxes: [NSRect] = [], refused = NSRect.zero
        if !refusal.isHidden {
            refused = NSRect(x: pad, y: bottom + AskCardMeasure.head.gap, width: inner, height: refusal.height(width: inner))
            bottom = Double(refused.maxY)
        }
        if facts.state.open {
            boxes = flow(width: inner).map { NSRect(x: pad + $0.minX, y: bottom + AskCardMeasure.footGap + $0.minY, width: $0.width, height: $0.height) }
            bottom = boxes.map { Double($0.maxY) }.max() ?? bottom
        } else {
            said = NSRect(x: pad, y: bottom + AskCardMeasure.head.gap, width: inner, height: sentence.height(width: inner))
            bottom = Double(said.maxY)
        }
        return (laid, refused, said, boxes, bottom + pad)
    }

    private static func height(of view: NSView, _ width: Double) -> Double {
        switch view {
        case let row as ChoiceRow: row.fit(width)
        case let text as SaidText: text.height(width: width)
        default: 0
        }
    }

    /// Each button's box in a run `room` wide, from the run's top leading corner: the leading ones
    /// from the start, a line further down when the next does not fit; the trailing ones together
    /// at the end of the last line, or of a line of their own when they do not fit beside it.
    private func flow(width room: Double) -> [NSRect] {
        let height = ButtonSize.small.height, gap = AskCardMeasure.buttonGap
        let widths = buttons.map { Double($0.intrinsicContentSize.width) }
        let trailing = zip(facts.buttons, widths).filter(\.0.trailing).map(\.1)
        var boxes: [NSRect] = [], x = 0.0, y = 0.0
        for (card, wide) in zip(facts.buttons, widths) where !card.trailing {
            if x > 0, x + wide > room {
                x = 0
                y += height + gap
            }
            boxes.append(NSRect(x: x, y: y, width: wide, height: height))
            x += wide + gap
        }
        let tail = trailing.reduce(0, +) + Double(max(0, trailing.count - 1)) * gap
        if x > 0, !trailing.isEmpty, x + tail > room { y += height + gap }
        var end = room
        var ends: [NSRect] = []
        for wide in trailing.reversed() {
            end -= wide
            ends.insert(NSRect(x: max(0, end), y: y, width: wide, height: height), at: 0)
            end -= gap
        }
        var leading = boxes.makeIterator(), atEnd = ends.makeIterator()
        return facts.buttons.compactMap { $0.trailing ? atEnd.next() : leading.next() }
    }

    private func reading(_ rect: NSRect) -> NSRect {
        guard userInterfaceLayoutDirection == .rightToLeft else { return rect }
        return NSRect(x: Double(bounds.width) - Double(rect.maxX), y: Double(rect.minY), width: Double(rect.width), height: Double(rect.height))
    }

    /// The eyebrow as drawn: whole, or cut at its end to the card's inner width.
    package var fittedEyebrow: NSAttributedString {
        let inner = Double(bounds.width) - 2 * (AskCardMeasure.padding + Look.hairline)
        return eyebrowWords.cut(to: inner, .byTruncatingTail)
    }

    private var eyebrowWords: NSAttributedString {
        Draw.eyebrow(facts.about, mono: mono, ink: AskCardPaint(facts.state, look: look).eyebrow)
    }

    override public func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        tip = fittedEyebrow.length < eyebrowWords.length ? facts.about : nil
    }

    override public func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        let laid = arrangement(width: Double(bounds.width))
        for (part, box) in zip(parts, laid.parts) {
            part.view.frame = reading(box)
        }
        sentence.frame = reading(laid.sentence)
        refusal.frame = reading(laid.refusal)
        for (button, box) in zip(buttons, laid.buttons) {
            button.frame = button.frame(forAlignmentRect: reading(box))
        }
    }

    override public func draw(_: NSRect) {
        let paint = AskCardPaint(facts.state, look: look)
        Draw.box(bounds, radius: AskCardMeasure.radius, fill: look.fillWell, edge: paint.edge)
        let eyebrow = fittedEyebrow, pad = AskCardMeasure.padding + Look.hairline, points = TextStyle.eyebrow.size
        let top = AskCardMeasure.head.top + (TextStyle.eyebrow.lineHeight - points) / 2
        let x = Double(reading(NSRect(x: pad, y: 0, width: Double(eyebrow.size().width), height: 0)).minX)
        Draw.line(eyebrow, x: x, baseline: TextLine.baseline(top: top, points: points, lineHeight: points))
    }
}
