import AppKit
import SailAPI
import SailControls
import SailLook
import SailPanels
import SailSession
import SwiftUI

/// The card's main surface beside the side panel, live from the app's ``SessionStore``: the place chosen for the destination the
/// rail chose (``ShellModel/destination``), and the rows of its side panel (``channelsPanel``, ``terminalsPanel``), which the
/// SwiftUI shell draws. A channel: its header (``ChannelHeader``),
/// whose room is kept whatever it shows so nothing under it moves, over the channel's view its switch
/// chose: the thread chosen (``ThreadPane``), whose row is nested under its channel in the side panel, and which says to choose one
/// while none is; its board (``BoardPane``); or its Environment (``EnvironmentPane``).
/// The store holds the board and the Environment open only while each shows. Each channel's view is the one chosen for it last this launch, its threads
/// at first. Clicking a card opens its thread, where the switch goes back to the
/// board. A board or an Environment the store let go (its read refused after a break) is opened again while it shows, its first
/// read then saying why. Each is let go while the section is hidden or its window is off screen (``away(_:)``), and opened again when it shows. The Inbox, chosen on
/// the rail, lists the person's inbox in its side panel (``inboxPanel``), held open in the store as the board is, while it shows; an
/// item chosen there shows its thread in the main surface, the thread's pane over all of it, the Inbox still chosen; with none open,
/// the main surface says the inbox is empty or to choose an item. Tasks, chosen on the rail, lays no side panel: the board of every
/// channel (``TasksBoard``, SwiftUI, hosted here as the other places' panes are) takes the whole card, held open in the store as a
/// channel's board is while it shows; empty, or its first read failed, the main surface says so in its place; a card chosen opens its
/// thread in its channel, as a jump there does. Configure, at the rail's foot, lists its pages in its side panel (``configure``) and
/// shows the page chosen across the main surface (``ConfigureSurface``, SwiftUI, hosted as Tasks' board is), each read as it shows.
/// The first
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
/// The inbox's rows' times are said again every ``Look/Timing/ages`` while the section is shown and in its window, its window on screen. The header stands over the view chosen, across the main surface. While the thread's Terminal fills
/// the canvas (``ThreadPane/expanded``) the thread stands over all of it, the channel's header hidden under it, until it gives the
/// canvas back or the thread is left.
@MainActor
public final class ChannelsView: NSView {
    /// The least the main surface is laid in: the thread's least.
    package static let least = ThreadPane.least
    static let chooseAThread = "Choose a thread"
    /// The widest an empty state stands in a place: a card's width.
    package static let cardWidth = 440.0

    /// How many times each part was drawn: what a test holds a change's reach to.
    package struct Draws: Equatable {
        var panels = 0, header = 0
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
            configureQuestion?.withdraw()
            made = nil
            reopen = oldValue.flatMap { old in old.openThread.map { (person: old.me?.person.id, thread: $0) } }
            store?.onChange = { [weak self] changed in self?.changed(changed) }
            pane.clear()
            terminals.endCloud()
            pane.store = store
            for machine in [terminals.machine, pane.machine] {
                machine?.panes.endAll()
                machine?.keptFiles.endAll()
                machine?.watches.endAll()
            }
            board.store = store
            tasks.store = store
            configure.closeOpened()
            configurePages.use(store)
            holdConfigure()
            environment.store = store
            inboxPanel.store = store
            inboxPanel.opened(nil)
            changed([.me, .threads, .connection])
        }
    }

    /// The thread open in the store replaced, and whose it was, until the new one has read the person.
    private var reopen: (person: String?, thread: String)?
    /// New Channel, while it asks.
    package private(set) var newChannel: NewChannelSheet?
    /// Add People, while it asks.
    package private(set) var addPeople: AddPeopleSheet?
    /// What a write of Configure ▸ Agents asks before it goes (Run now, Pause all agents), while it asks.
    package private(set) var configureQuestion: Sheet?
    /// The channel the person made, chosen whenever their channels hold it and it is not chosen (a read of the person older than
    /// it lets it go a moment), until the person chooses a channel themself.
    private var made: String?
    /// The place shown now came by itself (the Inbox's next item opening as the one open left), not by a choice of the person's:
    /// the window's history takes it in place of the one in force. Taken once, as the window settles.
    package var movedByItself = false

    /// What it shows may have changed (``place``), or the count its Inbox says: told after every change of the store and every
    /// choice, once it has settled.
    var onPlace: @MainActor () -> Void = {}
    /// The thread looked at (``viewedThread``) may have changed: with the place (told with ``onPlace``, except by a store change that
    /// only moved words or messages), or with what the pane shows (a drawer in the conversation's place, a new thread written).
    var onViewed: @MainActor () -> Void = {}
    /// The Cloud sessions Terminals lists changed: the Window menu lists them again.
    var onCloudListed: @MainActor () -> Void = {}
    /// What the place shown is called may have changed without the place (a Cloud session renamed).
    var onWords: @MainActor () -> Void = {}
    /// Sign In Again pressed where the server ended the store's sign-in.
    var onSignInAgain: @MainActor () -> Void = {}
    /// The time the rows' times are said as of.
    var now: @MainActor () -> Date = { Date() } {
        didSet {
            pane.now = now
            environment.now = now
        }
    }

    var look: Look {
        didSet { relook() }
    }

    /// The window's state: the destination, whether the side panel is put away, whether the welcome shows.
    package let shell: ShellModel
    /// Home's side panel's rows and Terminals'.
    package let channelsPanel: ChannelsPanelModel
    package let terminalsPanel: TerminalsPanelModel
    package private(set) var header: ChannelHeader?
    private var head: Head?
    package let pane: ThreadPane
    package let board: BoardPane
    package let environment: EnvironmentPane
    /// The Inbox's side panel: its rows, and the item whose thread the main surface shows.
    package let inboxPanel = InboxPanelModel()
    /// What the main surface says in the Inbox while no item is open: the inbox is empty, or to choose an item.
    package private(set) var inboxState: EmptyState?
    /// Tasks: the board of every channel, and its SwiftUI view, hosted.
    package let tasks = TasksModel()
    package let tasksPane: NSView
    /// Configure: its side panel's pages, what each page shows, and its SwiftUI view, hosted.
    package let configure: ConfigureModel
    package let configurePages: ConfigurePages
    package let configurePane: NSView
    /// What the main surface says in Tasks in place of the columns: no task is on the board, or why it could not be read.
    package private(set) var tasksState: EmptyState?
    package let terminals: TerminalsView
    /// The destination chosen on the rail: Home at first. Configure left gives back what its page held.
    package private(set) var destination: Destination {
        get { shell.destination }
        set {
            shell.destination = newValue
            holdConfigure()
        }
    }
    /// The Inbox is chosen, and shows in place of the channel while the section does.
    package var inboxChosen: Bool {
        destination == .inbox
    }

    /// The Inbox is chosen with an item open, whose thread fills the main surface.
    private var inboxThreadShows: Bool {
        inboxChosen && inboxPanel.open != nil
    }

    /// Tasks is chosen, and its board shows across the whole card.
    package var tasksChosen: Bool {
        destination == .tasks
    }

    /// Configure is chosen, and its page shows across the main surface.
    package var configureChosen: Bool {
        destination == .configure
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
            addSubview(welcome, positioned: .below, relativeTo: terminals)
            needsLayout = true
        }
    }

    /// No one is signed in, and no held session is being checked: the side panel offers Terminals alone, and the canvas shows the
    /// welcome until Terminals is chosen. Signing out leaves Terminals for the welcome; the terminals stay attached.
    package var signedOut: Bool {
        get { shell.welcoming }
        set {
            guard newValue != shell.welcoming else { return }
            shell.welcoming = newValue
            if signedOut {
                made = nil
                destination = .home
            }
            holdConfigure()
            showThePart()
            drawPanels()
            placed()
        }
    }

    /// Whether the welcome shows in the canvas.
    package var welcomes: Bool {
        shell.welcomes
    }

    /// Whether the Inbox, Tasks, Terminals, Configure or the welcome shows in the channel's place.
    package var elsewhere: Bool {
        inboxChosen || tasksChosen || terminalsChosen || configureChosen || welcomes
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

    init(shell: ShellModel, look: Look, mono: LabelFont, titleFont: TitleFont, terminals: TerminalsView, defaults: UserDefaults, company: CompanyServer) {
        self.shell = shell
        self.look = look
        self.mono = mono
        self.titleFont = titleFont
        channelsPanel = ChannelsPanelModel(defaults: defaults)
        pane = ThreadPane(look: look, mono: mono, titleFont: titleFont, defaults: defaults)
        board = BoardPane(look: look, titleFont: titleFont)
        environment = EnvironmentPane(look: look, mono: mono, titleFont: titleFont)
        let hosting = NSHostingView(rootView: TasksSurface(shell: shell, model: tasks))
        hosting.sizingOptions = []
        tasksPane = hosting
        configure = ConfigureModel(defaults: defaults)
        configurePages = ConfigurePages(company: CompanyPageModel(server: company))
        configurePages.labels = mono
        let configuring = ConfigureHost(rootView: ConfigureSurface(shell: shell, configure: configure, pages: configurePages, mono: MonoFaces(mono)))
        configuring.sizingOptions = []
        configurePane = configuring
        self.terminals = terminals
        terminalsPanel = TerminalsPanelModel(defaults: defaults)
        super.init(frame: .zero)
        pane.clipsToBounds = true
        board.isHidden = true
        environment.isHidden = true
        tasksPane.isHidden = true
        configurePane.isHidden = true
        terminals.isHidden = true
        for view in [pane, board, environment, tasksPane, configurePane, terminals] as [NSView] {
            addSubview(view)
        }
        pane.onViewed = { [weak self] in self?.onViewed() }
        pane.onExpanded = { [weak self] in
            self?.showExpansion()
            self?.onViewed()
        }
        pane.onShowing = { [weak self] in
            self?.showExpansion()
            self?.onViewed()
        }
        pane.onChannel = { [weak self] id in self?.go(to: id, part: .threads, thread: nil) }
        pane.onThread = { [weak self] id in self?.open(thread: id) }
        pane.onTakeOver = { [weak self] id in self?.open(thread: id, takingOver: true) }
        board.onOpen = { [weak self] id in
            guard let self else { return }
            leaving(unless: store?.openThread == id) { [weak self] in self?.openFromTheBoard(id) }
        }
        inboxPanel.onChoose = { [weak self] open, byItself in
            self?.movedByItself = byItself
            self?.openFromTheInbox(open)
        }
        tasks.onOpen = { [weak self] channel, thread in self?.go(to: channel, part: .threads, thread: thread) }
        tasks.onSignInAgain = { [weak self] in self?.onSignInAgain() }
        configure.onChoose = { [weak self] page in
            guard let self else { return }
            holdConfigure()
            placed()
        }
        configurePages.onEnvironment = { [weak self] id in self?.go(to: id, part: .environment, thread: nil) }
        configurePages.agents.onThread = { [weak self] channel, thread in self?.go(to: channel, part: .threads, thread: thread) }
        configurePages.agents.asks = { [weak self] question, answer in
            self?.ask(ConfigureAsk(title: question.title, body: question.body, confirm: question.confirm), answer) ?? false
        }
        configurePages.compute.asks = { [weak self] ask, answer in self?.ask(ask, answer) ?? false }
        configurePages.compute.onRevoked = { [weak self] id in
            guard let configure = self?.configure, configure.chosen == .compute, configure.opened == .row(id) else { return }
            configure.backToList()
        }
        configurePages.compute.enrollment.onDone = { [weak self] in self?.configure.finish() }
        configurePages.agents.editing.asks = { [weak self] ask, answer in self?.ask(ask, answer) ?? false }
        configurePages.agents.editing.onDone = { [weak self] agent in self?.configure.finish(showing: agent.map(ConfigureOpened.row)) }
        configurePages.skills.asks = { [weak self] ask, answer in self?.ask(ask, answer) ?? false }
        configurePages.skills.onDeleted = { [weak self] id in
            guard let configure = self?.configure, configure.chosen == .skills, configure.opened == .row(id) else { return }
            configure.backToList()
        }
        configurePages.skills.editor.onSaved = { [weak self] id in
            guard let self, configure.chosen == .skills, configure.formShown === configurePages.skills.editor else { return }
            configure.finish(showing: .row(id))
        }
        configurePages.connectors.asks = { [weak self] ask, answer in self?.ask(ask, answer) ?? false }
        configurePages.connectors.goes = { [weak self] from, to in self?.configure.moves(on: .connectors, from: from, to: to) }
        configurePages.connectors.presenter = MacWebSignIn { [weak self] in self?.window }
        configure.asks = { [weak self] ask, answer in self?.ask(ask, answer) ?? false }
        configure.form = { [weak self] page, opened in self?.configurePages.form(of: page, opened) }
        inboxPanel.holdsUnsaved = { [weak self] in self?.pane.unsavedFile != nil }
        inboxPanel.onList = { [weak self] in self?.sayInbox() }
        inboxPanel.now = { [weak self] in self?.now() ?? Date() }
        channelsPanel.onChoose = { [weak self] id in
            guard let self else { return }
            leaving(unless: id == chosen, { [weak self] in
                self?.made = nil
                self?.choose(id)
            }, otherwise: { [weak self] in self?.drawPanels() })
        }
        terminalsPanel.onChoose = { [weak self] session, byKeys in
            self?.showTerminals(givingKeys: !byKeys)
            self?.terminals.choose(session, givingKeys: !byKeys)
        }
        terminalsPanel.onClose = { [weak self] session in self?.terminals.close(session) }
        terminalsPanel.onSplit = { [weak self] session, axis in
            self?.showTerminals(givingKeys: true)
            self?.terminals.choose(session)
            self?.terminals.split(axis)
        }
        terminalsPanel.onNewTerminal = { [weak self] in self?.newTerminal() }
        terminalsPanel.onNewTerminalInFolder = { [weak self] in self?.newTerminalInFolder() }
        terminalsPanel.onRename = { [weak self] session, name in self?.terminals.rename(session, to: name) }
        terminalsPanel.onOpen = { [weak self] row, byKeys in self?.openTerminal(row.place, byKeys: byKeys) }
        terminalsPanel.onCloudChanged = { [weak self] in self?.cloudChanged() }
        terminalsPanel.heldHere = { [weak self] thread, session in
            self?.pane.machine?.panes.holds(CloudPanes.Key(thread: thread, session: session)) ?? false
        }
        terminals.cloudWords = { [weak self] session in self?.terminalsPanel.words(of: session.id) }
        terminals.onCloudProgram = { [weak self] thread, session, argv0, argv1 in self?.terminalsPanel.ran(argv0, argv1, thread: thread, session: session) }
        terminals.cloudOrder = { [weak self] in
            guard let self, case let .listed(groups) = terminalsPanel.cloud else { return [] }
            return groups.flatMap(\.rows).map(\.id)
        }
        terminals.onShowCloud = { [weak self] id in
            guard let self, let row = terminalsPanel.cloudRow(id) else { return }
            openTerminal(row.place)
        }
        terminals.current = { [weak self] thread in self?.store?.holdsCurrent(thread: thread) == true }
        terminals.onOpenChannel = { [weak self] session in self?.go(to: session.channel, part: .threads, thread: nil) }
        terminalsPanel.onNewSession = { [weak self] group in
            guard let self else { return }
            let open: @MainActor @Sendable () -> Void = { [weak self] in
                guard let self else { return }
                terminals.newCloudSession(thread: group.id, channel: group.channelID, said: (group.channelSaid, group.title), computer: cloudComputer(group.id))
                showTerminals(givingKeys: true)
            }
            guard let shown = terminals.cloud, shown.thread != group.id else { return open() }
            terminals.askToLeaveCloudFiles(then: open, otherwise: {})
        }
        terminals.onOpenThread = { [weak self] session in
            self?.terminals.askToLeaveCloudFiles(then: { [weak self] in
                self?.terminals.endCloud(session.thread)
                self?.go(to: session.channel, part: .threads, thread: session.thread)
            }, otherwise: {})
        }
        terminalsPanel.reach = { [weak self] in
            guard let self, store?.asks == true else { return nil }
            return pane.machine?.signedIn()?.client
        }
        terminalsPanel.channelName = { [weak self] id in self?.store?.me?.channels.first { $0.id == id }?.name }
        channelsPanel.onNewThread = { [weak self] in self?.newThread() }
        channelsPanel.onNewThreadIn = { [weak self] id in self?.newThread(in: id) }
        channelsPanel.onNewChannel = { [weak self] in self?.askNewChannel() }
        channelsPanel.onLeave = { [weak self] in self?.leaveToMain() }
        inboxPanel.onLeave = { [weak self] in self?.leaveToMain() }
        terminalsPanel.onLeave = { [weak self] in self?.leaveToMain() }
        configure.onLeave = { [weak self] in self?.leaveToMain() }
        channelsPanel.onAddPeople = { [weak self] id in self?.addPeople(to: id) }
        channelsPanel.onEnvironment = { [weak self] id in self?.go(to: id, part: .environment, thread: nil) }
        terminals.onHeld = { [weak self] in self?.terminalsPanel.heldChanged() }
        terminals.onChange = { [weak self] in
            guard let self else { return }
            terminalsPanel.heldChanged()
            drawPanels()
            placed()
        }
        channelsPanel.onOpen = { [weak self] key, channel in
            guard let self else { return }
            guard channel == chosen else { return openElsewhere(key, in: channel) }
            let stays = if case let .thread(id) = key { id == store?.openThread && pane.starting == nil } else { false }
            leaving(unless: stays, { [weak self] in self?.open(key) }, otherwise: { [weak self] in self?.drawPanels() })
        }
        channelsPanel.onOffer = { [weak self] sent, offer in
            guard let self, let store else { return }
            switch offer {
            case .askAgain: store.retry(sent)
            case .discard:
                if pane.starting?.sent == sent { pane.clear() }
                store.discard(sent)
            }
        }
        channelsPanel.onMore = { [weak self] id in
            guard let self, let store else { return }
            if store.failed[.channel(id)] != nil { store.retry(.channel(id)) } else { store.more(channel: id) }
            drawPanels()
        }
        channelsPanel.onAgain = { [weak self] press in
            guard let self, let store else { return }
            switch press {
            case .signInAgain: onSignInAgain()
            case .tryAgain: store.retry(.me)
            case let .again(id): store.retry(.channel(id))
            case let .writeAgain(id): store.retry(channel: id)
            case let .letGo(id): store.discard(channel: id)
            case let .markAgain(id): store.retry(done: id)
            case let .letGoMark(id): store.discard(done: id)
            case let .moreChildren(id): if store.failed[.children(id)] != nil { store.retry(.children(id)) } else { store.moreChildren(of: id) }
            case .more: break
            }
        }
        channelsPanel.onWrite = { [weak self] kind, id in self?.store?.write(kind, channel: id) }
        channelsPanel.onMark = { [weak self] id, done in self?.store?.mark(thread: id, done: done) }
        channelsPanel.onArchive = { [weak self] id in self?.askArchive(id) }
        channelsPanel.onOpened = { [weak self] in self?.drawPanels() }
        channelsPanel.onListing = { [weak self] in self?.listChildren() }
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
        drawPanels()
        pane.cameIntoSight()
        if !offScreen { tellAges() }
    }

    /// The rows' times said again every ``Look/Timing/ages``.
    private func tellAges() {
        ages = Timer.scheduledTimer(withTimeInterval: Look.Timing.ages, repeats: true) { [weak self] timer in
            guard let self else { return timer.invalidate() }
            MainActor.assumeIsolated {
                if self.inboxShows { self.drawInbox() }
                if !self.pane.isHiddenOrHasHiddenAncestor { self.pane.sayAges() }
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
        holdConfigure()
        environment.page.buildCard.away = away
        if away {
            ages = nil
            store?.closeBoard()
            if environment.edit.session == nil { store?.closeEnvironment() }
            store?.closeInbox()
        } else if !isHiddenOrHasHiddenAncestor {
            showThePart()
            drawPanels()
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

    /// Whether Tasks shows: chosen, in a section shown, its window on screen.
    private var tasksShows: Bool {
        tasksChosen && !isHiddenOrHasHiddenAncestor && !offScreen
    }

    /// Hidden, the section lets the board, the Environment and the inbox go: the store holds each open only while it shows, and
    /// showing the section again opens it.
    override public func viewDidHide() {
        super.viewDidHide()
        holdConfigure()
        ages = nil
        store?.closeBoard()
        store?.closeEnvironment()
        store?.closeInbox()
    }

    /// Shown again (the Account page or the welcome gave the card back): Configure holds what its page shows again.
    override public func viewDidUnhide() {
        super.viewDidUnhide()
        holdConfigure()
    }

    /// Configure holds what its page shows (its chosen page and the row opened over it) while it is seen: chosen, no welcome over it,
    /// the section shown and its window on screen; else it holds nothing, and takes its holds again when it is seen again.
    func holdConfigure() {
        let seen = configureChosen && !welcomes && !offScreen && !isHiddenOrHasHiddenAncestor
        configurePages.show(seen ? configure.chosen : nil, open: configure.opened)
    }

    /// What a change of the store's touched, drawn again. The person's read touches the threads'
    /// place too (its failure, no channel, the channel chosen), drawn here unless opening the
    /// chosen channel just drew it.
    package func changed(_ changed: SessionStore.Changed) {
        if !changed.isDisjoint(with: [.me, .connection]) {
            showCompose()
            newChannel?.show()
        }
        if changed.contains(.me) {
            openTheMade()
            configurePages.told(store?.me)
        }
        if !changed.isDisjoint(with: [.me, .connection]) { sayNoChannels() }
        let opened = changed.contains(.me) && openTheChosen()
        if let reopen, let store, let person = store.me?.person.id {
            self.reopen = nil
            if person == reopen.person { store.open(thread: reopen.thread) }
        } else if let store, store.me != nil, store.openThread == nil, let thread = pane.keptToReopen() {
            store.open(thread: thread)
        }
        if !opened, !changed.isDisjoint(with: [.me, .threads, .children, .connection]) { drawPanels() }
        if changed.contains(.thread) { channelsPanel.show(open: chosenRow) }
        if changed.contains(.threads) { openTheStarted() }
        if !changed.isDisjoint(with: [.thread, .messages, .spoken, .children, .board, .connection, .agents]) || changed.subtracting(.computers).isEmpty && pane.starting != nil {
            pane.changed(changed)
        } else if !changed.isDisjoint(with: [.me, .threads]) {
            pane.channelChanged()
        }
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
            if let store, store.asks, store.inbox == nil { showThePart() } else { drawInbox() }
        }
        if tasksShows, !changed.isDisjoint(with: [.board, .me, .connection]) {
            if let store, store.asks, store.board == nil { showThePart() } else { drawTasks() }
        }
        if terminalsChosen { terminalsPanel.told(changed) }
        if configureChosen { configurePages.told(changed) }
        if let addPeople, !changed.isDisjoint(with: [.me, .threads, .connection]) {
            if addPeople.channel == chosen { addPeople.show() } else { addPeople.withdraw() }
        }
        onPlace()
        // What an agent's words, or a message, changes is no thread's coming or going from sight: told every 50 ms, it costs nothing.
        if !changed.subtracting([.spoken, .messages, .computers]).isEmpty { onViewed() }
    }

    /// The place may have changed, and so what is looked at.
    private func placed() {
        onPlace()
        onViewed()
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
            drawPanels()
        }
    }

    /// Thread `id` opened from the thread shown (the thread a sub-thread was started from; a sub-thread, by Inspect or Take
    /// over), in its channel's threads, once the thread shown lets go. `takingOver`: its agent's open turn is stopped as it opens
    /// (WIRE.md 4.1 item 9: its owner's take over is the interrupt, then their own words), and the keys go to its composer.
    private func open(thread id: String, takingOver: Bool = false) {
        guard let store, let channel = store.held(thread: id)?.channelID ?? store.thread?.channelID else { return }
        leaving(unless: keeps(channel, part: .threads, thread: id), { [weak self] in
            guard let self else { return }
            if takingOver {
                store.interrupt(thread: id)
                pane.writeIn(id)
            }
            goNow(to: channel, part: .threads, thread: id)
        }, otherwise: { [weak self] in self?.drawPanels() })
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
        terminals.askToLeaveFiles(then: { [weak self] in
            guard let self else { return go() }
            askPaneToLeave(then: go, otherwise: otherwise)
        }, otherwise: otherwise)
    }

    /// ``askToLeave(then:otherwise:)`` for the open thread's Files.
    private func askPaneToLeave(then go: @escaping @MainActor () -> Void, otherwise: @escaping @MainActor () -> Void) {
        askingToLeave = true
        let before = (inbox: inboxChosen, tasks: tasksChosen, terminals: terminalsChosen, configure: configureChosen, part: part)
        let held = window.flatMap { KeyHolder.of($0.firstResponder) as? NSView }
        let away = before.tasks || before.terminals || before.configure
        let hidden = before.inbox && !inboxThreadShows || away || before.part != .threads
        let reveals = pane.unsavedFile != nil && (pane.kept == nil || pane.keptShows) && hidden
        environment.keptBehind = reveals && !before.inbox && !away && before.part == .environment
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
                if before.terminals {
                    showTerminals()
                } else if before.configure {
                    showConfigure()
                } else if before.tasks {
                    showTasks()
                } else {
                    show(inbox: before.inbox, part: before.part)
                }
                environment.keptBehind = false
                if let held, held.window === window, !held.isHiddenOrHasHiddenAncestor { window?.makeFirstResponder(held) } else { giveKeys() }
            }
            otherwise()
        })
    }

    /// The thread's unsaved file is being asked about: another leaving meanwhile is the person's Cancel. Told as a change of
    /// place, so the band's Back and Forward are off while it asks.
    private(set) var askingToLeave = false {
        didSet { if askingToLeave != oldValue { placed() } }
    }

    /// The inbox, or the chosen channel's view `part`, shown in place of what shows, the thread kept: what a question about the
    /// thread's file shows it by, and puts back.
    private func show(inbox: Bool, part: ChannelPart) {
        guard let chosen else { return }
        destination = inbox ? .inbox : .home
        parts[chosen] = part == .threads ? nil : part
        header?.model.chosen = part
        showThePart()
        drawPanels()
        drawHeader()
        if !inbox, part == .threads { pane.cameIntoSight() }
        placed()
    }

    /// The channel chosen this launch, else the first, opened while the section shows: whether it
    /// was opened now, which draws the side panel.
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
        if terminalsChosen { return terminals.cloud.map(WindowPlace.cloudTerminal) ?? .terminals(terminals.model.chosen) }
        if welcomes { return nil }
        if inboxChosen { return .inbox(inboxPanel.open) }
        if tasksChosen { return .tasks }
        if configureChosen { return .configure(configure.chosen, open: configure.opened) }
        return chosen.map { WindowPlace.channel($0, part: part, open: store?.openThread) }
    }

    /// The thread the person looks at now, nil while the window is off screen: the one its pane shows (``ThreadPane/viewedThread``).
    package var viewedThread: String? {
        offScreen ? nil : pane.viewedThread
    }

    /// The inbox while it is chosen (the thread an item opened, or what the main surface says with none), else the chosen channel's
    /// header and view shown, and the destination's side panel alone, a
    /// panel put away giving the keys it held to what shows, as nothing hidden holds them: the board, the Environment and the inbox each
    /// held open in the store while it shows (chosen, in a section shown, its window on screen), and let go otherwise; the Environment
    /// also while its edit session stands off screen (``away(_:)``). The inbox is opened only once the store has read the person: its
    /// first read of them reads the open inbox again, so one opened before it, as a sign-in lands on the Inbox, would be read twice.
    private func showThePart() {
        let onBoard = !elsewhere && part == .board, onEnvironment = !elsewhere && part == .environment
        pane.isHidden = onBoard || onEnvironment || elsewhere && !inboxThreadShows
        showExpansion()
        board.isHidden = !onBoard
        environment.isHidden = !onEnvironment
        tasksPane.isHidden = !tasksChosen
        configurePane.isHidden = !configureChosen
        terminals.isHidden = !terminalsChosen
        standWelcome()
        needsLayout = true
        sayNoChannels()
        board.channel = onBoard ? chosen : nil
        if !environment.keptBehind { environment.channel = onEnvironment ? chosen : nil }
        guard let store else { return }
        let shows = !isHiddenOrHasHiddenAncestor && !offScreen
        let scope: BoardScope? = !shows ? nil : tasksChosen ? .everyChannel : onBoard ? chosen.map(BoardScope.channel) : nil
        if let scope, store.board?.scope != scope {
            store.open(board: scope)
        } else if scope == nil, store.board != nil {
            store.closeBoard()
        }
        if onEnvironment, shows, let chosen, store.environment?.channel != chosen {
            store.open(environment: chosen)
        } else if !(onEnvironment && (shows || environment.edit.session != nil)), !environment.keptBehind, store.environment != nil {
            store.closeEnvironment()
        }
        if inboxChosen, shows, store.inbox?.list != inboxPanel.tab.list, store.me != nil {
            store.openInbox(inboxPanel.tab.list)
        } else if !(inboxChosen && shows), store.inbox != nil {
            store.closeInbox()
        }
        if onBoard { board.show() }
        if onEnvironment { environment.show() }
        if inboxChosen { drawInbox() } else { sayInbox() }
        if tasksChosen { drawTasks() } else { sayTasks() }
    }

    /// The welcome shown or hidden as the window's state says, at once as ever; where it is seen, it and the shell cross-fade over
    /// ``Look/Timing/fade`` (DESIGN-SYSTEM.md section 3.7, "launch"): coming, it fades in over what it covers; going, a still of
    /// it fades out over the shell that already stands (``Motion/go(_:over:motion:)``).
    private func standWelcome() {
        guard let welcome, welcome.isHidden == welcomes else { return }
        if welcomes {
            welcome.isHidden = false
            Motion.come(welcome, over: Look.Timing.fade)
        } else {
            Motion.go(welcome, over: Look.Timing.fade)
            welcome.isHidden = true
        }
    }

    /// Tasks' board drawn from the store, and what the main surface says in place of its columns.
    private func drawTasks() {
        tasks.draw()
        sayTasks()
    }

    /// What the main surface says in Tasks in place of the columns: that no task is on the board, or why it could not be read, with
    /// what mends it where something does; nothing while columns show or Tasks is not chosen. Made again only when that changes.
    private func sayTasks() {
        let words: (title: String, body: String, mends: String?)? = switch tasksChosen ? tasks.shows : nil {
        case .empty?: (BoardWords.empty, BoardWords.emptyBody, nil)
        case let .failed(error)?: (BoardWords.failed, error.description, error.mends)
        case .reading?, .columns?, nil: nil
        }
        guard words?.body != tasksState?.body || words?.title != tasksState?.title else { return }
        tasksState?.removeFromSuperview()
        tasksState = words.map { said in
            let mends = said.mends.map { Kit.EmptyAction($0) { [weak self] in self?.mendTasks(nil) } }
            let made = EmptyState(title: said.title, body: said.body, action: mends, look: look, titleFont: titleFont)
            made.userInterfaceLayoutDirection = userInterfaceLayoutDirection
            addSubview(made, positioned: .below, relativeTo: terminals)
            return made
        }
        needsLayout = true
    }

    @objc private func mendTasks(_: Any?) {
        tasks.tryAgain()
    }

    /// The Inbox's side panel drawn from the store, the item open followed where it left the list, and what the main surface says
    /// while none is open.
    private func drawInbox() {
        inboxPanel.draw()
        sayInbox()
    }

    /// What the main surface says in the Inbox while no item is open: that nothing needs the person, or, items listed, to choose
    /// one; nothing while the inbox is read or failed, which its panel says. Made again only when that changes.
    private func sayInbox() {
        let words: (title: String, body: String)? = switch inboxChosen && inboxPanel.open == nil ? inboxPanel.shows : nil {
        case .empty?: (inboxPanel.tab.empty.title, inboxPanel.tab.empty.body)
        case .items?: (InboxWords.chooseAnItem, InboxWords.chooseBody)
        case .reading?, .failed?, nil: nil
        }
        guard words?.title != inboxState?.title else { return }
        inboxState?.removeFromSuperview()
        inboxState = words.map { said in
            let made = EmptyState(title: said.title, body: said.body, look: look, titleFont: titleFont)
            made.userInterfaceLayoutDirection = userInterfaceLayoutDirection
            addSubview(made, positioned: .below, relativeTo: terminals)
            return made
        }
        needsLayout = true
    }

    /// The thread's Terminal fills the canvas (``ThreadPane/expanded``) while the threads show: the channel's header and the threads
    /// hidden under it, as they are while the inbox, the board or the Environment shows.
    private var expanded: Bool {
        pane.expanded && !elsewhere && part == .threads
    }

    /// A thread, or a new one being written, stands in the channel's threads with its own header: the one header row over the main
    /// surface (DESIGN-SYSTEM.md section 4, item 6), its channel's `# name` going to the channel's page; the channel's header, with
    /// its switch and its members, stands only over the channel's page.
    private var threadHeads: Bool {
        guard !elsewhere, part == .threads else { return false }
        switch pane.showing {
        case .thread, .composing: return true
        case .none, .gone: return false
        }
    }

    /// The channel's header shown as the part chosen, the thread's own header and the thread's Terminal leave it.
    private func showExpansion() {
        header?.isHidden = elsewhere || expanded || threadHeads
        needsLayout = true
    }

    /// `destination` chosen on the rail: the one place that says what each shows (``showHome()``, ``showInbox(movingKeys:)``,
    /// ``showTasks()``, ``showTerminals(givingKeys:)``, ``showConfigure(_:)``), each giving what it shows the keys as it is entered.
    package func show(_ destination: Destination) {
        switch destination {
        case .home: showHome()
        case .inbox: showInbox()
        case .tasks: showTasks()
        case .terminals: showTerminals()
        case .configure: showConfigure()
        }
    }

    /// Configure chosen, on the rail, by View ▸ Show Configure, the jump field, Back or Forward: the page `page` with `open` opened
    /// over its list, else the page chosen last with what was open over it (a form as it was left), shown across the main surface
    /// in place of the channel as it was left, the thread kept behind as the inbox keeps it, and held while it shows; its list given
    /// the keys, but where the company's name is being typed, whose field holds them, or a form shows, whose fields do. A form of
    /// Configure kept by its question (``ConfigureModel``) shows as it was, and `kept` is told.
    package func showConfigure(_ page: ConfigurePage? = nil, open: ConfigureOpened? = nil, otherwise kept: @escaping @MainActor () -> Void = {}) {
        guard !signedOut else { return }
        if let page { configure.show(page, open: open, otherwise: kept) }
        if !configureChosen {
            made = nil
            destination = .configure
            showThePart()
            drawPanels()
        }
        holdConfigure()
        if !configurePages.company.renaming, configure.formShown == nil { configure.takeKeys() }
        placed()
    }

    /// Tasks chosen, on the rail, by the jump field, Back or Forward: its board shown across the whole card in place of the channel
    /// as it was left, the thread kept behind as the inbox keeps it, and given the keys, chosen already or not.
    package func showTasks() {
        guard !signedOut else { return }
        if !tasksChosen {
            made = nil
            destination = .tasks
            showThePart()
            drawPanels()
            placed()
        }
        giveKeys()
    }

    /// Home chosen: the channel chosen shown again as it was left, its thread kept, in place of the Inbox or Terminals; with no
    /// channel, the one empty state that offers one. Its list takes the keys, chosen already or not.
    package func showHome() {
        guard !signedOut else { return }
        channelsPanel.takeKeys()
        guard destination != .home else { return }
        if let chosen { return choose(chosen) }
        destination = .home
        showThePart()
        drawPanels()
        placed()
    }

    /// The Inbox chosen, as View ▸ Show Inbox and the rail choose it: shown in place of the channel as it was left, the item open
    /// still open while its thread is the one open (another opened meanwhile, none is), its list taking the keys, chosen already
    /// or not, unless not `movingKeys` (a landing). A channel just made no longer pulls the person out of the inbox.
    package func showInbox(movingKeys: Bool = true) {
        guard !signedOut else { return }
        if movingKeys { inboxPanel.takeKeys() }
        guard !inboxChosen else { return }
        if let open = inboxPanel.open, open.thread != store?.openThread { inboxPanel.opened(nil) }
        made = nil
        destination = .inbox
        showThePart()
        drawPanels()
        placed()
    }

    /// The view `part` chosen on the header's switch for the channel shown.
    private func choose(part: ChannelPart) {
        guard let chosen, part != self.part else { return }
        let moves = keysInThePlace
        parts[chosen] = part == .threads ? nil : part
        header?.model.chosen = part
        showThePart()
        drawHeader()
        if part == .threads { pane.cameIntoSight() }
        if moves { giveKeys() }
        placed()
    }

    /// Whether the keys are held in what shows in the channel's place (its threads and thread, its board, its Environment, the inbox),
    /// or by no view
    /// of the window: they then go to what shows there next (``giveKeys()``). Held elsewhere (the side panel), they stay.
    private var keysInThePlace: Bool {
        guard let window else { return false }
        guard let holder = KeyHolder.of(window.firstResponder) as? NSView else { return true }
        return [pane, board, environment, tasksPane, configurePane, terminals].contains { !$0.isHidden && holder.isDescendant(of: $0) }
    }

    /// The keys given to what shows in the channel's place now: the thread's composer, in a channel's threads or opened from the
    /// Inbox; no view while the board, the Environment or the Inbox with no item open shows, which take none, nor where the thread
    /// has no composer.
    package func giveKeys() {
        if terminalsChosen { return terminals.shown() }
        if welcomes { return }
        if tasksChosen {
            window?.makeFirstResponder(tasksPane)
            return tasks.takeKeys()
        }
        if configureChosen { return configure.takeKeys() }
        if !inboxChosen || inboxThreadShows, part == .threads, pane.focusComposer() { return }
        window?.makeFirstResponder(nil)
    }

    /// Escape in a side panel's list (DESIGN-SYSTEM.md section 6a, principle 3): the keys given to the main surface, Configure's
    /// page where it shows, else as ``giveKeys()`` gives them.
    func leaveToMain() {
        if configureChosen {
            window?.makeFirstResponder(configurePane)
            return configure.givePageKeys()
        }
        giveKeys()
    }

    /// What Configure asks first, on a sheet over the window (``ConfigureAsk``): a write that costs or holds, its confirm the primary;
    /// leaving a form with something to lose, its confirm a destructive never filled; a thing destroyed, its confirm the destructive
    /// primary, Cancel taking Return. One at a time, none while another sheet is up.
    private func ask(_ ask: ConfigureAsk, _ answer: @escaping @MainActor (Bool) -> Void) -> Bool {
        guard let window, window.attachedSheet == nil, configureQuestion == nil else { return false }
        let kind: ButtonKind = switch ask.weight {
        case .plain: .primary
        case .discards: .destructive
        case .destroys: .destructivePrimary
        }
        let sheet = Sheet(title: ask.title, body: ask.body, confirm: ask.confirm, cancel: ask.cancel, kind: kind, look: look, titleFont: titleFont)
        configureQuestion = sheet
        sheet.ask(on: window) { [weak self] confirmed in
            self?.configureQuestion = nil
            answer(confirmed)
        }
        return true
    }

    /// The view `part` chosen as a click on the header's tab chooses it: whether it shows now.
    package func pick(_ part: ChannelPart) -> Bool {
        guard header != nil else { return false }
        choose(part: part)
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

    /// The Inbox shown with `open`'s thread in the main surface, or with no item open, as Back, Forward and the jump field go there:
    /// by the paths a row's choice takes. No item open, where none shows, lets no thread go: the one open stays held behind.
    package func showInbox(_ open: InboxThread?, otherwise kept: @escaping @MainActor () -> Void = {}) {
        guard !signedOut else { return }
        inboxPanel.takeKeys()
        guard open != nil || inboxThreadShows else {
            inboxPanel.opened(nil)
            guard inboxChosen else { return showInbox(movingKeys: false) }
            showThePart()
            return placed()
        }
        openFromTheInbox(open, otherwise: kept)
    }

    /// An item of the Inbox chosen, or the one that takes the place of the item open as it leaves: once the thread shown lets go
    /// (``leaving(unless:_:otherwise:)``; kept, nothing moves and `kept` is told), its thread opened in the main surface, the Inbox
    /// still chosen, or none.
    private func openFromTheInbox(_ open: InboxThread?, otherwise kept: @escaping @MainActor () -> Void = {}) {
        let stays = open.map { $0.thread == store?.openThread } ?? !inboxThreadShows
        leaving(unless: stays, { [weak self] in self?.openNow(open) }, otherwise: kept)
    }

    /// `open`'s thread opened and shown in the main surface, the Inbox chosen, its channel chosen in Home as the channel of the
    /// thread open, and its threads its view; the thread shown before is let go first, so it is never seen again on the way and marked
    /// read. None: the thread the Inbox showed let go.
    private func openNow(_ open: InboxThread?) {
        let shown = inboxThreadShows
        made = nil
        destination = .inbox
        inboxPanel.opened(open)
        if let open {
            if store?.openThread != open.thread {
                pane.clear()
                store?.open(thread: open.thread)
            }
            chosen = open.channel
            parts[open.channel] = nil
            openTheChosen()
        } else if shown {
            pane.clear()
            store?.closeThread()
        }
        showThePart()
        drawPanels()
        drawHeader()
        pane.cameIntoSight()
        placed()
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
            pane.cameIntoSight()
        }
        placed()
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

    /// Each panel's rows drawn as they are now, the row of what shows chosen, each channel's threads under it where it shows open:
    /// Terminals' only while it shows, as this Mac's name is asked of the system each time.
    package func drawPanels() {
        draws.panels += 1
        let entries = store?.sidebar() ?? [], shown = channelsPanel.opened.union([chosen].compactMap(\.self))
        let held = Dictionary(entries.compactMap { entry -> (String, ChannelThreads)? in
            guard case let .channel(channel) = entry, shown.contains(channel.id) || store?.threads[channel.id] != nil else { return nil }
            return (channel.id, threads(of: channel.id))
        }, uniquingKeysWith: { first, _ in first })
        let parents = channelsPanel.showsChildren.union(store?.children.keys.map(\.self) ?? [])
        let children = Dictionary(uniqueKeysWithValues: parents.compactMap { id in store.map { (id, $0.childRows(of: id, now: now())) } })
        channelsPanel.show(entries, chosen: chosen, open: chosenRow, threads: held, children: children, notice: notice)
        listOpened()
        listChildren()
        if terminalsChosen { terminalsPanel.show(mac: TerminalsWords.mac, terminals.rows, chosen: terminals.shownID, note: terminals.refusedFolder) }
        showCompose()
    }

    /// A thread's row of channel `channel`, not the one chosen, chosen in the side panel: that channel chosen and its thread opened,
    /// or the new thread it holds written again there, as a jump goes, once the thread shown lets go.
    private func openElsewhere(_ key: ThreadRowFacts.Key, in channel: String) {
        switch key {
        case let .thread(id): go(to: channel, part: .threads, thread: id)
        case .starting:
            leaving(unless: false, { [weak self] in
                self?.goNow(to: channel, part: .threads, thread: nil)
                self?.open(key)
            }, otherwise: { [weak self] in self?.drawPanels() })
        }
    }

    /// The channels shown open in Home's side panel listed in the store beside the one open, which reads their threads: told
    /// whenever the panel is drawn, a new store's too, and whenever the person opens or closes one.
    private func listOpened() {
        guard let store else { return }
        let listed = channelsPanel.opened.subtracting([store.openChannel].compactMap(\.self))
        if listed != store.listed { store.list(channels: listed) }
    }

    /// The threads whose sub-threads show under them in Home's side panel listed in the store, which reads them: told whenever
    /// the panel is drawn and whenever the person shows or puts away a thread's.
    private func listChildren() {
        guard let store, channelsPanel.listing != store.listedChildren else { return }
        store.list(childrenOf: channelsPanel.listing)
    }

    /// The row chosen under the chosen channel: the new thread written, else the thread open.
    private var chosenRow: String? {
        pane.starting?.sent.rawValue ?? store?.openThread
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
                made.onAddPeople = { [weak self] in self?.askAddPeople() }
                made.userInterfaceLayoutDirection = userInterfaceLayoutDirection
                made.isHidden = elsewhere || expanded || threadHeads
                addSubview(made, positioned: .below, relativeTo: terminals)
                return made
            }
        } else if let head {
            header?.model.members = head.members
            header?.connection = head.connection
            header?.model.chosen = head.part
        }
        header?.model.adds = head?.adds == true
        showCompose()
        self.head = head
        needsLayout = true
    }

    /// Terminals chosen in the side panel, or by View ▸ Show Terminals: shown in place of the channel, its terminals listed, the
    /// chosen one taking the keys, or with none its list, unless not `givingKeys` (its row reached by the arrow keys, which stay
    /// with the list); the thread kept behind as the inbox keeps it.
    package func showTerminals(givingKeys: Bool = true) {
        if !terminalsChosen {
            made = nil
            destination = .terminals
            showThePart()
            terminalsPanel.refresh()
            placed()
        }
        drawPanels()
        guard givingKeys else { return }
        if terminals.shownID == nil { terminalsPanel.takeKeys() } else { terminals.shown() }
    }

    /// A Cloud session chosen in Terminals' side panel: shown in Terminals' main surface, Terminals staying chosen, given the keys
    /// unless its row was reached by the arrow keys, which stay with the list.
    package func openTerminal(_ row: CloudSession, byKeys: Bool = false) {
        let open: @MainActor @Sendable () -> Void = { [weak self] in
            guard let self else { return }
            terminals.showCloud(row, computer: cloudComputer(row.thread), givingKeys: false)
            showTerminals(givingKeys: !byKeys)
        }
        guard let latest = terminals.latest, latest != row.thread else { return open() }
        terminals.askToLeaveCloudFiles(then: open, otherwise: {})
    }

    /// The unsaved file in the Files Terminals shows beside a Cloud session, else in the open thread's: what quitting and signing
    /// out ask about.
    var unsavedFile: FilePane? {
        terminals.unsavedFile ?? pane.unsavedFile
    }

    /// Thread `thread`'s computer as the store holds it; nil where it holds no such thread, which the terminals' view then reads.
    private func cloudComputer(_ thread: String) -> ChannelThread.Computer? {
        let held = store?.thread.flatMap { $0.id == thread ? $0 : nil } ?? store?.threads.values.lazy.flatMap(\.self).first { $0.id == thread }
        return held?.computer
    }

    /// The Cloud's rows drawn again: every kept Cloud thread the store holds told its computer, the one shown read where the store
    /// holds it not, and its words said again.
    private func cloudChanged() {
        for thread in terminals.cloudThreads where thread != terminals.cloud?.thread {
            if let computer = cloudComputer(thread) { terminals.tell(computer, of: thread) }
        }
        onCloudListed()
        guard let cloud = terminals.cloud else { return }
        terminals.tellCloud(cloudComputer(cloud.thread))
        terminals.relabel()
        onWords()
    }

    /// Signed out, the welcome shown in place of Terminals: the user menu's Sign In.
    package func showWelcome() {
        guard signedOut, terminalsChosen else { return }
        destination = .home
        showThePart()
        drawPanels()
        placed()
    }

    /// New terminal, from Terminals' side panel or the File menu: Terminals shown, a terminal opened in it.
    package func newTerminal() {
        showTerminals(givingKeys: false)
        terminals.newTerminal()
    }

    /// New terminal in folder…, from This Mac's `+` menu or the File menu: Terminals shown, the system's folder chooser asked over
    /// the window, a terminal opened in the folder chosen.
    package func newTerminalInFolder() {
        showTerminals(givingKeys: false)
        terminals.newTerminalInFolder()
    }

    /// Home's New Thread: on while a channel shows that a thread can be written in, else off, saying why; New Channel while the
    /// store asks the server.
    private func showCompose() {
        let asks = store?.asks == true
        let why: String? = if !asks { PanelWords.notReached } else if chosen == nil { PanelWords.chooseAChannel } else { nil }
        channelsPanel.offer(newThreadOff: why, createsChannels: asks)
    }

    /// The one empty state across the canvas while the person, read, has no channel and a channel's place shows; none otherwise.
    private func sayNoChannels() {
        let none = store?.me.map(\.channels.isEmpty) == true && !elsewhere
        pane.isHidden = pane.isHidden || none
        guard none != (noChannels != nil) else { return }
        noChannels?.removeFromSuperview()
        noChannels = nil
        guard none else { return needsLayout = true }
        let create = Kit.EmptyAction(ChannelWords.createAChannel, primary: true) { [weak self] in self?.createAChannel(nil) }
        let state = EmptyState(title: ChannelWords.noChannels, body: ChannelWords.noChannelsBody, action: create, look: look, titleFont: titleFont)
        state.userInterfaceLayoutDirection = userInterfaceLayoutDirection
        addSubview(state, positioned: .below, relativeTo: terminals)
        noChannels = state
        needsLayout = true
    }

    /// The sheet that asks before a channel is archived, while it is up.
    private(set) var archiving: Sheet?

    /// Archive channel, an admin's: asked first in a sheet whose purpose is to archive it (DESIGN-SYSTEM.md section 5, Button:
    /// a destructive primary only inside a confirming sheet), then sent.
    private func askArchive(_ id: String) {
        guard let window, window.attachedSheet == nil, let channel = store?.me?.channels.first(where: { $0.id == id }) else { return }
        let sheet = Sheet(
            title: ChannelWords.archiveTitle(channel.name), body: ChannelWords.archiveBody, confirm: PanelWords.archive, kind: .destructivePrimary, look: look,
            titleFont: titleFont
        )
        archiving = sheet
        sheet.ask(on: window) { [weak self] confirmed in
            self?.archiving = nil
            if confirmed { self?.store?.write(.archive, channel: id) }
        }
    }

    @objc private func createAChannel(_: Any?) {
        askNewChannel()
    }

    /// New Thread: a new thread written in the thread's place, the threads shown.
    private func newThread() {
        leaving(unless: false, { [weak self] in self?.writeNewThread() })
    }

    /// New thread in this channel, on channel `id`'s row: the channel chosen, then a new thread written in it.
    private func newThread(in id: String) {
        leaving(unless: false, { [weak self] in
            guard let self else { return }
            if elsewhere || chosen != id {
                made = nil
                choose(id)
            }
            writeNewThread()
        })
    }

    /// Add people, from channel `id`'s row: the channel shown, then Add People asked for it.
    private func addPeople(to id: String) {
        guard elsewhere || chosen != id else { return askAddPeople() }
        leaving(unless: false, { [weak self] in
            self?.made = nil
            self?.choose(id)
            self?.askAddPeople()
        })
    }

    /// A new thread written in the thread's place, the threads shown.
    private func writeNewThread() {
        guard let chosen else { return }
        if elsewhere { show(inbox: false, part: .threads) } else { choose(part: .threads) }
        pane.compose(in: chosen)
        store?.closeThread()
        drawPanels()
        placed()
    }

    /// What Home's side panel says in place of every channel's threads: the sign-in the server ended, with Sign In Again, or the
    /// person's read failed, with Try Again where asking again may mend it; nil otherwise. No channel is said once, by the main
    /// surface's empty state.
    private var notice: ChannelsPanelModel.Note? {
        guard let store else { return nil }
        let failure: SailError? = store.connection == .signedOut ? .signIn(.ended) : store.me == nil ? store.failed[.me] : nil
        return failure.map { error in
            let press: ChannelsPanelModel.Note.Press? = error == .signIn(.ended) ? .signInAgain : error.mayTryAgain ? .tryAgain : nil
            let action = press.map { $0 == .signInAgain ? Said.signInAgain : Said.tryAgain }
            return ChannelsPanelModel.Note(ChannelsPanelModel.noticeID, PanelWords.cannotList, failed: true, press: press, action: action)
        }
    }

    /// Channel `id`'s threads as the store holds them: not read yet, why they could not be, or its rows.
    private func threads(of id: String) -> ChannelThreads {
        guard let screen = store?.channelScreen(id, now: now()) else { return .loading }
        guard let rows = screen.rows else { return screen.failed.map(ChannelThreads.failed) ?? .loading }
        return .rows(rows, more: screen.more, failed: screen.failed)
    }

    private func relook() {
        newChannel?.sheet.look = look
        configureQuestion?.look = look
        addPeople?.sheet.look = look
        addPeople?.people.look = look
        header?.look = look
        pane.look = look
        board.look = look
        environment.look = look
        inboxState?.look = look
        tasksState?.look = look
        terminals.look = look
        noChannels?.look = look
        needsDisplay = true
    }

    /// `state` centred in `place`, as wide as a card and no wider than the place less its sides.
    package static func centre(_ state: EmptyState, in place: NSRect) {
        state.centre(in: place, widest: cardWidth)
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
            drawPanels()
        } else if part == .threads, case .composing = pane.showing {
            pane.clear()
            drawPanels()
        }
        placed()
    }

    /// The header over the view chosen, across the main surface; the thread over all of it while its Terminal fills it.
    override public func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        let width = Double(bounds.width), height = Double(bounds.height)
        let top = HeaderMeasure.height, under = max(height - top, 0)
        header?.frame = NSRect(x: 0, y: 0, width: width, height: top)
        pane.frame = expanded || inboxThreadShows || threadHeads ? bounds : NSRect(x: 0, y: top, width: width, height: under)
        board.frame = NSRect(x: 0, y: top, width: width, height: under)
        environment.frame = board.frame
        if let inboxState { ChannelsView.centre(inboxState, in: bounds) }
        tasksPane.frame = bounds
        configurePane.frame = bounds
        if let tasksState { ChannelsView.centre(tasksState, in: bounds) }
        terminals.frame = bounds
        welcome?.frame = bounds
        if let noChannels { ChannelsView.centre(noChannels, in: bounds) }
    }

    override public func draw(_: NSRect) {
        NSColor(Tint(look.surface)).setFill()
        bounds.fill()
    }
}

extension SailError {
    /// What mends it, as a button says it: asking again, signing in again, or nothing here.
    var mends: String? {
        if mayTryAgain { return Said.tryAgain }
        return self == .signIn(.ended) ? Said.signInAgain : nil
    }
}

extension ChannelConnection {
    /// The store's connection as a channel's header says it: nothing while it is live, connecting
    /// for the first time or stopped.
    init(_ connection: SessionStore.Connection) {
        switch connection {
        case .live, .connecting, .stopped: self = .live
        case .reconnecting: self = .reconnecting
        case .signedOut: self = .signedOut
        case .needsUpdate: self = .needsUpdate
        }
    }
}

extension SessionStore {
    /// Why nothing can be asked of the server now, as a sheet says it under its field: the connection's word; nil while it asks.
    var closed: String? {
        asks ? nil : ChannelConnection(connection).said ?? ChannelConnection.signedOut.said
    }
}
