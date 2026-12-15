import AppKit
import SailAPI
import SailControls
import SailLook

/// What the inbox shows: its head over skeleton rows while it is first read; its items, whether a page is left after them, and why
/// a later read failed while they are held; that nothing is in it; or why its first read failed.
package enum InboxShows: Equatable {
    case reading
    case items([InboxRowFacts], more: Bool, failed: SailError?)
    case empty
    case failed(SailError)
}

/// An item of the inbox as its row draws it: what its line says, whether the item is snoozed, the ways it may be snoozed now, whether
/// it may be marked done (an agent's question or approval may not: ``InboxKind/canBeMarkedDone``), whether a write of it is under
/// way, and what became of one that failed.
package struct InboxRowFacts: Equatable {
    package let id: String
    package let line: InboxLine
    package let snoozed: Bool
    package let snoozes: [Snooze]
    package let marksDone: Bool
    package let pending: Bool
    package let outcome: WriteOutcome?

    package init(id: String, line: InboxLine, snoozed: Bool, snoozes: [Snooze], marksDone: Bool, pending: Bool = false, outcome: WriteOutcome? = nil) {
        self.id = id
        self.line = line
        self.snoozed = snoozed
        self.snoozes = snoozes
        self.marksDone = marksDone
        self.pending = pending
        self.outcome = outcome
    }

    /// What the row says (``InboxLine/said``: its words, its channel, its kind's word, until when it is snoozed), then ", pending"
    /// while a write of it is under way, ", says" and the server's words after one was refused, or ", not confirmed".
    package var said: String {
        let after = switch outcome {
        case let .refused(words)?: ", says " + words
        case .unconfirmed?: ", not confirmed"
        case nil: pending ? ", pending" : ""
        }
        return line.said + after
    }

    /// What VoiceOver hears of its row: what it says, and how long ago it came.
    package var voice: String {
        said + ", " + line.time
    }
}

/// The person's inbox (``InboxShows``), across the channel's columns, as a list of one-line rows (``InboxRowCell``, `RowStyle.line`)
/// in the inbox's order: under the Inbox head the items open, under Snoozed those snoozed, each head counting its rows once the pages read hold
/// every one. Clicking a row opens its item's thread; its actions float over its end, Mark Done on it, and in its menu (⋯ under the
/// pointer, a right-click, and VoiceOver's actions) Mark Done and each way to snooze it the row is given; an agent's question or
/// approval is answered in its thread, so its row offers no Mark Done, on it or in its menu. A row whose write is under way is
/// dimmed and offers nothing; under a row whose write failed, the board's card's note: refused, in the server's words with Discard;
/// or not known, with Ask Again. While a page is left, Show More at the list's end reads it, chosen or scrolled into sight, never by
/// itself. While first read, the head over skeleton rows; empty, what comes to it; failed, why, with Try Again where asking again may
/// mend it; a later read that failed while items are held is said in a banner over them. Mirrored right to left.
@MainActor
package final class InboxView: NSView {
    /// The row at the list's end that reads the next page.
    static let more = "\u{0}more"
    /// What follows an item's id in the id of the row under it that says what became of its write.
    static let noteMark = "\u{1F}note"

    /// A row clicked: its item's thread opens.
    var onOpen: @MainActor (String) -> Void = { _ in }
    /// A way to snooze an item chosen in its row's menu; Mark Done pressed.
    var onSnooze: @MainActor (String, Snooze) -> Void = { _, _ in }
    var onDone: @MainActor (String) -> Void = { _ in }
    /// Ask Again, or Discard, pressed under a row whose write failed.
    var onAgain: @MainActor (String) -> Void = { _ in }
    var onDiscard: @MainActor (String) -> Void = { _ in }
    /// The next page asked: Show More chosen, or scrolled into sight.
    var onMore: @MainActor () -> Void = {}
    /// Try Again pressed where a read of the inbox failed.
    var onTryAgain: @MainActor () -> Void = {}

    package var look: Look {
        didSet { relook() }
    }

    package let list: SailList
    package let scroll: QuietScrollView
    let skeleton: SkeletonRows
    package private(set) var state: EmptyState?
    package private(set) var banner: Banner?
    package private(set) var shows: InboxShows?
    /// What each row drawn says, by its id in the list (``SailList/id(_:)``): an item's facts, a head's count, or the foot.
    private var drawn: [String: Drawn] = [:]
    /// The list's width the notes under rows were last made for: their words wrap to it.
    private var notesWidth = 0.0
    /// Where the list stood when last told: a scroll moves it, a resize does not.
    private var scrolledTo = 0.0
    private var drawing = false
    private let mono: LabelFont
    private let titleFont: TitleFont

    /// A row as drawn, to tell which changed.
    private enum Drawn: Equatable {
        case head(Int?)
        case item(InboxRowFacts)
        case note(WriteOutcome)
        case more
    }

    package init(look: Look, mono: LabelFont, titleFont: TitleFont) {
        self.look = look
        self.mono = mono
        self.titleFont = titleFont
        list = SailList(rowStyle: .line, look: look, mono: mono)
        scroll = QuietScrollView(look: look)
        skeleton = SkeletonRows(look: look, kind: .inbox)
        super.init(frame: .zero)
        list.actionsOver = \.surface
        scroll.documentView = list
        scroll.contentView.postsBoundsChangedNotifications = true
        skeleton.isHidden = true
        for view in [scroll, skeleton] as [NSView] {
            addSubview(view)
        }
        list.onChoose = { [weak self] id in self?.chose(id) }
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled(_:)), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override package var isFlipped: Bool {
        true
    }

    /// The inbox as `shows` says: only rows that changed are made again.
    package func show(_ shows: InboxShows) {
        guard shows != self.shows else { return }
        self.shows = shows
        draw()
        skeleton.isHidden = shows != .reading
        switch shows {
        case .reading:
            say(nil)
            warn(nil)
        case let .items(_, _, failed):
            say(nil)
            warn(failed)
        case .empty:
            say(.empty)
            warn(nil)
        case let .failed(error):
            say(.failed(error))
            warn(nil)
        }
        needsLayout = true
    }

    /// What the inbox says, row by row: each head and, once every row under it is read, its count; each item (``InboxRowFacts/said``);
    /// then Show More where it is offered; or, in place of rows, "reading", or what it says.
    package var said: [String] {
        switch shows {
        case nil: []
        case .reading?: ["reading"]
        case .empty?: [InboxWords.empty]
        case .failed?: [InboxWords.failed]
        case .items?:
            list.entries.compactMap { entry in
                switch entry {
                case let .head(title, count, _, _, _): count.map { "\(title) \($0)" } ?? title
                case let .item(item):
                    switch drawn[item.id] {
                    case let .item(facts)?: facts.said
                    case .more?: InboxWords.showMore
                    case .head?, .note?, nil: nil
                    }
                }
            }
        }
    }

    /// The list's rows for what it shows: the heads, the items and the notes under them, and the foot; skeleton rows' head alone
    /// while first read; none in place of rows.
    private func draw() {
        var rows: [(drawn: Drawn, entry: SailList.Entry)] = []
        func head(_ title: String, count: Int?) {
            rows.append((.head(count), .head(title, count: count)))
        }
        switch shows {
        case .reading?: head(InboxWords.inbox, count: nil)
        case let .items(items, more, _)?:
            let open = items.filter { !$0.snoozed }, snoozed = items.filter(\.snoozed)
            head(InboxWords.inbox, count: more && snoozed.isEmpty ? nil : open.count)
            for (index, facts) in items.enumerated() {
                if facts.snoozed, index == open.count { head(InboxWords.snoozed, count: more ? nil : snoozed.count) }
                rows.append((.item(facts), .item(item(facts))))
                if let outcome = facts.outcome { rows.append((.note(outcome), .item(note(facts.id, outcome)))) }
            }
            if more { rows.append((.more, .item(moreItem))) }
        case .empty?, .failed?, nil: break
        }
        let identified = rows.compactMap { row in SailList.id(row.entry).map { (id: $0, drawn: row.drawn) } }
        let changed = Set(identified.filter { row in drawn[row.id].map { $0 != row.drawn } ?? false }.map(\.id))
        drawn = Dictionary(identified.map { ($0.id, $0.drawn) }, uniquingKeysWith: { first, _ in first })
        drawing = true
        list.apply(rows.map(\.entry), changed: changed)
        drawing = false
        notesWidth = listWidth
    }

    /// The row of an item: its words, dimmed while its write is under way and then offering nothing; else Mark Done on it where it
    /// may be marked done, and in its menu every way it may be snoozed. VoiceOver hears it as it says itself.
    private func item(_ facts: InboxRowFacts) -> SailList.Item {
        let id = facts.id, look = look
        let done: @MainActor () -> Void = { [weak self] in self?.onDone(id) }
        let actions = facts.pending ? [] : InboxRow.actions(
            answers: [], snoozes: facts.snoozes, answer: { _ in }, snooze: { [weak self] way in self?.onSnooze(id, way) }, done: facts.marksDone ? done : nil
        )
        return SailList.Item(id: id, name: facts.line.text, voice: facts.voice, content: Self.cell(facts, look: look), actions: actions, inert: facts.pending)
    }

    private static func cell(_ facts: InboxRowFacts, look: Look) -> InboxRowCell {
        let cell = InboxRowCell(facts.line, look: look)
        cell.alphaValue = facts.pending ? Look.dim : 1
        return cell
    }

    /// The row under item `id` that says what became of its write, as wide as the list is now, which the keys pass.
    private func note(_ id: String, _ outcome: WriteOutcome) -> SailList.Item {
        let look = look
        let made = { [weak self] in InboxNote(outcome, look: look) { again in again ? self?.onAgain(id) : self?.onDiscard(id) } }
        let words = switch outcome {
        case let .refused(words): words
        case .unconfirmed: InboxWords.notConfirmed + ". " + InboxWords.notKnown
        }
        return SailList.Item(id: id + Self.noteMark, name: "", voice: words, content: made(), height: made().height(at: listWidth), full: true, inert: true)
    }

    private var moreItem: SailList.Item {
        let words = InboxWords.showMore, look = look, mono = mono
        return SailList.Item(id: Self.more, name: words, voice: words, content: SidebarRowCell(words, lead: .words, look: look, mono: mono))
    }

    /// A row chosen: an item's thread opened, or the next page asked. The choice is let go at once, so the same row chosen again
    /// does it again.
    private func chose(_ id: String?) {
        guard !drawing, let id else { return }
        drawing = true
        list.select(nil)
        drawing = false
        if id == Self.more { return onMore() }
        if case .item? = drawn[id] { onOpen(id) }
    }

    /// Scrolled, Show More in sight asks for the next page, as choosing it does; moved by a resize or a layout, nothing.
    @objc private func scrolled(_: Notification) {
        let to = Double(scroll.contentView.bounds.minY)
        guard to != scrolledTo else { return }
        scrolledTo = to
        guard let row = list.entries.firstIndex(where: { if case let .item(item) = $0 { item.id == Self.more } else { false } }) else { return }
        if list.rect(ofRow: row).intersects(scroll.documentVisibleRect) { onMore() }
    }

    /// What the inbox says in place of rows, made again only when that changes.
    private enum Said: Equatable {
        case empty
        case failed(SailError)
    }

    private var saying: Said?

    private func say(_ what: Said?) {
        guard what != saying else { return }
        saying = what
        state?.removeFromSuperview()
        let words: (icon: LineIcon, title: String, body: String, again: Bool)? = switch what {
        case nil: nil
        case .empty?: (.check, InboxWords.empty, InboxWords.emptyBody, false)
        case let .failed(error)?: (.cloudOff, InboxWords.failed, error.description, error.mayTryAgain)
        }
        state = words.map { said in
            let again = said.again ? [SailButton(SailAPI.Said.tryAgain, kind: .secondary, look: look, target: self, action: #selector(tryAgain(_:)))] : []
            let made = EmptyState(icon: said.icon, title: said.title, body: said.body, actions: again, look: look, titleFont: titleFont)
            made.userInterfaceLayoutDirection = userInterfaceLayoutDirection
            addSubview(made)
            return made
        }
    }

    /// The banner over the rows saying why a later read of the inbox failed, made again only when that changes.
    private var warned: SailError?

    private func warn(_ error: SailError?) {
        guard error != warned else { return }
        warned = error
        banner?.removeFromSuperview()
        banner = error.map { error in
            let again = error.mayTryAgain ? SailButton(SailAPI.Said.tryAgain, kind: .secondary, size: .small, look: look, target: self, action: #selector(tryAgain(_:))) : nil
            let made = Banner(.error, title: InboxWords.readFailed, line: error.description, action: again, look: look)
            made.userInterfaceLayoutDirection = userInterfaceLayoutDirection
            addSubview(made)
            return made
        }
    }

    @objc private func tryAgain(_: Any?) {
        onTryAgain()
    }

    /// The rows' entries made again for what they show now: in another look, or another width the notes' words wrap to.
    private var entries: [SailList.Entry] {
        list.entries.map { entry in
            guard case let .item(item) = entry else { return entry }
            switch drawn[item.id] {
            case let .item(facts)?: return .item(self.item(facts))
            case let .note(outcome)?: return .item(note(String(item.id.dropLast(Self.noteMark.count)), outcome))
            case .more?: return .item(moreItem)
            case .head?, nil: return entry
            }
        }
    }

    private func relook() {
        scroll.look = look
        skeleton.look = look
        state?.look = look
        banner?.look = look
        list.recolour(entries, look: look)
        needsDisplay = true
    }

    override package var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection {
        didSet {
            for view: NSView in [state, banner].compactMap(\.self) {
                view.userInterfaceLayoutDirection = userInterfaceLayoutDirection
            }
            needsLayout = true
        }
    }

    private var listWidth: Double {
        Double(scroll.contentSize.width)
    }

    override package func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        let width = Double(bounds.width), height = Double(bounds.height), inset = BoardMeasure.inset
        var top = 0.0
        if let banner {
            let wide = max(width - 2 * inset, 0)
            banner.frame = NSRect(x: inset, y: inset, width: wide, height: banner.height(width: wide))
            top = Double(banner.frame.maxY)
        }
        scroll.frame = NSRect(x: 0, y: top, width: width, height: max(height - top, 0))
        if listWidth != notesWidth, drawn.values.contains(where: { if case .note = $0 { true } else { false } }) {
            let notes = Set(drawn.compactMap { id, row in if case .note = row { id } else { nil } })
            drawing = true
            list.apply(entries, changed: notes)
            drawing = false
            notesWidth = listWidth
        }
        let rows = list.numberOfRows > 0 ? Double(list.rect(ofRow: list.numberOfRows - 1).maxY) : 0
        list.frame = NSRect(x: 0, y: 0, width: listWidth, height: rows)
        skeleton.frame = NSRect(x: 0, y: top + RowStyle.list.head, width: width, height: Double(SkeletonRows.words.count) * RowStyle.line.height)
        if let state { ChannelsView.centre(state, in: bounds) }
    }

    override package func draw(_: NSRect) {
        NSColor(Tint(look.surface)).setFill()
        bounds.fill()
    }

    /// Hidden, its list gives up the keys: no one sees it, and a key would choose a row of it, opening a thread.
    override package func viewDidHide() {
        super.viewDidHide()
        if KeyHolder.isFirst(list) { window?.makeFirstResponder(nil) }
    }
}

/// What became of a write of an inbox item, under its row as under a board's card (``BoardTile``): refused, in the server's words
/// with Discard; or not known, with Ask Again. It stands where the row's words start and end, a card's gap over the next row.
@MainActor
package final class InboxNote: NSView {
    package let banner: Banner
    private let pressed: @MainActor (Bool) -> Void

    /// The note of `outcome`, telling `pressed` whether Ask Again (true) or Discard was pressed.
    init(_ outcome: WriteOutcome, look: Look, pressed: @escaping @MainActor (Bool) -> Void) {
        self.pressed = pressed
        let made: Banner = switch outcome {
        case let .refused(words):
            Banner(.error, title: words, bold: false, action: SailButton(ThreadWords.discard, kind: .secondary, size: .small, look: look, target: nil, action: nil), look: look)
        case .unconfirmed:
            Banner(
                .warning, title: InboxWords.notConfirmed, line: InboxWords.notKnown, action: SailButton(ThreadWords.askAgain, kind: .secondary, size: .small, look: look, target: nil, action: nil),
                look: look
            )
        }
        banner = made
        super.init(frame: .zero)
        made.action?.target = self
        made.action?.action = #selector(press(_:))
        addSubview(made)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override package var isFlipped: Bool {
        true
    }

    @objc private func press(_: Any?) {
        pressed(banner.tone == .warning)
    }

    /// Its height in a row `width` wide: its banner's, the width less the row's insets, and a card's gap under it.
    func height(at width: Double) -> Double {
        banner.height(width: max(width - RowStyle.list.leading - RowStyle.list.trailing, 0)) + BoardMeasure.cardGap
    }

    override package var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection {
        didSet {
            banner.userInterfaceLayoutDirection = userInterfaceLayoutDirection
            needsLayout = true
        }
    }

    override package func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        let width = Double(bounds.width), wide = max(width - RowStyle.list.leading - RowStyle.list.trailing, 0)
        let leading = userInterfaceLayoutDirection == .rightToLeft ? RowStyle.list.trailing : RowStyle.list.leading
        banner.frame = NSRect(x: leading, y: 0, width: wide, height: banner.height(width: wide))
    }
}

extension InboxNote: LookedRow {
    package var look: Look {
        get { banner.look }
        set { banner.look = newValue }
    }
}
