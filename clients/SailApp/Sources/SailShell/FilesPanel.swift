import AppKit
import SailAPI
import SailControls
import SailFiles
import SailLook
import SailTerminal
import SailTerminalWire

/// A workspace's files, in the panel at its tab's trailing edge (⌃⌘S): a plain tree and nothing
/// else until something needs saying, then one quiet line at its top (``FilesLine``). Folders open
/// lazily; the tree follows the workspace through the watch (``FileTree``) over its own files
/// connection (``FilesSession``), which rides out a drop as the tab's terminals do and never starts a
/// stopped workspace: Start is the person's own act.
@MainActor
final class FilesPanel: NSView {
    /// 236 pt unless dragged, between 200 pt and 640 pt, as Mast's tree.
    static let width = (standard: 236.0, least: 200.0, most: 640.0)
    /// `width` kept between the least and the most.
    static func clamped(_ width: Double) -> Double {
        min(max(width, Self.width.least), Self.width.most)
    }

    let project: String
    let workspace: String
    /// The workspace it was made for, whose files it shows.
    let place: FilesPlace
    var look: Look {
        didSet { relook() }
    }

    /// Escape while it floats over the terminals.
    var onDismiss: @MainActor () -> Void = {}
    /// The tree has a new root, opened by the person.
    var onRoot: @MainActor (FileName) -> Void = { _ in }
    /// Why Up One Level is off changed (``upOff``): the bar's head says it again.
    var onUpOff: @MainActor () -> Void = {}
    /// Starts the workspace, answering nil once started or what refused it.
    var onStart: @MainActor (_ project: String, _ name: String) async -> [String]? = { _, _ in nil }
    /// Whether its line offers Start where the connection finds the workspace stopped; off, it says what starts it instead.
    var starts = true
    /// Opens the system's settings at a pane: the Mac's; a test's own.
    var openSettings: @MainActor (URL) -> Void = { _ = NSWorkspace.shared.open($0) }
    /// A file row opened (⏎, a double click): the tab's file pane shows it.
    var onOpenFile: @MainActor (FileName, FileEntry) -> Void = { _, _ in }
    /// A terminal path being looked for, place by place, and what to do with what is found. It lives
    /// only for the click's moment: it ends with the file found, with a refusal, or with any phase
    /// but connecting and connected (heard before the click or after it), each said; a close or
    /// another file opened ends it unsaid; its first ask waits for the connection's admission, and a
    /// reconnection never asks it again (the person clicks again).
    private var lookup: (path: TerminalPath.Lookup, unsent: Frame?, done: @MainActor (TerminalPath.Lookup.Next) -> Void)?
    private var nextLookup: Int32 = 1 << 29
    private var admitted = false
    /// Hears each frame the panel sends: what a test sees go out.
    var onSent: @MainActor ([Frame]) -> Void = { _ in }

    /// Whether a terminal path is being looked for: the connection is wanted meanwhile.
    var lookingUp: Bool {
        lookup != nil
    }
    /// The tab's file pane, which speaks over this connection: its requests' answers, the watch's
    /// word on its file, the ticks, admissions and drops reach it here.
    weak var filePane: FilePane?
    /// The file whose pane holds unsaved text: its row carries the unsaved mark.
    var unsaved: FileName? {
        didSet { if unsaved != oldValue { shownRevision = nil; refresh() } }
    }

    private var shownUnsaved: FileName?

    package let list: SailList
    package let scroll: QuietScrollView
    /// Its head: the folder it shows, and Up One Level.
    package let head: FilesHead
    package let line: FilesLineView
    private let castShadow: ShadowView
    /// Where the tree is read from, made at each open: the workspace's files on the runner, or its
    /// folder on this Mac.
    var source: @MainActor () -> any FilesSource
    /// A tree as each open starts it, at the panel's seconds then.
    private let freshTree: (FileName?, Double) -> FileTree
    /// The root the rows were last drawn from.
    private var shownRoot: FileName
    /// Why Up One Level was last said to be off.
    private var shownUpOff: String?
    private let mono: LabelFont
    /// Seconds on the panel's own clock: monotonic, and a test's to move.
    package var clock: @MainActor () -> Double
    package private(set) var tree: FileTree
    package private(set) var phase = FilesSession.Phase.connecting
    private var session: (any FilesSource)?
    private var listening: Task<Void, Never>?
    private var wake: Timer?
    /// The tree's revision as last shown, its rows, and the entries marked new among them.
    private var shownRevision: Int?
    private var shownRows: [FileTree.Row] = []
    private(set) var shownNew: Set<FileName> = []
    /// Each row shown as it was made: a row whose row and marks are the same keeps its item, so a
    /// listing that adds a few entries to thousands makes a few items, not thousands.
    private var made: [FileName: Made] = [:]
    /// Rows the watch brought, or whose new mark alone changed, that wait for a later turn of the
    /// main run loop (``madePerTurn``), and how many such rows this turn has made.
    private(set) var waiting: Set<FileName> = []
    private var madeThisTurn = 0
    private var nextTurn: Timer?
    /// How many times the rows were set: what a tick that changes nothing leaves alone.
    private(set) var rowSets = 0
    /// The chosen entry, by its path: the panel's own, never the list's row. Rows made again keep it
    /// chosen while it is listed; gone, the choice moves to its nearest folder still shown, else to
    /// the row now in its place.
    private(set) var chosenPath: FileName?
    private var rebuilding = false
    package private(set) var shownLine: FilesLine?
    /// Its tree's skeleton over its rows' place, while its first listing is awaited (``FilesLine/awaitsListing(tree:phase:)``).
    package private(set) var skeleton: FilesSkeleton?
    /// A skeleton already showed where this panel stands (its holder's, while its place was asked): its own goes on from it.
    var carriesSkeleton = false
    private var startRefusal: [String]?
    private var starting = false

    /// Whether it floats over the tab's terminals (a narrow tab), with its shadow.
    var floating = false

    /// What the person changes of the workspace's names, each under way until answered.
    var actions: FileActions
    /// The inline name field open now, a new entry's or a rename's, and the view it is.
    var naming: Naming?
    var nameRow: NameRow?
    private var shownNaming: Naming?
    /// A path made or moved to, chosen once the watch lists it (rows come only from the workspace),
    /// unless the person chooses or acts first.
    var choosing: FileName?
    /// An action's refusal with no field to say it under (a drag's move, a delete), said in the line
    /// until the next act or choice.
    var refused: String?
    /// The question while it asks: Delete's, or a drop's whose names are taken.
    var question: Sheet?
    /// Files of this Mac asked into a folder here, by a drop or ⌘V: the tab's drops take them.
    var onDrop: @MainActor (DropRequest) -> Void = { _ in }
    /// Files of the workspace asked onto this Mac: the tab's drops download them.
    var onDownload: @MainActor ([FileName]) -> Void = { _ in }
    /// The pasteboard ⌘V reads.
    var pasteboard: @MainActor () -> NSPasteboard = { .general }
    /// Files asked into a folder whose listing is not here yet: taken once it is heard.
    private(set) var awaited: [(paths: [String], folder: FileName)] = []
    /// Pastes text at the cursor of the tab's terminal; nil while the tab has none to paste into.
    var pasteInTerminal: @MainActor () -> (@MainActor (String) -> Void)? = { nil }
    let titleFont: TitleFont

    /// The files of workspace `workspace` of `project` on the runner, from `root` when one was
    /// opened as the root, else from the workspace's folder; a lost connection waits between its
    /// attempts by `reconnectWait`.
    convenience init(
        project: String, workspace: String, root: FileName? = nil, tickets: (any TicketSource)?, look: Look, mono: LabelFont, titleFont: TitleFont,
        clock: @escaping @MainActor () -> Double = FilesPanel.monotonic, reconnectWait: @escaping @Sendable (Duration) async throws -> Void = WallClock.sleep
    ) {
        self.init(
            project: project, workspace: workspace, place: .runner(project: project, name: workspace),
            source: { FilesSession(project: project, workspace: workspace, door: .runner(tickets ?? Unsigned()), sleep: reconnectWait) },
            tree: { FileTree(root: $0 ?? root, openedAt: $1) }, look: look, mono: mono, titleFont: titleFont, clock: clock
        )
    }

    /// This Mac's own disk, read and changed by the same frames and rules as a runner's workspace (``LocalFiles``), every folder
    /// of it from `/` down, rooted at `root`, the folder of the terminal beside it; `home` the person's, by its real path.
    convenience init(thisMacAt root: FileName, home: String, look: Look, mono: LabelFont, titleFont: TitleFont, clock: @escaping @MainActor () -> Double = FilesPanel.monotonic) {
        let disk = FileName("/"), name = TerminalsWords.mac
        self.init(
            project: "", workspace: name, place: .thisMac(root: root), source: { LocalFiles(folder: disk.shown, named: name, home: home) },
            tree: { FileTree(folder: disk, root: $0 ?? root, home: home, openedAt: $1) }, look: look, mono: mono, titleFont: titleFont, clock: clock
        )
    }

    private init(
        project: String, workspace: String, place: FilesPlace, source: @escaping @MainActor () -> any FilesSource, tree: @escaping (FileName?, Double) -> FileTree,
        look: Look, mono: LabelFont, titleFont: TitleFont, clock: @escaping @MainActor () -> Double
    ) {
        self.project = project
        self.workspace = workspace
        self.place = place
        self.source = source
        freshTree = tree
        self.look = look
        self.mono = mono
        self.titleFont = titleFont
        self.clock = clock
        actions = FileActions(workspace: workspace)
        self.tree = tree(nil, clock())
        shownRoot = self.tree.root
        list = SailList(rowStyle: .tree, look: look, mono: mono)
        scroll = QuietScrollView(look: look)
        line = FilesLineView(look: look)
        head = FilesHead(look: look)
        castShadow = ShadowView(.floating, look: look)
        super.init(frame: NSRect(x: 0, y: 0, width: Self.width.standard, height: 400))
        castShadow.isHidden = true
        scroll.documentView = list
        addSubview(scroll)
        addSubview(head)
        addSubview(line)
        head.up.target = self
        head.up.action = #selector(upPressed)
        list.returnKeyShown = false
        list.onKey = { [weak self] event in self?.key(event) ?? false }
        list.onKeys = { [weak self] in
            guard let self else { return }
            sayLine(at: clock())
            if list.holdsKeys { filePane?.keysTakenElsewhere() }
        }
        list.onChoose = { [weak self] key in
            guard let self, !rebuilding else { return }
            chosenPath = key.flatMap { key in shownRows.first { $0.path.key == key }?.path }
            let said = refused != nil
            acts()
            if said { refresh() }
        }
        list.allowsMultipleSelection = true
        let files: @MainActor ([String], String) -> Void = { [weak self] paths, into in self?.drop(files: paths, into: into) }
        list.moves = SailList.Moves(
            lands: { [weak self] over in self?.landing(over) }, drop: { [weak self] ids, into in self?.drop(ids, into: into) }, files: files,
            held: { [weak self] id in self?.open(restedOver: id) }, refused: { [weak self] in self?.dropRefused() }
        )
        list.emptyActions = { [weak self] in self?.rootActions() ?? [] }
        list.target = self
        list.doubleAction = #selector(doubleClicked(_:))
        line.onAction = { [weak self] action in self?.act(action) }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Files of \(workspace)")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    static func monotonic() -> Double {
        let since = ContinuousClock.now - origin
        return Double(since.components.seconds) + Double(since.components.attoseconds) / 1e18
    }

    private static let origin = ContinuousClock.now

    override var isFlipped: Bool {
        true
    }

    /// The shadow floats under the panel in its superview, beside it.
    var shadowView: NSView {
        castShadow
    }

    // MARK: Connection

    /// Connects, when not already, and keeps the tree live while shown.
    func open() {
        guard session == nil else { return }
        openedAt = CACurrentMediaTime()
        let session = source()
        self.session = session
        listening = Task { [weak self] in
            for await event in session.events {
                self?.heard(event)
            }
        }
        session.start()
        refresh()
    }

    /// Ends the connection and lets the tree go: shown again, it is listed afresh, as a first
    /// listing (no entry of it marked new).
    func close() {
        lookup = nil
        admitted = false
        letGoAwaited()
        question?.withdraw()
        guard session != nil else { return }
        wake?.invalidate()
        wake = nil
        listening?.cancel()
        listening = nil
        session?.close()
        session = nil
        tree = freshTree(tree.root, clock())
        shownRevision = nil
        phase = .connecting
        startRefusal = nil
        actions.disconnected().forEach(answered)
        refresh()
    }

    /// When, on the main thread's media clock, the last whole listing and the last change to each
    /// folder were heard: what the drive measures each drawing from.
    package private(set) var listingHeard: (path: String, at: Double)?
    package private(set) var changeHeard: [String: Double] = [:]
    /// When the connection was asked for and when it was admitted: a first listing's wait split
    /// into the ticket and connect, and the rest.
    package private(set) var openedAt: Double?
    package private(set) var admittedAt: Double?

    /// One event of the connection, as the tree takes it.
    package func heard(_ event: FilesSession.Event) {
        let now = clock()
        switch event {
        case let .phase(phase):
            self.phase = phase
            if phase != .connected {
                admitted = false
                letGoAwaited()
            }
            if let words = ending(phase), let ended = lookup {
                lookup = nil
                ended.done(.said(words))
            }
            if phase != .connected {
                tree.disconnected()
                filePane?.disconnected()
                actions.disconnected().forEach(answered)
            }
            if phase == .connected { startRefusal = nil }
        case .admitted:
            admitted = true
            admittedAt = CACurrentMediaTime()
            if let unsent = lookup?.unsent {
                lookup?.unsent = nil
                send([unsent])
            }
            send(tree.watchFile(filePane?.watched))
            send(tree.admitted())
            filePane?.admitted()
        case let .frame(frame):
            if lookedUp(frame) { break }
            if let answer = actions.receive(frame) {
                answered(answer)
                break
            }
            if filePane?.takes(frame) == true { break }
            let rooting = tree.rooting
            send(tree.receive(frame, at: now))
            if rooting != nil, let words = tree.refusedRoot { refused = words }
            takeAwaited()
            if TreeRowCell.measuring, frame.isWholeListing, let path = tree.lastListed { listingHeard = (path.key, CACurrentMediaTime()) }
            if case let .filesChanged(paths) = frame {
                let at = CACurrentMediaTime()
                if TreeRowCell.measuring { paths.forEach { changeHeard[$0.key] = at } }
            }
        }
        refresh()
    }

    /// What the tree asks of the host, sent on the connection admitted now, if any: the tree has
    /// taken its own change either way.
    func send(_ frames: [Frame]) {
        onSent(frames)
        session?.send(frames)
    }

    /// Looks for terminal path `path` on the workspace, from the folder the terminal reported
    /// (``TerminalPath/Lookup``): `done` hears the file found, or what was said, at once when the
    /// connection is parked; a lookup under way is given up, unsaid, for this one.
    func lookUp(_ path: String, cwd: String?, then done: @escaping @MainActor (TerminalPath.Lookup.Next) -> Void) {
        lookup = nil
        if let words = ending(phase) { return done(.said(words)) }
        var looking = TerminalPath.Lookup(path: path, cwd: cwd, workspace: workspace, in: tree, firstID: nextLookup)
        nextLookup += Int32(TerminalPath.Lookup.places)
        let first = looking.start()
        guard case let .ask(ask) = first else { return done(first) }
        lookup = (looking, admitted ? nil : ask, done)
        if admitted { send([ask]) }
    }

    /// Gives up the lookup under way, unsaid: the person opened another file since the click.
    func giveUpLookup() {
        lookup = nil
    }

    /// What a lookup ends with at a phase that ends the connection, parks it or is making it again:
    /// the files connection's state in the panel line's own words (``FilesLine/state(of:workspace:)``),
    /// and while it reconnects, that a click again will do once it is back.
    func ending(_ phase: FilesSession.Phase) -> String? {
        guard let state = FilesLine.state(of: phase, workspace: workspace) else { return nil }
        if case .reconnecting = phase { return state + " Click again once it is back." }
        return state
    }

    /// A frame the lookup under way was waiting for, taken: the next place asked, or its end told.
    private func lookedUp(_ frame: Frame) -> Bool {
        guard var current = lookup else { return false }
        let next = current.path.receive(frame)
        switch next {
        case .nothing:
            return false
        case let .ask(ask):
            lookup = current
            send([ask])
        case .found, .said:
            lookup = nil
            current.done(next)
        }
        return true
    }

    /// The open file watched at `watched`, or none.
    func watchFile(_ watched: WatchedPath?) {
        send(tree.watchFile(watched))
    }

    /// Whether a connection is up or being made: what a file pane opening needs.
    var connected: Bool {
        session != nil
    }

    // MARK: What it shows

    /// The line and the rows as the tree and the connection say now, each drawn again only when it
    /// changed: a tick that changes nothing touches no view. An action's refusal is the person's own
    /// and goes ahead of the tree's standing line, behind only what the connection says while down.
    package func refresh() {
        head.show(root: tree.rootName, path: tree.root.shown, upOff: upOff)
        if upOff != shownUpOff {
            shownUpOff = upOff
            onUpOff()
        }
        if tree.root != shownRoot { return rooted() }
        let now = clock()
        sayLine(at: now)
        awaitListing()
        schedule(after: now)
        let new = tree.newPaths(at: now), marked = new != shownNew || unsaved != shownUnsaved || naming != shownNaming
        let owed = !waiting.isEmpty && madeThisTurn < Self.madePerTurn
        guard tree.revision != shownRevision || marked || owed else { return chooseMade() }
        let rows = tree.rows
        if let naming, !shows(naming, in: rows) { return endNaming() }
        shownRevision = tree.revision
        shownNew = new
        shownUnsaved = unsaved
        guard rows != shownRows || marked || owed else { return chooseMade() }
        let place = chosenPath.flatMap { path in shownRows.firstIndex { $0.path == path } }
        let fresh = shownRows.isEmpty && (!rows.isEmpty || list.entries.isEmpty)
        let fields = naming != shownNaming ? Set([naming?.id, shownNaming?.id].compactMap { $0 }) : []
        let focus = naming.map { $0.id != shownNaming?.id || $0.refusal != nil && $0.refusal != shownNaming?.refusal } ?? false
        let taken = take(rows, new: new, fields: fields, fresh: fresh)
        shownRows = taken.rows
        shownNaming = naming
        rowSets += 1
        rebuilding = true
        if fresh { scroll.keepingScroll { list.entries = taken.entries } } else { list.apply(taken.entries, changed: taken.changed) }
        rebuilding = false
        named(focus: focus)
        keepChoice(in: taken.rows, place: place)
        chooseMade()
        needsLayout = true
        countTurn()
    }

    /// How many rows the watch brought, or whose new mark alone changed, one turn of the main run
    /// loop makes: the rest wait, unshown or as they were, for the turns after, each drawn between.
    /// A burst of thousands of changes is then never made in one turn, whatever the listing it
    /// arrived in held (on CI's runners a listing of 2,000 new entries held the main thread over
    /// 40 ms); a folder's first listing, a fill, and the person's own changes are made at once.
    static let madePerTurn = 16

    /// A row as it was made into the list: its row and marks, and the item made from them.
    private struct Made {
        let row: FileTree.Row
        let new: Bool
        let unsaved: Bool
        let item: SailList.Item

        /// Whether it was made from `row` as it is now, its new mark aside.
        func shows(_ row: FileTree.Row, unsaved: Bool) -> Bool {
            self.row == row && self.unsaved == unsaved
        }
    }

    /// Of `rows`, those shown this turn, the list's entries for them (a rename's entry as its field,
    /// a new entry's field at the top of its folder) and the ids whose items were made again: a row
    /// made as it is now keeps its item, but in a `fresh` fill, which makes every row again; a row
    /// never shown that the watch brought (marked new, or already waiting), or one whose new mark
    /// alone changed, is made only while the turn has room, else it waits, unshown or as it was; any
    /// other row is made at once. `fields`, the ids the name field came to or left, are always made
    /// again.
    private func take(_ rows: [FileTree.Row], new: Set<FileName>, fields: Set<String>, fresh: Bool) -> (rows: [FileTree.Row], entries: [SailList.Entry], changed: Set<String>) {
        let waited = waiting
        var shown: [FileTree.Row] = [], entries: [SailList.Entry] = [], taken: [FileName: Made] = [:], changed = fields
        waiting = []
        for row in rows {
            let isNew = new.contains(row.path), dotted = row.path == unsaved, before = made[row.path], had = fresh ? nil : before, remade = fields.contains(row.path.key)
            var now = had
            if remade || had?.shows(row, unsaved: dotted) != true || had?.new != isNew {
                let mayWait = !remade && (had.map { $0.shows(row, unsaved: dotted) } ?? (before == nil && (isNew || waited.contains(row.path))))
                if mayWait, madeThisTurn >= Self.madePerTurn {
                    waiting.insert(row.path)
                } else {
                    if mayWait { madeThisTurn += 1 }
                    now = Made(row: row, new: isNew, unsaved: dotted, item: item(row, new: isNew))
                    if had != nil { changed.insert(row.path.key) }
                }
            }
            guard let now else { continue }
            shown.append(now.row)
            taken[row.path] = now
            entries.append(.item(naming?.id == row.path.key ? nameItem() : now.item))
        }
        made = taken
        if let naming, naming.renaming == nil {
            let at = naming.folder == tree.root ? 0 : (shown.firstIndex { $0.path == naming.folder }).map { $0 + 1 } ?? 0
            entries.insert(.item(nameItem()), at: at)
        }
        return (shown, entries, changed)
    }

    /// Once this turn has made rows by ``madePerTurn`` or left some waiting: when the main run loop
    /// next wakes, past the drawing of this turn, the count starts again and the rows waiting are made.
    private func countTurn() {
        guard nextTurn == nil, madeThisTurn > 0 || !waiting.isEmpty else { return }
        let timer = Timer(timeInterval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.turnEnded() }
        }
        RunLoop.main.add(timer, forMode: .common)
        nextTurn = timer
    }

    private func turnEnded() {
        nextTurn = nil
        madeThisTurn = 0
        if !waiting.isEmpty { refresh() }
    }

    /// Its skeleton tree in its rows' place while its first listing is awaited, saying it is still listing once the wait is slow;
    /// the rows take its place the moment they come, fading in where it showed, and it goes at once where the connection says
    /// why there are none.
    private func awaitListing() {
        let awaits = session != nil && FilesLine.awaitsListing(tree: tree, phase: phase)
        if awaits, skeleton == nil {
            let made = FilesSkeleton(said: FilesLine.listing(tree), waitsOn: FilesLine.stillListing(tree), look: look)
            made.userInterfaceLayoutDirection = userInterfaceLayoutDirection
            addSubview(made, positioned: .above, relativeTo: scroll)
            made.carry(on: carriesSkeleton)
            carriesSkeleton = false
            skeleton = made
            needsLayout = true
        } else if !awaits, let skeleton {
            Motion.arrive(scroll, after: skeleton, shown: skeleton.shown && tree.rootKnown)
            self.skeleton = nil
        }
    }

    /// The line as the tree, the connection and what holds the keys say at `now`, drawn again only
    /// when it changed.
    private func sayLine(at now: Double) {
        let standing = FilesLine(tree: tree, phase: phase, workspace: workspace, at: now, newFileKey: list.holdsKeys ? Keys.chord(.newFile).said : nil) { [clock] at in Self.timeOfDay(at, now: clock()) }
        let refusal = refused.map { FilesLine(words: $0, mark: .bad) }
        let found = startRefusal.map { FilesLine(words: $0.joined(separator: " "), mark: .bad, action: .start) }
            ?? (FilesLine.state(of: phase, workspace: workspace) == nil ? refusal ?? standing : standing ?? refusal)
        let said = starts || found?.action != .start ? found : found.map { FilesLine(words: $0.words + " " + ThreadWords.startFromItsThread, mark: $0.mark, dims: $0.dims) }
        guard said != shownLine else { return }
        shownLine = said
        line.show(said, starting: starting)
        scroll.alphaValue = said?.dims == true ? Look.dim : 1
        needsLayout = true
    }

    /// The chosen path chosen again in `rows`: itself while listed; else its nearest folder still
    /// shown; else the row now at its old place `place`, never a note.
    private func keepChoice(in rows: [FileTree.Row], place: Int?) {
        guard let path = chosenPath else { return }
        let target: FileName?
        if rows.contains(where: { $0.path == path }) {
            target = path
        } else if let folder = sequence(first: path, next: tree.parent).dropFirst().first(where: { folder in rows.contains { $0.path == folder } }) {
            target = folder
        } else if let place, !rows.isEmpty {
            let index = min(place, rows.count - 1)
            target = (rows[index...].first { $0.kind != .note } ?? rows[..<index].last { $0.kind != .note })?.path
        } else {
            target = nil
        }
        chosenPath = target
        guard list.chosen != target?.key else { return }
        rebuilding = true
        list.select(target?.key)
        rebuilding = false
    }

    /// Wakes when time alone next changes what is shown, and at no other moment, while connected.
    private func schedule(after now: Double) {
        wake?.invalidate()
        wake = nil
        guard session != nil, let next = FilesLine.nextChange(tree: tree, phase: phase, at: now) else { return }
        wake = Timer.scheduledTimer(withTimeInterval: max(next - now, 0) + Look.Timing.past, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    static func timeOfDay(_ at: Double, now: Double) -> String {
        Date().addingTimeInterval(at - now).formatted(date: .omitted, time: .shortened)
    }

    /// The list's width, and its line's: the panel's less its edge's hairline.
    private var listWidth: Double {
        Double(bounds.width) - Look.hairline
    }

    /// A row's room for its content at the list's width now.
    private var rowRoom: Double {
        listWidth - RowStyle.tree.margin * 2 - RowStyle.tree.leading - RowStyle.tree.trailing
    }

    private func item(_ row: FileTree.Row, new: Bool) -> SailList.Item {
        let look = self.look, direction = userInterfaceLayoutDirection, width = rowRoom
        if row.kind == .note {
            let height = TreeRowCell.noteHeight(row.name, depth: row.depth, width: width)
            return SailList.Item(id: row.path.key, name: "", voice: row.name, content: TreeRowCell(row, new: false, height: height, direction: direction, look: look), height: height, inert: true)
        }
        let kind = switch row.kind {
        case .folder: row.expanded ? "folder, expanded" : "folder, collapsed"
        case .brokenLink: "broken link"
        case .other: "special file"
        default: "file"
        }
        // Made outside the row's autoclosure, which would hold the panel to make it: the list keeps its rows.
        let dotted = row.path == unsaved, disclose: @MainActor () -> Void = { [weak self] in self?.toggle(row.path) }
        return SailList.Item(
            id: row.path.key, name: row.name, voice: "\(row.name), \(kind)\(new ? ", new" : "")\(dotted ? ", unsaved" : "")",
            content: TreeRowCell(row, new: new, unsaved: dotted, height: RowStyle.tree.height, direction: direction, look: look, onDisclose: disclose),
            actions: rowActions(row.path, folder: row.kind == .folder),
            outline: SailList.Outline(level: row.depth, expanded: row.kind == .folder ? row.expanded : nil)
        )
    }

    // MARK: What the person does

    /// Opens a shut folder or shuts an open one; a broken link says why under it.
    func toggle(_ path: FileName) {
        guard let row = tree.rows.first(where: { $0.path == path }) else { return }
        send(row.kind == .folder && row.expanded ? tree.collapse(path) : tree.open(path))
        refresh()
    }

    @objc private func doubleClicked(_: Any?) {
        guard list.clickedRow >= 0, let path = chosenPath else { return }
        if !openFile(path) { toggle(path) }
    }

    /// Opens a file's row in the tab's file pane; false for a folder, a note or a broken link.
    @discardableResult
    func openFile(_ path: FileName) -> Bool {
        guard let row = tree.rows.first(where: { $0.path == path }), row.kind == .file || row.kind == .other, let entry = tree.entry(at: path) else { return false }
        onOpenFile(path, entry)
        return true
    }

    /// → opens a shut folder or goes into an open one; ← shuts an open folder or goes to the folder
    /// holding the row; Space opens or shuts a folder. Right to left the arrows swap, as the tree
    /// points.
    private func key(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .option, .control]).isEmpty, let path = chosenPath,
              let index = shownRows.firstIndex(where: { $0.path == path }) else { return false }
        let row = shownRows[index], rightToLeft = userInterfaceLayoutDirection == .rightToLeft
        let inward: UInt16 = rightToLeft ? 123 : 124, outward: UInt16 = rightToLeft ? 124 : 123
        switch event.keyCode {
        case inward where row.kind == .brokenLink:
            toggle(path)
            return true
        case inward where row.kind == .folder:
            if !row.expanded { toggle(path) } else if index + 1 < shownRows.count, shownRows[index + 1].depth > row.depth, shownRows[index + 1].kind != .note {
                list.choose(shownRows[index + 1].path.key)
            }
            return true
        case outward:
            if row.kind == .folder, row.expanded {
                toggle(path)
            } else if let parent = tree.parent(of: path), parent != tree.root {
                list.choose(parent.key)
            }
            return true
        case 49 where row.kind == .folder || row.kind == .brokenLink:
            toggle(path)
            return true
        case 36, 76:
            return openFile(path)
        default:
            return false
        }
    }

    /// The Mac woke, or its network reaches somewhere again: a connection waiting to try again, or
    /// one that stopped trying, tries now. Any other is left as it is.
    func reconnect() {
        switch phase {
        case .reconnecting, .unreachable: session?.reconnectNow()
        default: break
        }
    }

    /// Its workspace is told running again: a connection that ended as it stopped begins anew, and
    /// one waiting to try again tries now.
    func resume() {
        if case .stopped = phase { session?.reconnectNow() } else { reconnect() }
    }

    private func act(_ action: FilesLine.Action) {
        switch action {
        case .tryAgain:
            session?.reconnectNow()
        case .start:
            guard !starting else { return }
            starting = true
            line.show(shownLine, starting: true)
            Task { [weak self, project, workspace] in
                let refused = await self?.onStart(project, workspace)
                guard let self else { return }
                starting = false
                startRefusal = refused
                shownLine = nil
                if refused == nil { session?.reconnectNow() }
                refresh()
            }
        case .openSettings:
            openSettings(Self.privacySettings)
        }
    }

    /// Privacy & Security › Files and Folders, where the person lets Sail into a folder.
    static let privacySettings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders")!

    /// Laid out right to left (or back), its line and rows are drawn so again, each row made anew.
    override var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection {
        didSet {
            guard userInterfaceLayoutDirection != oldValue else { return }
            let chosen = nameRow?.chosen
            for view in [list, scroll, line] as [NSView] {
                view.userInterfaceLayoutDirection = userInterfaceLayoutDirection
            }
            skeleton?.userInterfaceLayoutDirection = userInterfaceLayoutDirection
            line.show(shownLine, starting: starting)
            drawRowsAgain(chosen: chosen)
        }
    }

    /// Escape puts away a panel floating over the terminals; beside them it goes on up the chain.
    override func cancelOperation(_ sender: Any?) {
        guard floating else { return passCancelUp() }
        onDismiss()
    }

    // MARK: Drawing

    private func relook() {
        let chosen = nameRow?.chosen
        list.look = look
        scroll.look = look
        head.look = look
        line.look = look
        skeleton?.look = look
        castShadow.look = look
        nameRow?.field.look = look
        question?.look = look
        shownLine = nil
        drawRowsAgain(chosen: chosen)
        needsDisplay = true
    }

    /// Every row made again, the name field given back the keys with what of its name was `chosen`
    /// when it held them, so the next key goes where it would have: asked before anything that may
    /// take them from it, as a change of look does.
    private func drawRowsAgain(chosen: NSRange?) {
        defer {
            if chosen != nil {
                named(focus: true)
                nameRow?.chosen = chosen
            }
        }
        shownRevision = nil
        shownRows = []
        refresh()
    }

    /// The width the rows were last measured at.
    private var measuredWidth = FilesPanel.width.standard

    /// Rows whose height their width decides (a note's words, the name field's sentence) measured
    /// again once the panel's width has changed, however it changed (its edge dragged, the window,
    /// the left panel, full screen); after the pass that set it, as rows set inside a layout pass
    /// would ask AppKit for another pass from inside it.
    override func setFrameSize(_ size: NSSize) {
        let resized = size.width != frame.width
        super.setFrameSize(size)
        guard resized else { return }
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.measureRows() }
        }
    }

    private func measureRows() {
        let width = Double(bounds.width)
        guard width != measuredWidth else { return }
        measuredWidth = width
        if naming != nil || shownRows.contains(where: { $0.kind == .note }) { drawRowsAgain(chosen: nameRow?.chosen) }
    }

    override func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        let lineHeight = line.isHidden ? 0 : line.height(for: listWidth)
        let leading = userInterfaceLayoutDirection == .rightToLeft ? 0 : Look.hairline
        head.frame = NSRect(x: leading, y: 0, width: listWidth, height: FilesHead.height)
        let top = Self.rowsTop
        line.frame = NSRect(x: leading, y: top, width: listWidth, height: lineHeight)
        let below = top + lineHeight
        let rows = Double(list.rect(ofRow: max(list.numberOfRows - 1, 0)).maxY)
        scroll.frame = NSRect(x: leading, y: below, width: listWidth, height: max(Double(bounds.height) - below, 0))
        skeleton?.frame = scroll.frame
        list.frame = NSRect(x: 0, y: 0, width: Double(scroll.contentSize.width), height: max(rows, Double(scroll.contentSize.height)))
    }

    /// Where its line stands, and its rows while it says none: under its head.
    static let rowsTop = FilesHead.height + FilesLineView.top

    /// Where the rows of a panel filling `bounds` stand while its line says nothing: what a skeleton shown before the panel is
    /// made stands in, so the panel's own takes its place without moving.
    static func rows(in bounds: NSRect, rightToLeft: Bool) -> NSRect {
        NSRect(x: rightToLeft ? 0 : Look.hairline, y: rowsTop, width: max(Double(bounds.width) - Look.hairline, 0), height: max(Double(bounds.height) - rowsTop, 0))
    }

    override func draw(_: NSRect) {
        NSColor(Tint(look.surface)).setFill()
        bounds.fill()
        NSColor(look.separator).setFill()
        let edge = userInterfaceLayoutDirection == .rightToLeft ? Double(bounds.width) - Look.hairline : 0
        NSRect(x: edge, y: 0, width: Look.hairline, height: Double(bounds.height)).fill()
    }

    /// No one signed in: every ticket refused so, said in the line.
    struct Unsigned: TicketSource {
        func ticket(for _: TicketRequest) async throws(SailError) -> TerminalTicket {
            throw .signIn(.signedOut)
        }
    }
}

/// A tree row's content, as the mockup's third pass draws it: 12 pt further in each level, the
/// folder's 11 pt disclosure in its 12 pt slot (none for a file), 4 pt, the name in 13 pt regular
/// ink, semibold while chosen, and after it the state mark (`StateMark`): the outline in `info` while
/// the entry is new, saying "New" under the pointer, and the filled ink one while its file's pane
/// holds unsaved text. A row too narrow cuts the name and keeps its marks. A note under
/// a folder (its refusal, or that it holds more than is shown) is 12 pt `textTertiary`, wrapped.
@MainActor
final class TreeRowCell: NSView {
    static let slot = 12.0, triangle = 11.0, gap = Look.Space.xs, newWords = "New", notePoints = TextStyle.small.size

    let row: FileTree.Row
    let new: Bool
    /// Its file's pane holds unsaved text.
    let unsaved: Bool
    private let height: Double
    private let look: Look
    private let onDisclose: @MainActor () -> Void
    private(set) var strong = false

    init(_ row: FileTree.Row, new: Bool, unsaved: Bool = false, height: Double, direction: NSUserInterfaceLayoutDirection, look: Look, onDisclose: @escaping @MainActor () -> Void = {}) {
        self.row = row
        self.new = new
        self.unsaved = unsaved
        self.height = height
        self.look = look
        self.onDisclose = onDisclose
        super.init(frame: .zero)
        userInterfaceLayoutDirection = direction
        setAccessibilityElement(false)
        if new { tip(parts: { [weak self] point in self?.said(at: point) }) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var isFlipped: Bool {
        true
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: height)
    }

    static func noteHeight(_ words: String, depth: Int, width: Double) -> Double {
        let room = max(width - Double(depth) * RowStyle.indent - slot - gap, 40)
        let box = note(words, ink: Look.light.textTertiary).boundingRect(with: NSSize(width: room, height: 1000), options: [.usesLineFragmentOrigin])
        return max(RowStyle.tree.height, ceil(Double(box.height)) + 2 * Look.Space.xs)
    }

    private static func note(_ words: String, ink: Tint) -> NSAttributedString {
        NSAttributedString(string: words, attributes: [.font: NSFont.interface(.small), .foregroundColor: NSColor(ink)])
    }

    /// Where the disclosure is drawn, in its slot after the row's indent.
    var disclosure: NSRect {
        let indent = Double(row.depth) * RowStyle.indent
        let x = userInterfaceLayoutDirection == .rightToLeft ? Double(bounds.width) - indent - Self.slot : indent
        return NSRect(x: x + (Self.slot - Self.triangle) / 2, y: (Double(bounds.height) - Self.triangle) / 2, width: Self.triangle, height: Self.triangle)
    }

    /// The name's attributes, made once for each weight and ink and kept as Foundation holds them: a
    /// row scrolled into a long tree draws its name without building them (round six's scroll stacks
    /// spent its hold hashing a new attribute dictionary per row).
    private static var inked: [Inked: [NSAttributedString.Key: Any]] = [:]

    private struct Inked: Hashable {
        let strong: Bool
        let ink: Tint
    }

    private static func attributes(strong: Bool, ink: Tint) -> [NSAttributedString.Key: Any] {
        let key = Inked(strong: strong, ink: ink)
        if let made = inked[key] { return made }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let made = NSDictionary(dictionary: [
            NSAttributedString.Key.font: NSFont.interface(strong ? .labelStrong : .label),
            NSAttributedString.Key.foregroundColor: NSColor(ink), NSAttributedString.Key.paragraphStyle: style,
        ]) as? [NSAttributedString.Key: Any] ?? [:]
        inked[key] = made
        return made
    }

    /// The name as drawn, built once for each weight the row shows: a draw builds none.
    var name: NSAttributedString {
        if let built, built.strong == strong { return built.text }
        let text = NSAttributedString(string: row.name, attributes: Self.attributes(strong: strong, ink: row.kind == .brokenLink ? look.textTertiary : look.text))
        built = (strong, text)
        if Self.measuring { Self.namesBuilt += 1 }
        return text
    }

    private var built: (strong: Bool, text: NSAttributedString)?
    /// Rows drawn and names built, in all: what the drive holds a scroll's drawing against.
    static private(set) var draws = 0
    static private(set) var namesBuilt = 0
    /// The main thread's own CPU spent in rows' draws, in all and the most one draw took, in ns.
    static private(set) var drawCPU: (total: UInt64, most: UInt64) = (0, 0)
    /// Whether the probes above and below count: off in the app, on only while the drive measures.
    package static var measuring = false

    /// The last row drawn, on the main thread's media clock: what the drive measures a listing or a
    /// change to its rows on the screen by.
    static private(set) var lastDrawn = (at: 0.0, path: "", new: false)
    /// When each entry was first drawn marked new: a change's row on the screen, whatever order the
    /// rows around it are drawn in.
    static private(set) var newDrawn: [String: Double] = [:]

    override func draw(_: NSRect) {
        let now = CACurrentMediaTime(), began = Self.measuring ? clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) : 0
        defer {
            if Self.measuring {
                let spent = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - began
                Self.drawCPU = (Self.drawCPU.total + spent, max(Self.drawCPU.most, spent))
            }
        }
        if Self.measuring {
            Self.draws += 1
            Self.lastDrawn = (now, row.path.key, new)
            if new, Self.newDrawn[row.path.key] == nil {
                Self.newDrawn = Self.newDrawn.filter { now - $0.value <= FileTree.newFor }
                Self.newDrawn[row.path.key] = now
            }
        }
        let rightToLeft = userInterfaceLayoutDirection == .rightToLeft, width = Double(bounds.width)
        let start = Double(row.depth) * RowStyle.indent + Self.slot + Self.gap
        if row.kind == .note {
            let words = Self.note(row.name, ink: look.textTertiary)
            let room = max(width - start, 0), box = NSRect(x: rightToLeft ? 0 : start, y: Look.Space.xs, width: room, height: Double(bounds.height) - 2 * Look.Space.xs)
            let style = NSMutableParagraphStyle()
            style.alignment = rightToLeft ? .right : .left
            let aligned = NSMutableAttributedString(attributedString: words)
            aligned.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: aligned.length))
            aligned.draw(with: box, options: [.usesLineFragmentOrigin])
            return
        }
        if row.kind == .folder { Draw.disclosure(open: row.expanded, in: disclosure, ink: look.textTertiary, rightToLeft: rightToLeft) }
        let name = self.name, placed = placed(name)
        let font = name.length > 0 ? name.attribute(.font, at: 0, effectiveRange: nil) as? NSFont : nil
        name.draw(with: NSRect(x: placed.x, y: placed.baseline - Double(font?.ascender ?? 0), width: placed.drawn, height: TextStyle.label.lineHeight), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        for (paint, box) in marks(after: placed) {
            StateMark.draw(paint, at: box.origin)
        }
    }

    /// Where the name is drawn: its start, how much of the room its marks leave it takes, and its
    /// baseline.
    private func placed(_ name: NSAttributedString) -> (x: Double, drawn: Double, baseline: Double) {
        let width = Double(bounds.width), start = Double(row.depth) * RowStyle.indent + Self.slot + Self.gap
        let marksRoom = Double([new, unsaved].count { $0 }) * (Self.gap + StateMarkPaint.side)
        let drawn = min(Double(name.size().width), max(width - start - marksRoom, 0)), points = TextStyle.label.size
        let baseline = TextLine.baseline(top: (Double(bounds.height) - points) / 2, points: points, lineHeight: points)
        return (userInterfaceLayoutDirection == .rightToLeft ? width - start - drawn : start, drawn, baseline)
    }

    /// The row's state marks and their boxes, after the name toward the row's end, each a gap from
    /// what is before it and centred on the name's x-height, on whole points: new, then unsaved.
    private func marks(after name: (x: Double, drawn: Double, baseline: Double)) -> [(paint: StateMarkPaint, box: NSRect)] {
        let rightToLeft = userInterfaceLayoutDirection == .rightToLeft, side = StateMarkPaint.side, step = Self.gap + side
        let first = rightToLeft ? (name.x - step).rounded(.down) : (name.x + name.drawn + Self.gap).rounded(.up)
        let top = (name.baseline - Double(NSFont.interface(.label).xHeight) / 2 - side / 2).rounded()
        let paints = [new ? StateMarkPaint.new(look) : nil, unsaved ? .unsaved(look) : nil].compactMap { $0 }
        return paints.enumerated().map { index, paint in
            (paint, NSRect(x: first + Double(index) * (rightToLeft ? -step : step), y: top, width: side, height: side))
        }
    }

    /// Where the mark of a new entry stands, in the row; nil, it is not new, or a note.
    var newMark: NSRect? {
        guard new, row.kind != .note else { return nil }
        return marks(after: placed(name)).first?.box
    }

    /// What the row says under the pointer at `point`: "New" over a new entry's mark, which no
    /// word beside it says.
    func said(at point: NSPoint) -> (words: String, box: NSRect)? {
        newMark.flatMap { $0.contains(point) ? (Self.newWords, $0) : nil }
    }

    /// Where the mark of unsaved text stands, in the row.
    var unsavedMark: NSRect? {
        guard unsaved, row.kind != .note else { return nil }
        return marks(after: placed(name)).last?.box
    }

    /// Whether a press at `point` opens or shuts the folder: inside the disclosure's own 12 pt slot,
    /// the row's whole height; past it, the press chooses the row.
    func opens(at point: NSPoint) -> Bool {
        guard row.kind == .folder else { return false }
        let indent = Double(row.depth) * RowStyle.indent
        let x = userInterfaceLayoutDirection == .rightToLeft ? Double(bounds.width) - indent - Self.slot : indent
        return NSRect(x: x, y: 0, width: Self.slot, height: Double(bounds.height)).contains(point)
    }

    override func mouseDown(with event: NSEvent) {
        guard opens(at: convert(event.locationInWindow, from: nil)) else { return super.mouseDown(with: event) }
        onDisclose()
    }
}

extension TreeRowCell: MarkedRow {
    package func mark(chosen: Bool, strong _: Bool, offers _: Bool) {
        guard chosen != strong else { return }
        strong = chosen
        needsDisplay = true
    }
}

/// The tree's head, over its line and its rows: Up One Level, off at the highest folder the tree may show (its tooltip then says
/// why), and the folder the tree shows as a person reads it (`~/name` under the home), cut in its middle, whole on hover. A drag
/// let go over it lands in that folder.
@MainActor
package final class FilesHead: NSView {
    static let height = ButtonSize.small.height + 2 * Look.Space.xs
    package let up: SailButton
    package let root = NSTextField(labelWithString: "")
    var look: Look {
        didSet { if look != oldValue { paint() } }
    }

    init(look: Look) {
        self.look = look
        up = SailButton(icon: .up, label: FilesPanel.upOneLevel, size: .small, look: look, target: nil, action: nil)
        super.init(frame: .zero)
        root.lineBreakMode = .byTruncatingMiddle
        addSubview(up)
        addSubview(root)
        paint()
    }

    @available(*, unavailable)
    package required init?(coder _: NSCoder) {
        nil
    }

    override package var isFlipped: Bool {
        true
    }

    /// The folder shown as `words`, its whole `path` on hover; Up One Level off for `upOff`, which its tooltip says, on for nil.
    func show(root words: String, path: String, upOff: String?) {
        if root.stringValue != words {
            root.stringValue = words
            needsLayout = true
        }
        root.tipWhenCut(path)
        up.isEnabled = upOff == nil
        if up.why != upOff { up.why = upOff }
    }

    private func paint() {
        up.look = look
        root.textColor = NSColor(look.text)
        root.font = .interface(.label)
    }

    /// Up One Level a row's margin and inset in from the leading edge, the folder a gap after it, both centred on the head.
    override package func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        let width = Double(bounds.width), middle = Double(bounds.height) / 2, start = FilesLineView.margin
        let size = up.intrinsicContentSize
        up.frame = up.frame(forAlignmentRect: NSRect(x: start, y: middle - Double(size.height) / 2, width: Double(size.width), height: Double(size.height)))
        let after = Double(up.alignmentRect(forFrame: up.frame).maxX) + Look.Space.xs, words = FilePane.measured(root)
        root.frame = NSRect(x: after, y: middle - Double(words.height) / 2, width: max(min(Double(words.width), width - after - FilesLineView.margin), 0), height: Double(words.height))
        root.alignment = userInterfaceLayoutDirection == .rightToLeft ? .right : .left
        if userInterfaceLayoutDirection == .rightToLeft {
            for view in subviews { view.frame.origin.x = width - view.frame.maxX }
        }
    }
}

/// The panel's one quiet line, as the mockup's `.sline` draws it: 6 pt in from the panel's sides
/// with 4 pt under it, 8 pt in, 4 pt above and 6 pt below its words, a hairline under it; the words in 12 pt secondary ink
/// (`error` for a bad one), wrapped, and its action at the trailing end: Try Again, or Start, the primary, busy while the
/// workspace starts (its spinner after ``Look/Timing/skeletonDelay``, its width held).
@MainActor
final class FilesLineView: NSView {
    static let top = RowStyle.tree.margin, margin = RowStyle.tree.margin, inset = Look.Space.s, above = Look.Space.xs, below = RowStyle.tree.margin, under = Look.Space.xs, gap = Look.Space.s, line = TextStyle.small.lineHeight

    var look: Look {
        didSet { show(shown, starting: starting) }
    }

    var onAction: @MainActor (FilesLine.Action) -> Void = { _ in }
    private(set) var shown: FilesLine?
    private var starting = false
    /// The library's own button: Start the one primary action in view, Try Again quiet.
    package let button: SailButton

    init(look: Look) {
        self.look = look
        button = SailButton(Said.tryAgain, kind: .quiet, size: .small, look: look, target: nil, action: nil)
        super.init(frame: .zero)
        button.target = self
        button.action = #selector(pressed(_:))
        addSubview(button)
        isHidden = true
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var isFlipped: Bool {
        true
    }

    func show(_ line: FilesLine?, starting: Bool) {
        shown = line
        self.starting = starting
        isHidden = line == nil
        let title = switch line?.action {
        case .tryAgain: Said.tryAgain
        case .start: "Start"
        case .openSettings: LocalWords.openSettings
        case nil: ""
        }
        button.isHidden = line?.action == nil
        button.look = look
        let kind: ButtonKind = line?.action == .start ? .primary : .quiet
        if button.kind != kind { button.kind = kind }
        if button.title != title { button.title = title }
        let flying = starting && line?.action == .start ? ThreadWords.startingWord : nil
        if button.busyWord != flying { button.fly(flying) }
        setAccessibilityLabel(line?.words)
        needsLayout = true
        needsDisplay = true
    }

    private var words: NSAttributedString {
        let ink = shown?.mark == .bad ? Tint(look.error) : look.textSecondary
        return TextSetting.interface(.small).said(shown?.words ?? "", ink, alignment: userInterfaceLayoutDirection == .rightToLeft ? .right : .left)
    }

    /// The room for the words and the action in a line `width` wide.
    private func room(_ width: Double) -> Double {
        width - 2 * Self.margin - 2 * Self.inset
    }

    /// Whether the action takes a row under the words in a line `width` wide (``OneLine``).
    private func actionUnder(_ width: Double) -> Bool {
        guard !button.isHidden else { return false }
        return OneLine.actionsUnder(words: Double(words.size().width), actions: Double(button.intrinsicContentSize.width) + Self.gap, room: room(width))
    }

    /// Where the words go in a line `width` wide: before the action beside them.
    private func wordsWidth(_ width: Double) -> Double {
        let action = button.isHidden || actionUnder(width) ? 0 : Double(button.intrinsicContentSize.width) + Self.gap
        return max(room(width) - action, 40)
    }

    /// Its height in a panel `width` wide: its words wrapped, with their padding and the gap under it.
    func height(for width: Double) -> Double {
        let under = actionUnder(width) ? Self.gap + Double(button.intrinsicContentSize.height) : 0
        // Whole points, so the hairline under it and the rows below start on the pixel grid: words
        // centred on a button's height would end it, and start them, on half a pixel.
        return ceil(Self.above + max(wordsHeight(width) + wordsTop(width), firstRow(width)) + under + Self.below + Look.hairline + Self.under)
    }

    private func wordsHeight(_ width: Double) -> Double {
        ceil(Double(words.boundingRect(with: NSSize(width: wordsWidth(width), height: 1000), options: [.usesLineFragmentOrigin]).height))
    }

    /// The first row's height: a line of words, or the button's beside them, whichever is taller.
    private func firstRow(_ width: Double) -> Double {
        max(Self.line, button.isHidden || actionUnder(width) ? 0 : Double(button.intrinsicContentSize.height))
    }

    /// How far the words start below the line's top padding: centred on the first row.
    private func wordsTop(_ width: Double) -> Double {
        (firstRow(width) - Self.line) / 2
    }

    override func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        let rightToLeft = userInterfaceLayoutDirection == .rightToLeft, width = Double(bounds.width)
        let firstLine = Self.above + firstRow(width) / 2
        let start = Self.margin + Self.inset
        let size = button.intrinsicContentSize
        let y = actionUnder(width) ? Self.above + wordsHeight(width) + Self.gap : firstLine - Double(size.height) / 2
        button.frame = NSRect(x: rightToLeft ? start : width - start - Double(size.width), y: y, width: Double(size.width), height: Double(size.height))
    }

    override func draw(_: NSRect) {
        guard shown != nil else { return }
        let rightToLeft = userInterfaceLayoutDirection == .rightToLeft, width = Double(bounds.width)
        let start = Self.margin + Self.inset, room = wordsWidth(width)
        let x = rightToLeft ? width - start - room : start
        words.draw(with: NSRect(x: x, y: Self.above + wordsTop(width), width: room, height: Double(bounds.height)), options: [.usesLineFragmentOrigin])
        NSColor(look.separator).setFill()
        NSRect(x: Self.margin, y: Double(bounds.height) - Self.under - Look.hairline, width: width - 2 * Self.margin, height: Look.hairline).fill()
    }

    @objc private func pressed(_: Any?) {
        guard let action = shown?.action, !starting else { return }
        onAction(action)
    }
}

// MARK: Making, renaming, moving and deleting

extension FilesPanel {

    /// What a row offers on its ⋯ and in its context menu, each the File menu's own with its key.
    func rowActions(_ path: FileName) -> [SailList.Action] {
        rowActions(path, folder: row(path)?.kind == .folder)
    }

    /// Row `path`'s actions, Open as Root first on a `folder`: told, not looked up, as every row
    /// drawn asks, and a lookup each would cost the rows of a 5,000-entry folder squared.
    private func rowActions(_ path: FileName, folder: Bool) -> [SailList.Action] {
        let root = folder ? [SailList.Action("Open as root", onRow: false) { [weak self] in self?.reroot(path) }] : []
        return root + newActions(at: path, startsGroup: !root.isEmpty) + [
            SailList.Action("Rename", key: Keys.chord(.rename).listKey, modifiers: Keys.chord(.rename).flags, onRow: false, startsGroup: true) { [weak self] in self?.beginRename(path) },
            revealAction(from: path),
            download(from: path),
            SailList.Action("Delete", key: Keys.chord(.delete).listKey, modifiers: Keys.chord(.delete).flags, onRow: false, startsGroup: true, destructive: true) { [weak self] in
                self?.askToDelete(from: path)
            },
            upAction,
        ]
    }

    /// What a right-click where no row stands offers, as the root's own row would: New File and New
    /// Folder at the root, Reveal in Terminal, and Show in Finder for a workspace on this Mac.
    private func rootActions() -> [SailList.Action] {
        let root = tree.root
        return newActions(at: nil, startsGroup: false) + [revealAction(from: root, startsGroup: true)] + (place.onThisMac ? [download(from: root)] : []) + [upAction]
    }

    /// Up One Level: the folder holding the root, on while the tree reaches it.
    private var upAction: SailList.Action {
        SailList.Action(Self.upOneLevel, onRow: false, startsGroup: true, enabled: { [weak self] in self?.tree.up != nil }) { [weak self] in self?.goUp() }
    }

    static let upOneLevel = "Up one level"

    @objc private func upPressed() {
        goUp()
    }

    /// Up One Level: the tree rooted at the folder holding its root, where it reaches.
    func goUp() {
        guard let up = tree.up else { return }
        reroot(up)
    }

    /// New File and New Folder, made in row `path`'s folder, or at the root for none.
    private func newActions(at path: FileName?, startsGroup: Bool) -> [SailList.Action] {
        [
            SailList.Action("New file", key: Keys.chord(.newFile).listKey, modifiers: Keys.chord(.newFile).flags, onRow: false, startsGroup: startsGroup) { [weak self] in self?.beginNew(folder: false, at: path) },
            SailList.Action("New folder", key: Keys.chord(.newFolder).listKey, modifiers: Keys.chord(.newFolder).flags, onRow: false) { [weak self] in self?.beginNew(folder: true, at: path) },
        ]
    }

    /// Reveal in Terminal, on while the tab has a terminal to paste into.
    private func revealAction(from path: FileName, startsGroup: Bool = false) -> SailList.Action {
        SailList.Action("Reveal in terminal", onRow: false, startsGroup: startsGroup, enabled: { [weak self] in self?.pasteInTerminal() != nil }) { [weak self] in
            self?.reveal(from: path)
        }
    }

    /// Download, a workspace's files brought to this Mac.
    private func download(from path: FileName) -> SailList.Action {
        if place.onThisMac { return SailList.Action(Self.showInFinder, onRow: false) { [weak self] in self?.bring(from: path) } }
        return SailList.Action(
            Self.download, key: Keys.chord(.download).listKey, modifiers: Keys.chord(.download).flags, onRow: false, named: { [weak self] in self?.downloadTitle(from: path) ?? Self.download },
            enabled: { [weak self] in self?.downloads(from: path) == true }
        ) { [weak self] in self?.bring(from: path) }
    }

    static let download = "Download", showInFinder = "Show in Finder"

    /// What bringing row `path` to this Mac is called now: with several entries acted on, how many; `titled` in the menu bar's
    /// title case.
    func downloadTitle(from path: FileName, titled: Bool = false) -> String {
        if place.onThisMac { return Self.showInFinder }
        let count = targets(from: path).count
        return count > 1 ? "Download \(count.formatted()) \(titled ? "Items" : "items")" : Self.download
    }

    /// Whether what row `path` acts on can be downloaded: files, every one.
    func downloads(from path: FileName) -> Bool {
        if place.onThisMac { return true }
        let kinds = Dictionary(shownRows.map { ($0.path, $0.kind) }, uniquingKeysWith: { first, _ in first })
        return targets(from: path).allSatisfy { kinds[$0] == .file }
    }

    func bring(from path: FileName) {
        acts()
        refresh()
        onDownload(targets(from: path))
    }

    /// The entries chosen now, by path, in the tree's order.
    var chosenPaths: [FileName] {
        let byKey = Dictionary(shownRows.map { ($0.path.key, $0.path) }, uniquingKeysWith: { first, _ in first })
        return list.chosenIDs.compactMap { byKey[$0] }
    }

    /// What an action from row `path` acts on: every chosen entry when it is one of them, else it
    /// alone; an entry inside another acted on goes with that one.
    func targets(from path: FileName) -> [FileName] {
        let chosen = chosenPaths, acted = chosen.contains(path) ? chosen : [path]
        return acted.filter { target in !acted.contains { target.isUnder($0) } }
    }

    private func row(_ path: FileName) -> FileTree.Row? {
        shownRows.first { $0.path == path }
    }

    /// The folder a new entry goes into from row `path`: the folder itself, else the one holding it.
    private func folder(of path: FileName?) -> FileName {
        guard let path, let row = row(path) else { return tree.root }
        return row.kind == .folder ? path : tree.parent(of: path) ?? tree.root
    }

    private var notConnected: String {
        "Not connected to \(workspace); nothing was changed."
    }

    // MARK: The root

    /// Why Up One Level is off, nil while it is on: the connection not had, in the line's words,
    /// or the root asked for at the top, the sandbox's home on the runner, its folder on this Mac.
    var upOff: String? {
        guard admitted else { return FilesLine.state(of: phase, workspace: workspace) ?? "Connecting to \(workspace)'s files." }
        return tree.up == nil ? "At the top of \(workspace)." : nil
    }

    /// Open as Root and Up One Level: `path` asked to be the root, the tree as it is until it is
    /// listed (``FileTree/reroot(_:)``); one the source refuses (above a folder of this Mac's) is
    /// said in the line.
    func reroot(_ path: FileName) {
        acts()
        guard admitted else {
            refused = notConnected
            return refresh()
        }
        send(tree.reroot(path))
        refresh()
    }

    /// The terminal beside it went to folder `path` (its shell said so): the tree is rooted there, where the tree reaches, at once
    /// while connected, else as it connects; a folder the person opened by hand stays until the terminal's next change.
    func follow(_ path: FileName) {
        guard path == tree.top || path.isUnder(tree.top), path != (tree.rooting ?? tree.root) else { return }
        guard admitted else {
            _ = tree.reroot(path)
            return
        }
        reroot(path)
    }

    /// The tree has a new root: an open name field closes, and the rows are drawn from its top, the
    /// folder walked up from chosen, else what was chosen while it is still under the root.
    private func rooted() {
        let from = shownRoot
        shownRoot = tree.root
        chosenPath = from.isUnder(tree.root) ? from : chosenPath.flatMap { $0.isUnder(tree.root) ? $0 : nil }
        onRoot(tree.root)
        scroll.contentView.scroll(to: .zero)
        guard naming == nil else { return endNaming() }
        refresh()
    }

    // MARK: The name field

    /// New File or New Folder from row `path` (none: the root): the name field opens at the top of
    /// its folder, the folder opened first.
    func beginNew(folder isFolder: Bool, at path: FileName?) {
        let into = folder(of: path)
        if into != tree.root, !tree.expanded.contains(into) { send(tree.expand(into)) }
        begin(Naming(kind: isFolder ? .folder : .file, folder: into), name: "")
    }

    /// Rename: the name field in the entry's own place, holding its name.
    func beginRename(_ path: FileName) {
        guard let row = row(path), row.kind != .note else { return }
        begin(Naming(kind: .rename(path), folder: tree.parent(of: path) ?? tree.root), name: row.name)
    }

    private func begin(_ new: Naming, name: String) {
        guard naming?.asked == nil, question == nil else { return }
        acts()
        let depth = new.folder == tree.root ? 0 : (row(new.folder)?.depth ?? -1) + 1
        let field = NameRow(name: name, voice: new.voice, depth: depth, direction: userInterfaceLayoutDirection, look: look, mono: mono)
        field.onCommit = { [weak self] in self?.commit() }
        field.onCancel = { [weak self] in self?.endNaming() }
        field.onEdit = { [weak self] in
            guard let self, naming?.refusal != nil else { return }
            naming?.refusal = nil
            refresh()
        }
        nameRow = field
        naming = new
        refresh()
    }

    /// Whether `naming`'s place is shown in `rows`: a rename's entry, a new entry's folder open.
    private func shows(_ naming: Naming, in rows: [FileTree.Row]) -> Bool {
        switch naming.kind {
        case let .rename(path): rows.contains { $0.path == path }
        case .file, .folder: naming.folder == tree.root || rows.contains { $0.path == naming.folder && $0.expanded }
        }
    }

    private func nameItem() -> SailList.Item {
        let field = nameRow
        field?.refusal = naming?.refusal
        return SailList.Item(
            id: naming?.id ?? "", name: "", voice: naming?.voice ?? "", content: field ?? NSView(), height: field?.height(in: rowRoom), paint: RowPaint(RowState()), inert: true
        )
    }

    /// After the rows are set: the field held as the list's edit, as tall as its words, and given
    /// the keys when it has just opened or was just refused (`focus`).
    private func named(focus: Bool) {
        if list.editing != naming?.id { list.editing = naming?.id }
        guard let naming, let field = nameRow, let at = list.entries.firstIndex(where: { if case let .item(item) = $0 { item.id == naming.id } else { false } }) else { return }
        list.noteHeightOfRows(withIndexesChanged: IndexSet(integer: at))
        guard focus else { return }
        list.scrollRowToVisible(at)
        list.layoutSubtreeIfNeeded()
        _ = list.view(atColumn: 0, row: at, makeIfNecessary: true)
        field.focus(stem: naming.refusal == nil)
    }

    /// ⏎ in the field: its name made, or the rename sent; nothing while one is unanswered, nothing
    /// for an empty name or a rename to its own; a name Sail does not make refused in place.
    func commit() {
        guard var naming, naming.asked == nil, let typed = nameRow?.text else { return }
        if case let .rename(path) = naming.kind, FileName(typed) == path.leaf { return endNaming() }
        guard !typed.isEmpty else { return }
        guard FileActions.isName(typed) else { return refuse(FileActions.notAName) }
        guard admitted else { return refuse(notConnected) }
        let path = naming.folder.appending(FileName(typed))
        let action: FileActions.Action = switch naming.kind {
        case .file: .create(path, folder: false)
        case .folder: .create(path, folder: true)
        case let .rename(from): .move(from: from, to: path)
        }
        switch actions.ask(action) {
        case let .send(frame, id):
            naming.asked = id
            self.naming = naming
            tree.expectOwn(path)
            send([frame])
            refresh()
        case let .refused(words):
            refuse(words)
        }
    }

    private func refuse(_ words: String) {
        naming?.refusal = words
        refresh()
    }

    /// The field closed (Esc, or its action done): the keys back to the tree.
    func endNaming() {
        let held = nameRow?.holdsKeys == true
        naming = nil
        nameRow = nil
        refresh()
        if held { window?.makeFirstResponder(list) }
    }

    /// The workspace answered an action: done, the field closes, an open file follows its move
    /// (M59), and what was made or moved to is chosen once the watch lists it; refused, the sentence
    /// under its field, or in the line when it has none.
    func answered(_ answer: FileActions.Answer) {
        switch answer {
        case let .done(action, id):
            if naming?.asked == id { endNaming() }
            switch action {
            case let .create(path, _): choosing = path
            case let .move(from, to):
                follow(from, to)
                choosing = to
            case .remove: break
            }
            refresh()
        case let .refused(action, words, id):
            switch action {
            case let .create(path, _), let .move(_, path): tree.expectOwn(path, made: false)
            case .remove: break
            }
            if naming?.asked == id {
                naming?.asked = nil
                refuse(words)
            } else {
                refused = words
                refresh()
            }
        }
    }

    /// The path the watch has now listed, chosen and given the keys' attention.
    private func chooseMade() {
        guard let path = choosing, shownRows.contains(where: { $0.path == path }) else { return }
        choosing = nil
        chosenPath = path
        rebuilding = true
        list.choose(path.key)
        rebuilding = false
    }

    /// The open file, or a folder holding it, moved from `from` to `to`: the pane goes with it, its
    /// dot with it.
    private func follow(_ from: FileName, _ to: FileName) {
        guard let pane = filePane, pane.path == from || pane.path.isUnder(from) else { return }
        let moved = FileName(to.bytes + pane.path.bytes.dropFirst(from.bytes.count)), dotted = unsaved == pane.path
        pane.moved(to: moved)
        if dotted { unsaved = moved }
    }

    // MARK: Revealing a file

    /// `path` shown and chosen in the tree, as a ⌘-clicked path opened beside it is: every folder between the root and it
    /// opened, the tree first rooted at its folder where it is not under the root, and it chosen and scrolled to once listed.
    func showInTree(_ path: FileName) {
        guard let folder = path.holder else { return }
        acts()
        if !path.isUnder(tree.root) {
            guard admitted, folder == tree.top || folder.isUnder(tree.top) else { return }
            send(tree.reroot(folder))
        } else {
            var opens: [FileName] = []
            var at = folder
            while at != tree.root, at.isUnder(tree.root) {
                opens.append(at)
                guard let up = at.holder else { break }
                at = up
            }
            for folder in opens.reversed() { send(tree.expand(folder)) }
        }
        choosing = path
        refresh()
        chooseMade()
    }

    /// A drag held over the column above the tree's rows (its head, its line): the rows scroll a row toward it, as they do under
    /// a drag held at their own edges; `location` in the window's coordinates.
    func scrollToward(drag location: NSPoint) {
        let inPanel = convert(location, from: nil), visible = scroll.contentView.bounds
        guard inPanel.y < scroll.frame.minY, visible.minY > 0 else { return }
        scroll.contentView.scroll(to: NSPoint(x: visible.minX, y: max(visible.minY - RowStyle.tree.height, 0)))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    // MARK: Moving by a drag

    /// Where a drop over row `over` (nil: anywhere in the column but a row) goes, as ``FilesColumn/dropInto(over:blocked:)``
    /// decides: a folder row itself; the folder shown anywhere else, a file's row included; nowhere over a note, or while a name
    /// is being typed or a question is up.
    func landing(_ over: String?) -> String? {
        FilesColumn.dropInto(over: dropOver(over), blocked: naming != nil || question != nil)
    }

    /// What row `over` is to a drop: a folder's, a note, another row; nil or a row no longer listed, nothing but the column.
    private func dropOver(_ over: String?) -> FilesColumn.Over {
        guard let over, let row = shownRows.first(where: { $0.path.key == over }) else { return .elsewhere }
        switch row.kind {
        case .folder: return row.path == tree.root ? .elsewhere : .folder(row.path.key)
        case .note: return .note
        default: return .file
        }
    }

    /// The dragged rows `ids` moved into folder `into` ("" the root), each by one move; one already
    /// there stays; a folder into itself is refused before any frame (M22).
    func drop(_ ids: [String], into: String) {
        let byKey = Dictionary(shownRows.map { ($0.path.key, $0.path) }, uniquingKeysWith: { first, _ in first })
        guard let folder = into.isEmpty ? tree.root : byKey[into] else { return }
        let dragged = ids.compactMap { byKey[$0] }
        acts()
        for path in dragged where !dragged.contains(where: { path.isUnder($0) }) && tree.parent(of: path) != folder {
            guard admitted else {
                refused = notConnected
                break
            }
            switch actions.ask(.move(from: path, to: folder.appending(path.leaf))) {
            case let .send(frame, _):
                tree.expectOwn(folder.appending(path.leaf))
                send([frame])
            case let .refused(words): refused = words
            }
        }
        refresh()
    }

    // MARK: Files dropped or pasted in

    /// A drag rested over row `id`: a shut folder opens, as Finder's does.
    func open(restedOver id: String) {
        guard let row = shownRows.first(where: { $0.path.key == id }), row.kind == .folder, !row.expanded else { return }
        toggle(row.path)
    }

    /// The files at `paths` dropped into the folder row `into` ("" the root); a row that went
    /// while the drag was held is said gone.
    func drop(files paths: [String], into: String) {
        guard let folder = into.isEmpty ? tree.root : shownRows.first(where: { $0.path.key == into })?.path else { return sayRefused(Self.folderGone) }
        take(paths, into: folder)
    }

    static let finishName = "Finish the name, then drop again."
    static let answerFirst = "Answer the question, then drop again."
    static let notThere = "Nothing can be dropped there."
    static let folderGone = "That folder is gone; nothing was dropped."

    /// Files were let go over the tree where no row took them: the line says why.
    func dropRefused() {
        sayRefused(inTheWay ?? Self.notThere)
    }

    /// What stands in the way of files anywhere in the tree now, in the line's words.
    private var inTheWay: String? {
        naming != nil ? Self.finishName : question != nil ? Self.answerFirst : nil
    }

    private func sayRefused(_ words: String) {
        refused = words
        refresh()
    }

    /// The files waiting for a folder's listing when the connection went are said not dropped.
    private func letGoAwaited() {
        if !awaited.isEmpty { refused = notConnected }
        awaited = []
    }

    /// ⌘V with a row chosen and files on the pasteboard: what a drop on that row does. Text there
    /// does nothing here.
    @objc func paste(_: Any?) {
        let paths = pasteboard().filePaths
        guard let path = chosenPath, !paths.isEmpty else { return }
        take(paths, into: folder(of: path))
    }

    /// The files of this Mac at `paths` asked into `folder`, by a drop or a paste: said in the line
    /// while the panel is not connected, as the tree cannot say what the folder holds. A folder not
    /// listed yet is opened and the files wait for its listing; one that cannot be listed takes none,
    /// and the line says why as its row does. Names the folder holds already are asked about once, for all of them:
    /// Keep Both, the default, lets the runner name each beside the one there; Stop sends nothing.
    /// While a name is being typed or a question is up no row is a drag's target (``landing(_:)``);
    /// files that reach here then, having waited for their folder's listing, are refused in the
    /// line. The folder is named by its own name, the workspace's own folder by the workspace's.
    func take(_ paths: [String], into folder: FileName) {
        if let inTheWay { return sayRefused(inTheWay) }
        acts()
        defer { refresh() }
        guard admitted else {
            refused = notConnected
            return
        }
        guard let listed = tree.folders[folder] else {
            if let unlisted = tree.refusals[folder] {
                refused = unlisted.words
                return
            }
            awaited.append((paths, folder))
            return send(tree.expand(folder))
        }
        let request = DropRequest(project: project, workspace: workspace, folder: folder, place: folder == tree.folder ? workspace : folder.leaf.shown, sources: paths)
        let clashes = request.clashes(in: listed.entries)
        guard !clashes.isEmpty else {
            request.names.forEach { tree.expectOwn(folder.appending($0)) }
            return onDrop(request)
        }
        guard let window else { return }
        let body = clashes.count == 1 ? "Keep both adds it under a new name." : "Keep both adds them under new names."
        let sheet = Sheet(title: request.question(clashes), body: body, confirm: "Keep both", cancel: "Stop", kind: .primary, look: look, titleFont: titleFont)
        question = sheet
        sheet.ask(on: window) { [weak self] keepBoth in
            self?.question = nil
            if keepBoth { self?.onDrop(request) }
        }
    }

    /// The files waiting for a folder's listing are taken once it is here, and refused in the
    /// folder's own words once it is said not to be listed.
    private func takeAwaited() {
        let heard = awaited.filter { tree.folders[$0.folder] != nil }
        let unlisted = awaited.lazy.compactMap { self.tree.refusals[$0.folder] }.first
        awaited.removeAll { tree.folders[$0.folder] != nil || tree.refusals[$0.folder] != nil }
        heard.forEach { take($0.paths, into: $0.folder) }
        if let unlisted { refused = unlisted.words }
    }

    // MARK: Delete and Reveal

    /// Delete from row `path`: asked once, the button in `error` and Cancel the default, naming one
    /// entry or counting several, saying so when an open file's unsaved text is among them (M23,
    /// M25); Cancel changes nothing.
    func askToDelete(from path: FileName) {
        guard naming?.asked == nil, question == nil, let window else { return }
        let deleted = targets(from: path)
        guard !deleted.isEmpty else { return }
        let folders = deleted.contains { row($0)?.kind == .folder }
        let title = deleted.count == 1
            ? (folders ? "Delete \(deleted[0].leaf.shown) and everything in it?" : "Delete \(deleted[0].leaf.shown)?")
            : (folders ? "Delete \(deleted.count) items and everything in them?" : "Delete \(deleted.count) items?")
        let open = unsaved.flatMap { open in deleted.contains { open == $0 || open.isUnder($0) } ? open : nil }
        let body = "This cannot be undone." + (open.map { " \($0.leaf.shown) has unsaved changes; they stay in its pane." } ?? "")
        let sheet = Sheet(title: title, body: body, confirm: "Delete", kind: .destructivePrimary, look: look, titleFont: titleFont)
        question = sheet
        acts()
        refresh()
        sheet.ask(on: window) { [weak self] confirmed in
            self?.question = nil
            if confirmed { self?.remove(deleted) }
        }
    }

    private func remove(_ paths: [FileName]) {
        guard admitted else {
            refused = notConnected
            return refresh()
        }
        for path in paths {
            if case let .send(frame, _) = actions.ask(.remove(path)) { send([frame]) }
        }
    }

    /// Reveal in Terminal: the shell-quoted path of each entry acted on, at the cursor of the tab's
    /// terminal through its own paste, no newline after; nothing runs (M45).
    func reveal(from path: FileName) {
        guard let paste = pasteInTerminal() else { return }
        acts()
        refresh()
        paste(targets(from: path).map(\.shellQuoted).joined(separator: " "))
    }

    /// The person acts: a refusal said in the line goes, and what was made or moved to is no longer
    /// chosen for them once the watch lists it.
    func acts() {
        refused = nil
        choosing = nil
    }

    // MARK: The File menu

    @objc func newFile(_: Any?) {
        beginNew(folder: false, at: chosenPath)
    }

    @objc func newFolder(_: Any?) {
        beginNew(folder: true, at: chosenPath)
    }

    @objc func renameFile(_: Any?) {
        chosenPath.map(beginRename)
    }

    @objc func revealInTerminal(_: Any?) {
        chosenPath.map(reveal)
    }

    @objc func deleteFiles(_: Any?) {
        chosenPath.map(askToDelete)
    }

    @objc func downloadFiles(_: Any?) {
        chosenPath.map(bring)
    }
}

extension FilesPanel: NSMenuItemValidation {
    /// The File menu's tree items act only while the tree itself holds the keys, so their keys pass
    /// to a name field, the file pane and a terminal; New with no row chosen makes at the root.
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard window?.firstResponder === list, naming == nil, question == nil else { return false }
        switch item.action {
        case #selector(newFile(_:)), #selector(newFolder(_:)): return true
        case #selector(revealInTerminal(_:)): return chosenPath != nil && pasteInTerminal() != nil
        case #selector(paste(_:)): return chosenPath != nil && !pasteboard().filePaths.isEmpty
        case #selector(downloadFiles(_:)):
            guard let chosenPath else { return false }
            item.title = downloadTitle(from: chosenPath, titled: true)
            return downloads(from: chosenPath)
        default: return chosenPath != nil
        }
    }
}

extension Frame {
    /// A listing's last frame.
    var isWholeListing: Bool {
        if case let .filesListing(listing) = self { !listing.more } else { false }
    }
}

/// A files panel the gallery draws, which it cannot make itself.
@MainActor
package enum ListedFiles {
    /// A panel of `workspace` connected and listing `entries` at its root, as its connection would: the tree the gallery draws, which
    /// asks nothing.
    package static func panel(_ entries: [FileEntry], workspace: String, look: Look, mono: LabelFont, titleFont: TitleFont) -> NSView {
        let panel = FilesPanel(project: "harbor", workspace: workspace, tickets: nil, look: look, mono: mono, titleFont: titleFont)
        panel.heard(.phase(.connected))
        panel.heard(.admitted)
        panel.heard(.frame(.filesListing(FileListing(id: 1, version: "v1", entries: entries, more: false, truncated: false))))
        return panel
    }
}
