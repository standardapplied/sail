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

    /// Shows what it depends on beyond its row as the chat stands now: true when its height changed.
    func refresh() -> Bool {
        false
    }

    static func make(_ row: ChatModel.Row, ink: ChatInk, host: CardHost?) -> RowView {
        let view: RowView = switch row.kind {
        case .said: SaidRow(ink: ink)
        case .text: TextRow(ink: ink)
        case .tool: ToolRow(ink: ink)
        case let .request(request) where request.asksOnACard: RequestCard(ink: ink, host: host)
        case .failed: FailedCard(ink: ink, host: host)
        case .request, .note: LineRow(ink: ink, host: host)
        case .signedOut: SignedOutRow(ink: ink, host: host)
        }
        _ = view.show(row)
        return view
    }
}

/// The person's message: its words as typed, in a quiet 6 pt card on the right, at most 84% of the
/// column.
@MainActor
final class SaidRow: RowView {
    static let padding = (x: 12.0, y: 9.0), share = 0.84

    let text = MessageText(NSAttributedString())
    /// The card behind the words.
    let box = NSView()
    private let ink: ChatInk
    /// Sent from this Mac and not yet in the chat's log.
    var pending = false {
        didSet { box.alphaValue = pending ? 0.6 : 1 }
    }

    init(ink: ChatInk) {
        self.ink = ink
        super.init(frame: .zero)
        box.wantsLayer = true
        box.layer?.cornerRadius = Look.contentRadius
        box.layer?.borderWidth = Look.hairline
        box.layer?.backgroundColor = NSColor(Tint(ink.look.surface.blended(toward: ink.look.text.rgb, by: 0.05))).cgColor
        box.layer?.borderColor = NSColor(ink.look.separator).cgColor
        addSubview(box)
        box.addSubview(text)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func show(_ row: ChatModel.Row) -> Bool {
        guard case let .said(words) = row.kind else { return false }
        say(words)
        return true
    }

    func say(_ words: String) {
        let font = ink.bodyFont
        text.show(NSAttributedString(string: words, attributes: [.font: font, .foregroundColor: NSColor(ink.look.text), .paragraphStyle: ink.style(font, line: ChatInk.said)]))
    }

    /// The card on the trailing side, as wide as its words up to its share of the column.
    override func fit(_ width: Double) -> Double {
        let most = (width * Self.share).rounded(.down) - 2 * Self.padding.x
        let inner = max(1, min(most, text.lineWidth + 1))
        let height = text.fit(inner)
        text.frame.origin = NSPoint(x: Self.padding.x, y: Self.padding.y)
        box.frame = NSRect(x: width - inner - 2 * Self.padding.x, y: 0, width: inner + 2 * Self.padding.x, height: height + 2 * Self.padding.y)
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
    private let ink: ChatInk

    init(ink: ChatInk) {
        self.ink = ink
        blocks = BlockStack(ink: ink)
        super.init(frame: .zero)
        clipped.font = .systemFont(ofSize: Look.Step.footnote.points)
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
        let newly = text.blocks.settled.dropFirst(settled)
        blocks.replaceLast(open, with: Array(newly) + text.blocks.open)
        settled = text.blocks.settled.count
        open = text.blocks.open.count
        clipped.isHidden = !text.clipped
        return true
    }

    override func fit(_ width: Double) -> Double {
        let y = blocks.fit(width)
        blocks.frame = NSRect(x: 0, y: 0, width: width, height: y)
        guard !clipped.isHidden else { return y }
        let line = Double(clipped.fittingSize.height)
        clipped.frame = NSRect(x: 0, y: y + 4, width: width, height: line)
        return y + 4 + line
    }
}

/// One tool call, folded to one quiet line: its kind's icon, its words, what it acted on in mono,
/// and how it went: failed, or what a sub-agent it started did, counted.
@MainActor
final class ToolRow: RowView {
    static let height = 26.0, icon = 13.0

    let words = NSTextField(labelWithString: "")
    let target = NSTextField(labelWithString: "")
    let meta = NSTextField(labelWithString: "")
    private let mark = NSImageView()
    private let ink: ChatInk

    init(ink: ChatInk) {
        self.ink = ink
        super.init(frame: .zero)
        words.font = .systemFont(ofSize: 12.5, weight: .medium)
        words.textColor = NSColor(ink.look.text)
        target.font = ink.codeFont(11.5)
        target.textColor = NSColor(ink.look.textSecondary)
        target.lineBreakMode = .byTruncatingTail
        meta.font = ink.codeFont(11)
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
        words.stringValue = tool.call.words
        target.stringValue = ChatWords.target(tool.call.detail)
        toolTip = target.stringValue.isEmpty ? nil : target.stringValue
        meta.stringValue = ChatWords.outcome(tool)
        meta.textColor = NSColor(tool.state == .failed ? Tint(ink.look.error) : ink.look.textTertiary)
        mark.image = SymbolInk.image(ChatWords.symbol(tool.call.kind), points: 11, weight: .regular, colour: ink.look.textTertiary, accessibility: tool.call.words)
        return true
    }

    override var after: Double {
        1
    }

    override func fit(_ width: Double) -> Double {
        let middle = Self.height / 2
        func place(_ view: NSView, x: Double, width: Double) {
            let height = Double(view.fittingSize.height)
            view.frame = NSRect(x: x, y: middle - height / 2, width: max(0, width), height: height)
        }
        place(mark, x: 0, width: Self.icon)
        let metaWidth = meta.stringValue.isEmpty ? 0 : Double(meta.fittingSize.width)
        let wordsWidth = min(Double(words.fittingSize.width), width - Self.icon - 8 - metaWidth)
        place(words, x: Self.icon + 8, width: wordsWidth)
        let start = Self.icon + 16 + wordsWidth
        place(target, x: start, width: width - start - (metaWidth > 0 ? metaWidth + 8 : 0))
        place(meta, x: width - metaWidth, width: metaWidth)
        return Self.height
    }
}

/// One quiet line in its own words: Sail's, a retry, a stop, a compaction, a refusal, an item that
/// could not be read; a request answered, withdrawn or not answered, folded into what it asked in
/// the secondary ink and how it closed in the tertiary, as tall as a tool row it lists with; or a
/// request this app cannot read, its needs-you glyph before it while it is open.
@MainActor
final class LineRow: RowView {
    let text = MessageText(NSAttributedString())
    let glyph: StateGlyph
    private let ink: ChatInk
    private weak var host: CardHost?

    init(ink: ChatInk, host: CardHost?) {
        self.ink = ink
        self.host = host
        glyph = StateGlyph(side: 8, look: ink.look)
        super.init(frame: .zero)
        addSubview(glyph)
        addSubview(text)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func show(_ row: ChatModel.Row) -> Bool {
        let font = NSFont.systemFont(ofSize: Look.Step.footnote.points), said = NSMutableAttributedString()
        var open = false
        func add(_ words: String, _ tint: Tint) {
            said.append(NSAttributedString(string: words, attributes: [.font: font, .foregroundColor: NSColor(tint), .paragraphStyle: ink.style(font, line: 1.5)]))
        }
        switch row.kind {
        case let .note(note): add(ChatWords.note(note), ink.look.textTertiary)
        case let .request(request) where request.closed == nil && !request.asksOnACard:
            add(ChatWords.unreadable, ink.look.textSecondary)
            open = true
        case let .request(request) where !request.asksOnACard:
            let conversation = host?.conversation
            let folded = ChatWords.folded(request, harness: conversation?.agent.display ?? "", person: conversation?.person(), on: .mac)
            add(folded.line, ink.look.textTertiary)
            said.addAttribute(.foregroundColor, value: NSColor(ink.look.textSecondary), range: NSRange(location: 0, length: (folded.asked as NSString).length))
        default: return false
        }
        text.show(said)
        listed = ConversationView.listed(row.kind)
        glyph.mark = open ? .needsYou : .none
        glyph.isHidden = !open
        return true
    }

    /// A folded request, as tall as a tool row and its words centred on it.
    private var listed = false

    override func fit(_ width: Double) -> Double {
        let lead = glyph.isHidden ? 0.0 : 16
        let height = text.fit(max(1, width - lead)), row = listed ? max(ToolRow.height, height) : height
        text.frame.origin = NSPoint(x: lead, y: (row - height) / 2)
        glyph.frame.origin = NSPoint(x: 2, y: 9 - glyph.side / 2)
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
        words.font = .systemFont(ofSize: Look.Step.footnote.points)
        words.textColor = NSColor(ink.look.textSecondary)
        words.stringValue = ChatWords.signedOut(host?.conversation.agent.display ?? "")
        mark.image = SymbolInk.image("person.crop.circle", points: 12, weight: .regular, colour: ink.look.textTertiary, accessibility: words.stringValue)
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
        let wordsWidth = min(Double(wordsSize.width), max(0, width - Self.icon - 8))
        words.frame = NSRect(x: Self.icon + 8, y: middle - Double(wordsSize.height) / 2, width: wordsWidth, height: Double(wordsSize.height))
        let button = signIn.intrinsicContentSize
        signIn.frame = NSRect(x: Self.icon + 8 + wordsWidth + 10, y: middle - Double(button.height) / 2, width: Double(button.width), height: Double(button.height))
            .insetBy(dx: -Look.haloRoom, dy: -Look.haloRoom)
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
        words.font = .systemFont(ofSize: 12.5)
        words.textColor = NSColor(ink.look.textSecondary)
        target.font = ink.codeFont(11.5)
        target.textColor = NSColor(ink.look.textSecondary)
        target.lineBreakMode = .byTruncatingTail
        time.font = ink.codeFont(11)
        time.textColor = NSColor(ink.look.textTertiary)
        for (index, dot) in dots.enumerated() {
            dot.frame = CGRect(x: Double(index) * 8, y: 8, width: 5, height: 5)
            dot.cornerRadius = 2.5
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
            Motion.pulse(dot, true, begin: Double(index) * 0.2)
        }
    }

    override func fit(_ width: Double) -> Double {
        let start = 3 * 8 + 1.0, timeWidth = Double(time.fittingSize.width)
        let wordsWidth = min(Double(words.fittingSize.width), max(0, width - start - timeWidth - 9))
        words.frame = NSRect(x: start, y: 2, width: wordsWidth, height: Double(words.fittingSize.height))
        var end = start + wordsWidth
        if !target.isHidden {
            let targetWidth = min(Double(target.fittingSize.width), max(0, width - end - 6 - timeWidth - 9))
            target.frame = NSRect(x: end + 6, y: 3, width: targetWidth, height: Double(target.fittingSize.height))
            end += 6 + targetWidth
        }
        time.frame = NSRect(x: end + 9, y: 3, width: timeWidth, height: Double(time.fittingSize.height))
        return 22
    }
}
