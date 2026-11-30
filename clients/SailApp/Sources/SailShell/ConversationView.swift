import AppKit
import SailChat
import SailControls
import SailLook

/// The conversation: a document of row views in a scroll view, in a column at most 600 pt wide and
/// centred, its rows at its foot while they are fewer than fill it (frame 1a). Only the rows in
/// sight, and a screen above and below, have views: every other row is a height, measured once it
/// was in sight and estimated before, so ten thousand rows cost what a screen of them costs.
/// Drawn from the model's rows appended and changed since it last drew. At the bottom it stays
/// pinned to the newest line; scrolled up it stays where the person is, the first row in sight
/// held in place while rows above it are measured, and Jump to Latest floats over its foot, raised
/// on the pop shadow (4b). The open tool call the working line speaks for waits there until it
/// closes (1a); rows pass under a fade at its top. What it moves under a still pointer, its own
/// scrolls and rows that grow, come or go, answers the pointer where it now is.
@MainActor
final class ConversationView: NSView {
    static let column = 600.0, side = 26.0, narrowSide = 14.0, top = 20.0, bottom = 6.0, gap = 12.0, toolGap = 1.0
    /// At most this narrow, the column takes the full width at its narrow side margins (4o).
    static let narrow = 480.0

    static let fade = 28.0
    /// How far Jump to Latest floats above the pane's bottom edge.
    static let jumpInset = 8.0

    let scroll: QuietScrollView
    let document = FlippedView()
    let jump: SailButton
    private(set) var working: WorkingLine
    let raised: PopShadowView
    let fade: TopFade
    private var ink: ChatInk
    private var rows: [ChatModel.Row] = []
    private var heights: [Double] = []
    private var measured: [Bool] = []
    private var tops: [Double] = []
    private(set) var live: [Int: RowView] = [:]
    private var pending: [SaidRow] = []
    private var fitted = 0.0
    /// How far the rows sit below the document's top while they are fewer than fill it.
    private var lift = 0.0
    private var laying = false
    /// Whether it follows the newest line: the person is at the bottom, or jumped there.
    private(set) var pinned = true
    /// The newest card come in a draw while it followed the bottom, until it lands.
    private var arriving: Int?
    /// The card whose height changes under the pointer, its foot in sight.
    private var keeping: Int?
    /// The open call's row the working line speaks for, held back while it runs.
    private(set) var held: Int?
    /// The rows' height, the held one taking none.
    private var rowsHeight = 0.0
    /// How many row views were made: what holds it to a screen's worth.
    private(set) var made = 0
    /// What its cards answer through.
    weak var host: CardHost?
    /// Where the pointer is in the window, when the one holding the view knows better than the
    /// window server (a test); nil, the window server says.
    var pointer: (@MainActor () -> NSPoint?)?

    init(ink: ChatInk) {
        self.ink = ink
        scroll = QuietScrollView(look: ink.look)
        jump = SailButton("Jump to Latest", kind: .secondary, size: .small, icon: .down, look: ink.look, target: nil, action: nil)
        working = WorkingLine(ink: ink)
        raised = PopShadowView(look: ink.look)
        raised.radius = ButtonSize.small.radius
        fade = TopFade(ink.look)
        super.init(frame: .zero)
        scroll.documentView = document
        scroll.contentView.postsBoundsChangedNotifications = true
        for view in [scroll, fade, raised, jump] as [NSView] {
            addSubview(view)
        }
        document.addSubview(working)
        working.isHidden = true
        jump.isHidden = true
        raised.isHidden = true
        jump.target = self
        jump.action = #selector(jumpToLatest)
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var isFlipped: Bool {
        true
    }

    /// The column's width in a view `width` wide, and where it starts.
    static func column(in width: Double) -> (start: Double, width: Double) {
        let side = width <= narrow ? narrowSide : Self.side
        let column = max(0, min(Self.column, width) - 2 * side)
        return ((width - column) / 2, column)
    }

    /// Painted in `ink`'s look: every row view made again where it is, its height kept, so the
    /// person stays where they were.
    func paint(_ ink: ChatInk) {
        self.ink = ink
        live.values.forEach { $0.removeFromSuperview() }
        live = [:]
        pending.forEach { $0.removeFromSuperview() }
        pending = []
        working.removeFromSuperview()
        working = WorkingLine(ink: ink)
        working.isHidden = true
        document.addSubview(working)
        scroll.look = ink.look
        jump.look = ink.look
        raised.look = ink.look
        fade.look = ink.look
    }

    /// The card row and the choice whose own words hold the window's keys, key or not.
    var typing: (row: Int, choice: Int)? {
        for (row, view) in live {
            if let choice = (view as? RequestCard)?.choices.firstIndex(where: { $0.field.map(KeyHolder.isFirst) == true }) { return (row, choice) }
        }
        return nil
    }

    /// The keys back in that choice's words, on its card made again, after the words: a field
    /// taking the keys selects its words whole, for the next key to replace.
    func type(in typing: (row: Int, choice: Int)?) {
        guard let typing, let choices = (live[typing.row] as? RequestCard)?.choices, choices.indices.contains(typing.choice), let field = choices[typing.choice].field,
              window?.makeFirstResponder(field) == true else { return }
        field.currentEditor()?.selectedRange = NSRange(location: (field.stringValue as NSString).length, length: 0)
    }

    /// Draws `model`'s rows past those it holds and those changed since it last drew (a view made
    /// for a model drawn before draws every row), the messages sending from this Mac after them,
    /// and the working line, as `working` says it, at `now`, holding back the row it speaks for.
    /// A row holding the keys that leaves, a card folded or withdrawn, gives them to the composer,
    /// so the next words typed are never lost.
    func draw(_ model: ChatModel, working said: ChatConversation.Working?, now: Date) {
        let rowHeld = keysInARow
        let known = heights.count
        rows = model.rows
        for index in known ..< rows.count {
            heights.append(estimate(rows[index]))
            measured.append(false)
        }
        for index in model.changed where index < known {
            measured[index] = false
            if let view = live[index], !view.show(rows[index]) {
                view.removeFromSuperview()
                live[index] = nil
            }
        }
        for (index, view) in live where view.refresh() {
            measured[index] = false
        }
        if said?.row != held {
            for index in [held, said?.row].compactMap(\.self) where index < measured.count {
                measured[index] = false
                live.removeValue(forKey: index)?.removeFromSuperview()
            }
            held = said?.row
        }
        if let said { working.show(said, now: now) }
        working.isHidden = said == nil
        showPending(model.sending.filter { !$0.queued }.map(\.text))
        if pinned, let asking = (known ..< rows.count).last(where: { Self.asks(rows[$0]) }) { arriving = asking }
        relayout()
        if rowHeld, !keysInARow { host?.keysLeft() }
    }

    /// The window's keys, key or not, are held inside one of its rows.
    private var keysInARow: Bool {
        guard let holder = KeyHolder.of(window?.firstResponder) as? NSView else { return false }
        return live.values.contains { holder.isDescendant(of: $0) }
    }

    private static func asks(_ row: ChatModel.Row) -> Bool {
        if case let .request(request) = row.kind { request.closed == nil && request.asksOnACard } else { false }
    }

    /// The card just come, at the first layout with a width after: one whose top is out of sight
    /// at the bottom lands once with its top in sight, and the pane follows the bottom no more, so
    /// the person reads what is asked before its answer, then scrolls down to it.
    private func land() {
        guard let index = arriving, tops.indices.contains(index) else { return }
        arriving = nil
        let top = lift + tops[index]
        guard pinned, top + Self.top < Double(scroll.contentView.bounds.minY) else { return }
        pinned = false
        scroll.contentView.scroll(to: NSPoint(x: 0, y: top))
    }

    /// Card `view` changes its height under the pointer: through the draw that follows, what is in
    /// sight stays where it is, unless that puts the card's foot, in sight before, out of sight;
    /// then the foot stays in sight, clear of Jump to Latest, the pane following the bottom again
    /// once it is there.
    func keep(_ view: RowView) {
        guard let index = live.first(where: { $0.value === view })?.key else { return }
        keeping = foot(of: index) <= Double(scroll.contentView.bounds.maxY) ? index : nil
        pinned = false
    }

    private func foot(of index: Int) -> Double {
        lift + Self.top + tops[index] + heights[index]
    }

    private func keepFoot() {
        guard let index = keeping, tops.indices.contains(index) else { return }
        keeping = nil
        let shown = scroll.contentView.bounds, foot = foot(of: index), under = Self.gap + Self.jumpInset + ButtonSize.small.height
        guard foot > Double(shown.maxY) - under else { return }
        let bottom = max(0, Double(document.frame.height) - Double(shown.height))
        scroll.contentView.scroll(to: NSPoint(x: 0, y: min(bottom, foot + under - Double(shown.height))))
    }

    /// Only the working line's time changed.
    func tick(_ said: ChatConversation.Working, now: Date) {
        working.show(said, now: now)
        _ = working.fit(Self.column(in: Double(bounds.width)).width)
    }

    private func showPending(_ texts: [String]) {
        while pending.count > texts.count {
            pending.removeLast().removeFromSuperview()
        }
        while pending.count < texts.count {
            let row = SaidRow(ink: ink)
            row.pending = true
            pending.append(row)
            document.addSubview(row)
        }
        zip(pending, texts).forEach { $0.say($1) }
    }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        scroll.frame = bounds
        relayout()
    }

    @objc private func scrolled() {
        guard !laying else { return }
        pinned = atBottom
        relayout()
    }

    @objc func jumpToLatest() {
        pinned = true
        relayout()
    }

    private var atBottom: Bool {
        let shown = scroll.contentView.bounds
        return Double(shown.maxY) >= Double(document.frame.height) - 2
    }

    /// Lays out the rows in sight at the column's width, measuring each the first time it is seen
    /// at this width, and keeps the scroll: at the bottom while pinned, else the first row in sight
    /// where it was.
    private func relayout() {
        guard !laying, bounds.width > 0 else { return }
        laying = true
        defer { laying = false }
        let before = placement
        let (start, width) = Self.column(in: Double(bounds.width))
        if width != fitted {
            fitted = width
            measured = measured.map { _ in false }
        }
        let anchor = pinned ? nil : firstInSight()
        for _ in 0 ..< 2 {
            sumTops()
            realize(width: width)
        }
        sumTops()
        let footer = placeFooter(start: start, width: width)
        let content = Self.top + footer + Self.bottom
        let viewport = Double(scroll.contentSize.height)
        lift = max(0, viewport - content)
        document.frame = NSRect(x: 0, y: 0, width: Double(bounds.width), height: max(content, viewport))
        for (index, view) in live {
            view.frame = NSRect(x: start, y: lift + Self.top + tops[index], width: width, height: heights[index])
        }
        for view in [working as Fitted] + pending where !view.isHidden {
            view.frame.origin.y += lift + Self.top
        }
        if pinned {
            scroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, Double(document.frame.height) - viewport)))
        } else if let anchor, tops.indices.contains(anchor.row) {
            let y = lift + Self.top + tops[anchor.row] + anchor.offset
            scroll.contentView.scroll(to: NSPoint(x: 0, y: min(max(0, y), max(0, Double(document.frame.height) - viewport))))
        }
        land()
        keepFoot()
        pinned = pinned || atBottom
        scroll.reflectScrolledClipView(scroll.contentView)
        jump.isHidden = pinned || rows.isEmpty
        raised.isHidden = jump.isHidden
        let jumpSize = jump.fittingSize
        jump.frame = NSRect(x: (Double(bounds.width) - Double(jumpSize.width)) / 2, y: Double(bounds.height) - Self.jumpInset - Double(jumpSize.height), width: Double(jumpSize.width), height: Double(jumpSize.height))
        raised.frame = jump.alignmentRect(forFrame: jump.frame)
        fade.frame = NSRect(x: 0, y: 0, width: Double(bounds.width), height: Self.fade)
        if placement != before { Hover.read(under: document, at: Hover.pointer(in: window, placed: pointer)) }
    }

    /// Where what is in sight stands: the place scrolled to, each row's frame, and whether Jump to
    /// Latest floats over them.
    private var placement: (NSPoint, [Int: NSRect], Bool) {
        (scroll.contentView.bounds.origin, live.mapValues(\.frame), jump.isHidden)
    }

    /// The working line and the messages sending, under the rows; the content's height above the
    /// bottom padding.
    private func placeFooter(start: Double, width: Double) -> Double {
        var y = rowsHeight
        for row in pending {
            y += rows.isEmpty && row === pending.first ? 0 : Self.gap
            let height = row.fit(width)
            row.frame = NSRect(x: start, y: y, width: width, height: height)
            y += height
        }
        if !working.isHidden {
            y += y > 0 ? Self.gap : 0
            let height = working.fit(width)
            working.frame = NSRect(x: start, y: y, width: width, height: height)
            y += height
        }
        return y
    }

    /// Each row's top, the gap after a row before the next; the held row takes no room.
    private func sumTops() {
        tops = []
        tops.reserveCapacity(rows.count)
        var y = 0.0, gap = 0.0
        for index in rows.indices {
            guard index != held else {
                tops.append(y)
                continue
            }
            y += gap
            tops.append(y)
            y += heights[index]
            gap = spacing(after: index)
        }
        rowsHeight = y
    }

    /// Tool rows and folded requests one after another read as one list, at the tool rows' pitch.
    private func spacing(after index: Int) -> Double {
        index + 1 < rows.count && Self.listed(rows[index].kind) && Self.listed(rows[index + 1].kind) ? Self.toolGap : Self.gap
    }

    static func listed(_ kind: ChatModel.Kind) -> Bool {
        switch kind {
        case .tool: true
        case let .request(request): request.closed != nil && !request.asksOnACard
        default: false
        }
    }

    /// The rows a screen above and below what is in sight; made, shown and laid out, each view
    /// made again laid out anew; the rest let go.
    private func realize(width: Double) {
        let shown = scroll.contentView.bounds, reach = max(Double(shown.height), 200)
        let from = Double(shown.minY) - reach - lift - Self.top, to = pinned ? .infinity : Double(shown.maxY) + reach - lift - Self.top
        let wanted = pinned ? rowsFromTheEnd(covering: Double(shown.height) + reach) : rowRange(from: from, to: to)
        for (index, view) in live where !wanted.contains(index) {
            view.removeFromSuperview()
            live[index] = nil
        }
        for index in wanted where index != held {
            let fresh = live[index] == nil, view = live[index] ?? make(index)
            if fresh || !measured[index] {
                heights[index] = view.fit(width)
                measured[index] = true
            }
        }
    }

    private func make(_ index: Int) -> RowView {
        let view = RowView.make(rows[index], ink: ink, host: host)
        made += 1
        live[index] = view
        document.addSubview(view)
        return view
    }

    /// The last rows that fill `height`, as measured or estimated.
    private func rowsFromTheEnd(covering height: Double) -> Range<Int> {
        var first = rows.count, covered = 0.0
        while first > 0, covered < height {
            first -= 1
            covered += heights[first] + Self.gap
        }
        return first ..< rows.count
    }

    /// The rows any part of which lies between `from` and `to`, in the rows' own coordinates.
    private func rowRange(from: Double, to: Double) -> Range<Int> {
        guard !rows.isEmpty else { return 0 ..< 0 }
        let first = max(0, (tops.firstIndex { $0 + 1 > from } ?? rows.count) - 1)
        var last = first
        while last < rows.count, tops[last] < to {
            last += 1
        }
        return first ..< max(first, last)
    }

    /// The first row in sight and how far its top is above the top of what is shown.
    private func firstInSight() -> (row: Int, offset: Double)? {
        let y = Double(scroll.contentView.bounds.minY) - lift - Self.top
        guard let row = tops.lastIndex(where: { $0 <= y }) ?? (tops.isEmpty ? nil : 0) else { return nil }
        return (row, y - tops[row])
    }

    /// A row's height before it is measured: its words at about 7 pt a character, a code block's
    /// lines, a tool's one line.
    private func estimate(_ row: ChatModel.Row) -> Double {
        let perLine = max(1, fitted > 0 ? fitted / 7.5 : 70)
        switch row.kind {
        case let .said(words): return (Double(words.count) / (perLine * SaidRow.share)).rounded(.up) * 22 + 18
        case let .text(text): return text.blocks.blocks.reduce(0.0) { $0 + Self.estimate($1, perLine: perLine) + ChatInk.gap }
        case .tool: return ToolRow.height
        case let .request(request) where request.asksOnACard: return 160
        case .failed: return 80
        case .request, .note: return 18
        case .signedOut: return SignedOutRow.height
        }
    }

    private static func estimate(_ block: MessageBlocks.Block, perLine: Double) -> Double {
        let line = ChatInk.body * ChatInk.bodyLine
        func lines(_ text: String) -> Double {
            max(1, (Double(text.count) / perLine).rounded(.up)) * line
        }
        switch block {
        case let .paragraph(text), let .heading(_, text): return lines(text)
        case let .code(_, code): return Double(code.split(separator: "\n", omittingEmptySubsequences: false).count) * 19 + 47
        case let .list(_, items): return items.joined().reduce(0) { $0 + estimate($1, perLine: perLine) }
        case let .quote(blocks): return blocks.reduce(0) { $0 + estimate($1, perLine: perLine) }
        case .rule: return 9
        case let .table(table): return TableBlock.cell.head + Double(table.rows.count) * TableBlock.cell.row
        }
    }
}

/// The conversation's top edge: the canvas fading to clear over its first 28 pt (4a's mask), so
/// rows pass under the header softly; it takes no clicks.
@MainActor
final class TopFade: NSView {
    var look: Look {
        didSet { needsDisplay = true }
    }

    init(_ look: Look) {
        self.look = look
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var isFlipped: Bool {
        true
    }

    override func hitTest(_: NSPoint) -> NSView? {
        nil
    }

    override func draw(_: NSRect) {
        NSGradient(starting: NSColor(look.canvas), ending: NSColor(look.canvas).withAlphaComponent(0))?.draw(from: .zero, to: NSPoint(x: 0, y: bounds.height), options: [])
    }
}

/// A view whose origin is its top-left, as the conversation's document lays its rows from the top.
@MainActor
final class FlippedView: NSView {
    override var isFlipped: Bool {
        true
    }
}
