import AppKit
import SailAPI
import SailControls
import SailLook
import SailSession

/// The Channels section, live from the app's ``SessionStore``: the sidebar of the person's channels
/// and This Mac (``ChannelsSidebar``), the chosen channel's threads under its header
/// (``ThreadsPane``), and beside them the thread chosen (``ThreadPane``), which says to choose one
/// while none is. The first channel is opened when the section is first shown, then the one chosen
/// last this launch. Each part is drawn again only for what touched it: the sidebar for the person
/// and their channels, the threads for them too and, with the header's members, for the channel's
/// list, the header's word for the connection, the row chosen for the open thread, and the thread
/// for its own changes (``ThreadPane/changed(_:)``); an agent's words draw its speaking line alone.
/// New Thread writes a new thread in the thread's place, and opens it once the channel holds it.
/// The rows' times are said again every ``Look/Timing/ages`` while the section is shown and in its
/// window. Its three columns are laid by arithmetic (``columns(_:sidebar:)``), so the threads and
/// the thread keep their least widths at the window's least size.
@MainActor
public final class ChannelsView: NSView {
    /// The threads column: never under 260 pt; 400 pt where there is room, so its header keeps the
    /// connection's room beside a short name whole.
    package static let threadsWidth = (least: 260.0, standard: 400.0)
    /// The least the section is laid in: the sidebar's, the threads' and the thread's leasts, so the channels stay in reach.
    package static let least = SidePanel.width.least + threadsWidth.least + ThreadPane.least
    static let chooseAThread = "Choose a thread"

    /// How many times each part was drawn: what a test holds a change's reach to.
    package struct Draws: Equatable {
        var sidebar = 0, threads = 0, header = 0
    }

    /// The store of the person signed in; nil, no one is. The thread open in the store it replaces opens again once this one has
    /// read the person, when they are the same.
    var store: SessionStore? {
        didSet {
            guard store !== oldValue else { return }
            oldValue?.onChange = { _ in }
            reopen = oldValue.flatMap { old in old.openThread.map { (person: old.me?.person.id, thread: $0) } }
            store?.onChange = { [weak self] changed in self?.changed(changed) }
            pane.store = store
            pane.clear()
            changed([.me, .threads, .connection])
        }
    }

    /// The thread open in the store replaced, and whose it was, until the new one has read the person.
    private var reopen: (person: String?, thread: String)?

    /// This Mac chosen in the sidebar.
    var onThisMac: @MainActor () -> Void = {}
    /// Sign In Again pressed where the server ended the store's sign-in.
    var onSignInAgain: @MainActor () -> Void = {}
    /// The time the rows' times are said as of.
    var now: @MainActor () -> Date = { Date() } {
        didSet { pane.now = now }
    }

    var look: Look {
        didSet { relook() }
    }

    package let sidebar: ChannelsSidebar
    package let threads: ThreadsPane
    package let pane: ThreadPane
    package private(set) var draws = Draws()
    /// The channel chosen last this launch, kept across a store made again for a new sign-in; one
    /// not among the person's channels gives way to their first.
    package private(set) var chosen: String?
    /// Says the rows' times again while the section is shown.
    package private(set) var ages: Timer? {
        didSet { oldValue?.invalidate() }
    }

    init(look: Look, mono: LabelFont, titleFont: TitleFont) {
        self.look = look
        sidebar = ChannelsSidebar(look: look, mono: mono)
        threads = ThreadsPane(look: look, mono: mono, titleFont: titleFont)
        pane = ThreadPane(look: look, mono: mono, titleFont: titleFont)
        super.init(frame: .zero)
        pane.clipsToBounds = true
        for view in [sidebar, threads, pane] as [NSView] {
            addSubview(view)
        }
        sidebar.onChoose = { [weak self] id in self?.choose(id) }
        sidebar.onThisMac = { [weak self] in self?.onThisMac() }
        threads.onChoose = { [weak self] key in
            guard let self, case let .thread(id) = key else { return }
            pane.clear()
            store?.open(thread: id)
        }
        threads.onNewThread = { [weak self] in
            guard let self, let chosen else { return }
            pane.compose(in: chosen)
        }
        threads.onMore = { [weak self] in
            guard let self, let store, let chosen else { return }
            if store.failed[.channel(chosen)] != nil { store.retry(.channel(chosen)) } else { store.more(channel: chosen) }
            drawThreads()
        }
        threads.onTryAgain = { [weak self] in
            guard let self, let store else { return }
            if store.connection == .signedOut { return onSignInAgain() }
            if store.failed[.me] != nil { return store.retry(.me) }
            if let chosen { store.retry(.channel(chosen)) }
        }
        changed([.me, .threads, .connection])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override public var isFlipped: Bool {
        true
    }

    /// The section shown: its channel opened, and its rows' times said again while it shows. A
    /// timer whose section is gone ends at its next tick.
    func shown() {
        openTheChosen()
        drawThreads()
        pane.cameIntoSight()
        ages = Timer.scheduledTimer(withTimeInterval: Look.Timing.ages, repeats: true) { [weak self] timer in
            guard let self else { return timer.invalidate() }
            MainActor.assumeIsolated { self.drawThreads() }
        }
    }

    /// Its window becoming key, which the thread is read in; watched only while it is in a window.
    package private(set) var keyWatch: (any NSObjectProtocol)?

    override public func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { ages = nil }
        keyWatch.map(NotificationCenter.default.removeObserver)
        keyWatch = window.map { window in
            NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { self?.pane.cameIntoSight() }
            }
        }
    }

    override public func viewDidHide() {
        super.viewDidHide()
        ages = nil
    }

    /// What a change of the store's touched, drawn again. The person's read touches the threads'
    /// place too (its failure, no channel, the channel chosen), drawn here unless opening the
    /// chosen channel just drew it.
    package func changed(_ changed: SessionStore.Changed) {
        if changed.contains(.me) { drawSidebar() }
        let opened = changed.contains(.me) && openTheChosen()
        if let reopen, let store, let person = store.me?.person.id {
            self.reopen = nil
            if person == reopen.person { store.open(thread: reopen.thread) }
        }
        if !opened, !changed.isDisjoint(with: [.me, .threads, .connection]) { drawThreads() }
        if changed.contains(.thread) { threads.choose(store?.openThread) }
        if changed.contains(.threads) { openTheStarted() }
        if !changed.isDisjoint(with: [.thread, .messages, .spoken, .connection]) || changed.isEmpty && pane.starting != nil { pane.changed(changed) }
        if !changed.isDisjoint(with: [.me, .threads, .connection]) { drawHeader() }
    }

    /// The channel chosen this launch, else the first, opened while the section shows: whether it
    /// was opened now, which draws its threads.
    @discardableResult
    private func openTheChosen() -> Bool {
        guard let store, !isHiddenOrHasHiddenAncestor, let channels = store.me?.channels else { return false }
        if !channels.contains(where: { $0.id == chosen }) { chosen = channels.first?.id }
        guard let chosen, store.openChannel != chosen else { return false }
        store.open(channel: chosen)
        drawSidebar()
        return true
    }

    /// Channel `id` chosen in the sidebar: opened, unless it is open; the thread shown is let go when another channel is chosen,
    /// its read answered or not.
    private func choose(_ id: String) {
        let before = chosen
        chosen = id
        if case let .composing(channel, _) = pane.showing, channel != id { pane.clear() }
        if let store, store.openThread != nil, id != before || store.thread.map({ $0.channelID != id }) == true {
            pane.clear()
            store.closeThread()
        }
        openTheChosen()
    }

    private func drawSidebar() {
        draws.sidebar += 1
        sidebar.show(store?.sidebar() ?? [.thisMac], chosen: chosen)
    }

    /// The threads drawn again, their times said as of ``now``: what the section's timer does too.
    package func drawThreads() {
        draws.threads += 1
        threads.show(body, chosen: store?.openThread)
    }

    /// The thread the person started opened, once the channel holds it.
    private func openTheStarted() {
        guard let store, let starting = pane.starting, let thread = store.threads[starting.channel]?.first(where: { $0.clientID == starting.sent }) else { return }
        pane.started(starting.sent)
        store.open(thread: thread.id)
    }

    private func drawHeader() {
        draws.header += 1
        guard let store, let chosen, let me = store.me, let channel = me.channels.first(where: { $0.id == chosen }) else { return threads.show(nil) }
        let members = store.members[chosen].map { ChannelMembers($0, me: me.person.id) { store.name(of: $0, in: chosen) ?? SessionStore.someone } } ?? .unknown
        threads.show(ThreadsPane.Head(id: chosen, name: channel.name, members: members, connection: ChannelConnection(store.connection), starts: store.asks))
    }

    /// What the threads' place shows: the sign-in the server ended, the person's read failed or
    /// still asked, no channel of theirs, or the chosen channel's threads, failure or none.
    private var body: ThreadsPane.Body {
        guard let store else { return .loading }
        if store.connection == .signedOut { return .failed(.signIn(.ended)) }
        if store.me == nil { return store.failed[.me].map(ThreadsPane.Body.failed) ?? .loading }
        guard let chosen, let screen = store.channelScreen(chosen, now: now()) else { return .noChannels }
        guard let rows = screen.rows else { return screen.failed.map(ThreadsPane.Body.failed) ?? .loading }
        return rows.isEmpty && !screen.more ? .empty : .rows(rows, more: screen.more, failed: screen.failed)
    }

    private func relook() {
        sidebar.look = look
        threads.look = look
        pane.look = look
        needsDisplay = true
    }

    /// The three columns' widths in a card `width` wide: the sidebar as chosen, the threads their
    /// standard width, the thread the rest; narrower, the sidebar gives way first, down to its least
    /// at the section's least (``least``, which the window's own least keeps the card at), then the
    /// threads down to theirs, so the threads and the thread keep their least widths.
    static func columns(_ width: Double, sidebar chosen: Double) -> (sidebar: Double, threads: Double, rest: Double) {
        let sidebar = min(chosen, max(width - threadsWidth.least - ThreadPane.least, 0))
        let room = width - sidebar
        let threads = min(room, max(threadsWidth.least, min(threadsWidth.standard, room - ThreadPane.least)))
        return (sidebar, threads, room - threads)
    }

    /// `state` centred in `place`, as wide as a card and no wider than the place less its sides.
    static func centre(_ state: EmptyState, in place: NSRect) {
        let width = max(min(WorkspacesView.cardWidth, Double(place.width) - 2 * Look.Space.l), 0)
        state.setFrameSize(NSSize(width: width, height: Double(state.frame.height)))
        let height = Double(state.intrinsicContentSize.height)
        state.frame = NSRect(x: Double(place.midX) - width / 2, y: max(Double(place.midY) - height / 2, Double(place.minY)), width: width, height: height)
    }

    override public func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        let height = Double(bounds.height), widths = Self.columns(Double(bounds.width), sidebar: sidebar.chosenWidth)
        let frames = [(sidebar as NSView, 0.0, widths.sidebar), (threads, widths.sidebar, widths.threads)]
        for (view, x, width) in frames {
            view.frame = reading(NSRect(x: x, y: 0, width: width, height: height))
        }
        pane.frame = reading(NSRect(x: widths.sidebar + widths.threads, y: 0, width: widths.rest, height: height))
    }

    /// `rect`, measured from the leading edge, where it stands in the reading direction.
    private func reading(_ rect: NSRect) -> NSRect {
        guard userInterfaceLayoutDirection == .rightToLeft else { return rect }
        return NSRect(x: Double(bounds.width) - Double(rect.maxX), y: Double(rect.minY), width: Double(rect.width), height: Double(rect.height))
    }

    override public func draw(_: NSRect) {
        NSColor(Tint(look.surface)).setFill()
        bounds.fill()
    }
}

/// The Channels section's sidebar (``SidePanel``): Channels in its header, then a row a place
/// (``ChannelRow``): each of the person's channels as the server lists them, in full ink while
/// something in it is unread, then This Mac. Choosing a channel shows it; This Mac opens the This
/// Mac workbench as the rail's Sessions does, and the channel shown stays chosen.
@MainActor
package final class ChannelsSidebar: SidePanel {
    static let remembered = "channels.sidebar.width"
    /// This Mac's row, which no channel's id is.
    package static let thisMac = "\u{0}thisMac"

    var onChoose: @MainActor (String) -> Void = { _ in }
    var onThisMac: @MainActor () -> Void = {}
    override var look: Look {
        didSet { relook() }
    }

    package let list: SailList
    package let scroll: QuietScrollView
    /// Each row as drawn, in order.
    package private(set) var rows: [(id: String, row: ChannelRow)] = []
    private var chosen: String?
    private var drawing = false
    private let mono: LabelFont

    init(look: Look, mono: LabelFont) {
        self.mono = mono
        list = SailList(rowStyle: .sidebar, look: look, mono: mono)
        scroll = QuietScrollView(look: look)
        super.init(title: "Channels", remembered: Self.remembered, look: look)
        scroll.documentView = list
        scroll.scrollerInsets.right = Self.edge
        addSubview(scroll)
        list.onChoose = { [weak self] id in
            guard let self, !drawing, let id else { return }
            guard id == Self.thisMac else { return onChoose(id) }
            onThisMac()
            choose(chosen)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    /// `entries` as rows, `chosen` the channel chosen: only rows that changed are made again.
    func show(_ entries: [SidebarEntry], chosen: String?) {
        let shown: [(id: String, row: ChannelRow)] = entries.map { entry in
            switch entry {
            case let .channel(channel): (channel.id, ChannelRow(name: channel.name, unread: channel.unread, agentsPaused: channel.agentsPaused))
            case .thisMac: (Self.thisMac, ChannelRow.thisMac())
            }
        }
        self.chosen = chosen
        if shown.map(\.id) != rows.map(\.id) || shown.map(\.row) != rows.map(\.row) {
            let before = Dictionary(rows.map { ($0.id, $0.row) }, uniquingKeysWith: { first, _ in first })
            let changed = Set(shown.filter { row in before[row.id].map { $0 != row.row } ?? false }.map(\.id))
            drawing = true
            list.apply(items(shown), changed: changed)
            drawing = false
            rows = shown
            needsLayout = true
        }
        choose(chosen)
    }

    private func items(_ shown: [(id: String, row: ChannelRow)]) -> [SailList.Entry] {
        shown.map { .item(SidebarRowCell.item(id: $0.id, $0.row, look: look, mono: mono)) }
    }

    private func choose(_ id: String?) {
        guard list.chosen != id else { return }
        drawing = true
        list.select(id)
        drawing = false
    }

    private func relook() {
        scroll.look = look
        list.recolour(items(rows), look: look)
    }

    override func widthChanged() {
        superview?.needsLayout = true
    }

    override package func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        let top = Self.header + Look.Space.xs
        let tall = list.numberOfRows > 0 ? Double(list.rect(ofRow: list.numberOfRows - 1).maxY) : 0
        let leading = userInterfaceLayoutDirection == .rightToLeft ? Look.hairline : 0
        scroll.frame = NSRect(x: leading, y: top, width: max(Double(bounds.width) - Look.hairline, 0), height: max(Double(bounds.height) - top, 0))
        list.frame = NSRect(x: 0, y: 0, width: Double(scroll.contentSize.width), height: tall)
    }
}
