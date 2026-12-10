import AppKit
import SailChat
import SailLook

/// One row of a thread's conversation (``MessageFacts``, ``MessageRowMeasure``), laid out at its
/// column's width by ``fit(_:)`` as the chat's rows are, and as the chat draws each part:
/// - someone else's message: their name strong, cut at its end and said whole on hover while it
///   is, and the time after it in the micro style; under that line, a person's words as typed
///   (``MessageText``) or an agent's Markdown (``BlockStack``); grouped under the message before
///   it, of the same author, it has no line of its own;
/// - an agent speaking: the same, the working state (``ThreadStateLabel``) in the time's place;
/// - the person's own message: the chat's card (``SaidRow``) at the trailing side, in the pending
///   strength until the server has it; refused, its reason in the error's ink under the card and
///   Try Again after it, which gives `onTryAgain`;
/// - an agent's folded work: one step line (``StepLine``) saying how long it worked and how many
///   steps it took, its chevron turning down while it is open and its steps' lines under it,
///   indented as a list's items are; a click on the line gives `onSteps`;
/// - a quiet line in words in the small style;
/// - where the unread begins: a hairline, then New in the eyebrow style in the info ink.
/// Its words are aligned to the reading direction's start; mirrored right to left.
@MainActor
package final class MessageRow: Fitted {
    package let facts: MessageFacts
    package private(set) var words: NSView?
    package private(set) var mine: SaidRow?
    package private(set) var reason: MessageText?
    package private(set) var again: SailButton?
    package private(set) var working: ThreadStateLabel?
    package private(set) var steps: [StepLine] = []
    package var onTryAgain: @MainActor () -> Void = {}
    package var onSteps: @MainActor () -> Void = {}
    private let ink: ChatInk

    package init(_ facts: MessageFacts, look: Look, mono: LabelFont) {
        self.facts = facts
        ink = ChatInk(look: look, mono: mono)
        super.init(frame: .zero)
        make()
        for view in [words, mine, reason, again, working].compactMap(\.self) + steps {
            addSubview(view)
        }
        say()
        tip(parts: { [weak self] point in self?.cutName(at: point) })
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    private func make() {
        switch facts {
        case let .said(author, _, text, _): words = author.agent ? BlockStack(MessageBlocks(text).blocks, ink: ink) : MessageText(NSAttributedString(), look: ink.look)
        case let .speaking(_, text, _):
            words = BlockStack(MessageBlocks(text).blocks, ink: ink)
            working = ThreadStateLabel(.working, style: MessageRowMeasure.time, look: ink.look)
        case let .mine(text, sending): makeMine(text, sending)
        case let .steps(folded): makeSteps(folded)
        case .line: words = MessageText(NSAttributedString(), look: ink.look)
        case .new: break
        }
    }

    private func makeMine(_ text: String, _ sending: MessageFacts.Sending) {
        let card = SaidRow(ink: ink)
        card.say(text)
        card.pending = sending.dimmed
        mine = card
        guard case .failed = sending else { return }
        reason = MessageText(NSAttributedString(), look: ink.look)
        let button = SailButton(ChatWords.tryAgain, kind: .secondary, size: MessageRowMeasure.again, look: ink.look, target: nil, action: nil)
        button.target = self
        button.action = #selector(tryAgain)
        again = button
    }

    private func makeSteps(_ folded: MessageFacts.Steps) {
        let line = StepLine(ink: ink)
        line.show(icon: nil, words: folded.said, target: "", meta: "", failed: false)
        line.chevron = folded.open
        let shown = folded.open ? folded.lines : []
        steps = [line] + shown.map { step in
            let detail = StepLine(ink: ink)
            detail.show(icon: nil, words: step.words, target: step.target, meta: step.meta, failed: step.failed)
            return detail
        }
    }

    /// Its words set again, aligned to the reading direction's start.
    override package var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection {
        didSet { if userInterfaceLayoutDirection != oldValue { say() } }
    }

    private var rightToLeft: Bool {
        userInterfaceLayoutDirection == .rightToLeft
    }

    private func say() {
        let alignment: NSTextAlignment = rightToLeft ? .right : .left
        switch facts {
        case let .said(author, _, text, _) where !author.agent: (words as? MessageText)?.show(TextSetting.interface(.body).said(text, ink.look.text, alignment: alignment))
        case let .line(text): (words as? MessageText)?.show(TextSetting.interface(MessageRowMeasure.line).said(text, ink.look.textSecondary, alignment: alignment))
        case let .mine(_, .failed(why)): reason?.show(TextSetting.interface(MessageRowMeasure.line).said(why, Tint(ink.look.error), alignment: alignment))
        default: break
        }
    }

    @objc private func tryAgain() {
        onTryAgain()
    }

    /// Its author's line: the name and the time, none where it is grouped or no message.
    private var authored: (name: String, time: String?)? {
        switch facts {
        case let .said(author, at, _, false): (author.name, at)
        case let .speaking(agent, _, false): (agent, nil)
        default: nil
        }
    }

    /// The author's line as drawn `width` wide, from the leading edge: the name, cut at its end to
    /// what the time or the working state leaves it, and where those start.
    private func line(_ width: Double) -> (name: NSAttributedString, whole: Bool, after: Double, time: NSAttributedString?)? {
        guard let authored else { return nil }
        let time = authored.time.map { Draw.text($0, .interface(MessageRowMeasure.time), ink.look.textTertiary) }
        let end = Double(time?.size().width ?? 0).rounded(.up) + (working?.fittingWidth ?? 0).rounded(.up)
        let whole = Draw.text(authored.name, .interface(MessageRowMeasure.author), ink.look.text)
        let name = whole.cut(to: width - end - MessageRowMeasure.timeGap, .byTruncatingTail)
        return (name, name.length == whole.length, Double(name.size().width).rounded(.up) + MessageRowMeasure.timeGap, time)
    }

    /// The top of its words: under its author's line, or its top where it has none.
    private var wordsTop: Double {
        authored == nil ? 0 : MessageRowMeasure.author.lineHeight + MessageRowMeasure.under
    }

    /// The name, whole, over its box where it is cut.
    private func cutName(at point: NSPoint) -> (words: String, box: NSRect)? {
        guard let authored, let line = line(Double(bounds.width)), !line.whole else { return nil }
        let box = reading(NSRect(x: 0, y: 0, width: Double(line.name.size().width), height: MessageRowMeasure.author.lineHeight))
        return box.contains(point) ? (authored.name, box) : nil
    }

    /// `rect`, measured from the leading edge, where it stands in the reading direction.
    private func reading(_ rect: NSRect) -> NSRect {
        guard rightToLeft else { return rect }
        return NSRect(x: Double(bounds.width) - Double(rect.maxX), y: Double(rect.minY), width: Double(rect.width), height: Double(rect.height))
    }

    override package func fit(_ width: Double) -> Double {
        setFrameSize(NSSize(width: width, height: frame.height))
        let height = switch facts {
        case .said, .speaking, .line: fitWords(width)
        case .mine: fitMine(width)
        case .steps: fitSteps(width)
        case .new: TextStyle.eyebrow.lineHeight
        }
        needsDisplay = true
        return height
    }

    private func fitWords(_ width: Double) -> Double {
        if let working, let line = line(width) {
            let top = TwoLineRowCell.baseline(top: 0, MessageRowMeasure.author) - TwoLineRowCell.baseline(top: 0, MessageRowMeasure.time)
            working.frame = reading(NSRect(x: line.after, y: top, width: working.fittingWidth.rounded(.up), height: MessageRowMeasure.time.lineHeight))
        }
        let tall = switch words {
        case let text as MessageText: text.fit(width)
        case let blocks as Fitted: blocks.fit(width)
        default: 0.0
        }
        words?.frame = NSRect(x: 0, y: wordsTop, width: width, height: tall)
        return wordsTop + tall
    }

    private func fitMine(_ width: Double) -> Double {
        guard let mine else { return 0 }
        let card = mine.fit(width)
        mine.frame = NSRect(x: 0, y: 0, width: width, height: card)
        guard let reason, let again else { return card }
        let button = again.intrinsicContentSize, top = card + MessageRowMeasure.failedGap
        let room = max(1, width - Double(button.width) - MessageRowMeasure.againGap), said = min(reason.lineWidth, room), tall = reason.fit(said)
        let line = max(tall, Double(button.height))
        again.frame = again.frame(forAlignmentRect: reading(NSRect(x: width - Double(button.width), y: top + (line - Double(button.height)) / 2, width: Double(button.width), height: Double(button.height))))
        reason.frame = reading(NSRect(x: width - Double(button.width) - MessageRowMeasure.againGap - said, y: top + ((line - tall) / 2).rounded(.down), width: said, height: tall))
        return top + line
    }

    private func fitSteps(_ width: Double) -> Double {
        var y = 0.0
        for (index, line) in steps.enumerated() {
            let indent = index == 0 ? 0 : ConversationMeasure.listIndent
            line.frame = reading(NSRect(x: indent, y: y, width: width - indent, height: line.fit(width - indent)))
            y += Double(line.frame.height) + ConversationMeasure.listedGap
        }
        return y - ConversationMeasure.listedGap
    }

    /// A press on its folded work's line opens or shuts it, on a release over the line.
    override package func mouseDown(with event: NSEvent) {
        guard case .steps = facts else { return super.mouseDown(with: event) }
    }

    override package func mouseUp(with event: NSEvent) {
        guard case .steps = facts else { return super.mouseUp(with: event) }
        let at = convert(event.locationInWindow, from: nil)
        if bounds.contains(at), at.y < ConversationMeasure.listedRow { onSteps() }
    }

    override package func draw(_: NSRect) {
        if case .new = facts { return drawNew() }
        guard let line = line(Double(bounds.width)) else { return }
        let baseline = TwoLineRowCell.baseline(top: 0, MessageRowMeasure.author)
        Draw.line(line.name, x: Double(reading(NSRect(x: 0, y: 0, width: Double(line.name.size().width), height: 0)).minX), baseline: baseline)
        if let time = line.time {
            Draw.line(time, x: Double(reading(NSRect(x: line.after, y: 0, width: Double(time.size().width), height: 0)).minX), baseline: baseline)
        }
    }

    /// The unread boundary: a hairline across to a group's gap before New, in the line's middle.
    private func drawNew() {
        let word = Draw.eyebrow(ThreadWords.new, mono: ink.mono, ink: Tint(ink.look.info)), points = TextStyle.eyebrow.size, tall = TextStyle.eyebrow.lineHeight
        let wide = Double(word.size().width).rounded(.up), run = max(0, Double(bounds.width) - wide - MessageRowMeasure.newGap)
        NSColor(ink.look.separator).setFill()
        reading(NSRect(x: 0, y: (tall / 2).rounded(.down), width: run, height: Look.hairline)).fill()
        let top = (tall - points) / 2
        Draw.line(word, x: Double(reading(NSRect(x: run + MessageRowMeasure.newGap, y: 0, width: wide, height: 0)).minX), baseline: TextLine.baseline(top: top, points: points, lineHeight: points))
    }
}
