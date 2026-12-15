import AppKit
import SailAPI
import SailControls
import SailLook
import SailSession

/// The card's work beside the rail, live from the app's ``SessionStore``: the destination chosen on the rail (``destination``), its
/// side panel (``panel(of:)``: Home's channels, ``HomePanel``; Terminals' terminals, ``TerminalsPanel``; none for the Inbox, which
/// takes the card) and beside it the place chosen there. A channel: its header (``ChannelHeader``),
/// whose room is kept whatever it shows so nothing under it moves, over the channel's view its switch
/// chose: its threads (``ThreadsPane``) and beside them the thread chosen (``ThreadPane``), which says
/// to choose one while none is; its board (``BoardPane``), across both; or its Environment (``EnvironmentPane``), across both too.
/// The store holds the board and the Environment open only while each shows. Each channel's view is the one chosen for it last this launch, its threads
/// at first. Clicking a card opens its thread in the threads, where the switch goes back to the
/// board. A board or an Environment the store let go (its read refused after a break) is opened again while it shows, its first
/// read then saying why. Each is let go while the section is hidden or its window is off screen (``away(_:)``), and opened again when it shows. The Inbox, chosen in
/// the side panel, shows the person's inbox (``InboxPane``) in place of the channel's header and view, held open in the store as the
/// board is, while it shows; clicking an item opens its thread in its channel's threads, and choosing a channel leaves it. The first
/// channel is
/// opened when the section is first shown, then the one chosen
/// last this launch. Each part is drawn again only for what touched it: the side panel for the person
/// and their channels, the threads for them too and, with the header's members, for the channel's
/// list, the header's word for the connection (and the side panel while it shows a channel being
/// created, which goes once the store no longer asks), the row chosen for the open thread, the thread
/// for its own changes (``ThreadPane/changed(_:)``), the board, while it shows, for its own and
/// for the names and states its cards say, and the inbox, while it shows, for its own and for the
/// channels its rows name; an agent's words draw its speaking line alone.
/// Terminals: this Mac's terminals (``TerminalsView``), the chosen one filling the canvas, listed in Terminals' side panel; they stay
/// attached while another place shows. They need no sign-in: signed out (``signedOut``), the rail offers Terminals alone, and the
/// card shows the welcome (``welcome``), with no side panel, while Terminals is not chosen. With no channel of the person's, one empty state across the
/// canvas offers Create a channel. The side panel's New Thread writes a new thread in the thread's place, the threads shown, and opens it once the channel holds it; the row of one not started yet
/// writes it there again, and offers Ask Again while it may be started, or Discard once it was not;
/// New Channel, at the side panel's head, asks for a channel's name (``NewChannelSheet``), and opens the
/// channel the server made once the person's channels hold it. Add People, at the end of the header's
/// members, asks who to add to the channel shown (``AddPeopleSheet``), which ends when another channel
/// is chosen or its channel is no longer the person's.
/// The rows' times, the threads' and the inbox's, are said again every ``Look/Timing/ages`` while the section is shown and in its
/// window, its window on screen. Its three columns are laid by arithmetic (``columns(_:sidebar:threads:wants:)``), so the threads and
/// the thread keep their least widths at the window's least size; the side panel and the threads are each resized by the divider on
/// their trailing edge (``PaneDivider``), to widths this person keeps on this Mac. While the thread's Terminal fills the canvas
/// (``ThreadPane/expanded``) the thread stands over all of it right of the side panel, the channel's header and the threads hidden
/// under it, until it gives the canvas back or the thread is left.
@MainActor
public final class ChannelsView: NSView {
    /// The threads column: never under 260 pt; 400 pt until the person drags it, so its header keeps the connection's room beside a
    /// short name whole; never over 600 pt.
    package static let threadsWidth = PaneWidth(least: 260, standard: 400, most: 600)
    /// The defaults key the threads' width is remembered under.
    static let threadsRemembered = "channels.threads.width"
    /// The least the section is laid in: the sidebar's, the threads' and the thread's leasts, so the channels stay in reach.
    package static let least = SidePanel.width.least + threadsWidth.least + ThreadPane.least
    static let chooseAThread = "Choose a thread"
    /// The widest an empty state stands in a place: a card's width.
    package static let cardWidth = 440.0

    /// How many times each part was drawn: what a test holds a change's reach to.
    package struct Draws: Equatable {
        var panels = 0, threads = 0, header = 0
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
            environment.store = store
            inbox.store = store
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

    /// What it shows may have changed (``place``), or the count its Inbox says: told after every change of the store and every
    /// choice, once it has settled.
    var onPlace: @MainActor () -> Void = {}
    /// Sign In Again pressed where the server ended the store's sign-in.
    var onSignInAgain: @MainActor () -> Void = {}
    /// The time the rows' times are said as of.
    var now: @MainActor () -> Date = { Date() } {
        didSet {
            pane.now = now
            environment.now = now
            inbox.now = now
        }
    }

    var look: Look {
        didSet { relook() }
    }

    /// Home's side panel and Terminals'.
    package let homePanel: HomePanel
    package let terminalsPanel: TerminalsPanel
    package private(set) var header: ChannelHeader?
    private var head: Head?
    package let threads: ThreadsPane
    package let pane: ThreadPane
    package let board: BoardPane
    package let environment: EnvironmentPane
    package let inbox: InboxPane
    /// The dividers on the side panel's trailing edge and the threads'.
    package let sidebarDivider: PaneDivider
    package let threadsDivider: PaneDivider
    /// The threads' width as the person dragged it.
    package private(set) var threadsChosen: Double
    package let terminals: TerminalsView
    /// The destination chosen on the rail: Home at first.
    package private(set) var destination = Destination.home
    /// The Inbox is chosen, and shows in place of the channel while the section does.
    package var inboxChosen: Bool {
        destination == .inbox
    }

    /// Terminals is chosen, and shows in place of the channel, its terminals listed in its side panel.
    package var terminalsChosen: Bool {
        destination == .terminals
    }
    /// The one empty state across the canvas while the person has no channel and a channel's place shows.
    package private(set) var noChannels: EmptyState?

    /// The signed-out welcome, which the canvas shows while no one is signed in and Terminals is not chosen.
    package var welcome: NSView? {
        didSet {
            oldValue?.removeFromSuperview()
            guard let welcome else { return }
            welcome.isHidden = !welcomes
            addSubview(welcome, positioned: .below, relativeTo: sidebarDivider)
            needsLayout = true
        }
    }

    /// No one is signed in, and no held session is being checked: the side panel offers Terminals alone, and the canvas shows the
    /// welcome until Terminals is chosen. Signing out leaves Terminals for the welcome; the terminals stay attached.
    package var signedOut = false {
        didSet {
            guard signedOut != oldValue else { return }
            if signedOut {
                made = nil
                destination = .home
            }
            showThePart()
            drawPanels()
            onPlace()
        }
    }

    /// Whether the welcome shows in the canvas.
    package var welcomes: Bool {
        signedOut && !terminalsChosen
    }

    /// Whether the Inbox, Terminals or the welcome shows in the channel's place.
    private var elsewhere: Bool {
        inboxChosen || terminalsChosen || welcomes
    }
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

    init(look: Look, mono: LabelFont, titleFont: TitleFont, terminals: TerminalsView, defaults: UserDefaults) {
        self.look = look
        self.mono = mono
        self.titleFont = titleFont
        homePanel = HomePanel(look: look, mono: mono, defaults: defaults)
        terminalsPanel = TerminalsPanel(look: look, mono: mono, defaults: defaults)
        threads = ThreadsPane(look: look, mono: mono, titleFont: titleFont)
        pane = ThreadPane(look: look, mono: mono, titleFont: titleFont, defaults: defaults)
        let threadsRemembered = RememberedWidth(key: Self.threadsRemembered, span: Self.threadsWidth, defaults: defaults)
        threadsChosen = threadsRemembered.width
        threadsDivider = PaneDivider(threadsRemembered, edge: .trailing, lined: false, label: ThreadWords.width(of: ThreadWords.threads), look: look)
        sidebarDivider = PaneDivider(
            RememberedWidth(key: SidePanel.remembered, span: SidePanel.span, defaults: defaults), edge: .trailing, lined: false, label: ThreadWords.width(of: ThreadWords.sidebar), look: look
        )
        board = BoardPane(look: look, titleFont: titleFont)
        environment = EnvironmentPane(look: look, mono: mono, titleFont: titleFont)
        inbox = InboxPane(look: look, mono: mono, titleFont: titleFont)
        self.terminals = terminals
        super.init(frame: .zero)
        pane.clipsToBounds = true
        board.isHidden = true
        environment.isHidden = true
        inbox.isHidden = true
        terminals.isHidden = true
        for view in [homePanel, terminalsPanel, threads, pane, board, environment, inbox, terminals, sidebarDivider, threadsDivider] as [NSView] {
            addSubview(view)
        }
        sidebarDivider.width = { [weak self] in self.map { Double($0.homePanel.chosenWidth) } ?? 0 }
        sidebarDivider.onResize = { [weak self] width in [self?.homePanel, self?.terminalsPanel].forEach { $0?.resize(to: width) } }
        threadsDivider.width = { [weak self] in self.map { Double($0.threads.frame.width) } ?? 0 }
        threadsDivider.onResize = { [weak self] width in
            self?.threadsChosen = width
            self?.needsLayout = true
        }
        pane.onExpanded = { [weak self] in
            self?.showExpansion()
            self?.needsLayout = true
        }
        board.onOpen = { [weak self] id in
            guard let self else { return }
            leaving(unless: store?.openThread == id) { [weak self] in self?.openFromTheBoard(id) }
        }
        inbox.onOpen = { [weak self] channel, thread in
            guard let self else { return }
            leaving(unless: store?.openThread == thread) { [weak self] in self?.openFromTheInbox(channel: channel, thread: thread) }
        }
        homePanel.onChoose = { [weak self] id in
            guard let self else { return }
            leaving(unless: id == chosen, { [weak self] in
                self?.made = nil
                self?.choose(id)
            }, otherwise: { [weak self] in self?.drawPanels() })
        }
        terminalsPanel.onTerminal = { [weak self] session, byKeys in
            self?.showTerminals(givingKeys: !byKeys)
            self?.terminals.choose(session, givingKeys: !byKeys)
        }
        terminalsPanel.onClose = { [weak self] session in self?.terminals.close(session) }
        terminalsPanel.onNewTerminal = { [weak self] in self?.newTerminal() }
        homePanel.onCompose = { [weak self] in self?.newThread() }
        homePanel.onNewChannel = { [weak self] in self?.askNewChannel() }
        terminals.onChange = { [weak self] in
            guard let self else { return }
            drawPanels()
            onPlace()
        }
        threads.onChoose = { [weak self] key in
            guard let self else { return }
            let stays = if case let .thread(id) = key { id == store?.openThread && pane.starting == nil } else { false }
            leaving(unless: stays, { [weak self] in self?.open(key) }, otherwise: { [weak self] in
                guard let self else { return }
                threads.choose(chosenRow)
            })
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

    /// The section shown: its channel opened, and its rows' times said again while it shows, its window on screen. A
    /// timer whose section is gone ends at its next tick.
    func shown() {
        openTheMade()
        openTheChosen()
        drawThreads()
        pane.cameIntoSight()
        if !offScreen { tellAges() }
    }

    /// The rows' times said again every ``Look/Timing/ages``.
    private func tellAges() {
        ages = Timer.scheduledTimer(withTimeInterval: Look.Timing.ages, repeats: true) { [weak self] timer in
            guard let self else { return timer.invalidate() }
            MainActor.assumeIsolated {
                self.drawThreads()
                if self.inboxShows { self.inbox.show() }
            }
        }
    }

    /// Its window becoming key, which the thread is read in; watched only while it is in a window.
    package private(set) var keyWatch: (any NSObjectProtocol)?
    /// Its window is off screen (closed, which only hides it; in the Dock; the app hidden), which hides none of its views.
    package private(set) var offScreen = false

    /// Its window off screen, or back (`away` false): off screen, the board, the Environment and the inbox are let go, as hidden,
    /// the rows' times and the build card's time no longer said; back, each is opened again where it shows and the times said, as
    /// when the section shows. The Environment's edit session, whose terminal stays attached as every terminal does, keeps the
    /// Environment held, so it stands on its return as it was; the thread and its Files, and a file's unsaved text, are untouched.
    func away(_ away: Bool) {
        guard away != offScreen else { return }
        offScreen = away
        environment.page.buildCard.away = away
        if away {
            ages = nil
            store?.closeBoard()
            if environment.edit.session == nil { store?.closeEnvironment() }
            store?.closeInbox()
        } else if !isHiddenOrHasHiddenAncestor {
            showThePart()
            drawThreads()
            pane.cameIntoSight()
            if window != nil { tellAges() }
        }
    }

    override public func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { ages = nil }
        if let keyWatch { NotificationCenter.default.removeObserver(keyWatch) }
        keyWatch = window.map { window in
            NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { self?.pane.cameIntoSight() }
            }
        }
    }

    /// The channel's members the board last named its cards' people by, and the Environment its people by: a change of a channel's
    /// list touches either only when it changes them, not at every thread's change.
    private var boardNamed: [Member]?
    private var environmentNamed: [Member]?

    /// Whether the board shows: chosen, in a section shown, its window on screen.
    private var boardShows: Bool {
        !elsewhere && part == .board && !isHiddenOrHasHiddenAncestor && !offScreen
    }

    /// Whether the Environment shows: chosen, in a section shown, its window on screen.
    private var environmentShows: Bool {
        !elsewhere && part == .environment && !isHiddenOrHasHiddenAncestor && !offScreen
    }

    /// Whether the inbox shows: chosen, in a section shown, its window on screen.
    private var inboxShows: Bool {
        inboxChosen && !isHiddenOrHasHiddenAncestor && !offScreen
    }

    /// Hidden, the section lets the board, the Environment and the inbox go: the store holds each open only while it shows, and
    /// showing the section again opens it.
    override public func viewDidHide() {
        super.viewDidHide()
        ages = nil
        store?.closeBoard()
        store?.closeEnvironment()
        store?.closeInbox()
    }

    /// What a change of the store's touched, drawn again. The person's read touches the threads'
    /// place too (its failure, no channel, the channel chosen), drawn here unless opening the
    /// chosen channel just drew it.
    package func changed(_ changed: SessionStore.Changed) {
        if !changed.isDisjoint(with: [.me, .connection]) {
            homePanel.newChannel.isEnabled = store?.asks == true
            newChannel?.show()
        }
        if changed.contains(.me) { openTheMade() }
        if !changed.isDisjoint(with: [.me, .connection]) { sayNoChannels() }
        if changed.contains(.me) || changed.contains(.connection) && homePanel.rows.contains(where: { $0.row.pending }) {
            drawPanels()
        }
        let opened = changed.contains(.me) && openTheChosen()
        if let reopen, let store, let person = store.me?.person.id {
            self.reopen = nil
            if person == reopen.person { store.open(thread: reopen.thread) }
        } else if let store, store.me != nil, store.openThread == nil, let thread = pane.keptToReopen() {
            store.open(thread: thread)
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
        if environmentShows, !changed.isDisjoint(with: [.environment, .me, .connection]) || changed.contains(.threads) && named != environmentNamed {
            environmentNamed = named
            if let store, store.asks, store.environment == nil { showThePart() } else { environment.show() }
        }
        if inboxShows, !changed.isDisjoint(with: [.inbox, .me, .connection]) {
            if let store, store.asks, store.inbox == nil { showThePart() } else { inbox.show() }
        }
        if let addPeople, !changed.isDisjoint(with: [.me, .threads, .connection]) {
            if addPeople.channel == chosen { addPeople.show() } else { addPeople.withdraw() }
        }
        onPlace()
    }

    /// A row of the threads chosen: its thread opened in place of the one shown, or the new thread it holds written again.
    private func open(_ key: ThreadRowFacts.Key) {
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

    /// `go`, which lets go of the thread shown, once its Files' unsaved file is saved or discarded, at once with none or `unless`
    /// it keeps the thread; `otherwise`, the person kept the file, puts back what their click chose.
    private func leaving(unless stays: Bool, _ go: @escaping @MainActor () -> Void, otherwise: @escaping @MainActor () -> Void = {}) {
        guard !stays else { return go() }
        guard !askingToLeave else { return otherwise() }
        askToLeave(then: go, otherwise: otherwise)
    }

    /// The thread's unsaved file asked about (``ThreadPane/askToLeave(then:otherwise:)``) where the person sees it: the inbox, the
    /// board or the Environment shown in the thread's place gives way to the channel's threads while it asks, and is shown again,
    /// the keys where they were, when the person keeps the file (`otherwise`); the Environment, kept behind, stands as it was, its
    /// edit session and sheets with it, and is let go only when the person goes on. `then` once the file is saved or discarded, at
    /// once with none. A kept file shown to no one is asked about where it stands.
    func askToLeave(then go: @escaping @MainActor () -> Void, otherwise: @escaping @MainActor () -> Void) {
        askingToLeave = true
        let before = (inbox: inboxChosen, terminals: terminalsChosen, part: part), held = window.flatMap { KeyHolder.of($0.firstResponder) as? NSView }
        let reveals = pane.unsavedFile != nil && (pane.kept == nil || pane.keptShows) && (before.inbox || before.terminals || before.part != .threads)
        environment.keptBehind = reveals && !before.inbox && !before.terminals && before.part == .environment
        if reveals { show(inbox: false, part: .threads) }
        pane.askToLeave(then: { [weak self] in
            guard let self else { return go() }
            askingToLeave = false
            if environment.keptBehind {
                environment.keptBehind = false
                showThePart()
            }
            go()
        }, otherwise: { [weak self] in
            guard let self else { return otherwise() }
            askingToLeave = false
            if reveals {
                if before.terminals { showTerminals() } else { show(inbox: before.inbox, part: before.part) }
                environment.keptBehind = false
                if let held, held.window === window, !held.isHiddenOrHasHiddenAncestor { window?.makeFirstResponder(held) } else { giveKeys() }
            }
            otherwise()
        })
    }

    /// The thread's unsaved file is being asked about: another leaving meanwhile is the person's Cancel. Told as a change of
    /// place, so the band's Back and Forward are off while it asks.
    private(set) var askingToLeave = false {
        didSet { if askingToLeave != oldValue { onPlace() } }
    }

    /// The inbox, or the chosen channel's view `part`, shown in place of what shows, the thread kept: what a question about the
    /// thread's file shows it by, and puts back.
    private func show(inbox: Bool, part: ChannelPart) {
        guard let chosen else { return }
        destination = inbox ? .inbox : .home
        parts[chosen] = part == .threads ? nil : part
        header?.parts?.chosen = part
        showThePart()
        drawPanels()
        drawHeader()
        if !inbox, part == .threads {
            drawThreads()
            pane.cameIntoSight()
        }
        onPlace()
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
        drawPanels()
        return true
    }

    /// The view chosen for the channel shown, its threads at first.
    package var part: ChannelPart {
        chosen.flatMap { parts[$0] } ?? .threads
    }

    /// Where the section is: Terminals and its terminal chosen, the inbox, or the chosen channel, its view and, in its threads, the
    /// thread open; nil while no channel is chosen or the welcome shows.
    package var place: WindowPlace? {
        if terminalsChosen { return .terminals(terminals.model.chosen) }
        if welcomes { return nil }
        if inboxChosen { return .inbox }
        return chosen.map { WindowPlace.channel($0, part: part, open: store?.openThread) }
    }

    /// The inbox while it is chosen, else the chosen channel's header and view shown, and the destination's side panel alone, a
    /// panel put away giving the keys it held to what shows, as nothing hidden holds them: the board, the Environment and the inbox each
    /// held open in the store while it shows (chosen, in a section shown, its window on screen), and let go otherwise; the Environment
    /// also while its edit session stands off screen (``away(_:)``). The inbox is opened only once the store has read the person: its
    /// first read of them reads the open inbox again, so one opened before it, as a sign-in lands on the Inbox, would be read twice.
    private func showThePart() {
        let onBoard = !elsewhere && part == .board, onEnvironment = !elsewhere && part == .environment
        pane.isHidden = onBoard || onEnvironment || elsewhere
        showExpansion()
        board.isHidden = !onBoard
        environment.isHidden = !onEnvironment
        inbox.isHidden = !inboxChosen
        terminals.isHidden = !terminalsChosen
        welcome?.isHidden = !welcomes
        let held = window.flatMap { KeyHolder.of($0.firstResponder) as? NSView }
        for panel in [homePanel, terminalsPanel] as [SidePanel] {
            panel.isHidden = panel !== sidePanel || tucked
            guard panel.isHidden, held?.isDescendant(of: panel) == true else { continue }
            if welcomes { window?.makeFirstResponder(nil) } else { giveKeys() }
        }
        needsLayout = true
        sayNoChannels()
        board.channel = onBoard ? chosen : nil
        if !environment.keptBehind { environment.channel = onEnvironment ? chosen : nil }
        guard let store else { return }
        let shows = !isHiddenOrHasHiddenAncestor && !offScreen
        if onBoard, shows, let chosen, store.board?.channel != chosen {
            store.open(board: chosen)
        } else if !(onBoard && shows), store.board != nil {
            store.closeBoard()
        }
        if onEnvironment, shows, let chosen, store.environment?.channel != chosen {
            store.open(environment: chosen)
        } else if !(onEnvironment && (shows || environment.edit.session != nil)), !environment.keptBehind, store.environment != nil {
            store.closeEnvironment()
        }
        if inboxChosen, shows, store.inbox == nil, store.me != nil {
            store.openInbox()
        } else if !(inboxChosen && shows), store.inbox != nil {
            store.closeInbox()
        }
        if onBoard { board.show() }
        if onEnvironment { environment.show() }
        if inboxChosen { inbox.show() }
    }

    /// The thread's Terminal fills the canvas (``ThreadPane/expanded``) while the threads show: the channel's header and the threads
    /// hidden under it, as they are while the inbox, the board or the Environment shows.
    private var expanded: Bool {
        pane.expanded && !elsewhere && part == .threads
    }

    /// The channel's header, the threads and their divider shown as the part chosen and the thread's Terminal leave them.
    private func showExpansion() {
        let onBoard = !elsewhere && part == .board, onEnvironment = !elsewhere && part == .environment
        header?.isHidden = elsewhere || expanded
        threads.isHidden = onBoard || onEnvironment || elsewhere || expanded
        threadsDivider.isHidden = threads.isHidden
    }

    /// `destination` chosen on the rail: the one place that says what each shows (``showHome()``, ``showInbox(movingKeys:)``,
    /// ``showTerminals(givingKeys:)``).
    package func show(_ destination: Destination) {
        switch destination {
        case .home: showHome()
        case .inbox: showInbox()
        case .terminals: showTerminals()
        }
    }

    /// Home chosen: the channel chosen shown again as it was left, its thread kept, in place of the Inbox or Terminals; with no
    /// channel, the one empty state that offers one.
    package func showHome() {
        guard !signedOut, destination != .home else { return }
        if let chosen { return choose(chosen) }
        destination = .home
        showThePart()
        drawPanels()
        onPlace()
    }

    /// The Inbox chosen, as View ▸ Show Inbox and the rail choose it: shown in place of the channel, the keys going to it where they
    /// were held in what it hides, unless not `movingKeys` (a landing). A channel just made no longer pulls the person out of the
    /// inbox.
    package func showInbox(movingKeys: Bool = true) {
        guard !inboxChosen, !signedOut else { return }
        let moves = movingKeys && keysInThePlace
        made = nil
        destination = .inbox
        showThePart()
        drawPanels()
        if moves { giveKeys() }
        onPlace()
    }

    /// The view `part` chosen on the header's switch for the channel shown.
    private func choose(part: ChannelPart) {
        guard let chosen, part != self.part else { return }
        let moves = keysInThePlace
        parts[chosen] = part == .threads ? nil : part
        header?.parts?.chosen = part
        showThePart()
        drawHeader()
        if part == .threads {
            drawThreads()
            pane.cameIntoSight()
        }
        if moves { giveKeys() }
        onPlace()
    }

    /// Whether the keys are held in what shows in the channel's place (its threads and thread, its board, its Environment, the inbox),
    /// or by no view
    /// of the window: they then go to what shows there next (``giveKeys()``). Held elsewhere (the side panel), they stay.
    private var keysInThePlace: Bool {
        guard let window else { return false }
        guard let holder = KeyHolder.of(window.firstResponder) as? NSView else { return true }
        return [threads, pane, board, environment, inbox, terminals].contains { !$0.isHidden && holder.isDescendant(of: $0) }
    }

    /// The keys given to what shows in the channel's place now: the inbox's list, or the threads' list; no view while the board or
    /// the Environment shows, which take none.
    private func giveKeys() {
        if terminalsChosen { return terminals.shown() }
        if welcomes { return }
        window?.makeFirstResponder(inboxChosen ? inbox.inbox.list : part == .threads ? threads.list : nil)
    }

    /// The view `part` chosen as a click on the header's switch chooses it: whether it shows now.
    package func pick(_ part: ChannelPart) -> Bool {
        guard let parts = header?.parts, let at = ChannelPart.allCases.firstIndex(of: part), let now = ChannelPart.allCases.firstIndex(of: self.part) else { return false }
        parts.step(at - now)
        return self.part == part
    }

    /// A card of the board clicked: its thread opened, then the threads shown, where the switch goes back to the board, the keys
    /// given to them; the thread shown before is let go first, so it is never seen again on the way and marked read.
    private func openFromTheBoard(_ id: String) {
        if store?.openThread != id {
            pane.clear()
            store?.open(thread: id)
        }
        choose(part: .threads)
        giveKeys()
    }

    /// An item of the inbox clicked: its thread opened, then its channel's threads shown in place of the inbox, where the rail's Inbox
    /// goes back to it, the keys given to them; the thread shown before is let go first, so it is never seen again on the way and
    /// marked read.
    private func openFromTheInbox(channel: String, thread: String) {
        made = nil
        destination = .home
        if store?.openThread != thread {
            pane.clear()
            store?.open(thread: thread)
        }
        chosen = channel
        parts[channel] = nil
        if !openTheChosen() { drawThreads() }
        drawPanels()
        drawHeader()
        threads.choose(chosenRow)
        pane.cameIntoSight()
        giveKeys()
        onPlace()
    }

    /// Channel `id` chosen in Home's panel, or Home on the rail: opened, unless it is open, in place of the inbox, the keys left with
    /// the panel its click gives them to; the thread shown is let go when another channel is chosen, its read answered or not.
    private func choose(_ id: String) {
        let before = chosen, wasInbox = elsewhere
        destination = .home
        chosen = id
        if case let .composing(channel, _) = pane.showing, channel != id { pane.clear() }
        if let store, store.openThread != nil, id != before || store.thread.map({ $0.channelID != id }) == true {
            pane.clear()
            store.closeThread()
        }
        let opened = openTheChosen()
        if wasInbox, !opened {
            drawPanels()
            drawThreads()
            pane.cameIntoSight()
        }
        onPlace()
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

    /// The channel the person made chosen, while their channels hold it and it is not: once the thread's unsaved file is saved or
    /// discarded; kept, the channel is not chosen. Not while the section is hidden, where its question would stand over another
    /// section, nor while a question is already up: it waits, the channel still to be chosen, until the section shows or the
    /// person's channels are read again.
    private func openTheMade() {
        guard let made, chosen != made, store?.me?.channels.contains(where: { $0.id == made }) == true, !isHiddenOrHasHiddenAncestor, !askingToLeave else { return }
        leaving(unless: false, { [weak self] in
            guard let self, self.made == made else { return }
            choose(made)
        }, otherwise: { [weak self] in self?.made = nil })
    }

    /// The side panel a destination lays beside its main surface: Home's, Terminals'; none for the Inbox, nor while the welcome shows.
    package func panel(of destination: Destination) -> SidePanel? {
        guard destination.hasSidePanel, !welcomes else { return nil }
        return destination == .terminals ? terminalsPanel : homePanel
    }

    /// The side panel of the destination chosen, nil where it lays none.
    package var sidePanel: SidePanel? {
        panel(of: destination)
    }

    /// Each panel's rows drawn as they are now, the row of what shows chosen: Terminals' only while it shows, as this Mac's name is
    /// asked of the system each time.
    private func drawPanels() {
        draws.panels += 1
        homePanel.show(store?.sidebar() ?? [], chosen: chosen)
        if terminalsChosen { terminalsPanel.show(mac: TerminalsWords.mac, terminals.rows, chosen: terminals.model.chosen) }
        showCompose()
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
                    onPart: { [weak self] part in self?.choose(part: part) }
                )
                made.members.onAddPeople = { [weak self] in self?.askAddPeople() }
                made.userInterfaceLayoutDirection = userInterfaceLayoutDirection
                made.isHidden = elsewhere || expanded
                addSubview(made, positioned: .below, relativeTo: sidebarDivider)
                return made
            }
        } else if let head {
            header?.members.members = head.members
            header?.connection = head.connection
            header?.parts?.chosen = head.part
            header?.needsLayout = true
        }
        header?.members.adds = head?.adds == true
        showCompose()
        self.head = head
        needsLayout = true
    }

    /// Terminals chosen in the side panel, or by View ▸ Show Terminals: shown in place of the channel, its terminals listed, the
    /// chosen one taking the keys unless not `givingKeys` (its row reached by the arrow keys, which stay with the list); the thread
    /// kept behind as the inbox keeps it.
    package func showTerminals(givingKeys: Bool = true) {
        if !terminalsChosen {
            made = nil
            destination = .terminals
            showThePart()
            onPlace()
        }
        drawPanels()
        if givingKeys { terminals.shown() }
    }

    /// Signed out, the welcome shown in place of Terminals: the user menu's Sign In.
    package func showWelcome() {
        guard signedOut, terminalsChosen else { return }
        destination = .home
        showThePart()
        drawPanels()
        onPlace()
    }

    /// New terminal, from Terminals' side panel or the File menu: Terminals shown, a terminal opened in it.
    package func newTerminal() {
        showTerminals()
        terminals.newTerminal()
    }

    /// Home's New Thread: on while a channel shows that a thread can be written in, else off, saying why.
    private func showCompose() {
        let compose = homePanel.compose
        let why: String? = if store?.asks != true { "Sail is not reaching your control plane." } else if chosen == nil { "Choose a channel first." } else { nil }
        compose.isEnabled = why == nil
        compose.why = why
        compose.tip = why ?? ChannelWords.newThread
    }

    /// The one empty state across the canvas while the person, read, has no channel and a channel's place shows; none otherwise.
    private func sayNoChannels() {
        let none = store?.me.map(\.channels.isEmpty) == true && !elsewhere
        threads.isHidden = threads.isHidden || none
        pane.isHidden = pane.isHidden || none
        threadsDivider.isHidden = threads.isHidden
        guard none != (noChannels != nil) else { return }
        noChannels?.removeFromSuperview()
        noChannels = nil
        guard none else { return needsLayout = true }
        let create = SailButton(ChannelWords.createAChannel, kind: .primary, look: look, target: self, action: #selector(createAChannel(_:)))
        let state = EmptyState(icon: .channel, title: ChannelWords.noChannels, body: ChannelWords.noChannelsBody, actions: [create], look: look, titleFont: titleFont)
        state.userInterfaceLayoutDirection = userInterfaceLayoutDirection
        addSubview(state, positioned: .below, relativeTo: sidebarDivider)
        noChannels = state
        needsLayout = true
    }

    @objc private func createAChannel(_: Any?) {
        askNewChannel()
    }

    /// New Thread: a new thread written in the thread's place, the threads shown.
    private func newThread() {
        leaving(unless: false, { [weak self] in self?.writeNewThread() })
    }

    /// A new thread written in the thread's place, the threads shown.
    private func writeNewThread() {
        guard let chosen else { return }
        if elsewhere { show(inbox: false, part: .threads) } else { choose(part: .threads) }
        pane.compose(in: chosen)
        store?.closeThread()
        threads.choose(chosenRow)
        onPlace()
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
        homePanel.look = look
        terminalsPanel.look = look
        sidebarDivider.look = look
        threadsDivider.look = look
        header?.look = look
        threads.look = look
        pane.look = look
        board.look = look
        environment.look = look
        inbox.look = look
        terminals.look = look
        noChannels?.look = look
        needsDisplay = true
    }

    /// The three columns' widths in a card `width` wide: the sidebar as chosen, the threads as the person dragged them (`threads`),
    /// the thread the rest; narrower, the sidebar gives way first, down to its least at the section's least (``least``, which the
    /// window's own least keeps the card at), then the threads down to theirs, so the threads and the thread keep their least widths.
    /// While the thread has drawers open, the threads give way down to their least for the first room the thread `wants` for them to
    /// stand beside its conversation that their giving way makes (``ThreadDrawers/wants(_:)``: all of them, then the one opened last),
    /// and keep their width where even that leaves too little, the drawer then standing in the conversation's place. Where the
    /// drawers stand follows from these widths alone (``ThreadDrawers/laid(width:open:chosen:)``): the thread asks nothing of the
    /// columns but which drawers are open.
    package static func columns(_ width: Double, sidebar chosen: Double, threads wanted: Double = threadsWidth.standard, wants: [Double] = []) -> (sidebar: Double, threads: Double, rest: Double) {
        let sidebar = min(chosen, max(width - threadsWidth.least - ThreadPane.least, 0))
        let room = width - sidebar
        var threads = min(room, max(threadsWidth.least, min(threadsWidth.clamped(wanted), room - ThreadPane.least)))
        for want in wants {
            if room - threads >= want { break }
            if room - threadsWidth.least >= want {
                threads = max(threadsWidth.least, room - want)
                break
            }
        }
        return (sidebar, threads, room - threads)
    }

    /// `state` centred in `place`, as wide as a card and no wider than the place less its sides.
    package static func centre(_ state: EmptyState, in place: NSRect) {
        state.centre(in: place, widest: cardWidth)
    }

    /// The side panel put away by ⌘\ or the band's toggle, whichever destination's shows, kept while the app runs; what is beside
    /// it then takes its room.
    package private(set) var tucked = false

    /// ⌘\: the side panel hidden, or shown again, the keys it held given to what shows beside it.
    func toggleSidebar() {
        tucked.toggle()
        showThePart()
        onPlace()
    }

    /// Goes to channel `id`, its view `part` and, in its threads, `thread`, by the paths a click
    /// takes, once the thread shown lets go (its Files' unsaved file saved or discarded, as any click
    /// that leaves it asks; kept, nothing moves and `kept` is told): the sidebar's row (the inbox left, the thread of
    /// another channel let go), the header's switch, then the threads' row (the thread shown before let
    /// go first); no thread, the one open let go as another channel's choice lets it go.
    package func go(to id: String, part: ChannelPart, thread: String?, otherwise kept: @escaping @MainActor () -> Void = {}) {
        leaving(unless: keeps(id, part: part, thread: thread), { [weak self] in self?.goNow(to: id, part: part, thread: thread) }, otherwise: { [weak self] in
            self?.drawPanels()
            kept()
        })
    }

    /// Whether going to channel `id`, its view `part` and `thread` keeps what the thread's pane holds, as ``goNow(to:part:thread:)``
    /// leaves it: the thread open stays open where it is of channel `id`, the one chosen, and `part` is not the threads or `thread` is
    /// it, the inbox left or not; with no thread open, a kept file or a new thread written stays only in the channel chosen, where
    /// no other thread is opened over it.
    private func keeps(_ id: String, part: ChannelPart, thread: String?) -> Bool {
        guard let open = store?.openThread else {
            return pane.kept == nil && pane.starting == nil || id == chosen && (part != .threads || thread == nil)
        }
        return id == chosen && store?.thread.map({ $0.channelID == id }) != false && (part != .threads || thread == open)
    }

    private func goNow(to id: String, part: ChannelPart, thread: String?) {
        if elsewhere || chosen != id {
            made = nil
            choose(id)
        }
        if part != self.part { choose(part: part) }
        if part == .threads, let thread {
            if store?.openThread != thread { open(.thread(thread)) }
        } else if part == .threads, store?.openThread != nil {
            pane.clear()
            store?.closeThread()
            threads.choose(chosenRow)
        }
        onPlace()
    }

    /// The columns as ``columns(_:sidebar:threads:wants:)`` lays them, the side panel of the destination first, where it has one and
    /// it is not put away; the header over the threads and the thread; the thread over all of the card right of the side panel while
    /// its Terminal fills it; each divider centred on the hairline its column draws down its trailing edge, the panel's none while
    /// none shows.
    override public func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        let height = Double(bounds.height)
        let panel = tucked ? nil : sidePanel
        let widths = Self.columns(Double(bounds.width), sidebar: panel?.chosenWidth ?? 0, threads: threadsChosen, wants: ThreadDrawers.wants(pane.drawers))
        let top = ChannelHeaderMeasure.height, under = max(height - top, 0), canvas = widths.threads + widths.rest
        for side in [homePanel, terminalsPanel] as [SidePanel] {
            side.frame = reading(NSRect(x: 0, y: 0, width: widths.sidebar, height: height))
        }
        header?.frame = reading(NSRect(x: widths.sidebar, y: 0, width: canvas, height: top))
        threads.frame = reading(NSRect(x: widths.sidebar, y: top, width: widths.threads, height: under))
        pane.frame = reading(expanded ? NSRect(x: widths.sidebar, y: 0, width: canvas, height: height) : NSRect(x: widths.sidebar + widths.threads, y: top, width: widths.rest, height: under))
        board.frame = reading(NSRect(x: widths.sidebar, y: top, width: canvas, height: under))
        environment.frame = board.frame
        inbox.frame = reading(NSRect(x: widths.sidebar, y: 0, width: canvas, height: height))
        terminals.frame = inbox.frame
        welcome?.frame = inbox.frame
        if let noChannels { ChannelsView.centre(noChannels, in: inbox.frame) }
        sidebarDivider.isHidden = panel == nil
        sidebarDivider.frame = reading(PaneDivider.strip(at: widths.sidebar - Look.hairline / 2, height: height))
        threadsDivider.frame = reading(PaneDivider.strip(at: widths.sidebar + widths.threads - Look.hairline / 2, height: under).offsetBy(dx: 0, dy: top))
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
