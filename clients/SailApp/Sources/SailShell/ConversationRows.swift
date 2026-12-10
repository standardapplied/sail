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
}

/// The person's message in the chat, drawn by the design system's card (``SaidCard``) from its row.
@MainActor
final class SaidRow: RowView {
    let card: SaidCard

    init(ink: ChatInk) {
        card = SaidCard(ink: ink)
        super.init(frame: .zero)
        addSubview(card)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func show(_ row: ChatModel.Row) -> Bool {
        guard case let .said(words, attachments) = row.kind else { return false }
        card.say(words, carrying: attachments)
        return true
    }

    override func madeOver(as row: ChatModel.Row) -> Bool {
        guard show(row) else { return false }
        card.text.setSelectedRange(NSRange(location: 0, length: 0))
        return true
    }

    override func fit(_ width: Double) -> Double {
        let height = card.fit(width)
        card.frame = NSRect(x: 0, y: 0, width: width, height: height)
        return height
    }
}

extension RowView {
    /// A view for `row`, standing at `place`: a run's line where it begins one, the line of a
    /// turn's work where it begins that.
    static func make(_ row: ChatModel.Row, at place: ChatRuns.Place, ink: ChatInk, host: CardHost?) -> RowView {
        if case let .worked(worked) = place {
            let view = WorkedRow(worked, row: row, ink: ink, host: host)
            _ = view.show(row)
            return view
        }
        if case let .run(run) = place {
            let view = RunRow(run, ink: ink, host: host)
            _ = view.show(row)
            return view
        }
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

extension StepLine {
    /// Says a step of `kind`, its kind's symbol before its words reading as `said`, none for no kind.
    func show(_ kind: Open<ChatToolKind>?, words: String, target: String, meta: String, failed: Bool, said: String) {
        let icon = kind.map { SymbolInk.image(ChatWords.symbol($0), points: TextStyle.micro.size, weight: .regular, colour: ink.look.textTertiary, accessibility: said) }
        show(icon: icon, words: words, target: target, meta: meta, failed: failed)
    }
}

/// A row whose step line opens what it folds (a tool call cut short, a run, a turn's work): its
/// line answers the pointer as a line that opens in place does (``StepLine/Lit``), and a press let
/// go over the line, never one dragged off it, toggles it (``toggle()``).
@MainActor
class FoldingRow: RowView {
    let line: StepLine
    private var hover: Hover?
    private var pressed = false {
        didSet { if pressed != oldValue { light() } }
    }

    init(ink: ChatInk) {
        line = StepLine(ink: ink)
        super.init(frame: .zero)
        addSubview(line)
        hover = Hover(over: self, area: { [weak self] in self?.lineArea ?? .zero }) { [weak self] in self?.light() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    /// Whether a click on its line opens or shuts it now.
    var opens: Bool {
        true
    }

    /// Its line opened or shut.
    func toggle() {}

    private var lineArea: NSRect {
        NSRect(x: 0, y: 0, width: Double(bounds.width), height: ToolRow.height)
    }

    /// Its line drawn as the pointer and a press stand on it.
    func light() {
        line.lit = !opens ? .rest : pressed ? .pressed : hover?.inside == true ? .hovered : .rest
    }

    private func holds(_ event: NSEvent) -> Bool {
        lineArea.contains(convert(event.locationInWindow, from: nil))
    }

    override func mouseDown(with event: NSEvent) {
        guard opens else { return super.mouseDown(with: event) }
        pressed = holds(event)
    }

    override func mouseDragged(with event: NSEvent) {
        guard opens else { return super.mouseDragged(with: event) }
        pressed = holds(event)
    }

    override func mouseUp(with event: NSEvent) {
        guard opens else { return super.mouseUp(with: event) }
        let held = pressed && holds(event)
        pressed = false
        if held { toggle() }
    }
}

/// One tool call, folded to one quiet line (``StepLine``): what it acted on only where that says
/// more than its words (not the shell's `/bin/bash -lc '…'` around the same command), and how it
/// went: the answer to the permission it was made under, failed, or what a sub-agent it started
/// did, counted. A line that cuts its target, or with none its words, opens with a click on the
/// line to show it whole under the line in the box a permission card shows a command in; open or
/// shut as the person left it.
@MainActor
final class ToolRow: FoldingRow {
    static let height = ConversationMeasure.listedRow

    /// The target whole, or the words, while the row is open.
    private(set) var detail: DetailBox?
    private let ink: ChatInk
    private weak var host: CardHost?
    private var call = ""
    private var whole = ""
    /// The line cuts its target, so a click opens the row.
    private var cuts = false

    init(ink: ChatInk, host: CardHost?) {
        self.ink = ink
        self.host = host
        super.init(ink: ink)
    }

    override var opens: Bool {
        cuts
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func show(_ row: ChatModel.Row) -> Bool {
        guard case let .tool(tool) = row.kind else { return false }
        let target = ChatWords.target(of: tool.call), words = tool.call.words ?? "", conversation = host?.conversation
        (call, whole) = (tool.call.id, ChatWords.whole(of: tool.call))
        let meta = ChatWords.outcome(tool, harness: conversation?.agent.display ?? "", person: conversation?.person(), on: .mac)
        line.show(tool.call.kind, words: words, target: target, meta: meta, failed: tool.state == .failed, said: words)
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
        return true
    }

    override var after: Double {
        1
    }

    override func toggle() {
        guard let host else { return }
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
        cuts = detail != nil || line.cuts(whole, width: width)
        line.chevron = opens ? detail != nil : nil
        line.frame = NSRect(x: 0, y: 0, width: width, height: line.fit(width))
        guard let detail else { return Self.height }
        let top = Self.height + Look.Space.xs, tall = detail.fit(width)
        detail.frame = NSRect(x: 0, y: top, width: width, height: tall)
        return top + tall + Look.Space.s
    }
}

/// A run of a turn's steps one after another, nothing said between them (``ChatRuns``), folded to
/// one step line that says them by kind and count ("Ran 3 commands"), or, while one of them runs,
/// that step and that it is running. A click on the line opens the run, its chevron turning down:
/// its first step's row under the line, here, and the others' rows under that, each opening on its
/// own as a tool row does; a second click folds them again.
@MainActor
final class RunRow: FoldingRow {
    let run: ChatRuns.Run
    /// The run's first step, under the line while the run is open.
    let first: ToolRow?
    private weak var host: CardHost?

    init(_ run: ChatRuns.Run, ink: ChatInk, host: CardHost?) {
        self.run = run
        self.host = host
        first = run.open ? ToolRow(ink: ink, host: host) : nil
        super.init(ink: ink)
        if let live = run.live {
            line.show(live.kind, words: live.words ?? "", target: ChatWords.target(of: live), meta: ChatWords.running, failed: false, said: live.words ?? "")
        } else {
            line.show(run.kind, words: run.summary, target: "", meta: "", failed: false, said: run.summary)
        }
        line.chevron = run.open
        if let first { addSubview(first) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func show(_ row: ChatModel.Row) -> Bool {
        guard case .tool = row.kind else { return false }
        return first?.show(row) ?? true
    }

    override func refresh() -> Bool {
        first?.refresh() ?? false
    }

    override func toggle() {
        guard let host else { return }
        host.conversation.toggle(run)
        host.resized(self)
    }

    /// The line takes the click; the first step's row under it, its own.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard frame.contains(point) else { return nil }
        let inside = convert(point, from: superview)
        if let first, first.frame.contains(inside) { return first.hitTest(inside) }
        return self
    }

    override func fit(_ width: Double) -> Double {
        line.frame = NSRect(x: 0, y: 0, width: width, height: line.fit(width))
        guard let first else { return ToolRow.height }
        let top = ToolRow.height + ConversationMeasure.listedGap
        first.frame = NSRect(x: 0, y: top, width: width, height: first.fit(width))
        return top + Double(first.frame.height)
    }
}

/// What an ended turn did before its last words (``ChatRuns/Worked``), folded to one step line
/// that says how long it worked ("Worked for 39s"), with no icon. A click on the line opens it, its
/// chevron turning down: its first row under the line, here, as it stands open (a run's line, a
/// step, words), and the turn's other rows under that; a second click folds them again.
@MainActor
final class WorkedRow: FoldingRow {
    let worked: ChatRuns.Worked
    /// The turn's first row of work, under the line while it is open.
    let first: RowView?
    private weak var host: CardHost?

    init(_ worked: ChatRuns.Worked, row: ChatModel.Row, ink: ChatInk, host: CardHost?) {
        self.worked = worked
        self.host = host
        first = worked.open && worked.first.takesRoom ? RowView.make(row, at: worked.first, ink: ink, host: host) : nil
        super.init(ink: ink)
        line.show(nil, words: worked.words, target: "", meta: "", failed: false, said: worked.words)
        line.chevron = worked.open
        if let first { addSubview(first) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func show(_ row: ChatModel.Row) -> Bool {
        first?.show(row) ?? true
    }

    override func refresh() -> Bool {
        first?.refresh() ?? false
    }

    override func toggle() {
        guard let host else { return }
        host.conversation.toggle(worked)
        host.resized(self)
    }

    /// The line takes the click; the first row under it, its own.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard frame.contains(point) else { return nil }
        let inside = convert(point, from: superview)
        if let first, first.frame.contains(inside) { return first.hitTest(inside) }
        return self
    }

    override func fit(_ width: Double) -> Double {
        line.frame = NSRect(x: 0, y: 0, width: width, height: line.fit(width))
        guard let first else { return ToolRow.height }
        let top = ToolRow.height + ConversationMeasure.listedGap
        first.frame = NSRect(x: 0, y: top, width: width, height: first.fit(width))
        return top + Double(first.frame.height)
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
