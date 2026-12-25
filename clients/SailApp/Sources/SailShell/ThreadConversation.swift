import AppKit
import SailAPI
import SailControls
import SailLook
import SailSession

/// A thread's conversation (``ThreadLine``): its lines, oldest first, as their components draw them, each a ``MessageRow``, an
/// ``AskCard`` or, where the thread's agent started sub-threads, a ``SpawnBlock``, in the chat's column (``ChatColumn``) of the
/// quiet scroll view, at its foot while they are fewer than fill it, as the chat's own conversation stands them. A line keeps its
/// view while it stays the same (its facts, that it is a comment, the names its words mention); an ask's card whose standing alone
/// changed is told so, and keeps what the person chose on it, and a block of sub-threads is told its rows as they change. Each
/// line is measured once at the column's width, by its component.
/// At the bottom it stays pinned to the newest line; scrolled up it stays where the person is, the first line in sight held in place
/// while older lines come in above it. What the agent says as it speaks changes only its own line (``speak(_:)``).
@MainActor
package final class ThreadConversation: NSView {
    /// The room over its first line and under its last.
    static let top = Look.Space.xl, bottom = Look.Space.s
    /// How near its end the conversation counts as at it: a layout's rounding.
    static let nearEnd = 2.0
    /// How many times its lines were drawn whole, its speaking line alone, and line views made.
    package struct Draws: Equatable {
        package var lines = 0, speaking = 0, made = 0
    }

    package let scroll: QuietScrollView
    package let document = FlippedView()
    package private(set) var lines: [ThreadLine] = []
    package private(set) var views: [ThreadLine.Key: NSView] = [:]
    package private(set) var draws = Draws()
    /// Whether it follows the newest line: the person is at the bottom.
    package private(set) var pinned = true
    var onSteps: @MainActor (String) -> Void = { _ in }
    var onAnswer: @MainActor (String, ChatAnswer) -> Void = { _, _ in }
    var onTryAgain: @MainActor (ClientID) -> Void = { _ in }
    /// Inspect and Take over pressed on a sub-thread's row, with the sub-thread's id.
    var onInspect: @MainActor (String) -> Void = { _ in }
    var onTakeOver: @MainActor (String) -> Void = { _ in }
    /// What a note that the person's sign-in of a harness ended offers under it, by the harness (``ThreadLine/signIn``), and its
    /// button pressed, with the harness.
    var offer: @MainActor (String) -> NoteOffer? = { _ in nil }
    var onSignIn: @MainActor (String) -> Void = { _ in }
    /// Its top came into sight, scrolled to, or drawn with every line in sight (told once the draw's change is done, so a read it
    /// starts is not the one that drew it); what is in sight moved.
    var onTop: @MainActor () -> Void = {}
    var onMoved: @MainActor () -> Void = {}
    var look: Look {
        didSet { relook() }
    }

    private let mono: LabelFont
    private var heights: [ThreadLine.Key: Double] = [:]
    private var tops: [ThreadLine.Key: Double] = [:]
    private var fitted = 0.0
    private var lift = 0.0
    private var laying = false

    init(look: Look, mono: LabelFont) {
        self.look = look
        self.mono = mono
        scroll = QuietScrollView(look: look)
        super.init(frame: .zero)
        scroll.documentView = document
        scroll.drawsBackground = false
        scroll.contentView.postsBoundsChangedNotifications = true
        addSubview(scroll)
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override package var isFlipped: Bool {
        true
    }

    /// `lines` drawn: a line that did not change keeps its view and its height; it follows the bottom when pinned.
    func show(_ lines: [ThreadLine]) {
        draws.lines += 1
        let before = Dictionary(self.lines.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        let anchor = pinned ? nil : firstInSight()
        let wanted = Set(lines.map(\.key))
        for (key, view) in views where !wanted.contains(key) {
            view.removeFromSuperview()
            views[key] = nil
            heights[key] = nil
        }
        for line in lines where before[line.key] != line {
            place(line, was: before[line.key]?.facts)
        }
        self.lines = lines
        relayout(keeping: anchor)
        if atTop {
            Task { [weak self] in
                guard let self, atTop else { return }
                onTop()
            }
        }
    }

    /// What the agent has said so far drawn in its line alone, which comes, grows or goes; nothing else is made or measured again.
    func speak(_ line: ThreadLine?) {
        draws.speaking += 1
        let at = lines.firstIndex { $0.key == .speaking }
        switch (line, at) {
        case let (line?, at?): lines[at] = line
        case let (line?, nil): lines.insert(line, at: lines.firstIndex { if case .mine = $0.key { true } else { false } } ?? lines.endIndex)
        case let (nil, at?): lines.remove(at: at)
        case (nil, nil): return
        }
        views.removeValue(forKey: .speaking)?.removeFromSuperview()
        heights[.speaking] = nil
        if let line { place(line, was: nil) }
        relayout(keeping: nil)
    }

    /// `line`'s view made, or an ask's card told where it now stands.
    private func place(_ line: ThreadLine, was: ThreadLine.Facts?) {
        heights[line.key] = nil
        if case let .ask(now) = line.facts, case let .ask(then)? = was, now.asks(as: then), let card = views[line.key] as? AskCard {
            return card.show(now)
        }
        if case let .spawned(now) = line.facts, let block = views[line.key] as? SpawnBlock {
            return block.show(now)
        }
        views.removeValue(forKey: line.key)?.removeFromSuperview()
        draws.made += 1
        let view: NSView
        switch line.facts {
        case let .message(facts):
            let row = MessageRow(facts, comment: line.comment, names: line.names, offer: line.signIn.flatMap(offer), look: look, mono: mono)
            if let harness = line.signIn { row.onOffer = { [weak self] in self?.onSignIn(harness) } }
            if case let .message(id) = line.key { row.onSteps = { [weak self] in self?.onSteps(id) } }
            if case let .mine(clientID) = line.key { row.onTryAgain = { [weak self] in self?.onTryAgain(clientID) } }
            view = row
        case let .ask(facts):
            let id = if case let .message(id) = line.key { id } else { "" }
            view = AskCard(facts, look: look, mono: mono) { [weak self] answer in self?.onAnswer(id, answer) }
        case let .spawned(facts):
            let block = SpawnBlock(facts, look: look, mono: mono)
            block.onInspect = { [weak self] id in self?.onInspect(id) }
            block.onTakeOver = { [weak self] id in self?.onTakeOver(id) }
            view = block
        }
        Self.direct(view, userInterfaceLayoutDirection)
        views[line.key] = view
        document.addSubview(view)
    }

    /// Every line made again in the look, where it is; an ask's card is painted in it, keeping what the person chose on it.
    private func relook() {
        scroll.look = look
        let anchor = pinned ? nil : firstInSight()
        for (key, view) in views where !(view is AskCard) {
            view.removeFromSuperview()
            views[key] = nil
        }
        heights = [:]
        for line in lines {
            if let card = views[line.key] as? AskCard { card.look = look } else { place(line, was: nil) }
        }
        relayout(keeping: anchor)
    }

    override package var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection {
        didSet {
            guard userInterfaceLayoutDirection != oldValue else { return }
            for view in views.values { Self.direct(view, userInterfaceLayoutDirection) }
            heights = [:]
            relayout(keeping: nil)
        }
    }

    override package func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        scroll.frame = bounds
        relayout(keeping: pinned ? nil : firstInSight())
    }

    @objc private func scrolled() {
        guard !laying else { return }
        pinned = atBottom
        if atTop { onTop() }
        onMoved()
    }

    /// Its top is in sight: scrolled there, or every line fits.
    private var atTop: Bool {
        !lines.isEmpty && Double(scroll.contentView.bounds.minY) <= Self.nearEnd
    }

    private var atBottom: Bool {
        Double(scroll.contentView.bounds.maxY) >= Double(document.frame.height) - Self.nearEnd
    }

    /// Whether the newest line is in sight, whole or in part.
    package var newestInSight: Bool {
        guard let last = lines.last, let view = views[last.key] else { return true }
        return view.frame.intersects(scroll.contentView.bounds) || pinned
    }

    /// The first line in sight and how far its top stands under the top of what is shown.
    private func firstInSight() -> (key: ThreadLine.Key, offset: Double)? {
        let top = Double(scroll.contentView.bounds.minY)
        return lines.lazy.compactMap { line -> (ThreadLine.Key, Double)? in
            guard let view = self.views[line.key], Double(view.frame.maxY) > top else { return nil }
            return (line.key, Double(view.frame.minY) - top)
        }.first
    }

    /// Each line at the column's width, measured the first time it is drawn at it, one under another at its gap; then the place
    /// scrolled to: the bottom while pinned, else `anchor` where it stood.
    private func relayout(keeping anchor: (key: ThreadLine.Key, offset: Double)?) {
        guard !laying, bounds.width > 0 else { return }
        laying = true
        defer { laying = false }
        let column = ChatColumn(pane: Double(bounds.width))
        if column.width != fitted {
            fitted = column.width
            heights = [:]
        }
        var y = 0.0
        for (index, line) in lines.enumerated() {
            guard let view = views[line.key] else { continue }
            y += index == 0 ? 0 : Self.above(line.facts)
            let height = heights[line.key] ?? measure(view, column.width - Self.lead(view))
            heights[line.key] = height
            tops[line.key] = y
            y += height
        }
        let content = Self.top + y + Self.bottom, viewport = Double(scroll.contentSize.height)
        lift = max(0, viewport - content)
        document.frame = NSRect(x: 0, y: 0, width: Double(bounds.width), height: max(content, viewport))
        for line in lines {
            guard let view = views[line.key], let top = tops[line.key], let height = heights[line.key] else { continue }
            let lead = Self.lead(view), start = userInterfaceLayoutDirection == .rightToLeft ? column.start : column.start + lead
            view.frame = NSRect(x: start, y: lift + Self.top + top, width: column.width - lead, height: height)
        }
        if pinned {
            scroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, Double(document.frame.height) - viewport)))
        } else if let anchor, let view = views[anchor.key] {
            scroll.contentView.scroll(to: NSPoint(x: 0, y: min(max(0, Double(view.frame.minY) - anchor.offset), max(0, Double(document.frame.height) - viewport))))
        }
        scroll.reflectScrolledClipView(scroll.contentView)
        pinned = pinned || atBottom
    }

    /// `view` and every view in it laid in `direction`, before it is measured: a line's parts (the person's card, a step's line, a
    /// choice) are each mirrored by their own direction.
    private static func direct(_ view: NSView, _ direction: NSUserInterfaceLayoutDirection) {
        view.userInterfaceLayoutDirection = direction
        for part in view.subviews { direct(part, direction) }
    }

    /// How far a line stands under the one before it: a message as its row says, an ask a row's gap.
    private static func above(_ facts: ThreadLine.Facts) -> Double {
        if case let .message(message) = facts { MessageRowMeasure.above(message) } else { ConversationMeasure.gap }
    }

    /// How far `view` stands in from the column's leading edge: an ask's card and a block of sub-threads after the messages'
    /// author column, as the thread specimen lines them up under its agent's words; a message lays its own column.
    private static func lead(_ view: NSView) -> Double {
        view is AskCard || view is SpawnBlock ? MessageRowMeasure.avatar + MessageRowMeasure.avatarGap : 0
    }

    /// `view`'s height `width` wide, by its component.
    private func measure(_ view: NSView, _ width: Double) -> Double {
        switch view {
        case let row as MessageRow: row.fit(width)
        case let card as AskCard: card.height(at: width)
        case let block as SpawnBlock: block.height
        default: 0
        }
    }
}
