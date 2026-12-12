import AppKit
import SailAPI
import SailControls
import SailLook
import SailSession

/// The Channels section, live from the app's ``SessionStore``: the sidebar of the person's channels
/// and This Mac (``ChannelsSidebar``), and beside it the chosen channel's header (``ChannelHeader``),
/// whose room is kept whatever it shows so nothing under it moves, over the channel's view its switch
/// chose: its threads (``ThreadsPane``) and beside them the thread chosen (``ThreadPane``), which says
/// to choose one while none is; or its board (``BoardPane``), across both, which the store holds open
/// only while it shows. Each channel's view is the one chosen for it last this launch, its threads
/// at first. Clicking a card opens its thread in the threads, where the switch goes back to the
/// board. A board the store let go (its read refused after a break) is opened again while it shows, its first read then saying
/// why. The board is let go while the section is hidden or its window closed, and opened again when it shows. The first channel is
/// opened when the section is first shown, then the one chosen
/// last this launch. Each part is drawn again only for what touched it: the sidebar for the person
/// and their channels, the threads for them too and, with the header's members, for the channel's
/// list, the header's word for the connection (and the sidebar while it shows a channel being
/// created, which goes once the store no longer asks), the row chosen for the open thread, the thread
/// for its own changes (``ThreadPane/changed(_:)``), and the board, while it shows, for its own and
/// for the names and states its cards say; an agent's words draw its speaking line alone.
/// New Thread writes a new thread in the thread's place, the threads shown, and opens it once the channel holds it; the row of one not started yet
/// writes it there again, and offers Ask Again while it may be started, or Discard once it was not;
/// New Channel, at the sidebar's head, asks for a channel's name (``NewChannelSheet``), and opens the
/// channel the server made once the person's channels hold it. Add People, at the end of the header's
/// members, asks who to add to the channel shown (``AddPeopleSheet``), which ends when another channel
/// is chosen or its channel is no longer the person's.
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

    /// What the header says: the channel, its members, how the connection stands, whether New Thread can start one (the store
    /// still asks the server), and the view shown.
    package struct Head: Equatable {
        let id: String
        let name: String
        let members: ChannelMembers
        let connection: ChannelConnection
        let starts: Bool
        /// Whether Add People is offered among the members: they are read, and the store still asks the server.
        let adds: Bool
        let part: ChannelPart
    }

    /// The store of the person signed in; nil, no one is. The thread open in the store it replaces opens again once this one has
    /// read the person, when they are the same.
    var store: SessionStore? {
        didSet {
            guard store !== oldValue else { return }
            oldValue?.onChange = { _ in }
            newChannel?.withdraw()
            addPeople?.withdraw()
            made = nil
            reopen = oldValue.flatMap { old in old.openThread.map { (person: old.me?.person.id, thread: $0) } }
            store?.onChange = { [weak self] changed in self?.changed(changed) }
            pane.clear()
            pane.store = store
            board.store = store
            changed([.me, .threads, .connection])
        }
    }

    /// The thread open in the store replaced, and whose it was, until the new one has read the person.
    private var reopen: (person: String?, thread: String)?
    /// New Channel, while it asks.
    package private(set) var newChannel: NewChannelSheet?
    /// Add People, while it asks.
    package private(set) var addPeople: AddPeopleSheet?
    /// The channel the person made, chosen whenever their channels hold it and it is not chosen (a read of the person older than
    /// it lets it go a moment), until the person chooses a channel themself.
    private var made: String?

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
    package private(set) var header: ChannelHeader?
    private var head: Head?
    package let threads: ThreadsPane
    package let pane: ThreadPane
    package let board: BoardPane
    package private(set) var draws = Draws()
    /// The view chosen last this launch for each channel that was not shown its threads.
    package private(set) var parts: [String: ChannelPart] = [:]
    private let mono: LabelFont, titleFont: TitleFont
    /// The channel chosen last this launch, kept across a store made again for a new sign-in; one
    /// not among the person's channels gives way to their first.
    package private(set) var chosen: String?
    /// Says the rows' times again while the section is shown.
    package private(set) var ages: Timer? {
        didSet { oldValue?.invalidate() }
    }

    init(look: Look, mono: LabelFont, titleFont: TitleFont) {
        self.look = look
        self.mono = mono
        self.titleFont = titleFont
        sidebar = ChannelsSidebar(look: look, mono: mono)
        threads = ThreadsPane(look: look, mono: mono, titleFont: titleFont)
        pane = ThreadPane(look: look, mono: mono, titleFont: titleFont)
        board = BoardPane(look: look, mono: mono, titleFont: titleFont)
        super.init(frame: .zero)
        pane.clipsToBounds = true
        board.isHidden = true
        for view in [sidebar, threads, pane, board] as [NSView] {
            addSubview(view)
        }
        board.onOpen = { [weak self] id in self?.openFromTheBoard(id) }
        sidebar.onChoose = { [weak self] id in
            self?.made = nil
            self?.choose(id)
        }
        sidebar.onThisMac = { [weak self] in self?.onThisMac() }
        sidebar.onNewChannel = { [weak self] in self?.askNewChannel() }
        threads.onChoose = { [weak self] key in
            guard let self else { return }
            switch key {
            case let .thread(id):
                pane.clear()
                store?.open(thread: id)
            case let .starting(sent):
                guard let chosen, pane.starting?.sent != sent else { return }
                pane.compose(in: chosen, sent: sent)
                store?.closeThread()
                threads.choose(chosenRow)
            }
        }
        threads.onOffer = { [weak self] sent, offer in
            guard let self, let store else { return }
            switch offer {
            case .askAgain: store.retry(sent)
            case .discard:
                if pane.starting?.sent == sent { pane.clear() }
                store.discard(sent)
            }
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

    /// Its window becoming key, which the thread is read in, and closing, which lets the board go; watched only while it is in a
    /// window.
    package private(set) var keyWatch: (any NSObjectProtocol)?
    private var closeWatch: (any NSObjectProtocol)?
    /// Its window was closed and has not been key since: closing a window hides none of its views, so the board is let go here, and
    /// opened again when the window is key again.
    private var closed = false

    override public func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { ages = nil }
        for watch in [keyWatch, closeWatch].compactMap(\.self) {
            NotificationCenter.default.removeObserver(watch)
        }
        keyWatch = window.map { window in
            NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { self?.becameKey() }
            }
        }
        closeWatch = window.map { window in
            NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.closed = true
                    self?.store?.closeBoard()
                }
            }
        }
    }

    /// The window key: what is in sight is read, and the board shown again after the window was closed.
    private func becameKey() {
        if closed, !isHiddenOrHasHiddenAncestor {
            closed = false
            showThePart()
        }
        pane.cameIntoSight()
    }

    /// The channel's members the board last named its cards' people by: a change of a channel's list touches the board only when it
    /// changes them, not at every thread's change.
    private var boardNamed: [Member]?

    /// Whether the board shows: chosen, in a section shown, in a window not closed.
    private var boardShows: Bool {
        part == .board && !isHiddenOrHasHiddenAncestor && !closed
    }

    /// Hidden, the section lets the board go: the store holds it open only while it shows, and showing the section again opens it.
    override public func viewDidHide() {
        super.viewDidHide()
        ages = nil
        store?.closeBoard()
    }

    /// What a change of the store's touched, drawn again. The person's read touches the threads'
    /// place too (its failure, no channel, the channel chosen), drawn here unless opening the
    /// chosen channel just drew it.
    package func changed(_ changed: SessionStore.Changed) {
        if !changed.isDisjoint(with: [.me, .connection]) {
            sidebar.newChannel.isEnabled = store?.asks == true
            newChannel?.show()
        }
        if changed.contains(.me) { openTheMade() }
        if changed.contains(.me) || changed.contains(.connection) && sidebar.rows.contains(where: { $0.row.pending }) { drawSidebar() }
        let opened = changed.contains(.me) && openTheChosen()
        if let reopen, let store, let person = store.me?.person.id {
            self.reopen = nil
            if person == reopen.person { store.open(thread: reopen.thread) }
        }
        if !opened, !changed.isDisjoint(with: [.me, .threads, .connection]) { drawThreads() }
        if changed.contains(.thread) { threads.choose(chosenRow) }
        if changed.contains(.threads) { openTheStarted() }
        if !changed.isDisjoint(with: [.thread, .messages, .spoken, .board, .connection]) || changed.isEmpty && pane.starting != nil { pane.changed(changed) }
        if !changed.isDisjoint(with: [.me, .threads, .connection]) { drawHeader() }
        let named = chosen.flatMap { store?.members[$0] }
        if boardShows, !changed.isDisjoint(with: [.board, .me, .connection]) || changed.contains(.threads) && named != boardNamed {
            boardNamed = named
            if let store, store.asks, store.board == nil { showThePart() } else { board.show() }
        }
        if let addPeople, !changed.isDisjoint(with: [.me, .threads, .connection]) {
            if addPeople.channel == chosen { addPeople.show() } else { addPeople.withdraw() }
        }
    }

    /// The channel chosen this launch, else the first, opened while the section shows: whether it
    /// was opened now, which draws its threads.
    @discardableResult
    private func openTheChosen() -> Bool {
        guard let store, !isHiddenOrHasHiddenAncestor, let channels = store.me?.channels else { return false }
        if !channels.contains(where: { $0.id == chosen }) { chosen = channels.first?.id }
        showThePart()
        guard let chosen, store.openChannel != chosen else { return false }
        store.open(channel: chosen)
        drawSidebar()
        return true
    }

    /// The view chosen for the channel shown, its threads at first.
    package var part: ChannelPart {
        chosen.flatMap { parts[$0] } ?? .threads
    }

    /// The chosen channel's view shown: its board held open in the store while it shows, and let go otherwise.
    private func showThePart() {
        let onBoard = part == .board
        threads.isHidden = onBoard
        pane.isHidden = onBoard
        board.isHidden = !onBoard
        board.channel = onBoard ? chosen : nil
        guard let store else { return }
        if onBoard, let chosen, store.board?.channel != chosen {
            store.open(board: chosen)
        } else if !onBoard, store.board != nil {
            store.closeBoard()
        }
        if onBoard { board.show() }
    }

    /// The view `part` chosen on the header's switch for the channel shown.
    private func choose(part: ChannelPart) {
        guard let chosen, part != self.part else { return }
        parts[chosen] = part == .threads ? nil : part
        header?.parts?.chosen = part
        showThePart()
        drawHeader()
        if part == .threads {
            drawThreads()
            pane.cameIntoSight()
        }
    }

    /// The view `part` chosen as a click on the header's switch chooses it: whether it shows now.
    package func pick(_ part: ChannelPart) -> Bool {
        guard let parts = header?.parts, let at = ChannelPart.allCases.firstIndex(of: part), let now = ChannelPart.allCases.firstIndex(of: self.part) else { return false }
        parts.step(at - now)
        return self.part == part
    }

    /// A card of the board clicked: its thread opened, then the threads shown, where the switch goes back to the board; the thread
    /// shown before is let go first, so it is never seen again on the way and marked read.
    private func openFromTheBoard(_ id: String) {
        if store?.openThread != id {
            pane.clear()
            store?.open(thread: id)
        }
        choose(part: .threads)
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

    /// New Channel asked over the section's window, once at a time, while the store asks the server.
    private func askNewChannel() {
        guard newChannel == nil, let store, store.asks, let window else { return }
        let asking = NewChannelSheet(store: store, look: look, titleFont: titleFont, mono: mono)
        asking.onEnd = { [weak self] in self?.newChannel = nil }
        asking.onMade = { [weak self] id in
            self?.made = id
            self?.openTheMade()
        }
        newChannel = asking
        asking.ask(on: window)
    }

    /// Add People asked over the section's window for the channel shown, once at a time, while the store asks the server.
    private func askAddPeople() {
        guard addPeople == nil, newChannel == nil, let store, store.asks, let chosen, let window else { return }
        let asking = AddPeopleSheet(store: store, channel: chosen, look: look, titleFont: titleFont, mono: mono)
        asking.onEnd = { [weak self] in self?.addPeople = nil }
        addPeople = asking
        asking.ask(on: window)
    }

    /// The channel the person made chosen, while their channels hold it and it is not.
    private func openTheMade() {
        guard let made, chosen != made, store?.me?.channels.contains(where: { $0.id == made }) == true else { return }
        choose(made)
    }

    private func drawSidebar() {
        draws.sidebar += 1
        sidebar.show(store?.sidebar() ?? [.thisMac], chosen: chosen)
    }

    /// The row chosen in the threads: the new thread written, else the thread open.
    private var chosenRow: String? {
        pane.starting?.sent.rawValue ?? store?.openThread
    }

    /// The threads drawn again, their times said as of ``now``: what the section's timer does too.
    package func drawThreads() {
        draws.threads += 1
        threads.show(body, chosen: chosenRow)
    }

    /// The thread the person started opened, once the channel holds it.
    private func openTheStarted() {
        guard let store, let starting = pane.starting, let thread = store.threads[starting.channel]?.first(where: { $0.clientID == starting.sent }) else { return }
        pane.started(starting.sent)
        store.open(thread: thread.id)
    }

    private func drawHeader() {
        draws.header += 1
        guard let store, let chosen, let me = store.me, let channel = me.channels.first(where: { $0.id == chosen }) else { return show(nil) }
        let members = store.members[chosen].map { ChannelMembers($0, me: me.person.id) { store.name(of: $0, in: chosen) ?? SessionStore.someone } } ?? .unknown
        let head = Head(
            id: chosen, name: channel.name, members: members, connection: ChannelConnection(store.connection), starts: store.asks, adds: store.asks && members.known, part: part
        )
        show(head)
    }

    /// The header for `head`: made again for another channel, else told only what changed.
    private func show(_ head: Head?) {
        guard head != self.head else { return }
        if head?.id != self.head?.id || head?.name != self.head?.name {
            header?.removeFromSuperview()
            header = head.map { head in
                let made = ChannelHeader(
                    name: head.name, members: head.members, connection: head.connection, parts: ChannelPart.allCases, chosen: head.part, look: look, mono: mono,
                    onPart: { [weak self] part in self?.choose(part: part) }, onNewThread: { [weak self] in self?.newThread() }
                )
                made.members.onAddPeople = { [weak self] in self?.askAddPeople() }
                made.userInterfaceLayoutDirection = userInterfaceLayoutDirection
                addSubview(made)
                return made
            }
        } else if let head {
            header?.members.members = head.members
            header?.connection = head.connection
            header?.parts?.chosen = head.part
            header?.needsLayout = true
        }
        header?.newThread.isEnabled = head?.starts == true
        header?.members.adds = head?.adds == true
        self.head = head
        needsLayout = true
    }

    /// New Thread: a new thread written in the thread's place, the threads shown.
    private func newThread() {
        guard let chosen else { return }
        choose(part: .threads)
        pane.compose(in: chosen)
        store?.closeThread()
        threads.choose(chosenRow)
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
        newChannel?.sheet.look = look
        addPeople?.sheet.look = look
        addPeople?.people.look = look
        sidebar.look = look
        header?.look = look
        threads.look = look
        pane.look = look
        board.look = look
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
        state.centre(in: place, widest: WorkspacesView.cardWidth)
    }

    override public func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        let height = Double(bounds.height), widths = Self.columns(Double(bounds.width), sidebar: sidebar.chosenWidth)
        let top = ChannelHeaderMeasure.height, under = max(height - top, 0)
        sidebar.frame = reading(NSRect(x: 0, y: 0, width: widths.sidebar, height: height))
        header?.frame = reading(NSRect(x: widths.sidebar, y: 0, width: widths.threads + widths.rest, height: top))
        threads.frame = reading(NSRect(x: widths.sidebar, y: top, width: widths.threads, height: under))
        pane.frame = reading(NSRect(x: widths.sidebar + widths.threads, y: top, width: widths.rest, height: under))
        board.frame = reading(NSRect(x: widths.sidebar, y: top, width: widths.threads + widths.rest, height: under))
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
    var onNewChannel: @MainActor () -> Void = {}
    override var look: Look {
        didSet { relook() }
    }

    /// New Channel, at the head's end.
    package let newChannel: SailButton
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
        newChannel = SailButton(icon: .plus, label: ChannelWords.newChannel, kind: .quiet, size: .row, look: look, target: nil, action: nil)
        super.init(title: "Channels", remembered: Self.remembered, look: look)
        scroll.documentView = list
        scroll.scrollerInsets.right = Self.edge
        newChannel.target = self
        newChannel.action = #selector(askNewChannel(_:))
        addSubview(scroll)
        addSubview(newChannel)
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
            case let .creating(clientID, name, unconfirmed): (clientID.rawValue, ChannelRow(name: name, pending: true, unconfirmed: unconfirmed))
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

    @objc private func askNewChannel(_: Any?) {
        onNewChannel()
    }

    private func relook() {
        scroll.look = look
        newChannel.look = look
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
        let size = newChannel.intrinsicContentSize, end = Double(bounds.width) - Look.hairline - RowStyle.sidebarHead
        let box = NSRect(x: end - Double(size.width), y: (Self.header - Double(size.height)) / 2, width: Double(size.width), height: Double(size.height))
        newChannel.frame = newChannel.frame(forAlignmentRect: leading > 0 ? NSRect(x: Double(bounds.width) - Double(box.maxX), y: Double(box.minY), width: Double(box.width), height: Double(box.height)) : box)
    }
}
