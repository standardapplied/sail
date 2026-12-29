import AppKit
import SailAPI
import SailChat
import SailControls
import SailFiles
import SailLook
import SailPanels
import SailSession
import SailTerminal
import SailTerminalWire

/// A thread's Files, in its sandbox, asked of the thread alone: one request (`files:ticket`) says where its sandbox is and opens
/// its files connection, its tree's skeleton standing meanwhile; one that fails opens nothing and says why with Try Again. Answered, it holds
/// a ``FilesStage`` made for that place, its host the thread's pane: the tree fills it, and a file opened from it stands over the
/// tree, as a file pane covers the terminals in a tab too narrow for both, with its own Preview | Raw and close; Show Files in the
/// file's title puts the file behind the tree, its text kept, and choosing that file in the tree again, or opening another, brings
/// a file forward; closing the file gives the tree back. Every ticket after the first (a reconnect's, each upload's and download's)
/// is asked by the thread alone as the person who opened it (``ThreadTickets``), only once its sandbox runs (``ComputerWatch``);
/// a sandbox told running again has a connection that ended as it stopped begin anew. Its drops and downloads are said by its own
/// toasts at its foot. Ended, its connection and its drops end, its views go, and nothing it made asks again.
/// What holds a thread's Files and stands them beside its terminal: a thread's pane (its drawer), or Terminals beside a Cloud
/// session. The Files ask it only for what they cannot know of themselves.
@MainActor
protocol ThreadFilesHolder: AnyObject {
    /// The folder each workspace's tree was rooted at, kept by the holder, so Files made again start there.
    var filesRoots: [String: FileName] { get set }
    /// The panel's Start, where its connection found the sandbox stopped: the thread's sandbox started, as its holder starts it.
    func startComputer()
    /// What pastes text at the cursor of the terminal the holder keeps beside the Files, giving it the keys; nil while there is
    /// none to paste into.
    func pasteTarget() -> (@MainActor (String) -> Void)?
    /// `files`' file closed: the keys go where the holder gives them.
    func filesClosedFile(_ files: FilesBeside)
    /// Escape in the tree: the holder puts the Files away.
    func filesDismissed()
    /// `files` were borrowed by another holder, or ended under this one: no longer this one's, which draws its place without them
    /// and acts on them no more.
    func filesTaken(_ files: ThreadFiles)
    /// A file came to stand in `files`, went, went behind their tree, or its width was dragged: the holder lays them out again,
    /// the file beside their tree where it has room (``FilesBeside/fileWidth``).
    func filesStandingChanged(_ files: FilesBeside)
}

/// Files standing beside what holds them (a thread's pane, or Terminals beside the terminal shown): a ``FilesStage`` once made for
/// its place, its tree, and a file opened from it standing as a column of its own at the tree's leading side, where what holds it
/// gives the file a width (``fileWidth``, as ``FilesColumn`` decides for every place), its divider dragging the file's width and
/// remembering it; where there is no room the file stands over the tree, its title offering Show Files, which puts the file behind
/// the tree, its text kept, and choosing that file in the tree again, or opening another, brings a file forward; closing the file
/// gives the tree back. A drag of files, or of the tree's rows, let go anywhere in it lands where ``FilesColumn/dropInto(over:blocked:)``
/// says: over a folder's row in that folder, anywhere else in the folder the tree shows. Its drops and downloads are said by its
/// own toasts at its foot. Where its files are and how they are reached is its
/// kind's (``ThreadFiles``, a thread's sandbox; ``MacFiles``, this Mac's disk). Ended, its connection and its drops end, its views
/// go, and nothing it made asks again.
@MainActor
class FilesBeside: NSView {
    /// Its stage, once made for its place.
    private(set) var stage: FilesStage?
    /// What it says in the stage's place: why it has no files; and its title.
    private(set) var said: EmptyState?
    private(set) var saidTitle: String?
    /// Its tree's skeleton where the tree's rows will stand, while its place is asked (``wait(_:)``).
    private(set) var waiting: FilesSkeleton?
    /// The toasts that say its drops and downloads, over its foot.
    let toasts: ToastStack
    var look: Look {
        didSet {
            stage?.look = look
            said?.look = look
            waiting?.look = look
            toasts.look = look
            fileDivider.look = look
            dropEdge.ink = look.text
        }
    }

    /// It came into sight with something to take the keys: what holds it asks whether they may go there.
    var onArrived: @MainActor () -> Void = {}
    /// It could not be opened: keys kept for it settle where what holds it says.
    var onRefused: @MainActor () -> Void = {}
    private(set) var ended = false
    weak var holder: (any ThreadFilesHolder)?
    /// What the app gives every files stage, asked as it stands at each ask.
    let supply: @MainActor () -> FilesSupply
    let mono: LabelFont
    let titleFont: TitleFont
    /// How wide its file stands beside its tree, at the tree's leading side, as what holds it lays them out; nil: a file stands
    /// over the tree, its title offering Show Files.
    var fileWidth: Double? {
        didSet { if fileWidth != oldValue { needsLayout = true } }
    }

    /// The width the person gave a file beside the tree, remembered on this Mac for every place (``FilesColumn/fileKey``).
    var fileChosen: Double {
        fileDivider.remembered.width
    }
    /// The divider at the file's leading edge, where it meets what holds the Files: what holds them places it (``place(fileDivider:)``).
    let fileDivider: PaneDivider
    /// Where a drag let go anywhere in it lands, lit while one is over it outside the tree's rows.
    private let dropEdge = DropEdge()

    init(holder: any ThreadFilesHolder, supply: @escaping @MainActor () -> FilesSupply, look: Look, mono: LabelFont, titleFont: TitleFont) {
        self.holder = holder
        self.supply = supply
        self.look = look
        self.mono = mono
        self.titleFont = titleFont
        toasts = ToastStack(look: look, clock: .waiting(supply().dropWait))
        let remembered = RememberedWidth(key: FilesColumn.fileKey, span: FilesColumn.file, defaults: supply().defaults)
        fileDivider = PaneDivider(remembered, edge: .leading, label: ThreadWords.width(of: "File"), look: look)
        super.init(frame: .zero)
        addSubview(toasts)
        dropEdge.isHidden = true
        dropEdge.ink = look.text
        addSubview(dropEdge)
        fileDivider.isHidden = true
        fileDivider.width = { [weak self] in self?.fileWidth ?? self?.fileChosen ?? 0 }
        fileDivider.onResize = { [weak self] width in
            guard let self else { return }
            fileDivider.remembered.keep(width)
            self.holder?.filesStandingChanged(self)
        }
        registerForDraggedTypes([SailList.rowType, .fileURL])
        toasts.onAction = { [weak self] id in
            guard let self else { return }
            DropToast.act(id, in: stage?.drops, showInFinder: supply().showInFinder)
        }
        toasts.onClose = { [weak self] in self?.stage?.drops?.close($0) }
        toasts.onLeft = { [weak self] in self?.stage?.drops?.close($0) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var isFlipped: Bool {
        true
    }

    /// Opens it, its kind's way.
    func start() {}

    /// The stage made for `place`, its tree shown, its connection opened: `behind` what a file covering the tree says to bring it
    /// forward.
    func makeStage(_ place: FilesPlace, behind: String) {
        let supply = supply()
        let made = FilesStage(host: self, look: look, mono: mono, titles: titleFont, defaults: supply.defaults, home: supply.home, behind: behind)
        made.userInterfaceLayoutDirection = userInterfaceLayoutDirection
        made.stand(in: self)
        stage = made
        let showed = waiting?.shown == true
        unsay()
        let panel = made.makePanel(place)
        panel.carriesSkeleton = showed
        if let following { panel.follow(following) }
        following = nil
        panel.isHidden = false
        addSubview(toasts, positioned: .above, relativeTo: nil)
        panel.open()
        needsLayout = true
        layoutSubtreeIfNeeded()
        onArrived()
        let waiting = staged
        staged = []
        waiting.forEach { $0(made) }
    }

    /// What waits for the stage: a drop on the terminal beside it, a path ⌘-clicked there.
    private var staged: [@MainActor (FilesStage) -> Void] = []

    /// `act` on the stage: now where it is made, else as it is (the first ticket on its way); nothing once ended.
    func onceStaged(_ act: @escaping @MainActor (FilesStage) -> Void) {
        guard !ended else { return }
        if let stage { return act(stage) }
        staged.append(act)
    }

    /// A path ⌘-clicked on the terminal beside it, looked for from `cwd`, the folder its shell is in, then the root: the file
    /// found opened at its line; what was said instead told on `pane`.
    func open(_ found: TerminalPath, cwd: String?, from pane: TerminalPane) {
        onceStaged { [weak pane] stage in
            stage.panel?.lookUp(found.path, cwd: cwd) { [weak stage, weak pane] next in
                switch next {
                case let .found(path, entry):
                    stage?.showFile(path, entry, line: found.line)
                    stage?.panel?.showInTree(path)
                case let .said(words): _ = pane?.tell(words)
                case .ask, .nothing: break
                }
            }
        }
    }

    /// A drop of the terminal beside it landed: its paths typed at that terminal's prompt by its kind (``ThreadFiles``).
    func landed(_: DropRequest, as _: [FileName]) {}

    /// The terminal beside it went to folder `path`: the tree follows it there (``FilesPanel/follow(_:)``), or, its stage not
    /// made yet (a thread's ticket on its way), as it is made.
    func follow(_ path: FileName) {
        guard let panel = stage?.panel else { return following = path }
        panel.follow(path)
    }

    /// The folder to follow once the stage is made.
    private var following: FileName?

    /// Where its drops and downloads go: its kind's.
    var filesDoor: Door {
        FilesStage.unsigned
    }

    /// The tickets its runner's panel asks through: its kind's; none on this Mac.
    var filesTickets: (any TicketSource)? {
        nil
    }

    /// The panel's Start, where its connection found its workspace stopped: its kind's; nothing by default.
    var startWorkspace: @MainActor (_ project: String, _ name: String) async -> [String]? {
        { _, _ in nil }
    }

    /// The Mac woke or reaches its network again: a connection waiting to try again tries now.
    func reached() {
        stage?.panel?.reconnect()
    }

    /// `title` and `body` in the stage's place, with Try Again when `again`.
    func say(_ title: String, body: String, again: Bool) {
        unsay()
        let action = again ? Kit.EmptyAction(Said.tryAgain) { [weak self] in self?.tryAgain() } : nil
        let made = EmptyState(title: title, body: body, action: action, look: look, titleFont: titleFont)
        made.userInterfaceLayoutDirection = userInterfaceLayoutDirection
        addSubview(made)
        said = made
        saidTitle = title
        needsLayout = true
    }

    /// Its place is asked: the tree's skeleton where its rows will stand (DESIGN-SYSTEM.md section 3.6, "Every wait": Files),
    /// nothing for ``Look/Timing/skeletonDelay``, and from ``Look/Timing/slowSaid`` one line saying it waits on the server.
    /// VoiceOver hears `said`. The stage made, its panel's own skeleton goes on from it while the tree is listed.
    func wait(_ said: String) {
        unsay()
        let made = FilesSkeleton(said: said, waitsOn: PanelWords.waitingForServer, look: look)
        made.userInterfaceLayoutDirection = userInterfaceLayoutDirection
        addSubview(made)
        waiting = made
        needsLayout = true
    }

    func unsay() {
        said?.removeFromSuperview()
        said = nil
        saidTitle = nil
        waiting?.removeFromSuperview()
        waiting = nil
    }

    /// Try Again, a person's press for the Files: the keys kept for them, given to no view, as the first ticket is asked again.
    @objc private func tryAgain() {
        window?.makeFirstResponder(nil)
        start()
    }

    /// What takes the keys in it now: the file in front, else the tree; nothing before the stage is made.
    var front: NSView? {
        guard let stage, let panel = stage.panel else { return nil }
        if let pane = stage.pane, stage.paneInFront { return pane.keyView }
        return panel.list
    }

    /// Whether the keys are held in it.
    var holdsKeys: Bool {
        guard let holder = window.flatMap({ KeyHolder.of($0.firstResponder) as? NSView }) else { return false }
        return holder.isDescendant(of: self)
    }

    /// The person asked for the Files while they show: what is in front takes the keys, or no view while the stage is not made,
    /// kept for it.
    func focus() {
        guard !isHiddenOrHasHiddenAncestor else { return }
        window?.makeFirstResponder(front)
    }

    /// It came into sight: what is in front takes the keys while no view holds them or they are already in it, never from a view
    /// the person gave them to meanwhile.
    func arrived() {
        guard let front, let window, !isHiddenOrHasHiddenAncestor else { return }
        let holder = KeyHolder.of(window.firstResponder) as? NSView
        guard holder == nil || holder?.isDescendant(of: self) == true else { return }
        window.makeFirstResponder(front)
    }

    /// The file put behind the tree, its text kept, the tree taking the keys: Show Files in the file's title.
    func showTree() {
        guard let stage, let panel = stage.panel else { return }
        stage.paneInFront = false
        holder?.filesStandingChanged(self)
        needsLayout = true
        (superview ?? self).layoutSubtreeIfNeeded()
        window?.makeFirstResponder(panel.list)
    }

    /// Whether a file stands in it now, beside the tree or over it, and not kept past its thread.
    var standsAFile: Bool {
        stage?.pane != nil && stage?.paneInFront == true && keptBecause == nil && stage?.closing != true
    }

    /// Its file's divider placed in `holder`'s view at `line` (its x there), `top` down and `height` tall, while a file stands
    /// beside the tree; hidden for none.
    func place(fileDivider line: Double?, in holder: NSView, top: Double, height: Double) {
        guard let line, fileWidth != nil else {
            fileDivider.isHidden = true
            return
        }
        if fileDivider.superview !== holder { holder.addSubview(fileDivider, positioned: .above, relativeTo: self) }
        fileDivider.isHidden = isHidden
        fileDivider.userInterfaceLayoutDirection = userInterfaceLayoutDirection
        let frame = PaneDivider.strip(at: line, height: height).offsetBy(dx: 0, dy: top)
        if fileDivider.frame != frame { fileDivider.frame = frame }
    }

    /// The toasts say the stage's drops and downloads as they are now.
    func showDrops() {
        toasts.userInterfaceLayoutDirection = userInterfaceLayoutDirection
        let waiting = dropsWait
        toasts.show((stage?.drops?.jobs ?? []).map { ToastStack.Item(id: $0.id, says: DropToast.says($0.said, waiting: waiting)) })
    }

    /// Why its drops have not begun, while something they need is awaited: its kind's; nothing by default.
    var dropsWait: String? {
        nil
    }

    /// The open file's unsaved text, if any.
    var unsavedFile: FilePane? {
        stage?.pane.flatMap { $0.unsaved ? $0 : nil }
    }

    /// Before it goes: the file's unsaved text asks first (Save, Discard, Cancel; Discard or Cancel where it `cannotSave`, saying
    /// why); `leave` runs once it is saved or discarded, the file then closed so nothing asks again, `otherwise` on Cancel or a save
    /// that did not land.
    func askToLeave(cannotSave why: String? = nil, then leave: @escaping @MainActor () -> Void, otherwise: @escaping @MainActor () -> Void) {
        guard let pane = unsavedFile else { return leave() }
        pane.askToLeave(cannotSave: why, then: { [weak self, weak pane] in
            pane?.finishClosing(replaced: true)
            if let self { holder?.filesClosedFile(self) }
            leave()
        }, otherwise: otherwise)
    }

    /// Why its file cannot be saved now, while it is kept past its thread; nil while it follows its thread.
    private(set) var keptBecause: String?

    /// Kept past its thread for `why`: the file in front over all of it, saying why in its line; its connection ended, so nothing
    /// is written for a person no longer signed in or a thread no longer theirs; a close of it asks with that reason, Discard or
    /// Cancel.
    func keep(_ why: String) {
        keptBecause = why
        stage?.paneInFront = true
        stage?.panel?.close()
        stage?.pane?.disconnected()
        stage?.pane?.cannotSave(why)
        holder?.filesStandingChanged(self)
        needsLayout = true
    }

    /// Its thread is back for the same person: the file follows it again, its connection asked anew (once the sandbox runs).
    func reattach() {
        keptBecause = nil
        stage?.pane?.cannotSave(nil)
        stage?.panel?.open()
        holder?.filesStandingChanged(self)
        needsLayout = true
    }

    /// What holds it let go of it: its connection, its file and its drops end.
    func end() {
        ended = true
        fileDivider.removeFromSuperview()
        stage?.end()
        stage?.putAway()
        stage = nil
    }

    override var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection {
        didSet {
            stage?.userInterfaceLayoutDirection = userInterfaceLayoutDirection
            said?.userInterfaceLayoutDirection = userInterfaceLayoutDirection
            waiting?.userInterfaceLayoutDirection = userInterfaceLayoutDirection
            needsLayout = true
        }
    }

    /// The tree fills it. A file in front stands beside it, at its leading side, where what holds it gives the file a width
    /// (``fileWidth``), the tree keeping the rest; else over it, the tree hidden under it once its slide in ends and shown again
    /// as it slides out or goes behind, the file's title offering Show Files. What it says, centred; its toasts over all of it.
    override func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        if toasts.frame != bounds { toasts.frame = bounds }
        if let said { ChannelsView.centre(said, in: bounds) }
        if let waiting {
            let rows = FilesPanel.rows(in: bounds, rightToLeft: userInterfaceLayoutDirection == .rightToLeft)
            if waiting.frame != rows { waiting.frame = rows }
        }
        guard let stage, let panel = stage.panel else { return }
        if liftedForFile, !stage.closing {
            liftedForFile = false
            if !Motion.isLeaving(self) { layer?.zPosition = 0 }
        }
        let pane = stage.pane, width = Double(bounds.width), height = Double(bounds.height), rightToLeft = userInterfaceLayoutDirection == .rightToLeft
        let beside = standsAFile ? fileWidth.map { min($0, width) } : nil
        let covered = beside == nil && (pane != nil && stage.paneInFront && stage.slide == nil || keptBecause != nil)
        if panel.isHidden != covered { panel.isHidden = covered }
        let tree = beside.map { NSRect(x: rightToLeft ? 0 : $0, y: 0, width: width - $0, height: height) } ?? bounds
        if panel.frame != tree { panel.frame = tree }
        guard let pane else { return }
        guard !stage.closing else { return keepWhereItStood(pane, at: stage.slide?.stood) }
        pane.covering = keptBecause == nil && beside == nil
        pane.onShowBehind = { [weak self] in self?.showTree() }
        pane.editor.dropTaker = self
        if pane.isHidden == stage.paneInFront { pane.isHidden = !stage.paneInFront }
        let file = beside.map { NSRect(x: rightToLeft ? width - $0 : 0, y: 0, width: $0, height: height) } ?? bounds
        if pane.frame != file { pane.frame = file }
    }

    /// Whether it is lifted over what stands beside it for its file sliding out.
    private var liftedForFile = false

    /// The file sliding out kept where it stood in the window as it began to (`at`), at its size, its text never laid out again,
    /// while this narrows to its tree at once, lifted over what stands beside it, which already has its room.
    private func keepWhereItStood(_ pane: FilePane, at stood: NSRect?) {
        guard let stood else { return }
        if !liftedForFile, !Motion.isLeaving(self) {
            liftedForFile = true
            layer?.zPosition = Motion.lifted
        }
        let frame = convert(stood, from: nil)
        if pane.frame.origin != frame.origin { pane.setFrameOrigin(frame.origin) }
    }

    /// Leaving as it is put away (``Motion/show(_:_:leaving:)``), it takes no pointer: what it is lifted over has it already.
    override func hitTest(_ point: NSPoint) -> NSView? {
        Motion.isLeaving(self) ? nil : super.hitTest(point)
    }

    /// Hidden, its file's divider goes with it.
    override var isHidden: Bool {
        didSet { if isHidden { fileDivider.isHidden = true } }
    }

    /// Moved to another holder or out of any: its file's divider leaves the one it stood in, the new holder placing it again.
    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        if fileDivider.superview !== superview { fileDivider.removeFromSuperview() }
    }

    // MARK: Drops anywhere in the column

    /// The tree's list, which decides what a drag does; nil before the stage is made, when nothing is taken.
    private var dropList: SailList? {
        stage?.panel?.list
    }

    /// A drag over it where the tree's rows do not take it first (its head, its line, a file beside or over the tree): it lands
    /// in the folder the tree shows (``FilesColumn``), the tree's whole list lit; nothing where the tree takes nothing now.
    override func draggingEntered(_ info: any NSDraggingInfo) -> NSDragOperation {
        draggingUpdated(info)
    }

    override func draggingUpdated(_ info: any NSDraggingInfo) -> NSDragOperation {
        guard !ended, keptBecause == nil, let panel = stage?.panel, panel.landing(nil) != nil, let operation = dropList?.dropOperation(info) else {
            light(false)
            return []
        }
        light(true)
        panel.scrollToward(drag: info.draggingLocation)
        return operation
    }

    override func draggingExited(_: (any NSDraggingInfo)?) {
        light(false)
    }

    override func prepareForDragOperation(_: any NSDraggingInfo) -> Bool {
        true
    }

    override func performDragOperation(_ info: any NSDraggingInfo) -> Bool {
        light(false)
        guard !ended, keptBecause == nil, let into = stage?.panel?.landing(nil), let list = dropList else { return false }
        return list.drop(info, into: into)
    }

    override func draggingEnded(_: any NSDraggingInfo) {
        light(false)
    }

    /// The edge around the tree's list where a drag lands in the folder it shows, or around all of it while the tree is behind its
    /// file; none.
    private func light(_ on: Bool) {
        defer { dropEdge.isHidden = !on }
        guard on, let panel = stage?.panel else { return }
        let around = panel.isHidden ? bounds : panel.convert(panel.scroll.frame, to: self)
        if dropEdge.frame != around { dropEdge.frame = around }
        addSubview(dropEdge, positioned: .above, relativeTo: nil)
    }
}

/// A thread's Files, in its sandbox, asked of the thread alone: one request (`files:ticket`) says where its sandbox is and opens
/// its files connection, saying it connects meanwhile; one that fails opens nothing and says why with Try Again. Answered, it holds
/// the stage made for that place, its host the thread's pane or Terminals. Every ticket after the first (a reconnect's, each
/// upload's and download's) is asked by the thread alone as the person who opened it (``ThreadTickets``), only once its sandbox runs
/// (``ComputerWatch``); a sandbox told running again has a connection that ended as it stopped begin anew.
@MainActor
final class ThreadFiles: FilesBeside {
    let thread: String
    /// The thread's sandbox as the store told it, which every ticket after the first waits on.
    let watch: ComputerWatch

    /// A drop on a terminal of this thread landed in its session: the paths typed at the prompt of the app's one pane of that
    /// session, wherever it shows.
    override func landed(_ request: DropRequest, as names: [FileName]) {
        guard let paths = request.typed(names), case let .session(name) = request.target else { return }
        guard let pane = machine.panes.pane(CloudPanes.Key(thread: thread, session: name)), pane.holds(request) else { return }
        pane.type(paths)
    }

    /// Files dropped or pasted on a terminal of this thread: uploaded into its session's drops folder through these Files' drops,
    /// once their stage is made.
    func upload(_ request: DropRequest) {
        onceStaged { $0.dropsMade().add(request) }
    }

    /// Its tickets, once the first was answered: what its panel, drops and downloads ask through.
    private(set) var tickets: ThreadTickets?
    /// The first ticket asked, while it is.
    private(set) var asking: Task<Void, Never>?
    private let machine: ThreadMachine

    /// `current` says whether the store's stream is live now with no gap and holds the thread (``ComputerWatch``).
    init(
        thread: String, machine: ThreadMachine, holder: any ThreadFilesHolder, current: @escaping @MainActor () -> Bool, look: Look, mono: LabelFont,
        titleFont: TitleFont
    ) {
        self.thread = thread
        self.machine = machine
        watch = ComputerWatch(current: current)
        super.init(holder: holder, supply: machine.files, look: look, mono: mono, titleFont: titleFont)
        watch.onWaits = { [weak self] in self?.showDrops() }
    }

    /// Asks the thread, as the person signed in now, for its files' first ticket, then makes the stage where it says; once until it
    /// is answered, nothing once it ended, the stage is made, or another person signed in meanwhile.
    override func start() {
        guard !ended, asking == nil, stage == nil else { return }
        guard let reached = machine.signedIn() else { return say(ThreadWords.filesRefused, body: SignIn.signedOut.lines.joined(separator: " "), again: false) }
        wait(RunnerLine.connecting(to: "this thread’s sandbox"))
        asking = Task { [weak self, thread] in
            let answer: Result<ThreadFilesTicket, SailError>
            do throws(SailError) {
                answer = .success(try await reached.client.send(.threadFilesTicket(thread)))
            } catch {
                answer = .failure(error)
            }
            guard let self, !ended else { return }
            asking = nil
            guard machine.signedIn()?.handle == reached.handle else {
                say(ThreadWords.filesRefused, body: "Someone else signed in while it was asked.", again: true)
                return onRefused()
            }
            switch answer {
            case let .success(ticket): open(ticket, as: reached.handle)
            case let .failure(error):
                say(ThreadWords.filesRefused, body: ChatWords.refusal(error) ?? error.description, again: true)
                onRefused()
            }
        }
    }

    /// The stage made for the ticket's place, its first connection presenting that ticket, and its tree shown.
    private func open(_ answer: ThreadFilesTicket, as handle: String) {
        tickets = ThreadTickets(thread: thread, handle: handle, first: answer.terminal, files: true, watch: watch, current: machine.signedIn)
        makeStage(.runner(project: answer.place.project, name: answer.place.workspace), behind: ThreadWords.showFiles)
    }

    /// The store tells the thread's sandbox as it holds it now: a ticket waiting for it to run is asked once it does, and a
    /// connection that ended as it stopped, or waits between its tries, begins again.
    func told(_ computer: ChannelThread.Computer?) {
        guard watch.tell(computer) else { return }
        stage?.panel?.resume()
        if stage == nil, asking == nil, saidTitle == ThreadWords.filesRefused { start() }
    }

    /// The Mac woke or reaches its network again: the next ticket reads the sandbox first, and a connection waiting to try
    /// again tries now.
    override func reached() {
        watch.reached()
        super.reached()
    }

    /// The thread let go of it: the first ticket asked is not used, its connection, its file and its drops end.
    override func end() {
        asking?.cancel()
        asking = nil
        super.end()
        tickets = nil
    }

    override var filesTickets: (any TicketSource)? {
        tickets
    }

    /// What a drop's toast says while its ticket waits for the thread's sandbox to run, rather than sit silent at 0 bytes.
    static let waitsForComputer = "Waits for this thread’s sandbox to run"

    override var dropsWait: String? {
        watch.waits ? Self.waitsForComputer : nil
    }

    override var filesDoor: Door {
        .runner(tickets ?? FilesPanel.Unsigned())
    }

    /// The panel's Start, where its connection found the sandbox stopped before the store said so: the thread's sandbox started
    /// by its holder; its connection then waits for the sandbox to run.
    override var startWorkspace: @MainActor (_ project: String, _ name: String) async -> [String]? {
        { [weak self] _, _ in
            self?.holder?.startComputer()
            return nil
        }
    }
}

/// A thread's Files kept past their thread with unsaved text: whose (the sign-in handle that opened them), of which thread, why they
/// cannot be saved now, and the sandbox's `since` when they were kept, by which a return knows it is the same sandbox.
struct KeptFiles: Equatable {
    enum Why: Equatable {
        /// The store was let go (a sign-out, or a sign-in made again): the same person back may follow the thread again.
        case signedOut
        /// The sandbox in a state the app does not know.
        case notConnected
        /// The thread or its sandbox gone: never followed again.
        case gone
        /// The sandbox changed meanwhile (stopped, started or made again): never followed again.
        case changed
    }

    let owner: String
    let thread: String
    var why: Why
    let since: Date?
    /// Its thread was opened again once for its owner.
    var reopened = false

    /// Whether a return of its thread may have it follow the thread again.
    var returns: Bool {
        why == .signedOut || why == .notConnected
    }

    /// Why it cannot be saved now, in its file's line.
    var words: String {
        switch why {
        case .signedOut: ThreadWords.keptSignedOut
        case .notConnected: ThreadWords.keptNotConnected
        case .gone: ThreadWords.keptGone
        case .changed: ThreadWords.keptChanged
        }
    }
}

/// A thread's Files, held by its pane: made the first time their drawer shows on a running sandbox, told the sandbox as the store
/// holds it, hidden where they do not show (the keys they held given back), and ended when the thread, the store or the sandbox
/// goes.
extension ThreadPane {
    /// The Files of the thread shown, as its sandbox and its drawers leave them: made and asked the first time their drawer shows
    /// while the sandbox runs and Sail asks the server; kept while it starts, stops or failed, while Sail does not ask, and while their
    /// drawer is closed or set aside, hidden, behind what is said in their place where it shows, so a file's unsaved text outlives a
    /// stop; ended once the sandbox is none (gone, its workspace with it), and when made for another thread. Coming into sight they
    /// take only keys no view holds (``ThreadFiles/arrived()``); going from sight, the keys they held are given back. Not `making`
    /// (inside a layout pass), Files neither made nor followed again from where they were kept: only shown or hidden.
    func showFiles(making: Bool = true) {
        guard let screen, let store, let machine, let held = screen.computer, held.state != .none else {
            return letGoFiles(gone: screen?.computer?.state == ThreadComputerFacts.State.none)
        }
        if files.map({ $0.thread != screen.id }) == true {
            letGoFiles()
            if kept != nil { return }
        }
        if let held = kept, files?.thread == screen.id {
            guard making else { return }
            guard held.returns, keptShows, store.thread?.computer.since == held.since, held.since != nil else {
                if held.returns { kept?.why = .changed }
                files?.keep(kept?.words ?? ThreadWords.keptGone)
                return
            }
            kept = nil
            files?.reattach()
            if !shows(.files) { return openDrawer(.files) }
        }
        let told = store.thread.flatMap { $0.id == screen.id ? $0.computer : nil }
        let wanted = making && files == nil && shows(.files) && store.asks && held.state == .running && !isHiddenOrHasHiddenAncestor
        if wanted, let borrowed = machine.keptFiles.borrow(screen.id, by: self) {
            take(borrowed)
        } else if wanted {
            let id = screen.id
            let made = ThreadFiles(
                thread: id, machine: machine, holder: self, current: { [weak self] in self?.store?.holdsCurrent(thread: id) == true },
                look: look, mono: mono, titleFont: titleFont
            )
            machine.keptFiles.keep(made)
            take(made)
            made.told(told)
            made.start()
        }
        guard let files else { return }
        files.told(told)
        let hidden = files.isHidden, hides = !shows(.files) || isSaid(.files)
        if hides, !hidden, files.holdsKeys { giveKeysBack(leaving: .files) }
        Motion.show(files, !hides, leaving: leaving(.files))
        if hidden, !hides { files.arrived() }
    }

    /// `made`, made here or borrowed from the app's kept Files, placed in the Files' drawer and answering to this pane.
    private func take(_ made: ThreadFiles) {
        made.onArrived = { [weak made] in made?.arrived() }
        made.onRefused = { [weak self] in self?.settleKeys() }
        made.look = look
        made.isHidden = true
        place(made, in: .files)
        files = made
    }

    /// The thread's Files let go: parked with the app (``CloudFiles``), connected and kept, where only their thread is left
    /// (`parking`); else ended, nothing they made asked again.
    func endFiles(parking: Bool = false) {
        guard let made = files else { return }
        files = nil
        guard parking, let machine else {
            guard let machine else {
                made.end()
                return made.removeFromSuperview()
            }
            return machine.keptFiles.end(made)
        }
        machine.keptFiles.giveBack(made, by: self)
    }

    /// The open file's unsaved text in the thread's Files, if any: what quitting, signing out and leaving the thread ask about.
    var unsavedFile: FilePane? {
        files?.unsavedFile
    }

    /// Before the thread's Files are let go (another thread or channel chosen or made, a new thread, a sign-out, a quit): an unsaved
    /// file is brought into sight in the Files' drawer, even while the band's buttons are off or the sandbox is said in its place
    /// (``revealing``), Terminal giving back the canvas it filled, and asks Save, Discard, Cancel, or Discard or Cancel where it cannot
    /// be saved now (``cannotSave``), the drawers put back as they were on Cancel; a kept file asks Discard or Cancel where it stands,
    /// shown only to its owner, the drawers of the thread shown left alone. `leave` runs once it is saved or discarded, at once with
    /// nothing unsaved, and `otherwise` on Cancel or a save that did not land. Closing the Files' drawer, or setting it aside, leaves
    /// the Files as they are, their file and its text kept, so it asks nothing.
    func askToLeave(then leave: @escaping @MainActor () -> Void, otherwise: @escaping @MainActor () -> Void = {}) {
        guard let files, files.unsavedFile != nil else { return leave() }
        if kept != nil {
            if keptShows { files.stage?.focusPane() }
            return files.askToLeave(then: leave, otherwise: otherwise)
        }
        let was = drawers
        reveal(true)
        if !shows(.files) { openDrawer(.files) }
        if !files.isHiddenOrHasHiddenAncestor { files.stage?.focusPane() }
        files.askToLeave(cannotSave: cannotSave, then: { [weak self] in
            self?.reveal(false)
            leave()
        }, otherwise: { [weak self] in
            if let self {
                if drawers != was { show(drawers: was) }
                reveal(false)
            }
            otherwise()
        })
    }

    /// Why the file asked about cannot be saved now though its thread holds it: its sandbox is not running, or its Files are not
    /// connected to it; nil, it can.
    private var cannotSave: String? {
        guard screen?.computer?.state == .running else { return ThreadWords.unsaveableNotRunning }
        return files?.stage?.panel?.phase == .connected ? nil : ThreadWords.unsaveableNotConnected
    }
}

extension ThreadWords {
    /// Why a thread's file with unsaved text cannot be saved as it is asked about, its thread still holding it: its sandbox is not
    /// running, or its Files are not connected to it.
    static let unsaveableNotRunning = "This thread’s sandbox is not running. Cancel to keep them and save once it runs."
    static let unsaveableNotConnected = "Not connected to this thread’s sandbox. Cancel to keep them and save once it connects."
    /// What a stopped thread's sandbox offers in place of Start outside its thread, whose Start Sandbox alone starts it.
    static let startFromItsThread = "Start it from its thread."
}

/// A stage stands in its Files, which are its host: what the app gives every stage is the supply's, and what only the Files' holder
/// knows (the terminal to paste into, where the keys go, Escape) it asks the holder; its drops are said by the Files' own toasts;
/// where its drops go and how a runner's tickets and Start are asked is the Files' kind's.
extension FilesBeside: FilesStageHost {
    var filesRoots: [String: FileName] {
        get { holder?.filesRoots ?? [:] }
        set { holder?.filesRoots = newValue }
    }

    var reconnectWait: @Sendable (Duration) async throws -> Void {
        supply().reconnectWait
    }

    var dropWait: @Sendable (Duration) async throws -> Void {
        supply().dropWait
    }

    var downloadsFolder: String {
        supply().downloadsFolder
    }

    var windowSeen: @MainActor (NSWindow?) -> Bool {
        supply().windowSeen
    }

    var showInFinder: @MainActor ([String]) -> Void {
        supply().showInFinder
    }

    /// A thread's Files start its own sandbox; this Mac's disk never asks.
    func starts(_: String) -> Bool {
        true
    }

    func pasteTarget(beside _: FilesStage) -> (@MainActor (String) -> Void)? {
        holder?.pasteTarget()
    }

    /// The tree's own head says its root.
    func filesHeadChanged(in _: FilesStage) {}

    /// The Files' connection is kept while they live, whatever their file: a file opened or gone is laid out again by what holds
    /// them.
    func filesFollowingChanged(in _: FilesStage) {
        holder?.filesStandingChanged(self)
    }

    /// Laid out with what holds them, so the file's width beside the tree is set before a slide measures it.
    func filesRedraw(_: FilesStage) {
        holder?.filesStandingChanged(self)
        needsLayout = true
        (superview ?? self).layoutSubtreeIfNeeded()
    }

    func filesSlid(in _: FilesStage) {
        needsLayout = true
    }

    /// The file closed: what holds them is told where the keys were in them or with no view, or the file was kept past its
    /// thread; keys a person gave the terminal or the conversation beside stay there.
    func filesGaveUpKeys(in _: FilesStage) {
        let elsewhere = window.map { !($0.firstResponder === $0) && !holdsKeys } ?? false
        guard keptBecause != nil || !elsewhere else { return }
        holder?.filesClosedFile(self)
    }

    func filesDismissed(in _: FilesStage) {
        holder?.filesDismissed()
    }

    func dropsChanged(in _: FilesStage) {
        showDrops()
    }

    func drop(_ request: DropRequest, landedAs names: [FileName], in _: FilesStage) {
        landed(request, as: names)
    }
}

/// The thread's pane holds its Files in their drawer: Start starts the thread's sandbox, Paste in Terminal pastes into the
/// thread's terminal and shows its drawer, a closed file gives the keys to the tree, else the composer, and Escape closes the drawer.
/// The thread pane keeps Files with unsaved text that no place holds, as it keeps its own past their thread: over the pane, for
/// their owner, Save or Discard (``letGoFiles(gone:)``), one at a time.
extension ThreadPane: UnsavedFilesKeeper {
    func keepUnsaved(_ orphan: ThreadFiles, gone: Bool) -> Bool {
        guard files == nil, kept == nil, orphan.tickets?.handle != nil else { return false }
        orphan.holder = self
        take(orphan)
        letGoFiles(gone: gone)
        return kept != nil
    }
}

extension ThreadPane: ThreadFilesHolder {
    func startComputer() {
        startComputer(for: .files)
    }

    /// The thread's Files gone to Terminals, or ended: its drawer draws its place without them, and borrows them back as it next
    /// shows them (``showFiles(making:)``).
    func filesTaken(_ taken: ThreadFiles) {
        guard files === taken else { return }
        files = nil
    }

    /// The thread's terminal, while it has a connection to paste over: pasted into, then its drawer shown, the terminal with the keys.
    func pasteTarget() -> (@MainActor (String) -> Void)? {
        guard let terminal = computer?.terminal?.pane?.terminal, terminal.link != nil else { return nil }
        return { [weak self, weak terminal] text in
            guard let self, let terminal else { return }
            terminal.paste(text: text)
            openDrawer(.terminal)
            if !terminal.isHiddenOrHasHiddenAncestor { window?.makeFirstResponder(terminal) }
        }
    }

    /// The file closed: the tree takes the keys where it shows, else the composer; a kept file closed lets its Files go.
    func filesClosedFile(_ files: FilesBeside) {
        if kept != nil, files.stage?.pane == nil || files.stage?.pane?.unsaved == false {
            closeKept()
            _ = focusComposer()
            return
        }
        guard let list = files.stage?.panel?.list else { return }
        files.needsLayout = true
        files.layoutSubtreeIfNeeded()
        if list.isHiddenOrHasHiddenAncestor || window?.makeFirstResponder(list) != true { _ = focusComposer() }
    }

    /// Escape in the tree closes the Files' drawer, the keys going to the composer.
    func filesDismissed() {
        close(.files)
    }

    func filesStandingChanged(_ standing: FilesBeside) {
        if standing === files { needsLayout = true }
    }
}

/// The thread's pane holds its Terminal drawer's terminal: a drop on it, or a path ⌘-clicked there, goes to the thread's Files,
/// their drawer opened for it where it is closed.
extension ThreadPane: ThreadTerminalHolder {
    func upload(_ request: DropRequest, to thread: String) {
        filesBesideTerminal(of: thread)?.upload(request)
    }

    func open(_ path: TerminalPath, cwd: String?, in thread: String, from pane: TerminalPane) {
        filesBesideTerminal(of: thread)?.open(path, cwd: cwd, from: pane)
    }

    /// The thread's Files, their drawer opened where it is closed, while thread `thread` is the one shown.
    private func filesBesideTerminal(of thread: String) -> ThreadFiles? {
        guard screen?.id == thread else { return nil }
        if !shows(.files) { openDrawer(.files, pressed: false) }
        return files
    }
}

/// Terminals holds the Cloud session's terminal: a drop on it, or a path ⌘-clicked there, goes to its thread's Files beside it,
/// shown for it where they are put away.
extension TerminalsView: ThreadTerminalHolder {
    func upload(_ request: DropRequest, to thread: String) {
        filesBesideCloud(of: thread)?.upload(request)
    }

    func open(_ path: TerminalPath, cwd: String?, in thread: String, from pane: TerminalPane) {
        filesBesideCloud(of: thread)?.open(path, cwd: cwd, from: pane)
    }
}

/// What the drive reads and does of Files, beside a thread's conversation or a terminal.
extension FilesBeside: FilesShowing {
    /// Its toasts, as each says its drop or download.
    package var toastsSaid: [String] {
        toasts.toasts.map { [$0.says.words, $0.says.detail, $0.counted].compactMap(\.self).joined(separator: " · ") }
    }

    package var filesOnScreen: FilesShown? {
        isHidden ? nil : stage?.panel?.shown
    }

    package var filePaneShown: FilePaneShown? {
        stage?.paneShown
    }

    package func openFile(at path: String) -> Bool {
        stage?.openFile(at: path) ?? false
    }

    package func saveFile() -> Bool {
        stage?.saveFile() ?? false
    }

    package func closeFile() -> Bool {
        stage?.closeFile() ?? false
    }

    package var fileStanding: FileStanding? {
        guard let stage, let pane = stage.pane, let panel = stage.panel, !pane.isHiddenOrHasHiddenAncestor else { return nil }
        let beside = !panel.isHidden && !pane.frame.intersects(panel.frame) && pane.frame.width > 0 && panel.frame.width > 0
        return FileStanding(pane: pane, close: pane.header.close, showBehind: pane.header.showBehind, beside: beside, divider: fileDivider.isHidden ? nil : fileDivider)
    }

    package func filesRow(named name: String) -> (list: SailList, id: String)? {
        stage?.panel?.row(named: name)
    }

    package func filesDrop(files paths: [String], on name: String) -> Bool {
        stage?.panel?.drop(files: paths, on: name) ?? false
    }

    package func filesAct(_ title: String, on name: String) -> Bool {
        stage?.panel?.act(title, on: name) ?? false
    }
}

/// What the drive reads of the open thread's parts.
extension ThreadPane {
    /// Its Files, as the drive reads and works them.
    package var filesShowing: (any FilesShowing)? {
        files
    }

    /// The thread's Files' toasts, as each says its job.
    package var filesToastsSaid: [String] {
        files?.toastsSaid ?? []
    }

    /// Who holds the keys among the thread's parts: "tree", "file", "composer", "terminal" or "neither".
    package var keysHeldBy: String {
        guard let holder = window.flatMap({ KeyHolder.of($0.firstResponder) as? NSView }) else { return composerHoldsKeys ? "composer" : "neither" }
        if composerHoldsKeys { return "composer" }
        if let list = files?.stage?.panel?.list, holder.isDescendant(of: list) { return "tree" }
        if let pane = files?.stage?.pane, holder.isDescendant(of: pane) { return "file" }
        if let terminal = computer?.terminal, holder.isDescendant(of: terminal) { return "terminal" }
        return "neither"
    }
}

/// This Mac's files beside its terminals: every folder of its disk, read and changed straight from it (``LocalFiles``), rooted at
/// the folder of the terminal shown and following it as the person changes directory; drops copied here, Show in Finder in place of
/// Download. Nothing is asked of a server, so it opens at once.
@MainActor
final class MacFiles: FilesBeside {
    /// This Mac's terminal host, the door its drops are said to go through: they are copied on this Mac's disk, with no connection.
    private let host: HostAddress
    /// The folder it opens at.
    private let root: FileName

    init(root: FileName, host: HostAddress, holder: any ThreadFilesHolder, supply: @escaping @MainActor () -> FilesSupply, look: Look, mono: LabelFont, titleFont: TitleFont) {
        self.root = root
        self.host = host
        super.init(holder: holder, supply: supply, look: look, mono: mono, titleFont: titleFont)
    }

    override func start() {
        guard !ended, stage == nil else { return }
        makeStage(.thisMac(root: root), behind: ThreadWords.showFiles)
    }

    override var filesDoor: Door {
        .local(host)
    }
}
