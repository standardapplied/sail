import AppKit
import SailAPI
import SailChat
import SailControls
import SailFiles
import SailLook
import SailRenderer
import SailSurface
import SailTerminal
import SailTerminalView
import SailTerminalWire
import SailVT
import SailWorkbench

/// Terminals: the window's terminals in tabs and splits. Each command changes the `Workbench` value
/// and `apply()` draws it, kept in user defaults; the first showing restores what lives.
@MainActor
public final class WorkbenchView: NSView {
    package static let arrangementKey = "workbench.arrangement"
    static let dividerStep = 10.0

    public let host: LocalHost
    public let strip: TabStrip
    public internal(set) var model = Workbench()
    public private(set) var panes: [PaneID: TerminalPane] = [:]
    var onTitle: @MainActor (String) -> Void = { _ in }
    /// Asked to show Terminals, for a command given while it is not shown.
    var onShow: @MainActor () -> Void = {}
    /// The tab Sessions shows, at each showing and each laying out while shown: what a test reads to
    /// find no frame drawn with another tab than the one asked.
    package var showing: @MainActor (TabID?) -> Void = { _ in }
    /// Who is signed in now and where they ask tickets, nil while no one is: a tab in a workspace
    /// asks it at every ticket (``SignedInTickets``), so it never holds a sign-in of its own.
    var signedIn: @MainActor @Sendable () -> (handle: String, tickets: any TicketSource)? = { nil }
    /// Asked to sign in again, for a runner tab whose sign-in lapsed.
    var onSignIn: @MainActor () -> Void = {}
    /// A runner tab in a workspace attached or went, or a chat there opened or went, so what counts
    /// its sessions counts again.
    var onRunnerTabs: @MainActor (_ project: String, _ name: String) -> Void = { _, _ in }
    /// This Mac's terminals changed (one opened, went, was titled, moved folder or ended) or could
    /// not be listed, which the pages of this Mac's workspaces say (``terminals(in:)``).
    var onSessions: @MainActor () -> Void = {}
    /// The tabs' list changed (one opened, closed, moved, renamed, retitled or selected): the Window
    /// menu lists them again.
    var onTabsListed: @MainActor () -> Void = {}
    /// Whether something outside the workbench holds the keys and keeps them while it redraws (the
    /// window band's jump field): no redraw gives them to a terminal or a chat then.
    var keysElsewhere: @MainActor () -> Bool = { false }
    private var listed = TabMenu(Workbench())
    /// How each of this Mac's panes whose session ended, the pane kept, ended ("Ended 11:02 · exit 3").
    private(set) var endings: [PaneID: String] = [:]
    /// The window is closed or in the Dock: no workspace's files are followed.
    var filesAway = false
    /// The folder each workspace's files panel was rooted at since the app started, by its key.
    var filesRoots: [String: FileName] = [:]
    /// Whether a person sees `window` now: a file pane slides only where one does.
    var windowSeen = FilesSupply.standard.windowSeen
    /// Starts a workspace for its files panel's Start, answering nil once started or what refused it.
    var startWorkspace: @MainActor (_ project: String, _ name: String) async -> [String]? = { _, _ in ["No one is signed in."] }

    var look: Look {
        didSet { paint() }
    }

    private let fonts: TerminalFonts
    /// The files panels' words in mono, as every list's.
    let labels: LabelFont
    /// The list the bar's workspace pop-up opens under it; its keys go to the pane in front when
    /// what held them is gone.
    package private(set) lazy var barPicker = {
        let picker = Picker(look: look, mono: labels)
        picker.side = .under
        picker.popover.fallback = { [weak self] in
            guard let self else { return nil }
            return model.focusedPane.flatMap { chats[$0.id] }?.composer.field ?? focused?.terminal
        }
        return picker
    }()
    /// The new chat the workspace list was opened for.
    var workspacesPane: PaneID?
    /// The files panels' questions' titles, as every sheet's.
    let titles: TitleFont
    private(set) var tabViews: [TabID: TabView] = [:]
    /// The toasts that say the selected tab's drops and downloads (`toastsOf`), over the tab views
    /// and under the banner.
    let toasts: ToastStack
    var toastsOf: TabID?
    /// The release of Sail staged to open next, said over every tab until the person closes it.
    package var updateReady: String? {
        didSet { if updateReady != oldValue { showDrops() } }
    }
    /// Restart, on the toast that says a release is ready.
    package var onRestart: @MainActor () -> Void = {}
    /// A runner's terminal attached again after its connection dropped, as when its server
    /// restarted for an upgrade.
    package var onReconnected: @MainActor () -> Void = {}
    /// How a tab's drops wait before a toast says one runs, and how its toasts wait while one
    /// says a result.
    package var dropWait = FilesSupply.standard.dropWait {
        didSet { toasts.clock = .waiting(dropWait) }
    }
    /// How a workspace's files connection waits between its attempts after a drop.
    package var reconnectWait = FilesSupply.standard.reconnectWait
    /// How a terminal's session waits between its attempts after a drop.
    package var terminalReconnectWait = Door.wallClock
    /// The bar over the tabs (``showBar()``).
    private(set) lazy var bar = makeBar()

    /// The one direction the bar, every files panel and every file pane lay out in, as the
    /// workbench places them by it: the panel's header in the bar stands over the panel on either side, and the
    /// panel's separator on its inner edge.
    override public var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection {
        didSet {
            bar.userInterfaceLayoutDirection = userInterfaceLayoutDirection
            tabViews.values.forEach { $0.stage.userInterfaceLayoutDirection = userInterfaceLayoutDirection }
        }
    }
    private var shownSelected: TabID?
    private let banner: Card
    private let emptyLabel = NSTextField(labelWithString: EmptyCard.noTerminal.words)
    private let emptyButton: SailButton
    /// The first restore is under way or done.
    package private(set) var started = false
    /// The terminals were shown, or asked to show for a tab about to open in them: a restore that
    /// leaves no tab then opens one, and a later first showing opens none.
    private var shownOnce = false
    /// A tab was drawn in this window, restored or opened: the person has opened something, so the
    /// end of a listing that comes later lands no one unasked, whether or not they have closed it
    /// since (``bringThisMac(landing:)``).
    private var drewATab = false
    /// Terminals asked to show for a tab not selected yet: shown once it is (``showAsked()``), so no
    /// frame shows the tab that was in front before, however long the tab waits on a listing.
    private var showWhenSelected = false
    private var pendingKeep: DispatchWorkItem?
    private var kept: Data?
    /// The kept arrangement restored but for this Mac's tabs, which wait on its terminals' listing:
    /// the person's from here on, so worth keeping.
    private(set) var arranged = false
    /// This Mac's terminals: being listed, listed, or why they could not be, no answer for this
    /// Mac's shells alone, which the pages of its workspaces say with Try Again (in flight while
    /// listed again); every other tab and the Sessions page go on.
    private var listing = Listing.listing
    enum Listing: Equatable {
        case listing, listed, unlisted(LocalWorkspaceView.Why), listingAgain(LocalWorkspaceView.Why)
    }
    /// The restore done, this Mac's terminals listed or said unlisted.
    var restored: Bool {
        arranged && listing != .listing
    }
    /// This Mac's terminals listed: restored, and no listing of them failed since.
    package var thisMacListed: Bool {
        arranged && listing == .listed
    }
    /// Why this Mac's terminals could not be listed, nil while nothing failed.
    package var unlisted: String? {
        switch listing {
        case let .unlisted(why), let .listingAgain(why): why.words
        case .listing, .listed: nil
        }
    }
    /// This Mac's kept tabs, each with its place, until its terminals are listed: kept with the
    /// arrangement at those places, and brought back there for what the listing that answers names
    /// live.
    private var unlistedTabs: [Arrangement.Placed] = []
    /// The place of the kept tab in front, while it is one of ``unlistedTabs``.
    private var keptFront: Int?
    /// The tab in front once the rest was restored: another in front when this Mac's tabs arrive
    /// was chosen by the person, and stays.
    private var frontRestored: TabID?
    /// This Mac's workspaces, by folder, removed from Sail while their shells end.
    private(set) var removing: Set<String> = []
    /// Workspaces asked to open, and sessions asked to start, before the first restore, done in turn
    /// once it has replaced the model; a session only for the person who asked for it there.
    private var pending: [@MainActor () -> Void] = []
    /// What waits on the first listing of this Mac's terminals through ``whenListed(_:)``: run
    /// after ``pending`` once it lists them, forgotten when it fails.
    private var listedThen: [@MainActor () -> Void] = []
    /// Shells of this Mac asked for while its terminals are unlisted, opened once they are listed
    /// again or that fails too.
    private var shellsAsked: [@MainActor () -> Void] = []
    /// The control plane signed in to, which with the handle says who asked for a queued start.
    var controlPlane: @MainActor () -> String = { "" }

    /// Who is signed in, on which control plane; nil, no one.
    private var asker: [String]? {
        signedIn().map { [controlPlane(), $0.handle] }
    }
    /// Runner tabs kept aside while no one is signed in, and whose they are: still kept with the
    /// arrangement, and brought back by that person's sign-in alone.
    private(set) var held: [Arrangement.Tab] = []
    private var heldFor: String?
    /// The chat panes, by pane.
    var chats: [PaneID: ChatPane] = [:]
    /// Every chat's one reader, as the person signed in now.
    let readers = ChatReaders()
    /// The API as the person signed in now, for a chat's calls; and what reads a chat, the same
    /// sign-in on its long-poll transport.
    var chatClient: @MainActor () -> SailClient? = { nil }
    var chatReader: @MainActor () -> SailClient? = { nil }
    /// Each chat's conversation, kept while its sign-in is away, by its session: what it read, and
    /// the answers to what it asked, which come back with it.
    var parked: [String: ChatConversation] = [:]
    /// Who the chats were read as, which a sign-out keeps them for.
    var chatPerson: String?
    /// The chats' way through their harness's own sign-in, and the sheet showing it.
    package private(set) lazy var signIns: SignInFlow = {
        let flow = SignInFlow { [weak self] in self?.chatClient() }
        flow.onChange = { [weak self] in self?.signInChanged() }
        return flow
    }()

    package var signInSheet: SignInSheet?
    /// The sweeps of the person's live sessions, what the newest found, and the one under way.
    var sweep = SessionsSweep()
    package var sweeping: Task<Void, Never>?
    /// Who the last sweep was for; nil once no one is signed in, so their next sign-in sweeps again.
    var sweptFor: String?
    /// The time now, for the sweep's age and the landing's wait: the wall's, or a test's.
    var now: @MainActor () -> Date = { Date() }
    /// How the person signed in now works, as the server last said it to this Mac; nil when it never
    /// has, or no one is signed in.
    var preference: FormPreference?
    /// The person's starts, which a new chat's harness and mode follow.
    var memory: @MainActor () -> ModeMemory = { ModeMemory() }
    /// Keeps, among the person's starts, the models a harness listed for a chat of theirs and
    /// the one they chose.
    var keepModels: @MainActor (ModelMemory, String) -> Void = { _, _ in }
    /// Where a landing is or why it opened no chat, said in the empty card until a tab opens.
    var empty: EmptyCard?
    /// The landing under way, if any: one at a time.
    var landing: Landing?
    /// Wakes a landing still waiting for the first round once its wait is out.
    var landingWake: Timer?
    /// The sessions whose tabs the person closed here while they ran on, which no sweep brings back
    /// in this run of the app; Open on their workspace opens them again, and they leave it.
    var closedHere: Set<String> = []
    /// The newest move asked of each new chat still open, so only that choice's answer moves it.
    var moves: [PaneID: Int] = [:]
    /// Asked to show Workspaces: the empty card's Workspaces.
    var onWorkspaces: @MainActor () -> Void = {}
    /// Asked to open New session for workspace `place` from `anchor`, the strip's +.
    var onNewSession: @MainActor (_ place: Place, _ anchor: NSView) -> Void = { _, _ in }
    /// Shows files of this Mac, by path, chosen in Finder; a test's own.
    package var showInFinder = FilesSupply.standard.showInFinder
    /// Where downloads land: this Mac's Downloads folder; a test's own.
    package var downloadsFolder = FilesSupply.standard.downloadsFolder
    /// Opens a sign-in's page in the person's browser; the drive's own.
    package var openSignInPage: @MainActor (URL) -> Void = { NSWorkspace.shared.open($0) }

    convenience init(fonts directory: URL, helper: String?, look: Look, defaults: UserDefaults = .standard, home: String = NSHomeDirectory()) throws(ShellError) {
        let host: LocalHost
        do {
            host = try LocalHost(binary: helper)
        } catch {
            throw .host("this Mac's terminal host has no place to listen: \(error)")
        }
        try self.init(fonts: directory, host: host, look: look, defaults: defaults, home: home)
    }

    /// Where the arrangement is kept, which workspaces show their files, and this Mac's workspaces:
    /// the app's own defaults, or a test's.
    let defaults: UserDefaults
    /// This Mac's workspaces, which its tabs are called by and its files read in: the one list the
    /// shell's Workspaces section draws too, kept in ``defaults`` with `home` the person's home, or
    /// a test's.
    let locals: LocalWorkspaces

    init(fonts directory: URL, host: LocalHost, look: Look, defaults: UserDefaults = .standard, home: String = NSHomeDirectory()) throws(ShellError) {
        self.look = look
        self.host = host
        self.defaults = defaults
        locals = LocalWorkspaces(home: home, defaults: defaults)
        do {
            fonts = try TerminalFonts(directory: directory)
            labels = try LabelFont(directory: directory)
            titles = try TitleFont(directory: directory)
        } catch {
            throw .resources("the terminal's fonts cannot be read: \(error)")
        }
        banner = Card(look: look, mono: labels)
        strip = TabStrip(look: look)
        toasts = ToastStack(look: look)
        emptyButton = SailButton(EmptyCard.noTerminal.button ?? "", kind: .primary, look: look, target: nil, action: #selector(WorkbenchView.emptyPressed))
        super.init(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        model.localWorkspaces = locals.all
        compose()
        toasts.onAction = { [weak self] in $0 == Self.updateToast ? self?.onRestart() : self?.dropActed($0) }
        toasts.onClose = { [weak self] in $0 == Self.updateToast ? self?.updateReady = nil : self?.dropClosed($0) }
        toasts.onLeft = { [weak self] in if $0 != Self.updateToast { self?.dropClosed($0) } }
        addSubview(toasts, positioned: .above, relativeTo: bar)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override public var isFlipped: Bool {
        true
    }

    public var focused: TerminalPane? {
        model.focusedPane.flatMap { panes[$0.id] }
    }

    /// The empty card's words and its button while no tab is open: what the drive reads and clicks.
    package var emptyCard: (words: String, button: NSButton?)? {
        emptyLabel.isHiddenOrHasHiddenAncestor ? nil : (emptyLabel.stringValue, emptyButton.isHidden ? nil : emptyButton)
    }

    /// The first showing restores what lives, or, a local page having restored none, opens a
    /// shell as a first showing always did; every showing gives the focused pane the keys and
    /// leaves no ask to show waiting (``showForATab()``).
    func shown() {
        showWhenSelected = false
        if let focused, !keysElsewhere() { window?.makeFirstResponder(focused.terminal) }
        if !keysElsewhere() { model.focusedPane.flatMap { chats[$0.id] }?.focusField() }
        sweepWhenStale()
        if !shownOnce, arranged, model.tabs.isEmpty, held.isEmpty, !awaitingThisMac { land(asked: false) }
        shownOnce = true
        restoreOnce()
    }

    /// The terminals to show for a tab about to open in them, once it is selected
    /// (``showAsked()``), so their first showing opens no other; the restore it may wait on begun.
    /// False, nothing asked, while an earlier ask waits for its tab: Workspaces keeps the keys until
    /// that tab lands, so a second Return or press there would open a second tab.
    func showForATab() -> Bool {
        guard !showWhenSelected else { return false }
        shownOnce = true
        showWhenSelected = true
        restoreOnce()
        return true
    }

    /// The ask to show ended with no tab to show, so the next is taken.
    func dropAsk() {
        showWhenSelected = false
    }

    /// The tab asked for (``showForATab()``) selected, or the card said in its place: the terminals
    /// shown now, in the same turn, never before.
    func showAsked() {
        guard showWhenSelected else { return }
        showWhenSelected = false
        onShow()
    }

    override public func viewDidUnhide() {
        super.viewDidUnhide()
        showing(model.selected)
    }

    override public func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        if !isHiddenOrHasHiddenAncestor { showing(model.selected) }
    }

    /// What lives restored, once, whether or not the terminals are shown: the local pages list
    /// them. A restore that finds none opens a tab only for the terminals shown, never for the page.
    func restoreOnce() {
        guard !started else { return }
        started = true
        Task { await restore() }
    }

    /// The terminals of this Mac's workspace at folder `path` as its page knows them: being listed
    /// until the first restore lists them, unlisted while it could not.
    func terminals(in path: String) -> LocalWorkspaceView.Terminals {
        switch listing {
        case .listing: .listing
        case .listed: .listed(model.localSessions(in: path, ended: endings))
        case let .unlisted(why): .unlisted(why)
        case let .listingAgain(why): .listingAgain(why)
        }
    }

    /// Kept tabs of this Mac's wait on the first listing of its terminals: nothing lands meanwhile.
    private var awaitingThisMac: Bool {
        listing == .listing && !unlistedTabs.isEmpty
    }

    /// This Mac's workspaces changed: its tabs are called by them as they are now.
    func localsChanged() {
        change { $0.localWorkspaces = locals.all }
    }

    /// A shell in a new tab in this Mac's folder `path`, shown: New Shell on a workspace's page or
    /// row. Asked before the first restore, it opens once that is done.
    func openShell(in path: String) {
        guard showForATab() else { return }
        guard arranged else { return pending.append({ [weak self] in self?.openTab(in: .thisMac(folder: path)) }) }
        openTab(in: .thisMac(folder: path))
    }

    /// `then` run once this Mac's terminals are listed: now when they are, else after the first
    /// restore lists them, asked for now; false, nothing kept, when that listing failed, and nothing
    /// kept once it does. Remove from Sail counts and ends shells only so.
    @discardableResult
    func whenListed(_ then: @escaping @MainActor () -> Void) -> Bool {
        switch listing {
        case .listed:
            then()
        case .listing:
            listedThen.append(then)
            restoreOnce()
        case .unlisted, .listingAgain:
            return false
        }
        return true
    }

    /// Try Again on a listing of this Mac's terminals that failed: listed once more, as the restore
    /// lists them; nothing else is asked again.
    func listAgain() {
        guard case let .unlisted(why) = listing else { return }
        listing = .listingAgain(why)
        onSessions()
        Task { await bringThisMac(landing: false) }
    }

    /// This Mac's terminals listed and what the listing names live of its kept tabs brought back at
    /// their places, the kept front tab coming to the front unless the person chose another since
    /// the rest was restored, with each live shell no tab holds; with no tab open, Sessions once
    /// shown and none ever drawn (``drewATab``), the person lands as a restore lands them, after a
    /// failed listing too when `landing`.
    /// The shells asked for meanwhile open after it, answered or not.
    private func bringThisMac(landing: Bool) async {
        let live = await listThisMac()
        if let live {
            let front = model.selected == frontRestored ? keptFront : nil
            let made = model.adopt(unlistedTabs, live: live, home: locals.home, front: front)
            unlistedTabs = []
            keptFront = nil
            for id in made {
                if let pane = model.panes[id], !opened(pane, start: .resume, points: points) { model.close(id) }
            }
        }
        if live != nil || landing {
            if shownOnce, !drewATab, model.tabs.isEmpty, held.isEmpty, shellsAsked.isEmpty { land(asked: false) } else { apply() }
            onSessions()
        }
        let waiting = live == nil ? [] : listedThen
        listedThen = []
        waiting.forEach { $0() }
        let asked = shellsAsked
        shellsAsked = []
        asked.forEach { $0() }
    }

    /// This Mac's live sessions, its host made to serve first, each wait bounded by the host's own
    /// (``LocalHost/ensureServing(telling:)``, ``SessionListing/sessions(at:timeout:)``); nil, no
    /// answer, why kept in ``listing`` for the pages of this Mac's workspaces.
    private func listThisMac() async -> [String]? {
        do {
            try await host.ensureServing { [weak self] sentence in await self?.tell(sentence) }
            let listed = try await SessionListing.sessions(at: host.address)
            listing = .listed
            return listed.filter(\.live).map(\.name)
        } catch {
            listing = .unlisted(LocalWorkspaceView.Why(words: Said.sentence("\(error)"), command: (error as? ShellError)?.command))
            onSessions()
            return nil
        }
    }

    /// Remove from Sail, confirmed: every terminal opened in this Mac's workspace at folder `path`
    /// ends, its question asked already, its tab closing with its last one, and the workspace
    /// leaves the list once the host has answered for them, ``removing`` meanwhile, so no shell of
    /// it is Home's; those the host does not confirm ended leave with it, told to `mayStillRun` in
    /// one sentence naming them; asked before the first restore, once that has listed them.
    func remove(_ path: String, mayStillRun: @escaping @MainActor (String) -> Void) {
        whenListed { [weak self] in
            guard let self else { return }
            let ending = leaving(elsewhere: model.localSessions(in: path, ended: [:]).compactMap { self.panes[$0.pane] })
            guard !ending.isEmpty else {
                locals.remove(path)
                return
            }
            removing.insert(path)
            onSessions()
            end(ending, leavingUnconfirmed: true) { [weak self] left in
                guard let self else { return }
                removing.remove(path)
                _ = locals.remove(path)
                guard !left.isEmpty else { return }
                mayStillRun(EndOutcome.mayStillRun(left.map(\.title), left.flatMap(\.why), onThisMac: true))
            }
        }
    }

    /// Pane `id` focused and its tab chosen: Open on a workspace of this Mac's row.
    func focus(_ id: PaneID) {
        change { $0.focus(id) }
    }

    /// The kept arrangement restored but for this Mac's tabs, the sweep started and the person
    /// landed, then this Mac's terminals listed and its kept tabs brought back at their places: its
    /// host, however long it takes to answer or fail, never holds up another tab.
    private func restore() async {
        let kept = defaults.data(forKey: Self.arrangementKey).flatMap { try? JSONDecoder().decode(Arrangement.self, from: $0) }
        let person = signedIn()?.handle
        model = Workbench.restore(kept, live: kept?.runnerSessions(for: person) ?? [], home: locals.home, for: person)
        if let kept, kept.version == Arrangement.currentVersion {
            unlistedTabs = kept.thisMacTabs
            keptFront = kept.selected.flatMap { front in unlistedTabs.contains { $0.index == front } ? front : nil }
        }
        model.localWorkspaces = locals.all
        if person == nil, let kept {
            held = kept.runnerTabs
            heldFor = kept.runner
        }
        arranged = true
        for pane in model.panes.values.sorted(by: { $0.id < $1.id }) {
            if !opened(pane, start: .resume, points: FontLadder.standard) { model.close(pane.id) }
        }
        model.fit(in: room, minimum: minimum(of: Array(panes.values)), scale: scale)
        frontRestored = model.selected
        let waiting = pending
        pending = []
        sweepFor(person)
        if shownOnce, model.tabs.isEmpty, waiting.isEmpty, held.isEmpty, !awaitingThisMac { land(asked: false) } else { apply() }
        waiting.forEach { $0() }
        await bringThisMac(landing: true)
    }

    /// Who is signed in changed: signed out, the runner tabs leave the window and keep their
    /// places for that person, their sessions running on; that person signed in again, they come
    /// back attached; anyone else signed in, they are dropped.
    func standingChanged() {
        showWhenSelected = false
        readers.signedIn(chatReader())
        guard arranged else { return }
        let person = signedIn()?.handle
        model.setPerson(person)
        sweepFor(person)
        guard let person else {
            let leaving = panes.values.filter(\.place.onRunner), talking = Array(chats.values)
            guard !leaving.isEmpty || !talking.isEmpty else { return }
            if held.isEmpty { heldFor = Self.runnerPerson(of: leaving) ?? chatPerson }
            held += model.arrangement.runnerTabs
            leaving.forEach { $0.detach() }
            leaving.forEach(remove)
            talking.forEach(park)
            return apply()
        }
        defer {
            chatPerson = person
            chats.values.forEach { $0.follow() }
        }
        guard !held.isEmpty else { return }
        if heldFor != person { parked = [:] }
        let coming = heldFor == person ? model.adopt(held) : []
        held = []
        heldFor = nil
        for id in coming {
            if let pane = model.panes[id], !opened(pane, start: .resume, points: points) { model.close(id) }
        }
        if model.selectedTab == nil, let tab = coming.lazy.compactMap(model.tab(holding:)).first { model.select(tab.id) }
        apply()
    }

    /// The person the runner panes `views` were reached as.
    private static func runnerPerson(of views: [TerminalPane]) -> String? {
        views.map(\.person).first { !$0.isEmpty }
    }

    /// The person signed in again: each of their runner terminals whose session ended for want of a
    /// sign-in attaches again by itself.
    func signedInAgain() {
        guard let person = signedIn()?.handle else { return }
        panes.values.filter { $0.person == person }.forEach { $0.signedInAgain() }
    }

    /// The Mac woke, or its network reaches somewhere again: every terminal and every files panel
    /// whose connection is down tries now, once, instead of sitting out its wait or staying
    /// stopped until asked; a terminal that is attached proves its connection (``TerminalPane/reconnect()``).
    func reached() {
        panes.values.forEach { $0.reconnect() }
        tabViews.values.forEach { $0.stage.panel?.reconnect() }
    }

    func detachAll() {
        keep()
        panes.values.forEach { $0.detach() }
        chats.values.forEach { $0.stopFollowing() }
    }

    /// Whether `window`'s keys are with `view` or inside it already: a chat whose reply the person
    /// selected keeps the selection, the window key or not.
    private static func holds(_ window: NSWindow?, in view: NSView) -> Bool {
        (window?.firstResponder as? NSView)?.isDescendant(of: view) == true
    }

    /// Its window's key changes, told to the model: a chat's turn is seen only in a key window.
    private var keyWatch: [any NSObjectProtocol] = []

    /// Out of a window, its sweep stops; back in one, it goes on as when the window comes back
    /// (``away(_:)``).
    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        for watch in keyWatch { NotificationCenter.default.removeObserver(watch) }
        keyWatch = []
        guard let window else { return stopSweeping() }
        keyWatch = [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification].map { name in
            NotificationCenter.default.addObserver(forName: name, object: window, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { self?.keyChanged() }
            }
        }
        keyChanged()
        if !isHidden { sweepWhenStale() }
    }

    private func keyChanged() {
        let key = window?.isKeyWindow == true
        guard key != model.windowKey else { return }
        model.setWindowKey(key)
        apply()
    }

    /// Draws the model, by frames and `isHidden` only (W2), and keeps it soon after.
    func apply() {
        if model.focusedPane?.id != shownFocus {
            shownFocus = model.focusedPane?.id
            focusMoves += 1
        }
        endRenamesLeftBehind()
        for (id, view) in tabViews where !model.tabs.contains(where: { $0.id == id }) {
            view.stage.end()
            view.removeFromSuperview()
            tabViews[id] = nil
        }
        model.tabs.forEach { _ = tabView($0.id) }
        prepareFiles()
        connectFiles()
        for tab in model.tabs {
            let view = tabView(tab.id)
            view.isHidden = tab.id != model.selected
            layout(tab, in: view)
        }
        showDrops()
        panes.values.forEach { $0.begin() }
        if !model.tabs.isEmpty {
            empty = nil
            drewATab = true
        }
        let noTabs = model.tabs.isEmpty && arranged && !awaitingThisMac
        if noTabs, emptyLabel.isHidden { emptyLabel.textColor = NSColor(look.textSecondary) }
        emptyLabel.isHidden = !noTabs
        emptyButton.isHidden = emptyLabel.isHidden || emptySaid.button == nil
        emptyLabel.stringValue = emptySaid.words
        if let title = emptySaid.button, emptyButton.title != title { emptyButton.title = title }
        showTitles()
        if let focused, !isHidden, !strip.isRenaming, !filesHoldTheKeys, !keysElsewhere(), window?.firstResponder !== focused.terminal { window?.makeFirstResponder(focused.terminal) }
        focusChat()
        keepSoon()
    }

    /// The keys to the focused chat's field, unless it has them, the tree holds them, a tab is being
    /// renamed or the jump field holds them.
    func focusChat() {
        if let chat = model.focusedPane.flatMap({ chats[$0.id] }), !isHidden, !strip.isRenaming, !filesHoldTheKeys, !keysElsewhere(), !Self.holds(window, in: chat) { chat.focusField() }
    }

    /// A redraw ends a rename only when another tab was chosen, the tab selected before still
    /// there (a selection moved by its tab closing is no one's choice, and closing a tab selects
    /// none), or when the renamed tab itself is gone; the name typed is kept. Any other redraw (a
    /// focus change, a shell ending in another tab, a change of look) leaves the field as it is, so
    /// Escape still keeps nothing.
    private func endRenamesLeftBehind() {
        let chosen = shownSelected.map { shown in shown != model.selected && model.tabs.contains { $0.id == shown } } ?? false
        shownSelected = model.selected
        let left = strip.tabs.filter { tab in
            tab.field != nil && (chosen && tab.id != model.selected || !model.tabs.contains { $0.id == tab.id })
        }
        left.forEach { $0.endRename() }
    }

    func showTitles() {
        let items = model.tabs.map { tab in
            TabStrip.Item(
                id: tab.id, title: model.title(of: tab.id), zoomed: tab.zoomed != nil,
                unended: tab.layout.leaves.contains { panes[$0]?.unended == true }, chat: model.panes[tab.focused]?.converses == true, mark: model.mark(of: tab.id)
            )
        }
        strip.show(items, selected: model.selected)
        showBar()
        let tabs = TabMenu(model)
        if tabs != listed {
            listed = tabs
            onTabsListed()
        }
        onTitle(model.selectedTab.map { model.title(of: $0.id) } ?? ShellApp.title)
        onSessions()
    }

    /// The selected tab laid out again, the rest as it was: a divider moved by drag or key.
    private func layoutSelected() {
        guard let tab = model.selectedTab, let view = tabViews[tab.id] else { return }
        layout(tab, in: view)
        keepSoon()
    }

    /// `tab` laid out again and the bar said again, the keys left where they are: a file pane's
    /// slide in ended.
    func layoutAgain(_ tab: Tab) {
        guard let view = tabViews[tab.id] else { return }
        layout(tab, in: view)
        showBar()
    }

    /// Every tab laid out at the new size, and the bar's header as wide as the files panel now
    /// stands: the window resized, zoomed or full screen changes it with no drag.
    override public func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        model.tabs.forEach { tab in tabViews[tab.id].map { layout(tab, in: $0) } }
        showBar()
    }

    /// The focused pane as last drawn, and how many times the focus moved since the workbench was
    /// made: what tells a late end whether the person moved since it began.
    private var shownFocus: PaneID?
    private var focusMoves = 0

    /// How many times a tab's panes were laid out: what a change of look leaves alone.
    package private(set) var tabLayouts = 0

    private func layout(_ tab: Tab, in view: TabView) {
        tabLayouts += 1
        if view.frame != roomFrame { view.frame = roomFrame }
        let give = filePaneGive(of: tab, in: view, panelWidth: filesBesideWidth(of: tab, in: view)), held = view.stage.slide?.opening == true ? 0 : give
        let room = placeFiles(of: tab, in: view, trailing: held)
        placeFilePane(of: tab, in: view, room: room, give: give, held: held)
        let frames = model.frames(of: tab.id, in: room, scale: scale)
        for id in tab.layout.leaves {
            let dimmed = frames.panes.count > 1 && id != tab.focused
            if let chat = chats[id] {
                chat.isHidden = frames.panes[id] == nil
                if let frame = frames.panes[id], chat.frame != frame { chat.frame = frame }
                chat.isDimmed = dimmed
            }
            guard let pane = panes[id] else { continue }
            pane.isHidden = frames.panes[id] == nil
            if let frame = frames.panes[id], pane.frame != frame { pane.frame = frame }
            pane.isDimmed = dimmed
        }
        view.show(frames.dividers, look: look)
        if tab.id == model.selected { showDrops() }
    }

    func tabView(_ id: TabID) -> TabView {
        if let view = tabViews[id] { return view }
        let room = TabView(frame: roomFrame, stage: FilesStage(host: self, look: look, mono: labels, titles: titles, defaults: defaults, home: locals.home, dividing: "the terminals and the file"))
        room.stage.userInterfaceLayoutDirection = userInterfaceLayoutDirection
        room.onDrag = { [weak self] path, position in self?.drag(path, to: position) }
        room.onDragEnded = { [weak self] in self?.keepSoon() }
        addSubview(room, positioned: .below, relativeTo: toasts)
        tabViews[id] = room
        return room
    }

    /// Whether a keep of the arrangement is scheduled and not yet done: what tells a change's write
    /// is still to come.
    package var isKeepingSoon: Bool {
        pendingKeep != nil
    }

    /// Keeps the arrangement a moment after the last change, so a burst of changes (held keys, a
    /// drag) writes once; quitting keeps it at once.
    func keepSoon() {
        pendingKeep?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.keep() }
        }
        pendingKeep = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Look.Timing.keep, execute: work)
    }

    private func keep() {
        pendingKeep?.cancel()
        pendingKeep = nil
        let arrangement = model.arrangement(runner: held.isEmpty ? signedIn()?.handle : heldFor, holding: held).placing(unlistedTabs)
        guard arranged, let data = try? JSONEncoder().encode(arrangement), data != kept else { return }
        defaults.set(data, forKey: Self.arrangementKey)
        kept = data
    }

    /// The terminal for `pane`, on this Mac or reached as whoever is signed in now, in no tab yet;
    /// `kept`, its tickets stay that person's past a sign-out, so the end a sign-out asks of it
    /// still reaches the runner, since Sail's sign-out forgets the session on this Mac alone.
    func terminal(_ pane: Pane, start: TerminalPane.Start, points: Double, kept: Bool = false) throws(ShellError) -> TerminalPane {
        let reached = pane.place.onRunner ? signedIn() : nil
        let tickets = reached.map { reached in
            kept ? SignedInTickets(for: reached.handle) { reached } : SignedInTickets(for: reached.handle, current: signedIn)
        }
        return try TerminalPane(pane, start: start, host: host, runner: tickets, person: reached?.handle ?? "", fonts: fonts, points: points, mono: labels, look: look, reconnectWait: terminalReconnectWait)
    }

    /// The view for `pane`, added once to its tab's view; nil, said in the banner, when it cannot
    /// be made.
    @discardableResult
    func makeView(_ pane: Pane, start: TerminalPane.Start, points: Double) -> TerminalPane? {
        guard let tab = model.tab(holding: pane.id) else { return nil }
        let view: TerminalPane
        do {
            view = try terminal(pane, start: start, points: points)
        } catch {
            banner.show(Said.sentence(error.description), tone: .error)
            return nil
        }
        view.onEvent = { [weak self] view, event in self?.handle(event, from: view) }
        view.onSignIn = { [weak self] in self?.onSignIn() }
        view.onClose = { [weak self] view in
            self?.remove(view)
            self?.apply()
        }
        view.onDrop = { [weak self, id = pane.id] request in self?.drops(holding: id)?.add(request) }
        view.onRefused = { [weak self, id = pane.id] words in self?.drops(holding: id)?.refuse(words) }
        view.terminal.contextMenu = { [weak self] in self?.paneMenu() }
        view.terminal.onFocus = { [weak self, id = pane.id] in self?.focusClicked(id) }
        if pane.place.onRunner {
            view.terminal.linkIn = { [weak self, id = pane.id] text, column in
                self?.model.panes[id]?.elsewhere == false ? TerminalPath.find(in: text, at: column)?.range : nil
            }
            view.terminal.onLink = { [weak self, weak view] text, column in
                guard let self, let view else { return }
                openTerminalPath(in: text, at: column, from: view)
            }
        }
        panes[pane.id] = view
        tabView(tab.id).addPane(view)
        return view
    }

    /// The view for `pane`, a chat's or a terminal's; false when it cannot be made.
    func opened(_ pane: Pane, start: TerminalPane.Start, points: Double) -> Bool {
        pane.converses ? makeChat(pane) != nil : makeView(pane, start: start, points: points) != nil
    }

    private func open(_ id: PaneID, start: TerminalPane.Start = .open, points: Double) {
        if let pane = model.panes[id], !opened(pane, start: start, points: points) {
            model.close(id)
        }
        apply()
    }

    private func remove(_ view: TerminalPane) {
        endings[view.id] = nil
        model.close(view.id)
        view.removeFromSuperview()
        panes[view.id] = nil
        runnerTabsChanged(in: view.place)
    }

    /// A session of the person's in `place` came or went from this window, a terminal's or a chat's.
    func runnerTabsChanged(in place: Place) {
        guard case let .workspace(project, name) = place else { return }
        onRunnerTabs(project, name)
    }

    private func handle(_ event: SessionEvent, from view: TerminalPane) {
        switch event {
        case .phase(.attached):
            runnerTabsChanged(in: view.place)
            if view.place.onRunner, view.attaches > 1 { onReconnected() }
        case let .screen(.title(title)):
            model.setTitle(title, of: view.id)
            showTitles()
        case let .screen(.workingDirectory(folder)):
            model.setFolder(folder, of: view.id)
            onSessions()
        case let .phase(.ended(.ended(reason))) where Ending.closesPane(reason: reason, lived: ContinuousClock.now - view.opened):
            view.detach()
            remove(view)
            apply()
        case let .phase(.ended(end)) where !view.place.onRunner && end != .closed:
            endings[view.id] = Self.said(end, at: Date())
            onSessions()
        default:
            break
        }
    }

    /// A click made a pane the first responder: the model follows at once, the drawing next turn.
    func focusClicked(_ id: PaneID) {
        model.tab(holding: id).flatMap { tabViews[$0.id]?.stage.pane }?.keysTakenElsewhere()
        guard model.focusedPane?.id != id else { return }
        model.focus(id)
        applySoon()
    }

    /// Draws the model on the next turn, for a change told from inside AppKit's own first-responder
    /// change, which drawing now would re-enter.
    private func applySoon() {
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.apply() }
        }
    }

    private var scale: Double {
        window.map { Double($0.backingScaleFactor) } ?? 2
    }

    /// A tab's room, under the bar.
    package var room: CGSize {
        CGSize(width: Double(bounds.width), height: max(0, Double(bounds.height) - WorkbenchBar.height))
    }

    /// Where a tab's view stands: its room, under the bar.
    var roomFrame: NSRect {
        NSRect(origin: NSPoint(x: 0, y: WorkbenchBar.height), size: room)
    }

    /// The least a pane of the selected tab may be: 10 columns by 3 rows and the padding, at the
    /// largest font among its panes, so every pane keeps its own.
    private var minimum: CGSize {
        minimum(of: (model.selectedTab?.layout.leaves ?? []).compactMap { panes[$0] })
    }

    private func minimum(of views: [TerminalPane]) -> CGSize {
        var least = (width: 0.0, height: 0.0)
        for metrics in views.map(\.terminal.metrics) {
            least.width = max(least.width, Double(10 * metrics.width + 2 * metrics.padding.width) / metrics.scale)
            least.height = max(least.height, Double(3 * metrics.height + 2 * metrics.padding.height) / metrics.scale)
        }
        return CGSize(width: least.width, height: least.height)
    }

    /// Where a new pane opens: as the focused one, in the folder its shell reported when that is
    /// on this Mac, else where it opened; in the home folder with no tab. The folder is taken by its
    /// real path, as the workspaces' are, so a shell that went there through a link, or by a name
    /// typed in another case, is in the workspace holding it.
    func newPlace() -> Place {
        .thisMac(folder: model.folderForNewPane(hostNames: [Self.hostName], isFolder: Self.isFolder).map(LocalWorkspaces.real) ?? locals.home)
    }

    /// When a session of this Mac ended, its pane kept, as `locale` tells the time, and how, unless
    /// its program exited 0: "Ended 11:02", "Ended 11:02 AM · exit 3".
    static func said(_ end: SessionEnd, at date: Date, locale: Locale = .autoupdatingCurrent) -> String {
        let how: String? = if case let .ended(reason) = end, reason.hasPrefix("exited("), reason.hasSuffix(")") {
            reason == "exited(0)" ? nil : "exit " + reason.dropFirst("exited(".count).dropLast()
        } else {
            end.description
        }
        return Said.ended(date, how: how, locale: locale)
    }

    /// This Mac's name as `hostname` says it, read from the kernel: `ProcessInfo.hostName` asks
    /// the network, which can hold the main thread for seconds and has macOS ask the person for
    /// local network access. It names this Mac when no computer name is set, and is sent nowhere.
    package static let hostName: String = {
        var name = [CChar](repeating: 0, count: 256)
        gethostname(&name, name.count)
        return String(decoding: name.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }()

    static func isFolder(_ path: String) -> Bool {
        var folder: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &folder) && folder.boolValue
    }

    var points: Double {
        focused?.terminal.fontPoints ?? FontLadder.standard
    }

    private func drag(_ path: [Side], to position: Double) {
        guard model.drag(path, to: position, in: room, minimum: minimum, scale: scale) else { return }
        layoutSelected()
    }

    /// What the workbench's banner says now: for the drive.
    public var bannerSays: String? {
        banner.shown
    }

    /// The last sentence ``tell(_:)`` said, which the end of a restore leaves in the banner.
    private var told: String?

    /// Where the banner's top sits: 32 pt below the terminals' top under the bar, or lower, a small
    /// gap below the first row of the tallest font shown.
    private var bannerTop = NSLayoutConstraint()

    /// Says `sentence` in the banner for 10 s, unless something else is said meanwhile. The banner
    /// sits at the top of the terminals, below their first row and clear of a pane's own card at
    /// the foot, so it hides no first line and neither covers the other's actions.
    func tell(_ sentence: String) {
        let firstRow = panes.values.map { pane in
            let metrics = pane.terminal.metrics
            return Double(metrics.padding.height + metrics.height) / metrics.scale
        }.max() ?? 0
        bannerTop.constant = WorkbenchBar.height + max(Look.Space.x3l, firstRow + Look.Space.s)
        told = sentence
        banner.show(sentence)
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(Look.Timing.told))
            if self?.banner.shown == sentence { self?.banner.hide() }
        }
    }

    /// Workspace `name` of `project` beside this Mac's terminals, shown for it: a tab attached to
    /// each of the person's live sessions there that no tab holds, newest first, or a tab with a new
    /// one when there are none (or they cannot be listed); before the first restore, once it is done.
    func openWorkspace(project: String, name: String) {
        guard showForATab() else { return }
        openInWorkspace(project: project, name: name)
    }

    private func openInWorkspace(project: String, name: String) {
        let place = Place.workspace(project: project, name: name)
        guard arranged else { return pending.append({ [weak self] in self?.openInWorkspace(project: project, name: name) }) }
        guard let reached = signedIn() else { return openTab(in: place) }
        Task { [weak self] in
            let listed = try? await reached.tickets.sessions(in: project, workspace: name)
            self?.open(place, attaching: listed, for: reached.handle)
        }
    }

    /// Opens `place` for `person`, still the one signed in: a last tab attached to each of their
    /// live sessions there, terminal or chat, that no tab holds, the newest chosen; when every one
    /// is in a tab already, the newest's tab is chosen and nothing starts (a split of one of its
    /// panes starts one); with none, a new terminal.
    func open(_ place: Place, attaching listed: RunnerSessions?, for person: String) {
        guard signedIn()?.handle == person else { return }
        guard let listed else { return openTab(in: place) }
        let made = model.adopt(listing: listed, in: place, for: person, beside: held)
        closedHere.subtract(made.compactMap { model.panes[$0]?.session })
        open(made)
        guard let newest = made.last(where: { model.panes[$0] != nil }) ?? model.newestHeld(in: listed, for: person) else { return openTab(in: place) }
        model.focus(newest)
        apply()
        showAsked()
    }

    /// A new tab of a new session at `place`. One of this Mac's asked for while its terminals are
    /// being listed opens once that answers or fails; while they are unlisted it lists them again
    /// first, as Try Again does, the host made to serve and saying what that did, and opens once
    /// that answers, or says why it failed again.
    func openTab(in place: Place, agent: AgentStart? = nil) {
        guard place.onRunner || listing == .listed else {
            shellsAsked.append { [weak self] in self?.openNewTab(in: place, agent: agent) }
            return listAgain()
        }
        openNewTab(in: place, agent: agent)
    }

    private func openNewTab(in place: Place, agent: AgentStart?) {
        open(model.newTab(session: place.newSessionName, place: place, agent: agent), points: points)
        showAsked()
    }

    /// A new runner tab with a new session in workspace `name` of `project`, whatever its tabs
    /// hold already: `agent`, whose command the host composes and signs in, the tab titled by its
    /// harness and workspace, or a shell when it is nil, shown for it. Asked before the first restore
    /// (the section never shown yet), it opens once that is done, for the person who asked alone.
    func startSession(_ agent: AgentStart?, project: String, name: String) {
        guard showForATab() else { return }
        startInWorkspace(agent, project: project, name: name)
    }

    private func startInWorkspace(_ agent: AgentStart?, project: String, name: String) {
        guard arranged else {
            let askedBy = asker
            return pending.append({ [weak self] in
                guard let self, askedBy == asker else { return }
                startInWorkspace(agent, project: project, name: name)
            })
        }
        if let agent, agent.form == .chat { return openChat(agent, in: .workspace(project: project, name: name)) }
        openTab(in: .workspace(project: project, name: name), agent: agent)
    }

    /// ⌘T: a tab like the one in front (``openLikeFront()``), shown; asked before the first
    /// restore, once it is done, beside what it restores.
    @objc public func newTab(_: Any?) {
        guard showForATab() else { return }
        guard arranged else { return pending.append({ [weak self] in self?.openLikeFront() }) }
        openLikeFront()
    }

    @objc public func splitRight(_: Any?) {
        split(.sideBySide)
    }

    @objc public func splitDown(_: Any?) {
        split(.stacked)
    }

    private func split(_ axis: Axis) {
        let size = points
        let place = if let focused = model.focusedPane, focused.place.onRunner { focused.place } else { newPlace() }
        guard let id = model.split(axis, session: place.newSessionName, place: place, in: room, minimum: minimum, scale: scale) else {
            return NSSound.beep()
        }
        open(id, points: size)
    }

    @objc public func closePane(_: Any?) {
        if let file = filePaneHoldingKeys { return file.closePressed() }
        model.selected.map(strip.reveal)
        if let chat = model.focusedPane.flatMap({ chats[$0.id] }) { return closeChat(chat) }
        guard let pane = focused else { return }
        end(pane, asking: "Close this terminal?")
    }

    /// End Session on a workspace of this Mac's row: pane `id`'s session ended as Close ends it, its
    /// question naming the terminal, which is not on screen there.
    func endSession(_ id: PaneID) {
        guard let pane = panes[id] else { return }
        end(pane, asking: endQuestion(id))
    }

    /// What End Session asks: "Close Shell 2?", the terminal's row as its workspace's page names it.
    func endQuestion(_ id: PaneID) -> String {
        let workspace = model.panes[id].flatMap(model.localWorkspace(of:))?.name ?? ""
        return "Close \(model.tab(holding: id).map { LocalWords.row(model.title(of: id, in: $0), in: workspace) } ?? "this terminal")?"
    }

    private func end(_ pane: TerminalPane, asking question: String) {
        guard !leaving(elsewhere: [pane]).isEmpty else { return }
        closing([], [pane], question: question, detail: "The program running in it will end.")
    }

    /// Closes those of `views` whose keyboard is elsewhere by detaching them only: each session goes
    /// on where its keyboard is, which is said once. Ending one is done there, or after Take
    /// Keyboard. Answers the rest, whose sessions closing ends.
    private func leaving(elsewhere views: [TerminalPane]) -> [TerminalPane] {
        let elsewhere = views.filter(\.keyboardElsewhere)
        guard let first = elsewhere.first else { return views }
        let title = model.tab(holding: first.id).map { model.title(of: $0.id) } ?? "This terminal"
        let said = Card.fitting(title, width: min(Card.width, Double(bounds.width) - 2 * Look.Space.l)) { first.stillRunning($0) ?? $0 }
        for view in elsewhere {
            if let session = model.panes[view.id]?.session { closedHere.insert(session) }
            view.detach()
            remove(view)
        }
        apply()
        tell(said)
        return views.filter { !$0.keyboardElsewhere }
    }

    /// The tab a command acts on, brought into the strip's view first: the one whose menu it came
    /// from (a tab's menu acts on that tab, selected or not), else the selected one.
    private func shownTab(for sender: Any?) -> Tab? {
        let id = (sender as? NSMenuItem)?.representedObject as? TabID
        let tab = id.flatMap { id in model.tabs.first { $0.id == id } } ?? model.selectedTab
        if let tab { strip.reveal(tab.id) }
        return tab
    }

    @objc public func closeTab(_ sender: Any?) {
        guard let tab = shownTab(for: sender) else { return }
        close(tab)
    }

    /// Ends `tab`'s terminals, asking first when one may end a running program. Closing a tab
    /// chooses no tab: it is not selected first, so a rename open in another tab goes on.
    private func close(_ tab: Tab) {
        guard let stage = tabViews[tab.id]?.stage, stage.pane?.unsaved == true else { return closeTerminals(of: tab) }
        stage.askToLeave { [weak self] in
            self?.tabViews[tab.id]?.stage.pane?.finishClosing()
            self?.closeTerminals(of: tab)
        }
    }

    private func closeTerminals(of tab: Tab) {
        let talking = chats(of: tab), views = leaving(elsewhere: tab.layout.leaves.compactMap { panes[$0] })
        guard !talking.isEmpty || !views.isEmpty else { return }
        closing(talking, views, question: closeQuestion(for: tab, terminals: views.count, chats: talking.count), detail: views.count > 1 ? "Its \(views.count) terminals will end." : "The program running in it will end.")
    }

    /// What closing `tab`, of `count` terminals and `chats` chats, asks: a tab that is not the one
    /// shown, closed by its X from another, is named as the strip names it, so the question says
    /// which it means.
    func closeQuestion(for tab: Tab, terminals count: Int, chats: Int = 0) -> String {
        guard tab.id == model.selected else { return "Close \(model.title(of: tab.id))?" }
        return count + chats > 1 ? "Close this tab?" : chats > 0 ? "Close this chat?" : "Close this terminal?"
    }

    /// Closes every tab but this one, asking first as Close Tab does.
    @objc public func closeOtherTabs(_ sender: Any?) {
        guard let kept = shownTab(for: sender)?.id else { return }
        let others = model.tabs.filter { $0.id != kept }
        let talking = others.flatMap(chats(of:)), views = leaving(elsewhere: others.flatMap(\.layout.leaves).compactMap { panes[$0] })
        guard !talking.isEmpty || !views.isEmpty else { return }
        closing(talking, views, question: "Close the other tabs?", detail: "Their \(views.count == 1 ? "terminal" : "\(views.count) terminals") will end.")
    }

    /// Ends `talking`'s chats and `views`' sessions together, asking `question` once first when a
    /// chat's turn is open or a terminal may end a running program, as one not attached may: the
    /// detail says what ends of each, `detail` the terminals'.
    func closing(_ talking: [ChatPane], _ views: [TerminalPane], question: String, detail: String) {
        let turn = talking.first(where: \.conversation.asksBeforeEnding), program = views.contains(where: \.mayEndAProgram)
        guard turn != nil || program, let window else { return close(talking, views) }
        let kinds = [talking.isEmpty ? nil : "chat", views.isEmpty ? nil : "terminal"].compactMap(\.self).joined(separator: " and ")
        let said = [turn.map { "\($0.conversation.agent.display)'s turn stops and the chat ends." }, program ? detail : nil].compactMap(\.self)
        Confirmation.ask(question, detail: (said + ["Quitting Sail instead leaves every \(kinds) running."]).joined(separator: " "), action: "Close", on: window) { [weak self] close in
            if close { self?.close(talking, views) }
        }
    }

    private func close(_ talking: [ChatPane], _ views: [TerminalPane]) {
        endChats(talking)
        if !views.isEmpty { end(views) }
    }

    /// Ends `views`' sessions, then runs `then` once the host has answered for each. A pane stays
    /// until its host says its session ended (or had already), the focus moving on at once; when the
    /// host does not confirm, the pane says so and offers to end it again or to close it anyway,
    /// never vanishing as if it had ended; `leavingUnconfirmed`, as its workspace leaves Sail, it
    /// closes, and `then` is given those so left, by their tabs' titles, in the order ended.
    private func end(_ views: [TerminalPane], leavingUnconfirmed: Bool = false, then: @escaping @MainActor (_ left: [Left]) -> Void = { _ in }) {
        var ending: [(TerminalPane, Task<EndOutcome, Never>)] = []
        for view in views where panes[view.id] === view {
            guard let task = view.end() else {
                remove(view)
                continue
            }
            view.showEnding()
            ending.append((view, task))
        }
        focusPastEnding()
        apply()
        let moves = focusMoves
        Task { [weak self] in
            let left = await withTaskGroup(of: (Int, Left)?.self) { group in
                for (index, (view, task)) in ending.enumerated() {
                    group.addTask { [weak self] in
                        let outcome = await task.value
                        return await self?.settle(view, outcome, focusMovesAtEnd: moves, leaving: leavingUnconfirmed).map { (index, $0) }
                    }
                }
                var left: [(Int, Left)] = []
                for await case let ended? in group {
                    left.append(ended)
                }
                return left
            }
            then(left.sorted { $0.0 < $1.0 }.map(\.1))
        }
    }

    /// Moves the focus off a pane being ended to where its close will put it: the tab's most
    /// recently focused other pane, else the tab before's, else the one after's. A second ⌘W while
    /// the host answers closes the next pane, never the same one again. Moving it ends a zoom, so
    /// the pane the keys go to is one the person sees.
    private func focusPastEnding() {
        guard let focused = model.focusedPane, panes[focused.id]?.isEnding == true,
              let at = model.tabs.firstIndex(where: { $0.id == model.selected }) else { return }
        let tabs = model.tabs
        var order = [tabs[at]]
        order += tabs[..<at].reversed()
        order += tabs[(at + 1)...]
        let candidates = order.flatMap { $0.history.reversed() }
        guard let next = candidates.first(where: { panes[$0]?.isEnding == false }) else { return }
        model.focus(next)
    }

    /// What an end came to. An unconfirmed pane is shown, its tab selected and the pane focused,
    /// only when the focus has not moved since the end left it (`focusMovesAtEnd`, so moving away
    /// and back counts as moving); once the person has moved, the pane says so where it is and its
    /// tab is marked, the keys staying where the person is. `leaving`, it closes as Close Anyway
    /// closes it, and is what it returns, named as its page's row names it.
    private func settle(_ view: TerminalPane, _ outcome: EndOutcome, focusMovesAtEnd moves: Int, leaving: Bool) -> Left? {
        guard panes[view.id] === view else { return nil }
        guard !outcome.closesTab, case let .unconfirmed(why) = outcome else {
            remove(view)
            apply()
            return nil
        }
        guard !leaving else {
            let title = model.tab(holding: view.id).map { model.title(of: view.id, in: $0) } ?? "This terminal"
            remove(view)
            apply()
            return Left(title: title, why: why)
        }
        if focusMoves == moves { model.focus(view.id) }
        apply()
        view.showUnended(why, endAgain: { [weak self] in self?.end([view]) }, closeAnyway: { [weak self] in
            guard let self, panes[view.id] === view else { return }
            remove(view)
            apply()
        })
        return nil
    }

    /// A pane closed as its workspace left Sail, its end unconfirmed: what its page's row called it and
    /// the end's words.
    struct Left {
        let title: String
        let why: [String]
    }

    /// Zooms the focused terminal: the file pane hides while it is zoomed, and the keys go to the
    /// terminal.
    @objc public func zoomSplit(_: Any?) {
        change { $0.toggleZoom() }
        if filePaneHoldingKeys != nil || model.selectedTab?.zoomed != nil, let terminal = focused { window?.makeFirstResponder(terminal.terminal) }
    }

    /// Window ▸ Select Previous Split (⌘[ in Sessions alone, where Go ▸ Back lets the key go).
    @objc public func selectPreviousSplit(_: Any?) {
        guard !isHidden, !moveKeysAmongSides(next: false) else { return }
        change { $0.focusNeighbour(next: false) }
    }

    /// Window ▸ Select Next Split (⌘] in Sessions alone).
    @objc public func selectNextSplit(_: Any?) {
        guard !isHidden, !moveKeysAmongSides(next: true) else { return }
        change { $0.focusNeighbour(next: true) }
    }

    /// Focuses the pane the menu item's tag points to: its `Direction` in `Direction.allCases`.
    @objc public func selectSplit(_ sender: NSMenuItem) {
        guard Direction.allCases.indices.contains(sender.tag) else { return }
        let (direction, size, pixels) = (Direction.allCases[sender.tag], room, scale)
        if filePaneHoldingKeys != nil || filesHoldTheKeys { return _ = moveKeysTowardSide(direction, focusMoved: false) }
        let before = model.selectedTab?.focused
        change { $0.moveFocus(direction, in: size, scale: pixels) }
        _ = moveKeysTowardSide(direction, focusMoved: model.selectedTab?.focused != before)
    }

    @objc public func equalizeSplits(_: Any?) {
        let (size, least, pixels) = (room, minimum, scale)
        change { $0.equalize(in: size, minimum: least, scale: pixels) }
    }

    /// Moves the focused pane's nearest divider 10 pt the way the menu item's tag points: its
    /// `Direction` in `Direction.allCases`.
    @objc public func moveDivider(_ sender: NSMenuItem) {
        guard Direction.allCases.indices.contains(sender.tag) else { return }
        guard model.moveDivider(Direction.allCases[sender.tag], by: Self.dividerStep, in: room, minimum: minimum, scale: scale) else { return }
        layoutSelected()
    }

    @objc public func showPreviousTab(_: Any?) {
        change { $0.selectNeighbourTab(next: false) }
    }

    @objc public func showNextTab(_: Any?) {
        change { $0.selectNeighbourTab(next: true) }
    }

    /// The tab the menu item names, chosen from the strip's count or the Window menu, or by its key:
    /// selected, the tabs shown and it in view, also when it was selected already.
    @objc public func selectTab(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? TabID else { return }
        change { $0.select(id) }
        onShow()
        strip.reveal(id)
    }

    /// The widest a tab's title is listed in a menu before it is cut in the middle.
    static let listedTitleWidth = 280.0

    /// `title` as a tab menu lists it, in `font`, with `sign` after it by the strip's one rule:
    /// ``TabMark/signGap`` after the words (a kern on their last character), in their ink and weight.
    static func listed(_ title: String, sign: String?, font: NSFont) -> NSAttributedString {
        let listed = NSMutableAttributedString(string: title + (sign ?? ""), attributes: [.font: font]), words = title as NSString
        if sign != nil, words.length > 0 {
            listed.addAttribute(.kern, value: TabMark.signGap, range: words.rangeOfComposedCharacterSequence(at: words.length - 1))
        }
        return listed
    }

    /// Every tab as a menu item, in the strip's order (``TabMenu``): a slot for its mark and its
    /// form's icon, its title as the strip names it, cut in the middle past ``listedTitleWidth`` and
    /// whole in its tooltip, its sign after it, its key, the selected one checked. The strip's
    /// count and the Window menu list these.
    package func tabItems() -> [NSMenuItem] {
        let font = NSFont.menuFont(ofSize: 0)
        return TabMenu(model).entries.map { entry in
            let cut = NSAttributedString(string: entry.title, attributes: [.font: font]).cut(to: Self.listedTitleWidth).string
            let listed = Self.listed(cut, sign: entry.mark.sign, font: font)
            let item: NSMenuItem = SystemMenu.item(listed.string, key: entry.key ?? "", action: #selector(selectTab(_:)), target: self)
            if entry.mark.sign != nil { item.attributedTitle = listed }
            item.representedObject = entry.id
            item.state = entry.selected ? .on : .off
            item.toolTip = entry.title
            item.image = entry.chat ? TabIcon.chat(entry.mark, look: look) : TabIcon.terminal
            return item
        }
    }

    /// ⌘9 with eight tabs or fewer, where the last tab's item has its own number: a hidden item
    /// that selects the last tab, as the browsers' ⌘9 does; nil from nine tabs, where the last
    /// tab's item holds the key.
    package func lastTabItem() -> NSMenuItem? {
        guard let last = model.tabs.last, !TabMenu(model).entries.contains(where: { $0.key == TabMenu.lastKey }) else { return nil }
        let item = SystemMenu.hidden(SystemMenu.item("Select Last Tab", key: TabMenu.lastKey, action: #selector(selectTab(_:)), target: self))
        item.representedObject = last.id
        return item
    }

    /// The menu the strip's count opens.
    func tabsMenu() -> NSMenu {
        SystemMenu.menu("", tabItems())
    }

    @objc public func renameTab(_ sender: Any?) {
        guard let id = shownTab(for: sender)?.id else { return }
        strip.tabs.first { $0.id == id }?.rename()
    }

    @objc public func toggleLatency(_ sender: Any?) {
        focused?.toggleLatency(sender)
    }

    /// The workbench's own shortcuts are taken here, before the menu bar, which answers only after
    /// highlighting its menu's title (⌘D held 80 to 180 ms on the runner). The matching menu item's
    /// action is sent, validated as the menu would; a disabled one does nothing.
    override public func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard !isHidden, let item = Self.shortcut(for: event, in: NSApp.mainMenu, target: self), let action = item.action else {
            return super.performKeyEquivalent(with: event)
        }
        if validateMenuItem(item) { NSApp.sendAction(action, to: self, from: item) }
        return true
    }

    static func shortcut(for event: NSEvent, in menu: NSMenu?, target: AnyObject) -> NSMenuItem? {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        for item in menu?.items ?? [] {
            if let found = shortcut(for: event, in: item.submenu, target: target) { return found }
            guard item.target === target, !item.keyEquivalent.isEmpty, item.keyEquivalentModifierMask == modifiers else { continue }
            if item.keyEquivalent == event.charactersIgnoringModifiers { return item }
        }
        return nil
    }

    func change(_ command: (inout Workbench) -> Void) {
        command(&model)
        apply()
    }

    private func compose() {
        wantsLayer = true
        emptyLabel.font = .interface(.body)
        emptyButton.target = self
        let empty = NSStackView(views: [emptyLabel, emptyButton])
        empty.orientation = .vertical
        empty.spacing = Look.Space.m
        empty.translatesAutoresizingMaskIntoConstraints = false
        bannerTop = banner.topAnchor.constraint(equalTo: topAnchor, constant: WorkbenchBar.height + Look.Space.x3l)
        addSubview(empty)
        addSubview(bar)
        banner.stand(in: self, .above, toasts, held: [
            banner.centerXAnchor.constraint(equalTo: centerXAnchor),
            bannerTop,
            banner.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: Look.Space.l),
        ])
        NSLayoutConstraint.activate([empty.centerXAnchor.constraint(equalTo: centerXAnchor), empty.centerYAnchor.constraint(equalTo: centerYAnchor)])
        emptyLabel.isHidden = true
        emptyButton.isHidden = true
        strip.onSelect = { [weak self] id in self?.change { $0.select(id) } }
        strip.onMenu = { [weak self] id in self?.tabMenu(for: id) }
        strip.onClose = { [weak self] id in
            guard let self, let tab = model.tabs.first(where: { $0.id == id }) else { return }
            close(tab)
        }
        strip.onNew = { [weak self] in self?.plusPressed() }
        strip.onCount = { [weak self] in self?.tabsMenu() ?? SystemMenu.menu() }
        strip.onRename = { [weak self] id, name in
            if let name { self?.model.rename(id, to: name) }
            self?.applySoon()
        }
        strip.onMove = { [weak self] id, index in self?.change { $0.moveTab(id, to: index) } }
        paint()
    }

    private func paint() {
        layer?.backgroundColor = NSColor(look.palette.background).cgColor
        if !emptyLabel.isHidden { emptyLabel.textColor = NSColor(look.textSecondary) }
        emptyButton.look = look
        banner.look = look
        strip.look = look
        toasts.look = look
        bar.look = look
        barPicker.look = look
        panes.values.forEach { $0.look = look }
        repaintChats()
        tabViews.values.forEach { $0.paint(look) }
        tabViews.values.forEach { $0.stage.look = look }
        (window?.attachedSheet as? ConflictSheet)?.look = look
        signInSheet?.look = look
    }
}

extension WorkbenchView: NSMenuItemValidation {
    /// Every workbench command waits while a sheet is on the window. Select Previous and Next Split hold ⌘[ and ⌘] only in
    /// Sessions, and are off elsewhere, where the keys are Go ▸ Back's and Forward's (``ShellApp``'s, which let them go in Sessions):
    /// AppKit asks the menu bar for its items' state before it matches a key, and an item that is off but keeps its key takes the
    /// chord and does nothing.
    public func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(selectNextSplit(_:)) || item.action == #selector(selectPreviousSplit(_:)) {
            item.keyEquivalent = isHidden ? "" : item.action == #selector(selectNextSplit(_:)) ? "]" : "["
        }
        guard window?.attachedSheet == nil else { return false }
        let panes = model.selectedTab?.layout.leaves.count ?? 0
        switch item.action {
        case #selector(newTab(_:)), #selector(selectTab(_:)): return true
        case #selector(closeOtherTabs(_:)): return !isHidden && model.tabs.count > 1
        case #selector(selectNextSplit(_:)), #selector(selectPreviousSplit(_:)):
            return !isHidden && panes > 1
        case #selector(zoomSplit(_:)), #selector(equalizeSplits(_:)):
            return !isHidden && panes > 1
        default: return !isHidden && panes > 0
        }
    }
}

final class TabView: NSView {
    /// Its workspace's files: the panel once shown, the file pane while a file is open, and the
    /// tab's drops and downloads, its views standing in this one.
    let stage: FilesStage

    init(frame: NSRect, stage: FilesStage) {
        self.stage = stage
        super.init(frame: frame)
        stage.stand(in: self)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        nil
    }
    var onDrag: @MainActor ([Side], Double) -> Void = { _, _ in }
    var onDragEnded: @MainActor () -> Void = {}
    private var dividers: [DividerView] = []

    override var isFlipped: Bool {
        true
    }

    /// Adds a pane's view under the dividers; the only place a pane's view is added (W2).
    func addPane(_ pane: NSView) {
        addSubview(pane, positioned: .below, relativeTo: dividers.first)
    }

    func show(_ shown: [Divider], look: Look) {
        while dividers.count > shown.count {
            dividers.removeLast().removeFromSuperview()
        }
        while dividers.count < shown.count {
            let divider = DividerView()
            divider.onDrag = { [weak self] path, position in self?.onDrag(path, position) }
            divider.onDragEnded = { [weak self] in self?.onDragEnded() }
            addSubview(divider)
            dividers.append(divider)
        }
        for (view, divider) in zip(dividers, shown) {
            view.show(divider, color: NSColor(look.separatorStrong))
        }
    }

    /// The dividers take `look`'s colour where they are: a change of look moves nothing, so it lays
    /// nothing out, and a line's colour changes at once, never fading through both looks.
    func paint(_ look: Look) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        dividers.forEach { $0.line.backgroundColor = NSColor(look.separatorStrong).cgColor }
        CATransaction.commit()
    }
}

final class DividerView: NSView {
    var onDrag: @MainActor ([Side], Double) -> Void = { _, _ in }
    var onDragEnded: @MainActor () -> Void = {}
    private var divider: Divider?
    let line = CALayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.addSublayer(line)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    func show(_ divider: Divider, color: NSColor) {
        self.divider = divider
        frame = divider.hitArea
        line.frame = CGRect(x: divider.line.minX - frame.minX, y: divider.line.minY - frame.minY, width: divider.line.width, height: divider.line.height)
        line.backgroundColor = color.cgColor
        window?.invalidateCursorRects(for: self)
    }

    override var isFlipped: Bool {
        true
    }

    override var mouseDownCanMoveWindow: Bool {
        false
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: divider?.axis == .stacked ? .resizeUpDown : .resizeLeftRight)
    }

    override func mouseDown(with _: NSEvent) {}

    override func mouseUp(with _: NSEvent) {
        onDragEnded()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let divider, let room = superview else { return }
        let point = room.convert(event.locationInWindow, from: nil)
        onDrag(divider.path, Double(divider.axis == .sideBySide ? point.x : point.y))
    }
}
