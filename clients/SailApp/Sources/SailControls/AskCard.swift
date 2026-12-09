import AppKit
import SailAPI
import SailLook

/// An agent's ask in its thread (`AskFacts`, drawn as `AskCardPaint` and `AskCardMeasure` say): the
/// conversation's card shape on paper, its eyebrow saying who asks for whom and what for, on one
/// line cut at its end and said whole on hover while it is; the question in words that wrap whole
/// and can be copied; and while it is open, the buttons its answer may press, small, the leading
/// ones from the start and the trailing ones at the end, wrapping onto lines of their own where the
/// card is too narrow. A press gives `onAnswer` its decision. While this Mac's answer is on its
/// way, its button stays down and the others take no press; once answered or withdrawn, the
/// buttons go and its sentence says what came of it. Mirrored right to left.
@MainActor
public final class AskCard: NSView {
    public var look: Look {
        didSet { show() }
    }

    public private(set) var facts: AskFacts
    package let question: SaidText
    package let sentence: SaidText
    package private(set) var buttons: [SailButton] = []
    private let onAnswer: @MainActor (ChatDecision) -> Void
    private let mono: LabelFont

    public init(_ facts: AskFacts, look: Look, mono: LabelFont, onAnswer: @escaping @MainActor (ChatDecision) -> Void) {
        self.facts = facts
        self.look = look
        self.mono = mono
        self.onAnswer = onAnswer
        question = SaidText(look: look, mono: mono)
        sentence = SaidText(look: look, mono: mono)
        super.init(frame: .zero)
        addSubview(question)
        addSubview(sentence)
        buttons = facts.buttons.map { card in
            let button = SailButton(card.title, kind: card.kind, size: .small, look: look, target: self, action: #selector(pressed(_:)))
            button.identifier = NSUserInterfaceItemIdentifier(card.decision.rawValue)
            addSubview(button)
            return button
        }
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
        didSet { if userInterfaceLayoutDirection != oldValue { show() } }
    }

    /// Drawn as `state` says, where it stands: an ask answered or withdrawn on the server, or this
    /// Mac's answer sent.
    public func show(_ state: AskState) {
        facts = AskFacts(about: facts.about, question: facts.question, buttons: facts.buttons, state: state)
        show()
    }

    private func show() {
        question.look = look
        sentence.look = look
        let alignment: NSTextAlignment = userInterfaceLayoutDirection == .rightToLeft ? .right : .left
        question.show(TextSetting.interface(AskCardMeasure.question).said(facts.question, look.text, alignment: alignment))
        sentence.show(TextSetting.interface(AskCardMeasure.said).said(closedWords ?? "", look.textSecondary, alignment: alignment))
        sentence.isHidden = closedWords == nil
        let sending: ChatDecision? = if case let .sending(decision) = facts.state { decision } else { nil }
        for (button, card) in zip(buttons, facts.buttons) {
            button.look = look
            button.isHidden = !facts.state.open
            button.held = sending == card.decision
            button.isEnabled = sending == nil || sending == card.decision
        }
        needsLayout = true
        needsDisplay = true
    }

    /// What came of it, once it is closed.
    private var closedWords: String? {
        switch facts.state {
        case .open, .sending: nil
        case let .answered(words), let .withdrawn(words): words
        }
    }

    @objc private func pressed(_ button: SailButton) {
        guard facts.state == .open, let decision = button.identifier.flatMap({ ChatDecision(rawValue: $0.rawValue) }) else { return }
        onAnswer(decision)
    }

    /// Its height `width` wide.
    public func height(at width: Double) -> Double {
        arrangement(width: width).height
    }

    /// Where its parts stand `width` wide, from the leading edge, and its height: the eyebrow's line
    /// under the head's top, the question the head's gap under it, then its buttons or its sentence,
    /// and the padding under them.
    private func arrangement(width: Double) -> (question: NSRect, sentence: NSRect, buttons: [NSRect], height: Double) {
        let pad = AskCardMeasure.padding + Look.hairline, inner = max(1, width - 2 * pad)
        let questionTop = AskCardMeasure.head.top + TextStyle.eyebrow.lineHeight + AskCardMeasure.head.gap
        let asked = NSRect(x: pad, y: questionTop, width: inner, height: question.height(width: inner))
        var bottom = Double(asked.maxY)
        var said = NSRect.zero, boxes: [NSRect] = []
        if facts.state.open {
            boxes = flow(width: inner).map { NSRect(x: pad + $0.minX, y: bottom + AskCardMeasure.footGap + $0.minY, width: $0.width, height: $0.height) }
            bottom = boxes.map { Double($0.maxY) }.max() ?? bottom
        } else {
            said = NSRect(x: pad, y: bottom + AskCardMeasure.head.gap, width: inner, height: sentence.height(width: inner))
            bottom = Double(said.maxY)
        }
        return (asked, said, boxes, bottom + pad)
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
        let parts = arrangement(width: Double(bounds.width))
        question.frame = reading(parts.question)
        sentence.frame = reading(parts.sentence)
        for (button, box) in zip(buttons, parts.buttons) {
            button.frame = button.frame(forAlignmentRect: reading(box))
        }
    }

    override public func draw(_: NSRect) {
        let paint = AskCardPaint(facts.state, look: look)
        Draw.box(bounds, radius: AskCardMeasure.radius, fill: Tint(look.surface), edge: paint.edge)
        let eyebrow = fittedEyebrow, pad = AskCardMeasure.padding + Look.hairline, points = TextStyle.eyebrow.size
        let top = AskCardMeasure.head.top + (TextStyle.eyebrow.lineHeight - points) / 2
        let x = Double(reading(NSRect(x: pad, y: 0, width: Double(eyebrow.size().width), height: 0)).minX)
        Draw.line(eyebrow, x: x, baseline: TextLine.baseline(top: top, points: points, lineHeight: points))
    }
}
