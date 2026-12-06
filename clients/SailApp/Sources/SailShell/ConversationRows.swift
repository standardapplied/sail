import AppKit
import SailAPI
import SailChat
import SailControls
import SailLook
import SailWorkbench

/// One row of the conversation as it is drawn: made for its kind, shown again in place as the row
/// changes.
@MainActor
class RowView: Fitted {
    /// Shows `row` now, false when it is no longer a row this view draws.
    func show(_ row: ChatModel.Row) -> Bool {
        false
    }

    /// Made over whole to show `row`, another row of its kind, as a view let go is: false, nothing
    /// changed, when it cannot.
    func madeOver(as _: ChatModel.Row) -> Bool {
        false
    }

    /// Shows what it depends on beyond its row as the chat stands now: true when its height changed.
    func refresh() -> Bool {
        false
    }

    static func make(_ row: ChatModel.Row, ink: ChatInk, host: CardHost?) -> RowView {
        let view: RowView = switch row.kind.form {
        case .said: SaidRow(ink: ink)
        case .text: TextRow(ink: ink)
        case .tool: ToolRow(ink: ink, host: host)
        case .card: RequestCard(ink: ink, host: host)
        case .failed: FailedCard(ink: ink, host: host)
        case .line: LineRow(ink: ink, host: host)
        case .signedOut: SignedOutRow(ink: ink, host: host)
        }
        _ = view.show(row)
        return view
    }
}

/// The person's message: its words as typed, in a quiet 6 pt card on the right, at most 80% of the
/// column, and under them a chip for each file it carried, by the name it is stored under.
@MainActor
final class SaidRow: RowView {
    let text: MessageText
    /// The card behind the words.
    let box = FlippedView()
    private(set) var carried: [FileChip] = []
    private var paths: [String] = []
    private let ink: ChatInk
    /// Sent from this Mac and not yet in the chat's log.
    var pending = false {
        didSet { box.alphaValue = pending ? Look.dim : 1 }
    }

    init(ink: ChatInk) {
        self.ink = ink
        text = MessageText(NSAttributedString(), look: ink.look)
        super.init(frame: .zero)
        box.wantsLayer = true
        box.layer?.borderWidth = Look.hairline
        box.layer?.backgroundColor = NSColor(ink.look.fillHover).cgColor
        box.layer?.borderColor = NSColor(ink.look.separator).cgColor
        addSubview(box)
        box.addSubview(text)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func show(_ row: ChatModel.Row) -> Bool {
        guard case let .said(words, attachments) = row.kind else { return false }
        say(words, carrying: attachments)
        return true
    }

    override func madeOver(as row: ChatModel.Row) -> Bool {
        guard show(row) else { return false }
        text.setSelectedRange(NSRange(location: 0, length: 0))
        return true
    }

    func say(_ words: String, carrying attachments: [String] = []) {
        if attachments != paths {
            paths = attachments
            carried.forEach { $0.removeFromSuperview() }
            carried = attachments.map { FileChip(FileChip.Content(carried: $0), look: ink.look) }
            carried.forEach(box.addSubview)
        }
        text.isHidden = words.isEmpty
        text.show(TextSetting.interface(.body).said(words, ink.look.text))
    }

    /// The card on the trailing side, as wide as its words or its chips in one row, up to its share
    /// of the column, in the chat box's corners.
    override func fit(_ width: Double) -> Double {
        let most = (width * ConversationMeasure.saidShare).rounded(.down) - 2 * ConversationMeasure.saidPadding.x
        let chips = carried.reduce(-FileChipMeasure.gap) { $0 + $1.width(in: most) + FileChipMeasure.gap }
        let inner = max(1, min(most, max(text.isHidden ? 0 : text.lineWidth + 1, chips)))
        let words = text.isHidden ? 0 : text.fit(inner)
        text.frame.origin = NSPoint(x: ConversationMeasure.saidPadding.x, y: ConversationMeasure.saidPadding.y)
        let under = words > 0 && !carried.isEmpty ? words + Look.Space.s : words
        let height = under + FileChip.flow(carried, width: inner, rightToLeft: userInterfaceLayoutDirection == .rightToLeft)
        for chip in carried {
            chip.frame = chip.frame.offsetBy(dx: ConversationMeasure.saidPadding.x, dy: ConversationMeasure.saidPadding.y + under)
        }
        box.frame = NSRect(x: width - inner - 2 * ConversationMeasure.saidPadding.x, y: 0, width: inner + 2 * ConversationMeasure.saidPadding.x, height: height + 2 * ConversationMeasure.saidPadding.y)
        box.layer?.cornerRadius = Look.Corner.surface
        return Double(box.frame.height)
    }
}

/// The agent's text, on the canvas without a card: the blocks that settled laid out once at a
/// width, the open ones again as they stream.
@MainActor
final class TextRow: RowView {
    let blocks: BlockStack
    private let clipped = NSTextField(labelWithString: ChatWords.clipped)
    private var settled = 0
    private var open = 0
    /// The row it shows.
    private var id: ChatModel.Row.ID?
    private let ink: ChatInk

    init(ink: ChatInk) {
        self.ink = ink
        blocks = BlockStack(ink: ink)
        super.init(frame: .zero)
        clipped.font = .interface(.small)
        clipped.textColor = NSColor(ink.look.textTertiary)
        clipped.isHidden = true
        addSubview(blocks)
        addSubview(clipped)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func show(_ row: ChatModel.Row) -> Bool {
        guard case let .text(text) = row.kind else { return false }
        id = row.id
        let newly = text.blocks.settled.dropFirst(settled)
        blocks.replaceLast(open, with: Array(newly) + text.blocks.open)
        settled = text.blocks.settled.count
        open = text.blocks.open.count
        clipped.isHidden = !text.clipped
        return true
    }

    /// Made over only for the row it showed, with what came since: its blocks, as many as a long
    /// answer holds, come back as they were left, neither made, set nor laid out again. Another
    /// row would free the blocks it lacks and make those it adds, costing what a new view costs.
    override func madeOver(as row: ChatModel.Row) -> Bool {
        guard row.id == id, show(row) else { return false }
        MessageText.unselect(in: blocks)
        return true
    }

    override func fit(_ width: Double) -> Double {
        let y = blocks.fit(width)
        blocks.frame = NSRect(x: 0, y: 0, width: width, height: y)
        guard !clipped.isHidden else { return y }
        let line = Double(clipped.fittingSize.height)
        clipped.frame = NSRect(x: 0, y: y + Look.Space.xs, width: width, height: line)
        return y + Look.Space.xs + line
    }
}

/// One tool call, folded to one quiet line: its kind's icon, its words, what it acted on in mono,
/// and how it went: failed, or what a sub-agent it started did, counted. Words or a target of many
/// lines show their first. A target the line cuts (many lines, or too wide) opens with a click on
/// the line, its chevron at the line's end turning down, to show it whole under the line in the box
/// a permission card shows a command in; open or shut as the person left it. Its tooltip says the
/// target whole, or its words where it names nothing.
@MainActor
final class ToolRow: RowView {
    static let height = ConversationMeasure.listedRow, icon = 13.0

    let words = NSTextField(labelWithString: "")
    let target = NSTextField(labelWithString: "")
    let meta = NSTextField(labelWithString: "")
    /// The target whole, while the row is open.
    private(set) var detail: DetailBox?
    private let mark = NSImageView()
    private let ink: ChatInk
    private weak var host: CardHost?
    private var call = ""
    private var whole = ""
    /// The line cuts its target, so a click opens the row.
    private(set) var opens = false

    init(ink: ChatInk, host: CardHost?) {
        self.ink = ink
        self.host = host
        super.init(frame: .zero)
        words.font = .interface(.small.weighted(.medium))
        words.textColor = NSColor(ink.look.text)
        words.lineBreakMode = .byTruncatingTail
        target.font = ink.codeFont
        target.textColor = NSColor(ink.look.textSecondary)
        target.lineBreakMode = .byTruncatingTail
        meta.font = ink.codeFont
        for view in [mark, words, target, meta] as [NSView] {
            addSubview(view)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func show(_ row: ChatModel.Row) -> Bool {
        guard case let .tool(tool) = row.kind else { return false }
        (call, whole) = (tool.call.id, ChatWords.target(tool.call.detail))
        let callWords = tool.call.words ?? ""
        words.stringValue = ChatWords.oneLine(callWords)
        target.stringValue = ChatWords.oneLine(whole)
        let cutWords = words.stringValue == callWords ? nil : callWords
        tip = whole.isEmpty ? cutWords : whole
        meta.stringValue = ChatWords.outcome(tool)
        meta.textColor = NSColor(tool.state == .failed ? Tint(ink.look.error) : ink.look.textTertiary)
        mark.image = SymbolInk.image(ChatWords.symbol(tool.call.kind), points: TextStyle.micro.size, weight: .regular, colour: ink.look.textTertiary, accessibility: callWords)
        detail?.removeFromSuperview()
        detail = nil
        _ = refresh()
        return true
    }

    override func madeOver(as row: ChatModel.Row) -> Bool {
        show(row)
    }

    /// Open or shut as the person left it: true when that changed.
    override func refresh() -> Bool {
        let open = host?.conversation.disclosed.contains(call) == true && !whole.isEmpty
        guard open != (detail != nil) else { return false }
        detail?.removeFromSuperview()
        detail = open ? DetailBox(whole, ink: ink) : nil
        if let detail { addSubview(detail) }
        needsDisplay = true
        return true
    }

    override var after: Double {
        1
    }

    override func mouseDown(with event: NSEvent) {
        if !opens { super.mouseDown(with: event) }
    }

    override func mouseUp(with event: NSEvent) {
        guard opens, let host, convert(event.locationInWindow, from: nil).y < Self.height else { return }
        host.conversation.disclosed.formSymmetricDifference([call])
        host.resized(self)
    }

    /// The line takes the click; the open box's words stay selectable.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard frame.contains(point) else { return nil }
        if let detail, detail.frame.contains(convert(point, from: superview)) { return super.hitTest(point) }
        return self
    }

    override func fit(_ width: Double) -> Double {
        let middle = Self.height / 2, chevron = ConversationMeasure.fold.chevron
        func place(_ view: NSView, x: Double, width: Double) {
            let height = Double(view.fittingSize.height)
            view.frame = NSRect(x: x, y: middle - height / 2, width: max(0, width), height: height)
        }
        place(mark, x: 0, width: Self.icon)
        let metaWidth = meta.stringValue.isEmpty ? 0 : Double(meta.fittingSize.width)
        func wordsWidth(_ room: Double) -> Double {
            min(Double(words.fittingSize.width), width - room - Self.icon - Look.Space.s - metaWidth)
        }
        func start(_ room: Double) -> Double {
            min(width - room, Self.icon + 2 * Look.Space.s + wordsWidth(room))
        }
        let end = width - (metaWidth > 0 ? metaWidth + Look.Space.s : 0)
        opens = detail != nil || !whole.isEmpty && (target.stringValue != whole || Double(target.fittingSize.width) > end - start(0))
        let room = opens ? chevron + Look.Space.s : 0
        place(words, x: Self.icon + Look.Space.s, width: wordsWidth(room))
        place(target, x: start(room), width: end - room - start(room))
        place(meta, x: width - room - metaWidth, width: metaWidth)
        guard let detail else { return Self.height }
        let top = Self.height + Look.Space.xs, tall = detail.fit(width)
        detail.frame = NSRect(x: 0, y: top, width: width, height: tall)
        return top + tall + Look.Space.s
    }

    override func draw(_: NSRect) {
        guard opens else { return }
        let side = ConversationMeasure.fold.chevron
        Draw.disclosure(open: detail != nil, in: NSRect(x: Double(bounds.width) - side, y: (Self.height - side) / 2, width: side, height: side), ink: ink.look.textTertiary, rightToLeft: false)
    }
}

/// One quiet line in its own words: Sail's, a retry, a stop, a compaction, a refusal, an item that
/// could not be read; a request answered, withdrawn or not answered, folded into what it asked in
/// the secondary ink and how it closed in the tertiary, as tall as a tool row it lists with; or a
/// request this app cannot read, said as a card says it needs the person while it is open.
@MainActor
final class LineRow: RowView {
    let text: MessageText
    private let ink: ChatInk
    private weak var host: CardHost?

    init(ink: ChatInk, host: CardHost?) {
        self.ink = ink
        self.host = host
        text = MessageText(NSAttributedString(), look: ink.look)
        super.init(frame: .zero)
        addSubview(text)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func show(_ row: ChatModel.Row) -> Bool {
        let conversation = host?.conversation
        guard let line = ChatWords.line(row.kind, harness: conversation?.agent.display ?? "", person: conversation?.person(), on: .mac) else { return false }
        let said = NSMutableAttributedString(attributedString: TextSetting.interface(.small).said(line.words, ink.tint(line.tone)))
        said.addAttribute(.foregroundColor, value: NSColor(ink.tint(line.leadTone)), range: NSRange(location: 0, length: (line.lead as NSString).length))
        text.show(said)
        listed = row.kind.listed
        return true
    }

    override func madeOver(as row: ChatModel.Row) -> Bool {
        guard row.kind.form == .line, show(row) else { return false }
        text.setSelectedRange(NSRange(location: 0, length: 0))
        return true
    }

    /// A folded request, as tall as a tool row and its words centred on it.
    private var listed = false

    override func fit(_ width: Double) -> Double {
        let height = text.fit(max(1, width)), row = listed ? max(ToolRow.height, height) : height
        text.frame.origin = NSPoint(x: 0, y: (row - height) / 2)
        return row
    }
}

/// A turn that found the harness's own sign-in missing (B, C2), in place of the harness's words:
/// one quiet line naming the harness, its Sign In beside it while the line still asks.
@MainActor
final class SignedOutRow: RowView {
    static let height = ButtonSize.small.height, icon = 14.0, line = 18.0

    let words = NSTextField(labelWithString: "")
    let signIn: SailButton
    private let mark = NSImageView()
    private weak var host: CardHost?

    init(ink: ChatInk, host: CardHost?) {
        self.host = host
        signIn = SailButton(ChatWords.signIn, kind: .secondary, size: .small, look: ink.look, target: nil, action: nil)
        super.init(frame: .zero)
        words.font = .interface(.small)
        words.textColor = NSColor(ink.look.textSecondary)
        words.stringValue = ChatWords.signedOut(host?.conversation.agent.display ?? "")
        mark.image = SymbolInk.image("person.crop.circle", points: TextStyle.small.size, weight: .regular, colour: ink.look.textTertiary, accessibility: words.stringValue)
        signIn.target = self
        signIn.action = #selector(pressed)
        for view in [mark, words, signIn] as [NSView] {
            addSubview(view)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func show(_ row: ChatModel.Row) -> Bool {
        guard case let .signedOut(out) = row.kind else { return false }
        signIn.isHidden = !out.asks
        return true
    }

    @objc private func pressed() {
        guard let conversation = host?.conversation else { return }
        Task { await conversation.signInAgain() }
    }

    override func fit(_ width: Double) -> Double {
        let height = signIn.isHidden ? Self.line : Self.height, middle = height / 2
        let iconSize = Double(mark.fittingSize.height), wordsSize = words.fittingSize
        mark.frame = NSRect(x: 0, y: middle - iconSize / 2, width: Self.icon, height: iconSize)
        let wordsWidth = min(Double(wordsSize.width), max(0, width - Self.icon - Look.Space.s))
        words.frame = NSRect(x: Self.icon + Look.Space.s, y: middle - Double(wordsSize.height) / 2, width: wordsWidth, height: Double(wordsSize.height))
        let button = signIn.intrinsicContentSize
        signIn.frame = NSRect(x: Self.icon + Look.Space.s + wordsWidth + Look.Space.s, y: middle - Double(button.height) / 2, width: Double(button.width), height: Double(button.height))
            .insetBy(dx: -Look.controlRoom, dy: -Look.controlRoom)
        return height
    }
}

/// What the turn is doing now, under the last row (1a): three dots, the open step in its words
/// and what it acts on in mono, and how long it has run. The dots are a wait, so they take the
/// working ink, as every wait in the app does.
@MainActor
final class WorkingLine: Fitted {
    let words = NSTextField(labelWithString: "")
    let target = NSTextField(labelWithString: "")
    let time = NSTextField(labelWithString: "")
    let dots: [CALayer] = (0 ..< 3).map { _ in CALayer() }

    init(ink: ChatInk) {
        super.init(frame: .zero)
        wantsLayer = true
        words.font = .interface(.small)
        words.textColor = NSColor(ink.look.textSecondary)
        target.font = ink.codeFont
        target.textColor = NSColor(ink.look.textSecondary)
        target.lineBreakMode = .byTruncatingTail
        time.font = ink.codeFont
        time.textColor = NSColor(ink.look.textTertiary)
        for (index, dot) in dots.enumerated() {
            dot.frame = CGRect(x: Double(index) * ConversationMeasure.working.pitch, y: ConversationMeasure.working.drop, width: ConversationMeasure.working.dot, height: ConversationMeasure.working.dot)
            dot.cornerRadius = Look.Corner.full(Double(dot.frame.width))
            dot.backgroundColor = NSColor(SpinnerInk.working(ink.look).arc).cgColor
            layer?.addSublayer(dot)
        }
        for view in [words, target, time] {
            addSubview(view)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(pulse), name: Motion.changed, object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    func show(_ working: ChatConversation.Working, now: Date) {
        words.stringValue = working.words
        target.stringValue = working.target
        target.isHidden = working.target.isEmpty
        time.stringValue = ChatWords.elapsed(since: working.since, now: now)
        pulse()
    }

    @objc private func pulse() {
        for (index, dot) in dots.enumerated() {
            Motion.pulse(dot, true, begin: Double(index) * Look.Timing.stagger)
        }
    }

    override func fit(_ width: Double) -> Double {
        let start = Double(dots.count) * ConversationMeasure.working.pitch + ConversationMeasure.working.lead, timeWidth = Double(time.fittingSize.width)
        let wordsWidth = min(Double(words.fittingSize.width), max(0, width - start - timeWidth - ConversationMeasure.working.timeGap))
        words.frame = NSRect(x: start, y: ConversationMeasure.working.words, width: wordsWidth, height: Double(words.fittingSize.height))
        var end = start + wordsWidth
        if !target.isHidden {
            let targetWidth = min(Double(target.fittingSize.width), max(0, width - end - ConversationMeasure.working.targetGap - timeWidth - ConversationMeasure.working.timeGap))
            target.frame = NSRect(x: end + ConversationMeasure.working.targetGap, y: ConversationMeasure.working.mono, width: targetWidth, height: Double(target.fittingSize.height))
            end += ConversationMeasure.working.targetGap + targetWidth
        }
        time.frame = NSRect(x: end + ConversationMeasure.working.timeGap, y: ConversationMeasure.working.mono, width: timeWidth, height: Double(time.fittingSize.height))
        return ConversationMeasure.working.height
    }
}
