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
/// held in place while rows above it are measured, and Jump to Latest appears (4b).
@MainActor
final class ConversationView: NSView {
    static let column = 600.0, side = 26.0, narrowSide = 14.0, top = 20.0, bottom = 6.0, gap = 12.0, toolGap = 1.0
    /// At most this narrow, the column takes the full width at its narrow side margins (4o).
    static let narrow = 480.0

    let scroll: QuietScrollView
    let document = FlippedView()
    let jump: SailButton
    let working: WorkingLine
    private let ink: ChatInk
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
    /// Where a view made again in its place left the person, until it is laid out there.
    private var restored: (row: Int, offset: Double)?
    /// How many row views were made: what holds it to a screen's worth.
    private(set) var made = 0

    init(ink: ChatInk) {
        self.ink = ink
        scroll = QuietScrollView(look: ink.look)
        jump = SailButton("Jump to Latest", kind: .secondary, size: .small, icon: .down, look: ink.look, target: nil, action: nil)
        working = WorkingLine(ink: ink)
        super.init(frame: .zero)
        scroll.documentView = document
        scroll.contentView.postsBoundsChangedNotifications = true
        addSubview(scroll)
        addSubview(jump)
        document.addSubview(working)
        working.isHidden = true
        jump.isHidden = true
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

    /// Draws `model`'s rows past those it holds and those changed since it last drew (a view made
    /// for a model drawn before draws every row), the messages sending from
    /// this Mac after them, and the working line, as `working` says it, at `now`.
    func draw(_ model: ChatModel, working said: (words: String, since: Date)?, now: Date) {
        let held = heights.count
        rows = model.rows
        for index in held ..< rows.count {
            heights.append(estimate(rows[index]))
            measured.append(false)
        }
        for index in model.changed where index < held {
            measured[index] = false
            if let view = live[index], !view.show(rows[index]) {
                view.removeFromSuperview()
                live[index] = nil
            }
        }
        if let said { working.show(said.words, since: said.since, now: now) }
        working.isHidden = said == nil
        showPending(model.sending.filter { !$0.queued }.map(\.text))
        relayout()
    }

    /// Only the working line's time changed.
    func tick(_ said: (words: String, since: Date), now: Date) {
        working.show(said.words, since: said.since, now: now)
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

    /// Where the person is, scrolled up: the first row in sight and how far into it; nil at the
    /// bottom.
    var place: (row: Int, offset: Double)? {
        pinned ? nil : restored ?? firstInSight()
    }

    /// Scrolled up to `place`, as the view it takes the place of was.
    func go(to place: (row: Int, offset: Double)) {
        pinned = false
        restored = place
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
        let (start, width) = Self.column(in: Double(bounds.width))
        if width != fitted {
            fitted = width
            measured = measured.map { _ in false }
        }
        let anchor = pinned ? nil : restored ?? firstInSight()
        restored = nil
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
        scroll.reflectScrolledClipView(scroll.contentView)
        jump.isHidden = pinned || rows.isEmpty
        let jumpSize = jump.fittingSize
        jump.frame = NSRect(x: (Double(bounds.width) - Double(jumpSize.width)) / 2, y: Double(bounds.height) - 8 - Double(jumpSize.height), width: Double(jumpSize.width), height: Double(jumpSize.height))
    }

    /// The working line and the messages sending, under the rows; the content's height above the
    /// bottom padding.
    private func placeFooter(start: Double, width: Double) -> Double {
        var y = rows.isEmpty ? 0 : (tops.last ?? 0) + (heights.last ?? 0)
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

    private func sumTops() {
        tops = []
        tops.reserveCapacity(rows.count)
        var y = 0.0
        for index in rows.indices {
            tops.append(y)
            y += heights[index] + (index == rows.count - 1 ? 0 : spacing(after: index))
        }
    }

    private func spacing(after index: Int) -> Double {
        guard case .tool = rows[index].kind, index + 1 < rows.count, case .tool = rows[index + 1].kind else { return Self.gap }
        return Self.toolGap
    }

    /// The rows a screen above and below what is in sight; made, shown and measured; the rest
    /// let go.
    private func realize(width: Double) {
        let shown = scroll.contentView.bounds, reach = max(Double(shown.height), 200)
        let from = Double(shown.minY) - reach - lift - Self.top, to = pinned ? .infinity : Double(shown.maxY) + reach - Self.top
        let wanted = pinned ? rowsFromTheEnd(covering: Double(shown.height) + reach) : rowRange(from: from, to: to)
        for (index, view) in live where !wanted.contains(index) {
            view.removeFromSuperview()
            live[index] = nil
        }
        for index in wanted {
            let view = live[index] ?? make(index)
            if !measured[index] {
                heights[index] = view.fit(width)
                measured[index] = true
            }
        }
    }

    private func make(_ index: Int) -> RowView {
        let view = RowView.make(rows[index], ink: ink)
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
        let perLine = max(1, fitted > 0 ? fitted / 7.5 : 70), line = ChatInk.body * ChatInk.bodyLine
        switch row.kind {
        case let .said(words): return (Double(words.count) / (perLine * SaidRow.share)).rounded(.up) * 22 + 18
        case let .text(text):
            return text.blocks.blocks.reduce(0.0) { sum, block in
                if case let .code(_, code) = block { return sum + Double(code.split(separator: "\n", omittingEmptySubsequences: false).count) * 19 + 47 + ChatInk.gap }
                return sum + max(1, (Double(String(describing: block).count) / perLine).rounded(.up)) * line + ChatInk.gap
            }
        case .tool: return ToolRow.height
        case .request, .note, .failed: return 18
        }
    }

    /// The frame of row `index` in the document, when it has a view.
    func frame(ofRow index: Int) -> NSRect? {
        live[index]?.frame
    }
}

/// A view whose origin is its top-left, as the conversation's document lays its rows from the top.
@MainActor
final class FlippedView: NSView {
    override var isFlipped: Bool {
        true
    }
}
