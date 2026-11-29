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

    static func make(_ row: ChatModel.Row, ink: ChatInk) -> RowView {
        let view: RowView = switch row.kind {
        case .said: SaidRow(ink: ink)
        case .text: TextRow(ink: ink)
        case .tool: ToolRow(ink: ink)
        case .request, .note, .failed: LineRow(ink: ink)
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

/// The agent's text, on the canvas without a card: the blocks that settled laid out once, the
/// open ones again as they stream.
@MainActor
final class TextRow: RowView {
    let blocks: BlockStack
    private let clipped = NSTextField(labelWithString: "Cut for length")
    private var settled = 0
    private var open = 0
    private let ink: ChatInk
    /// How many times a settled block was laid out: what a test holds to once each.
    private(set) var settledLayouts = 0
    private var fittedWidth = 0.0
    private var settledHeights: [Double] = []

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
        if width != fittedWidth {
            settledHeights = []
            fittedWidth = width
        }
        var y = 0.0
        for (index, view) in blocks.views.enumerated() {
            let height: Double
            if index < settled, index < settledHeights.count {
                height = settledHeights[index]
            } else {
                height = view.fit(width)
                if index < settled {
                    settledHeights.append(height)
                    settledLayouts += 1
                }
            }
            if view.frame.origin.y != y || view.frame.height != height { view.frame = NSRect(x: 0, y: y, width: width, height: height) }
            y += height + (index == blocks.views.count - 1 ? 0 : view.after)
        }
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
        target.stringValue = Self.target(tool.call.detail)
        toolTip = target.stringValue.isEmpty ? nil : target.stringValue
        let steps = tool.rows.count
        meta.stringValue = tool.state == .failed ? "failed" : steps > 0 ? "\(steps) \(steps == 1 ? "step" : "steps")" : ""
        meta.textColor = NSColor(tool.state == .failed ? Tint(ink.look.error) : ink.look.textTertiary)
        mark.image = SymbolInk.image(Self.symbol(tool.call.kind), points: 11, weight: .regular, colour: ink.look.textTertiary, accessibility: tool.call.words)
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

    /// What a call acted on, as its detail names it: the command, the file, the search, the address.
    static func target(_ detail: ChatDetail) -> String {
        switch detail {
        case let .command(command): command.line ?? ""
        case let .edit(changes): changes.first?.path.map { changes.count > 1 ? "\($0) and \(changes.count - 1) more" : $0 } ?? ""
        case let .read(read): read.path ?? ""
        case let .search(search): [search.what.map { "“\($0)”" }, search.where.map { "in \($0)" }].compactMap(\.self).joined(separator: " ")
        case let .fetch(fetch): fetch.address ?? ""
        case let .other(other): other.name
        case .unknown: ""
        }
    }

    static func symbol(_ kind: Open<ChatToolKind>) -> String {
        switch kind {
        case .known(.command): "terminal"
        case .known(.edit): "pencil"
        case .known(.read): "doc.text"
        case .known(.search): "magnifyingglass"
        case .known(.web): "globe"
        case .known(.agent): "person.2"
        case .known(.mcp): "puzzlepiece"
        default: "wrench.adjustable"
        }
    }
}

/// One quiet line in its own words: Sail's, a retry, a stop, a compaction, a refusal, an item that
/// could not be read, a failed turn's words in the error ink, or a request the agent holds, its
/// needs-you glyph before it while it is open.
@MainActor
final class LineRow: RowView {
    let text = MessageText(NSAttributedString())
    let glyph: StateGlyph
    private let ink: ChatInk

    init(ink: ChatInk) {
        self.ink = ink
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
        let said: (words: String, ink: Tint, open: Bool)
        switch row.kind {
        case let .note(note): said = (Self.words(note), ink.look.textTertiary, false)
        case let .failed(failed): said = (failed.words, Tint(ink.look.error), false)
        case let .request(request): said = Self.words(request, look: ink.look)
        default: return false
        }
        let font = NSFont.systemFont(ofSize: Look.Step.footnote.points)
        text.show(NSAttributedString(string: said.words, attributes: [.font: font, .foregroundColor: NSColor(said.ink), .paragraphStyle: ink.style(font, line: 1.5)]))
        glyph.mark = said.open ? .needsYou : .none
        glyph.isHidden = !said.open
        return true
    }

    override func fit(_ width: Double) -> Double {
        let lead = glyph.isHidden ? 0.0 : 16
        let height = text.fit(max(1, width - lead))
        text.frame.origin = NSPoint(x: lead, y: 0)
        glyph.frame.origin = NSPoint(x: 2, y: 9 - glyph.side / 2)
        return height
    }

    static func words(_ note: ChatModel.Note) -> String {
        switch note {
        case let .told(words): words
        case let .retrying(retrying): "Busy, retrying in \(max(1, (retrying.delayMs + 999) / 1000)) s (attempt \(retrying.attempt) of \(retrying.attempts))"
        case .compacted: "Earlier messages summarised to make room"
        case .stopped: "Stopped"
        case let .refused(refused): refused.words
        case let .unreadable(unreadable): unreadable.tooLarge ? "Too large to show" : "This item could not be read"
        case .undecodable: "This item could not be read"
        }
    }

    static func words(_ request: ChatModel.Request, look: Look) -> (words: String, ink: Tint, open: Bool) {
        let asked: String = switch request.asked {
        case let .permission(permission): permission.words
        case let .question(question): question.questions.first?.question ?? question.questions.first?.header ?? "A question"
        case .plan: "A plan to approve"
        case .unreadable: "A request this app cannot read"
        }
        guard let closed = request.closed else { return (asked, look.textSecondary, true) }
        let how: String = switch closed {
        case let .answered(answered):
            switch answered.decision {
            case .known(.allow): "allowed"
            case .known(.allowAlways): "always allowed"
            case .known(.deny): "denied"
            default: "answered"
            }
        case .withdrawn: "withdrawn"
        case .ended: "not answered"
        case .refused: "answered elsewhere"
        }
        return ("\(asked) · \(how)", look.textTertiary, false)
    }
}

/// What the turn is doing now, under the last row: three dots, the open step in its words, and
/// how long it has run.
@MainActor
final class WorkingLine: Fitted {
    let words = NSTextField(labelWithString: "")
    let time = NSTextField(labelWithString: "")
    private let dots: [CALayer] = (0 ..< 3).map { _ in CALayer() }
    private let ink: ChatInk

    init(ink: ChatInk) {
        self.ink = ink
        super.init(frame: .zero)
        wantsLayer = true
        words.font = .systemFont(ofSize: 12.5)
        words.textColor = NSColor(ink.look.textSecondary)
        words.lineBreakMode = .byTruncatingTail
        time.font = ink.codeFont(11)
        time.textColor = NSColor(ink.look.textTertiary)
        for (index, dot) in dots.enumerated() {
            dot.frame = CGRect(x: Double(index) * 8, y: 8, width: 5, height: 5)
            dot.cornerRadius = 2.5
            dot.backgroundColor = NSColor(Tint(ink.look.info)).cgColor
            layer?.addSublayer(dot)
        }
        addSubview(words)
        addSubview(time)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    static let pulse = "pulse"

    func show(_ said: String, since: Date, now: Date) {
        words.stringValue = said
        let seconds = max(0, Int(now.timeIntervalSince(since)))
        time.stringValue = seconds >= 3600 ? String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60) : String(format: "%d:%02d", seconds / 60, seconds % 60)
        for (index, dot) in dots.enumerated() {
            guard dot.animation(forKey: Self.pulse) == nil, !Motion.shared.reduced else { continue }
            let pulse = CABasicAnimation(keyPath: "opacity")
            pulse.fromValue = 1
            pulse.toValue = 0.25
            pulse.duration = Look.Timing.pulse / 2
            pulse.beginTime = CACurrentMediaTime() + Double(index) * 0.2
            pulse.autoreverses = true
            pulse.repeatCount = .infinity
            dot.add(pulse, forKey: Self.pulse)
        }
    }

    override func fit(_ width: Double) -> Double {
        let start = 3 * 8 + 1.0, timeWidth = Double(time.fittingSize.width)
        let wordsWidth = min(Double(words.fittingSize.width), width - start - timeWidth - 9)
        words.frame = NSRect(x: start, y: 2, width: max(0, wordsWidth), height: Double(words.fittingSize.height))
        time.frame = NSRect(x: start + wordsWidth + 9, y: 3, width: timeWidth, height: Double(time.fittingSize.height))
        return 22
    }
}
