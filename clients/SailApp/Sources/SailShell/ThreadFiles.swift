import AppKit
import SailAPI
import SailChat
import SailControls
import SailFiles
import SailLook
import SailSession
import SailTerminal
import SailTerminalWire

/// A thread's Files, in its computer, asked of the thread alone: one request (`files:ticket`) says where its computer is and opens
/// its files connection, saying it connects meanwhile; one that fails opens nothing and says why with Try Again. Answered, it holds
/// a ``FilesStage`` made for that place, its host the thread's pane: the tree fills it, and a file opened from it stands over the
/// tree, as a file pane covers the terminals in a tab too narrow for both, with its own Preview | Raw and close; Show Files in the
/// file's title puts the file behind the tree, its text kept, and choosing that file in the tree again, or opening another, brings
/// a file forward; closing the file gives the tree back. Every ticket after the first (a reconnect's, each upload's and download's)
/// is asked by the thread alone as the person who opened it (``ThreadTickets``), only once its computer runs (``ComputerWatch``);
/// a computer told running again has a connection that ended as it stopped begin anew. Its drops and downloads are said by its own
/// toasts at its foot. Ended, its connection and its drops end, its views go, and nothing it made asks again.
/// What holds a thread's Files and stands them beside its terminal: a thread's pane (its drawer), or Terminals beside a Cloud
/// session. The Files ask it only for what they cannot know of themselves.
@MainActor
protocol ThreadFilesHolder: AnyObject {
    /// The folder each workspace's tree was rooted at, kept by the holder, so Files made again start there.
    var filesRoots: [String: FileName] { get set }
    /// The panel's Start, where its connection found the computer stopped: the thread's computer started, as its holder starts it.
    func startComputer()
    /// What pastes text at the cursor of the terminal the holder keeps beside the Files, giving it the keys; nil while there is
    /// none to paste into.
    func pasteTarget() -> (@MainActor (String) -> Void)?
    /// `files`' file closed: the keys go where the holder gives them.
    func filesClosedFile(_ files: ThreadFiles)
    /// Escape in the tree: the holder puts the Files away.
    func filesDismissed()
}

@MainActor
final class ThreadFiles: NSView {
    let thread: String
    /// The thread's computer as the store told it, which every ticket after the first waits on.
    let watch: ComputerWatch
    /// Its tickets, once the first was answered: what its panel, drops and downloads ask through.
    private(set) var tickets: ThreadTickets?
    /// Its stage, once the first ticket was answered.
    private(set) var stage: FilesStage?
    /// The first ticket asked, while it is.
    private(set) var asking: Task<Void, Never>?
    /// What it says in the stage's place: connecting, or why it has no files; and its title.
    private(set) var said: EmptyState?
    private(set) var saidTitle: String?
    /// The toasts that say its drops and downloads, over its foot.
    let toasts: ToastStack
    var look: Look {
        didSet {
            stage?.look = look
            said?.look = look
            toasts.look = look
        }
    }

    /// It came into sight with something to take the keys: what holds it asks whether they may go there.
    var onArrived: @MainActor () -> Void = {}
    /// Its first ticket was refused or could not be asked: keys kept for it settle where what holds it says.
    var onRefused: @MainActor () -> Void = {}
    private var ended = false
    private let machine: ThreadMachine
    private weak var holder: (any ThreadFilesHolder)?
    private let mono: LabelFont
    private let titleFont: TitleFont
    /// What its divider stands between, as VoiceOver says it.
    private let dividing: String

    /// `current` says whether the store's stream is live now with no gap and holds the thread (``ComputerWatch``).
    init(
        thread: String, machine: ThreadMachine, holder: any ThreadFilesHolder, current: @escaping @MainActor () -> Bool, dividing: String, look: Look, mono: LabelFont,
        titleFont: TitleFont
    ) {
        self.thread = thread
        self.machine = machine
        self.holder = holder
        self.dividing = dividing
        watch = ComputerWatch(current: current)
        self.look = look
        self.mono = mono
        self.titleFont = titleFont
        toasts = ToastStack(look: look, clock: .waiting(machine.files().dropWait))
        super.init(frame: .zero)
        addSubview(toasts)
        toasts.onAction = { [weak self] id in
            guard let self else { return }
            DropToast.act(id, in: stage?.drops, showInFinder: machine.files().showInFinder)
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

    /// Asks the thread, as the person signed in now, for its files' first ticket, then makes the stage where it says; once until it
    /// is answered, nothing once it ended, the stage is made, or another person signed in meanwhile.
    func start() {
        guard !ended, asking == nil, stage == nil else { return }
        guard let reached = machine.signedIn() else { return say(ThreadWords.filesRefused, body: SignIn.signedOut.lines.joined(separator: " "), again: false) }
        say(RunnerLine.connecting(to: "this thread’s computer"), body: "", again: false)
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
        let supply = machine.files()
        tickets = ThreadTickets(thread: thread, handle: handle, first: answer.terminal, files: true, watch: watch, current: machine.signedIn)
        let made = FilesStage(
            host: self, look: look, mono: mono, titles: titleFont, defaults: supply.defaults, home: supply.home, dividing: dividing,
            behind: ThreadWords.showFiles
        )
        made.userInterfaceLayoutDirection = userInterfaceLayoutDirection
        made.stand(in: self)
        stage = made
        unsay()
        let panel = made.makePanel(.runner(project: answer.place.project, name: answer.place.workspace))
        panel.isHidden = false
        addSubview(toasts, positioned: .above, relativeTo: nil)
        panel.open()
        needsLayout = true
        layoutSubtreeIfNeeded()
        onArrived()
    }

    /// `title` and `body` in the stage's place, with Try Again when `again`.
    private func say(_ title: String, body: String, again: Bool) {
        unsay()
        let action = again ? [SailButton(Said.tryAgain, kind: .secondary, look: look, target: self, action: #selector(tryAgain))] : []
        let made = EmptyState(icon: .folder, title: title, body: body, actions: action, look: look, titleFont: titleFont)
        made.userInterfaceLayoutDirection = userInterfaceLayoutDirection
        addSubview(made)
        said = made
        saidTitle = title
        needsLayout = true
    }

    private func unsay() {
        said?.removeFromSuperview()
        said = nil
        saidTitle = nil
    }

    /// Try Again, a person's press for the Files: the keys kept for them, given to no view, as the first ticket is asked again.
    @objc private func tryAgain() {
        window?.makeFirstResponder(nil)
        start()
    }

    /// The store tells the thread's computer as it holds it now: a ticket waiting for it to run is asked once it does, and a
    /// connection that ended as it stopped, or waits between its tries, begins again.
    func told(_ computer: ChannelThread.Computer?) {
        guard watch.tell(computer) else { return }
        stage?.panel?.resume()
        if stage == nil, asking == nil, saidTitle == ThreadWords.filesRefused { start() }
    }

    /// The Mac woke or reaches its network again: the next ticket reads the computer first, and a connection waiting to try
    /// again tries now.
    func reached() {
        watch.reached()
        stage?.panel?.reconnect()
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
        needsLayout = true
        layoutSubtreeIfNeeded()
        window?.makeFirstResponder(panel.list)
    }

    /// The toasts say the stage's drops and downloads as they are now.
    func showDrops() {
        toasts.userInterfaceLayoutDirection = userInterfaceLayoutDirection
        toasts.show((stage?.drops?.jobs ?? []).map { ToastStack.Item(id: $0.id, says: DropToast.says($0.said)) })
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
        needsLayout = true
    }

    /// Its thread is back for the same person: the file follows it again, its connection asked anew (once the computer runs).
    func reattach() {
        keptBecause = nil
        stage?.pane?.cannotSave(nil)
        stage?.panel?.open()
        needsLayout = true
    }

    /// The thread let go of it: the first ticket asked is not used, its connection, its file and its drops end.
    func end() {
        ended = true
        asking?.cancel()
        asking = nil
        stage?.end()
        stage?.putAway()
        stage = nil
        tickets = nil
    }

    override var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection {
        didSet {
            stage?.userInterfaceLayoutDirection = userInterfaceLayoutDirection
            said?.userInterfaceLayoutDirection = userInterfaceLayoutDirection
            needsLayout = true
        }
    }

    /// The tree fills it; a file stands over it while in front, the tree hidden under it once its slide in ends and shown again as
    /// it slides out or goes behind; what it says, centred; its toasts over all of it.
    override func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        if toasts.frame != bounds { toasts.frame = bounds }
        if let said { ChannelsView.centre(said, in: bounds) }
        guard let stage, let panel = stage.panel else { return }
        let pane = stage.pane, covered = pane != nil && stage.paneInFront && stage.slide == nil || keptBecause != nil
        if panel.isHidden != covered { panel.isHidden = covered }
        if panel.frame != bounds { panel.frame = bounds }
        guard let pane else { return }
        pane.covering = keptBecause == nil
        pane.onShowBehind = { [weak self] in self?.showTree() }
        if pane.isHidden == stage.paneInFront { pane.isHidden = !stage.paneInFront }
        if pane.frame != bounds { pane.frame = bounds }
    }
}

/// A thread's Files kept past their thread with unsaved text: whose (the sign-in handle that opened them), of which thread, why they
/// cannot be saved now, and the computer's `since` when they were kept, by which a return knows it is the same computer.
struct KeptFiles: Equatable {
    enum Why: Equatable {
        /// The store was let go (a sign-out, or a sign-in made again): the same person back may follow the thread again.
        case signedOut
        /// The computer in a state the app does not know.
        case notConnected
        /// The thread or its computer gone: never followed again.
        case gone
        /// The computer changed meanwhile (stopped, started or made again): never followed again.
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

/// A thread's Files, held by its pane: made the first time their drawer shows on a running computer, told the computer as the store
/// holds it, hidden where they do not show (the keys they held given back), and ended when the thread, the store or the computer
/// goes.
extension ThreadPane {
    /// The Files of the thread shown, as its computer and its drawers leave them: made and asked the first time their drawer shows
    /// while the computer runs and Sail asks the server; kept while it starts, stops or failed, while Sail does not ask, and while their
    /// drawer is closed or set aside, hidden, behind what is said in their place where it shows, so a file's unsaved text outlives a
    /// stop; ended once the computer is none (gone, its workspace with it), and when made for another thread. Coming into sight they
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
        if making, files == nil, shows(.files), store.asks, held.state == .running {
            let id = screen.id
            let made = ThreadFiles(
                thread: id, machine: machine, holder: self, current: { [weak self] in self?.store?.holdsCurrent(thread: id) == true }, dividing: "the conversation and the file",
                look: look, mono: mono, titleFont: titleFont
            )
            made.onArrived = { [weak made] in made?.arrived() }
            made.onRefused = { [weak self] in self?.settleKeys() }
            place(made, in: .files)
            files = made
            made.told(told)
            made.start()
        }
        guard let files else { return }
        files.told(told)
        let hidden = files.isHidden, hides = !shows(.files) || isSaid(.files)
        if hides, !hidden, files.holdsKeys { giveKeysBack(leaving: .files) }
        files.isHidden = hides
        if hidden, !hides { files.arrived() }
    }

    /// The thread's Files ended and let go: nothing they made is asked again.
    func endFiles() {
        guard let made = files else { return }
        files = nil
        made.end()
        made.removeFromSuperview()
    }

    /// The open file's unsaved text in the thread's Files, if any: what quitting, signing out and leaving the thread ask about.
    var unsavedFile: FilePane? {
        files?.unsavedFile
    }

    /// Before the thread's Files are let go (another thread or channel chosen or made, a new thread, a sign-out, a quit): an unsaved
    /// file is brought into sight in the Files' drawer, even while the band's buttons are off or the computer is said in its place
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

    /// Why the file asked about cannot be saved now though its thread holds it: its computer is not running, or its Files are not
    /// connected to it; nil, it can.
    private var cannotSave: String? {
        guard screen?.computer?.state == .running else { return ThreadWords.unsaveableNotRunning }
        return files?.stage?.panel?.phase == .connected ? nil : ThreadWords.unsaveableNotConnected
    }
}

extension ThreadWords {
    /// Why a thread's file with unsaved text cannot be saved as it is asked about, its thread still holding it: its computer is not
    /// running, or its Files are not connected to it.
    static let unsaveableNotRunning = "This thread’s computer is not running. Cancel to keep them and save once it runs."
    static let unsaveableNotConnected = "Not connected to this thread’s computer. Cancel to keep them and save once it connects."
    /// What a stopped thread's computer offers in place of Start outside its thread, whose Start Computer alone starts it.
    static let startFromItsThread = "Start it from its thread."
}

/// A thread's stage stands in its Files, which are its host: what the app gives every stage is the workbench's
/// (``ThreadMachine/files``), and what only the Files' holder knows (Start, the terminal to paste into, where the keys go, Escape) it
/// asks the holder; its drops are said by the Files' own toasts.
extension ThreadFiles: FilesStageHost {
    private var supply: FilesSupply {
        machine.files()
    }

    var filesTickets: (any TicketSource)? {
        tickets
    }

    var filesRoots: [String: FileName] {
        get { holder?.filesRoots ?? [:] }
        set { holder?.filesRoots = newValue }
    }

    var reconnectWait: @Sendable (Duration) async throws -> Void {
        supply.reconnectWait
    }

    var dropWait: @Sendable (Duration) async throws -> Void {
        supply.dropWait
    }

    var downloadsFolder: String {
        supply.downloadsFolder
    }

    var windowSeen: @MainActor (NSWindow?) -> Bool {
        supply.windowSeen
    }

    /// The panel's Start, where its connection found the computer stopped before the store said so: the thread's computer started
    /// by its holder; its connection then waits for the computer to run.
    var startWorkspace: @MainActor (_ project: String, _ name: String) async -> [String]? {
        { [weak self] _, _ in
            self?.holder?.startComputer()
            return nil
        }
    }

    var showInFinder: @MainActor ([String]) -> Void {
        supply.showInFinder
    }

    /// A thread's Files start its own computer.
    func starts(_: String) -> Bool {
        true
    }

    func pasteTarget(beside _: FilesStage) -> (@MainActor (String) -> Void)? {
        holder?.pasteTarget()
    }

    /// The tree has no head of its own: nothing says its root.
    func filesHeadChanged(in _: FilesStage) {}

    /// The Files' connection is kept while they live, whatever their file.
    func filesFollowingChanged(in _: FilesStage) {}

    func filesRedraw(_: FilesStage) {
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    func filesSlid(in _: FilesStage) {
        needsLayout = true
    }

    func filesGaveUpKeys(in _: FilesStage) {
        holder?.filesClosedFile(self)
    }

    func filesDismissed(in _: FilesStage) {
        holder?.filesDismissed()
    }

    func dropsChanged(in _: FilesStage) {
        showDrops()
    }

    /// A thread's drops land in its workspace alone: none is typed at a terminal's prompt.
    func drop(_: DropRequest, landedAs _: [FileName], in _: FilesStage) {}
}

/// The thread's pane holds its Files in their drawer: Start starts the thread's computer, Paste in Terminal pastes into the
/// thread's terminal and shows its drawer, a closed file gives the keys to the tree, else the composer, and Escape closes the drawer.
extension ThreadPane: ThreadFilesHolder {
    func startComputer() {
        startComputer(for: .files)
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
    func filesClosedFile(_ files: ThreadFiles) {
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
}

/// What the drive reads and does of the open thread's Files, as of a workspace tab's.
extension ThreadPane: FilesShowing {
    package var filesOnScreen: FilesShown? {
        files.flatMap { $0.isHidden ? nil : $0.stage?.panel?.shown }
    }

    package var filePaneShown: FilePaneShown? {
        files?.stage?.paneShown
    }

    package func openFile(at path: String) -> Bool {
        files?.stage?.openFile(at: path) ?? false
    }

    package func saveFile() -> Bool {
        files?.stage?.saveFile() ?? false
    }

    package func closeFile() -> Bool {
        files?.stage?.closeFile() ?? false
    }

    package func filesRow(named name: String) -> (list: SailList, id: String)? {
        files?.stage?.panel?.row(named: name)
    }

    package func filesDrop(files paths: [String], on name: String) -> Bool {
        files?.stage?.panel?.drop(files: paths, on: name) ?? false
    }

    package func filesAct(_ title: String, on name: String) -> Bool {
        files?.stage?.panel?.act(title, on: name) ?? false
    }

    /// The thread's Files' toasts, as each says its job.
    package var filesToastsSaid: [String] {
        files?.toasts.toasts.map { [$0.says.words, $0.says.detail, $0.counted].compactMap(\.self).joined(separator: " · ") } ?? []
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
