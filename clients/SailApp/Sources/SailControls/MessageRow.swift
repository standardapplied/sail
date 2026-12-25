import AppKit
import SailAPI
import SailChat
import SailLook

/// One row of a thread's conversation (``MessageFacts``, ``MessageRowMeasure``), laid out at its
/// column's width by ``fit(_:)`` as the chat's rows are, and as the chat draws each part. A message
/// and an agent's folded work stand after the author's column, their 28 avatar (initials on the
/// strong well) beside the name's line where the row has one:
/// - someone else's message: their name strong, cut at its end and said whole on hover while it
///   is, and the time after it in the micro style; under that line, its words read as Markdown
///   (``BlockStack``), a person's set from the reading direction's start and an agent's in a well; grouped under the message before
///   it, of the same author, it has no line of its own;
/// - an agent speaking: the same, the working state (``ThreadStateLabel``) in the time's place;
///   grouped, its mark alone at the trailing end of its first line, its word on hover; an agent's
///   grouped words keep that room whether it speaks or its message has landed, so the row is as
///   tall either way;
/// - the person's own message: their name and the time as anyone's, grouped the same way; under
///   them its words read as Markdown as anyone's are (``SaidCard``), in the pending strength until the server has
///   it; refused, or not known to be sent, its reason in the error's ink under the words and Try
///   Again after it, which gives `onTryAgain`;
/// - an agent's folded work: one line that opens in place (``FoldLine``) saying how long it worked
///   and how many steps it took, its chevron turning down while it is open and its steps' lines
///   (``StepLine``) under it, indented as a list's items are; a click on the line gives `onSteps`;
/// - a quiet line in words in the small style, and under it what a note offers (``NoteOffer``) where it offers something: a
///   button at its leading edge, which gives `onOffer`, or a second quiet line;
/// - where the unread begins: a hairline, then New in the eyebrow style in `ink-2`.
/// A comment, a person's message the thread's agents were not given, says so in a quiet tag after its author's name
/// (``MessageRowMeasure/tag``); a mention in a message's words is `@` and its member's name in the medium weight. VoiceOver reads
/// the author's line as one: the name, the tag, the time.
/// Its words are aligned to the reading direction's start; mirrored right to left.
@MainActor
package final class MessageRow: Fitted {
    package let facts: MessageFacts
    package private(set) var words: NSView?
    package private(set) var mine: SaidCard?
    package private(set) var reason: MessageText?
    package private(set) var again: SailButton?
    package private(set) var working: ThreadStateLabel?
    /// Its folded work's line, and the lines of its steps under it while open.
    package private(set) var fold: FoldLine?
    package private(set) var steps: [StepLine] = []
    /// The author's avatar, where the row has an author's line.
    package private(set) var avatar: Initial?
    /// What a note offers under its words: its button, or its line.
    package private(set) var offered: SailButton?
    package private(set) var offeredLine: MessageText?
    package var onTryAgain: @MainActor () -> Void = {}
    package var onSteps: @MainActor () -> Void = {}
    package var onOffer: @MainActor () -> Void = {}
    /// Whether it is a comment, said after its author's name.
    package let comment: Bool
    /// What it offers under its words, a note alone.
    package let offer: NoteOffer?
    private let ink: ChatInk

    /// `comment`: a person's message the thread's agents were not given. `names`: the members its words name by id. `offer`: what a
    /// quiet line offers under it.
    package init(_ facts: MessageFacts, comment: Bool = false, names: [String: String] = [:], offer: NoteOffer? = nil, look: Look, mono: LabelFont) {
        self.facts = facts
        self.comment = comment
        if case .line = facts { self.offer = offer } else { self.offer = nil }
        ink = ChatInk(look: look, mono: mono, names: names)
        super.init(frame: .zero)
        make()
        if let authored {
            avatar = Initial(
                authored.name, side: MessageRowMeasure.avatar, font: .interface(TextStyle.small.weighted(.medium)), mark: \.avatarInitials, letters: 2, look: look
            )
        }
        for view in [words, mine, reason, again, working, fold, avatar, offered, offeredLine].compactMap(\.self) + steps {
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
        case let .said(author, _, text, _): words = author.agent ? BlockStack(MessageBlocks(text).blocks, ink: ink) : nil
        case let .speaking(_, text, _):
            words = BlockStack(MessageBlocks(text).blocks, ink: ink)
            working = ThreadStateLabel(.working, style: MessageRowMeasure.time, look: ink.look)
            if facts.grouped { working?.tip = ThreadState.working.said }
        case let .mine(_, _, text, sending, _): makeMine(text, sending)
        case let .steps(folded): makeSteps(folded)
        case .line:
            words = MessageText(NSAttributedString(), look: ink.look)
            makeOffer()
        case .new: break
        }
    }

    private func makeOffer() {
        switch offer {
        case let .button(title, spoken)?:
            let button = SailButton(title, kind: .secondary, size: MessageRowMeasure.again, look: ink.look, target: nil, action: nil)
            button.target = self
            button.action = #selector(pressedOffer(_:))
            button.setAccessibilityLabel(spoken)
            offered = button
        case .line?: offeredLine = MessageText(NSAttributedString(), look: ink.look)
        case nil: break
        }
    }

    private func makeMine(_ text: String, _ sending: MessageFacts.Sending) {
        let card = SaidCard(ink: ink)
        card.pending = sending.dimmed
        mine = card
        guard sending.why != nil else { return }
        reason = MessageText(NSAttributedString(), look: ink.look)
        let button = SailButton(Said.tryAgain, kind: .secondary, size: MessageRowMeasure.again, look: ink.look, target: nil, action: nil)
        button.target = self
        button.action = #selector(tryAgain)
        again = button
    }

    private func makeSteps(_ folded: MessageFacts.Steps) {
        let line = FoldLine(folded.said, ink: ink)
        line.open = folded.open
        line.onToggle = { [weak self] in self?.onSteps() }
        fold = line
        steps = (folded.open ? folded.lines : []).map { step in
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
        case let .said(author, _, text, _) where !author.agent:
            words?.removeFromSuperview()
            let blocks = BlockStack(MessageBlocks(text).blocks, ink: ink.aligned(alignment))
            words = blocks
            addSubview(blocks)
        case let .line(text):
            (words as? MessageText)?.show(TextSetting.interface(MessageRowMeasure.line).said(text, ink.look.textSecondary, alignment: alignment))
            if case let .line(said)? = offer { offeredLine?.show(TextSetting.interface(MessageRowMeasure.line).said(said, ink.look.textTertiary, alignment: alignment)) }
        case let .mine(_, _, text, sending, _):
            mine?.say(text, alignment: alignment)
            reason?.show(TextSetting.interface(MessageRowMeasure.line).said(sending.why ?? "", Tint(ink.look.error), alignment: alignment))
        default: break
        }
    }

    @objc private func tryAgain() {
        onTryAgain()
    }

    @objc private func pressedOffer(_: Any?) {
        onOffer()
    }

    /// Its author's line: the name and the time, none where it is grouped or no message.
    private var authored: (name: String, time: String?)? {
        switch facts {
        case let .said(author, at, _, false): (author.name, at)
        case let .mine(name, at, _, _, false): (name, at)
        case let .speaking(agent, _, false): (agent, nil)
        default: nil
        }
    }

    /// The author's line as drawn `width` wide, from the leading edge: the name, cut at its end to
    /// what the comment's tag, the time or the working state leaves it, where the tag's box stands after it, and where the time
    /// and the state start.
    private func line(_ width: Double) -> (name: NSAttributedString, whole: Bool, tag: (words: NSAttributedString, box: NSRect)?, after: Double, time: NSAttributedString?)? {
        guard let authored else { return nil }
        let time = authored.time.map { Draw.text($0, .digits(MessageRowMeasure.time), ink.look.textTertiary) }
        let said = tagged ? Draw.text(ThreadWords.comment, .interface(MessageRowMeasure.tag), ink.look.textSecondary) : nil
        let tagWidth = said.map { Double($0.size().width).rounded(.up) + 2 * MessageRowMeasure.tagPadding } ?? 0
        let end = Double(time?.size().width ?? 0).rounded(.up) + (working?.fittingWidth ?? 0).rounded(.up) + (said == nil ? 0 : tagWidth + MessageRowMeasure.timeGap)
        let whole = Draw.text(authored.name, .interface(MessageRowMeasure.author), ink.look.text)
        let name = whole.cut(to: width - end - MessageRowMeasure.timeGap, .byTruncatingTail)
        var after = Double(name.size().width).rounded(.up) + MessageRowMeasure.timeGap
        let tag = said.map { said in
            let top = ((MessageRowMeasure.author.lineHeight - MessageRowMeasure.tagHeight) / 2).rounded()
            let box = NSRect(x: after, y: top, width: tagWidth, height: MessageRowMeasure.tagHeight)
            after += tagWidth + MessageRowMeasure.timeGap
            return (words: said, box: box)
        }
        return (name, name.length == whole.length, tag, after, time)
    }

    /// Whether its author's line says it is a comment: a comment with a line of its own.
    private var tagged: Bool {
        comment && authored != nil
    }

    /// The top of its words: under its author's line, or its top where it has none.
    private var wordsTop: Double {
        authored == nil ? 0 : MessageRowMeasure.author.lineHeight + MessageRowMeasure.under
    }

    /// Where its words start from the leading edge: after the author's column for a message and an agent's work, at the edge for
    /// a quiet line and the unread boundary.
    private var lead: Double {
        switch facts {
        case .said, .mine, .speaking, .steps: MessageRowMeasure.avatar + MessageRowMeasure.avatarGap
        case .line, .new: 0
        }
    }

    /// Whether its words are an agent's, which stand in a well.
    private var welled: Bool {
        switch facts {
        case let .said(author, _, _, _): author.agent
        case .speaking: true
        default: false
        }
    }

    /// The well round an agent's words, from the leading edge; none for anything else.
    private var well: NSRect?

    /// The name, whole, over its box where it is cut.
    private func cutName(at point: NSPoint) -> (words: String, box: NSRect)? {
        guard let authored, let line = line(Double(bounds.width) - lead), !line.whole else { return nil }
        let box = reading(NSRect(x: lead, y: 0, width: Double(line.name.size().width), height: MessageRowMeasure.author.lineHeight))
        return box.contains(point) ? (authored.name, box) : nil
    }

    /// `rect`, measured from the leading edge, where it stands in the reading direction.
    private func reading(_ rect: NSRect) -> NSRect {
        guard rightToLeft else { return rect }
        return NSRect(x: Double(bounds.width) - Double(rect.maxX), y: Double(rect.minY), width: Double(rect.width), height: Double(rect.height))
    }

    override package func fit(_ width: Double) -> Double {
        setFrameSize(NSSize(width: width, height: frame.height))
        avatar?.frame = reading(NSRect(x: 0, y: 0, width: MessageRowMeasure.avatar, height: MessageRowMeasure.avatar))
        let height = switch facts {
        case .said, .speaking: fitWords(width)
        case .line: fitOffer(width, under: fitWords(width))
        case .mine: fitMine(width)
        case .steps: fitSteps(width)
        case .new: TextStyle.eyebrow.lineHeight
        }
        needsDisplay = true
        return height
    }

    private func fitWords(_ width: Double) -> Double {
        let pad = welled ? MessageRowMeasure.well.padding : 0, box = max(1, width - lead - markRoom), room = max(1, box - 2 * pad)
        if let working, let line = line(width - lead) {
            let top = TwoLineRowCell.baseline(top: 0, MessageRowMeasure.author) - TwoLineRowCell.baseline(top: 0, MessageRowMeasure.time)
            working.frame = reading(NSRect(x: lead + line.after, y: top, width: working.fittingWidth.rounded(.up), height: MessageRowMeasure.time.lineHeight))
        } else if let working {
            let mark = markRoom - MessageRowMeasure.timeGap, top = pad + ((MessageRowMeasure.words.lineHeight - MessageRowMeasure.time.lineHeight) / 2).rounded(.down)
            working.frame = reading(NSRect(x: width - mark, y: top, width: mark, height: MessageRowMeasure.time.lineHeight))
        }
        let tall = switch words {
        case let text as MessageText: text.fit(room)
        case let blocks as Fitted: blocks.fit(room)
        default: 0.0
        }
        words?.frame = reading(NSRect(x: lead + pad, y: wordsTop + pad, width: room, height: tall))
        well = welled ? NSRect(x: lead, y: wordsTop, width: box, height: tall + 2 * pad) : nil
        return wordsTop + tall + 2 * pad
    }

    /// What a note offers, under its words from their leading edge, `top` its words' end: a button, or a line; where it ends.
    private func fitOffer(_ width: Double, under top: Double) -> Double {
        let start = top + MessageRowMeasure.failedGap, room = max(1, width)
        if let offered {
            let size = offered.intrinsicContentSize
            offered.frame = offered.frame(forAlignmentRect: reading(NSRect(x: 0, y: start, width: Double(size.width), height: Double(size.height))))
            return start + Double(size.height)
        }
        guard let offeredLine else { return top }
        let tall = offeredLine.fit(room)
        offeredLine.frame = reading(NSRect(x: 0, y: start, width: room, height: tall))
        return start + tall
    }

    /// The room an agent's grouped words keep at their trailing end for the working mark: its
    /// square and a row's gap; none for anything else.
    private var markRoom: Double {
        switch facts {
        case let .said(author, _, _, true) where author.agent: Self.markRoom(ink.look)
        case .speaking(_, _, true): Self.markRoom(ink.look)
        default: 0
        }
    }

    private static func markRoom(_ look: Look) -> Double {
        (ThreadState.working.mark(look)?.room ?? 0) + MessageRowMeasure.timeGap
    }

    private func fitMine(_ width: Double) -> Double {
        guard let mine else { return 0 }
        let room = max(1, width - lead), card = wordsTop + mine.fit(room)
        mine.frame = reading(NSRect(x: lead, y: wordsTop, width: room, height: card - wordsTop))
        guard let reason, let again else { return card }
        let button = again.intrinsicContentSize, top = card + MessageRowMeasure.failedGap
        let space = max(1, room - Double(button.width) - MessageRowMeasure.againGap), said = min(reason.lineWidth, space), tall = reason.fit(said)
        let line = max(tall, Double(button.height))
        again.frame = again.frame(forAlignmentRect: reading(NSRect(x: width - Double(button.width), y: top + (line - Double(button.height)) / 2, width: Double(button.width), height: Double(button.height))))
        reason.frame = reading(NSRect(x: width - Double(button.width) - MessageRowMeasure.againGap - said, y: top + ((line - tall) / 2).rounded(.down), width: said, height: tall))
        return top + line
    }

    private func fitSteps(_ width: Double) -> Double {
        guard let fold else { return 0 }
        let room = max(1, width - lead)
        var y = fold.fit(room)
        fold.frame = reading(NSRect(x: lead, y: 0, width: room, height: y))
        let indent = lead + ConversationMeasure.listIndent
        for line in steps {
            y += ConversationMeasure.listedGap
            line.frame = reading(NSRect(x: indent, y: y, width: width - indent, height: line.fit(width - indent)))
            y += Double(line.frame.height)
        }
        return y
    }

    override package func draw(_: NSRect) {
        if case .new = facts { return drawNew() }
        if let well { Draw.box(reading(well), radius: MessageRowMeasure.well.radius, fill: ink.look.fillWell, edge: nil) }
        guard let line = line(Double(bounds.width) - lead) else { return }
        let baseline = TwoLineRowCell.baseline(top: 0, MessageRowMeasure.author)
        Draw.line(line.name, x: Double(reading(NSRect(x: lead, y: 0, width: Double(line.name.size().width), height: 0)).minX), baseline: baseline)
        if let time = line.time {
            Draw.line(time, x: Double(reading(NSRect(x: lead + line.after, y: 0, width: Double(time.size().width), height: 0)).minX), baseline: baseline)
        }
        if let tag = line.tag {
            let box = reading(tag.box.offsetBy(dx: lead, dy: 0))
            Draw.box(box, radius: MessageRowMeasure.tagRadius, fill: nil, edge: ink.look.separatorStrong)
            Draw.line(tag.words, x: Double(box.minX) + MessageRowMeasure.tagPadding, baseline: TwoLineRowCell.baseline(top: Double(box.minY) + (MessageRowMeasure.tagHeight - MessageRowMeasure.tag.lineHeight) / 2, MessageRowMeasure.tag))
        }
    }

    /// Its words as it draws them, a message's block by block, a mention as its member's name; nil where it has none.
    package var drawn: String? {
        (words as? MessageText)?.string ?? (words as? BlockStack)?.said ?? mine?.words.said
    }

    /// The author's line as VoiceOver reads it, before the message's words: the name, that it is a comment, the time.
    package var authorSaid: String? {
        authored.map { [$0.name, tagged ? ThreadWords.comment : nil, $0.time].compactMap(\.self).joined(separator: ", ") }
    }

    private lazy var authorElement: NSAccessibilityElement = {
        let element = NSAccessibilityElement()
        element.setAccessibilityRole(.staticText)
        element.setAccessibilityParent(self)
        return element
    }()

    override package func accessibilityChildren() -> [Any]? {
        guard let said = authorSaid else { return super.accessibilityChildren() }
        authorElement.setAccessibilityValue(said)
        authorElement.setAccessibilityFrameInParentSpace(NSRect(x: 0, y: bounds.height - MessageRowMeasure.author.lineHeight, width: bounds.width, height: MessageRowMeasure.author.lineHeight))
        return [authorElement] + (super.accessibilityChildren() ?? [])
    }


    /// The unread boundary: a hairline in `line` across to a group's gap before New, in the line's middle; New in the eyebrow in
    /// `ink-2`, quiet ink as the phone draws it, never flare.
    private func drawNew() {
        let word = Draw.eyebrow(ThreadWords.new, mono: ink.mono, ink: ink.look.textSecondary), points = TextStyle.eyebrow.size, tall = TextStyle.eyebrow.lineHeight
        let wide = Double(word.size().width).rounded(.up), run = max(0, Double(bounds.width) - wide - MessageRowMeasure.newGap)
        NSColor(ink.look.separator).setFill()
        reading(NSRect(x: 0, y: (tall / 2).rounded(.down), width: run, height: Look.hairline)).fill()
        let top = (tall - points) / 2
        Draw.line(word, x: Double(reading(NSRect(x: run + MessageRowMeasure.newGap, y: 0, width: wide, height: 0)).minX), baseline: TextLine.baseline(top: top, points: points, lineHeight: points))
    }
}

/// What a quiet line of a thread offers under its words (the note that the person's sign-in of an agent ended): a button, by its title
/// and what VoiceOver says of it, or a second quiet line where there is nothing to press.
package enum NoteOffer: Equatable, Sendable {
    case button(String, spoken: String)
    case line(String)
}
