import AppKit
import SystemConfiguration
import SailAPI
import SailControls
import SailDesign
import SailFiles
import SailTerminalWire
import SailLook
import SailRenderer
import SailSurface
import SailTerminal
import SailTerminalView

/// The Terminals place's canvas: this Mac's terminals (``LocalTerminals``), the chosen one filling it on its own ground, edge to
/// edge, under one quiet header line saying its title and where it is, where that informs; the side panel lists them all. With
/// none, one empty state offers New terminal. A Cloud session chosen in the side panel shows in its place (``showCloud(_:computer:givingKeys:)``),
/// on the thread's terminal its Terminal drawer hosts (``ThreadTerminal``), which says in its place why it cannot show (held
/// elsewhere, its computer not running, the sign-in ended, the attach refused), the header saying `# channel › thread · session`
/// with Open thread at its end. Each terminal is a ``TerminalPane`` on this Mac's host (``LocalHost``), made once and kept attached while
/// another terminal or another place shows, so its program runs on and its screen is current when it shows again. They are the
/// person's own shells: no sign-in is asked for, and signing out leaves them attached. A Cloud session's pane is kept so too, by its
/// thread's terminal, while ``KeptCloudPanes`` keeps it: the thread shown last keeps its terminal and Files, and every other thread
/// whose terminal still holds a pane keeps them hidden; signing out, another sign-in or company, and quitting let every one go.
///
/// At launch the host is made to serve and listed (``restore()``): each terminal kept from the last run that the host still runs
/// comes back attached, as does every other session of this Mac's the app opened. A sentence told meanwhile (the host's own, as
/// another copy's host handed over) is held until the place shows, and said for ten seconds from then. A listing that fails says
/// why in a sentence, the command that would help offered to copy, with Try again; a terminal asked for meanwhile opens once the
/// host lists its terminals (not after a failure, when New terminal lists it again). A new terminal takes the chosen one's text
/// size. A terminal whose program exits goes; one that ended otherwise stays, saying how. Close asks first where it may end a
/// running program, then ends the session at the host, the terminal going once the host confirms, or saying it may still run and
/// offering End again and Close anyway. Quitting detaches every terminal and asks nothing: each lives on at the host.
@MainActor
package final class TerminalsView: NSView {
    /// Where what is kept of the terminals between launches is kept: on this Mac, whoever signs in.
    package static let keptKey = "terminals.kept"

    package let host: LocalHost
    package private(set) var model = LocalTerminals()
    /// Each terminal's pane, by its session, made once.
    package private(set) var panes: [String: TerminalPane] = [:]
    /// How the host's listing stands: not asked yet, asked, answered, or why it failed and the command that would help.
    package enum Listing: Equatable {
        case waiting, listing, listed, failed(String, command: String?)
    }
    package private(set) var listing = Listing.waiting
    /// The list, the choice or a row's words changed: the side panel and the Window menu say it again.
    var onChange: @MainActor () -> Void = {}
    /// Whether something outside holds the keys and keeps them (the band's jump field): the chosen terminal takes none then.
    var keysElsewhere: @MainActor () -> Bool = { false }
    /// How a terminal's session waits between its attempts after a drop: the drive's own.
    package var reconnectWait = Door.wallClock
    /// How a hidden terminal waits out what it does once hidden a while (``WhileHidden``): a test's clock.
    var hiddenWait: WhileHidden.Wait = { try await Task.sleep(for: $0) }
    /// How this Mac names itself to a shell's folder reports, and whether a path is a folder: a test's own.
    var hostNames: Set<String> = [TerminalsView.hostName]
    var isFolder: (String) -> Bool = TerminalsView.isFolder {
        didSet { folders = [:] }
    }
    /// Makes a terminal's pane in place of ``TerminalPane``'s own: a test's, to refuse one.
    var makePane: (@MainActor (Pane, TerminalPane.Start, Double) throws(ShellError) -> TerminalPane)?
    /// How a told sentence waits out its ten seconds: a test's to hold.
    var toldWait: @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }

    var look: Look {
        didSet { relook() }
    }

    private let fonts: TerminalFonts
    private let mono: LabelFont
    private let titleFont: TitleFont
    private let defaults: UserDefaults
    package let home: String
    private let header = TerminalsHeader()
    private let banner: Card
    /// What makes a Cloud session's terminal: what a thread's Terminal is made with, while someone is signed in.
    var machine: ThreadMachine?
    /// Whether the store holds thread `id` live with no gap, as a thread's Terminal asks of its computer.
    var current: @MainActor (String) -> Bool = { _ in false }
    /// What the header says of a Cloud session: where it is and its title; nil while its row is not listed.
    var cloudWords: @MainActor (CloudSession) -> (place: String, session: String)? = { _ in nil }
    /// Open thread pressed on the Cloud session shown.
    var onOpenThread: @MainActor (CloudSession) -> Void = { _ in }
    /// The Cloud session the canvas shows, nil while this Mac's terminal (or none) shows.
    package private(set) var cloud: CloudSession?
    /// The thread of the Cloud session shown last, whose terminal and Files show with it, kept while this Mac's shows.
    private(set) var latest: String?
    /// Each Cloud thread's terminal kept, by thread: the latest's, and every other's that still holds a pane, hidden.
    private(set) var cloudTerminals: [String: ThreadTerminal] = [:]
    /// The thread's terminal the Cloud session shown last shows on, kept while this Mac's shows, so it comes back as it was.
    var cloudTerminal: ThreadTerminal? {
        latest.flatMap { cloudTerminals[$0] }
    }

    /// How many reads of the Cloud session's computer were asked: only the newest one's answer is taken.
    private var computerReads = 0
    /// Each kept thread's computer as last told, which Files made later are told before they ask.
    private var toldComputers: [String: ChannelThread.Computer] = [:]
    /// Each kept thread's Files (``ThreadFiles``, the ones a thread's Files drawer holds), made the first time they show beside its
    /// terminal; only the latest's show, and only they may hold unsaved text, which leaving their thread asks about first.
    private var filesOf: [String: ThreadFiles] = [:]
    /// The latest thread's Files; and whether Files show, kept on this Mac, their divider and their width as dragged.
    var cloudFiles: ThreadFiles? {
        latest.flatMap { filesOf[$0] }
    }
    package private(set) var filesShown: Bool
    let filesDivider: PaneDivider
    private var filesWidth: Double
    /// The header's Files: shows or hides the Files beside a Cloud session, held while they show.
    let filesButton: SailButton
    /// The folder each workspace's tree was rooted at this launch, so Files made again start there.
    var filesRoots: [String: FileName] = [:]
    /// Where whether the Files show is kept on this Mac.
    package static let filesKey = "terminals.files", filesWidthKey = "terminals.files.width"
    private let openThread: SailButton
    /// What the place says in a terminal's place: the empty state, or why the listing failed.
    private var said: NSView?
    /// Terminals asked for while the host was being listed, opened once it answers.
    private var asked = 0
    /// What is kept now, so an unchanged list is not written again; a write asked for the next turn.
    private var kept: LocalTerminals.Kept?
    private var keeping = false
    /// Whether each folder a shell reported is a folder here, asked once a report: a title report asks the disk nothing.
    private var folders: [String: Bool] = [:]
    /// The sentence told and not yet said, held until the place shows.
    private var held: (sentence: String, tone: BannerTone)?
    private var told = 0

    init(host: LocalHost, fonts: TerminalFonts, look: Look, mono: LabelFont, titleFont: TitleFont, defaults: UserDefaults, home: String) {
        self.host = host
        self.fonts = fonts
        self.look = look
        self.mono = mono
        self.titleFont = titleFont
        self.defaults = defaults
        self.home = home
        banner = Card(look: look, mono: mono)
        openThread = SailButton(TerminalsWords.openThread, kind: .secondary, size: .small, look: look, target: nil, action: nil)
        filesShown = defaults.bool(forKey: Self.filesKey)
        let remembered = RememberedWidth(key: Self.filesWidthKey, span: ThreadDrawers.files, defaults: defaults)
        filesDivider = PaneDivider(remembered, edge: .leading, label: ThreadWords.width(of: ThreadPart.files.said), look: look)
        filesWidth = remembered.width
        filesButton = SailButton(icon: .folder, label: ThreadPart.files.said, kind: .quiet, size: ThreadHeaderMeasure.control, look: look, target: nil, action: nil)
        super.init(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        wantsLayer = true
        addSubview(header)
        openThread.target = self
        openThread.action = #selector(openTheThread)
        filesButton.target = self
        filesButton.action = #selector(toggleFiles)
        if let keys = ThreadPart.files.keys { filesButton.says(menuKey: keys.said, mono: mono) }
        addSubview(filesButton)
        filesDivider.isHidden = true
        filesDivider.width = { [weak self] in self?.filesWidth ?? 0 }
        filesDivider.onResize = { [weak self] width in
            self?.filesWidth = width
            self?.needsLayout = true
        }
        addSubview(filesDivider)
        addSubview(openThread)
        banner.stand(in: self, .above, header, held: [
            banner.centerXAnchor.constraint(equalTo: centerXAnchor),
            banner.topAnchor.constraint(equalTo: topAnchor, constant: ChannelHeaderMeasure.height + Look.Space.l),
            banner.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: Look.Space.l),
        ])
        banner.hide()
        relook()
        say()
    }

    @available(*, unavailable)
    package required init?(coder: NSCoder) {
        nil
    }

    override package var isFlipped: Bool {
        true
    }

    /// The rows the side panel lists, made once a change.
    package private(set) var rows: [LocalTerminals.Row] = []

    /// The chosen terminal's pane, while this Mac's terminal shows.
    package var chosen: TerminalPane? {
        cloud == nil ? model.chosen.flatMap { panes[$0] } : nil
    }

    /// The side panel's row whose terminal the canvas shows: the Cloud session's, else this Mac's chosen one.
    package var shownID: String? {
        cloud?.id ?? model.chosen
    }

    // MARK: The host's listing

    /// The host made to serve and listed, once: what it still runs of the kept terminals comes back, attached, and every other
    /// session of this Mac's the app opened. Again only by Try again, or by a terminal asked for after a listing failed.
    package func restore() {
        guard listing == .waiting else { return }
        list()
    }

    private func list() {
        listing = .listing
        say()
        Task { [weak self] in
            guard let self else { return }
            let answer: Result<[String], ShellError>
            do throws(ShellError) {
                answer = .success(try await live())
            } catch {
                answer = .failure(error)
            }
            listed(answer)
        }
    }

    /// The host's live sessions, the host made to serve first, its sentences told.
    private func live() async throws(ShellError) -> [String] {
        try await host.ensureServing { [weak self] sentence in await self?.tell(sentence) }
        do {
            return try await SessionListing.sessions(at: host.address).filter(\.live).map(\.name)
        } catch {
            throw .host(Said.sentence("this Mac's terminals could not be listed: \(error)"))
        }
    }

    /// The listing answered: its terminals brought back, the chosen one taking the keys where Terminals shows; or why it failed,
    /// said in the place. A listing answers only once, the terminals asked for meanwhile opened after it; after a failure they are
    /// not opened, and New terminal lists the host again. A test gives it an answer no host it can play would.
    func listed(_ answer: Result<[String], ShellError>) {
        switch answer {
        case let .success(live):
            listing = .listed
            var restored = LocalTerminals.restored(Self.stored(in: defaults), live: live, home: home)
            for terminal in restored.terminals where !open(terminal, start: .resume, points: FontLadder.standard) { restored.close(terminal.session) }
            model = restored
        case let .failure(error):
            listing = .failed(Said.sentence(error.description), command: error.command)
        }
        let waiting = asked
        asked = 0
        if listing == .listed { (0 ..< waiting).forEach { _ in newTerminal() } }
        changed()
        giveKeys()
    }

    /// What was kept of the terminals at the last run, nil for nothing.
    static func stored(in defaults: UserDefaults) -> LocalTerminals.Kept? {
        defaults.data(forKey: keptKey).flatMap { try? JSONDecoder().decode(LocalTerminals.Kept.self, from: $0) }
    }

    /// Try again on a listing that failed.
    @objc private func tryAgain() {
        guard case .failed = listing else { return }
        list()
    }

    // MARK: What the person does

    /// New terminal: a shell in the chosen terminal's folder, else the home folder, at its text size, last in the list, chosen and
    /// given the keys; a pane that cannot be made leaves the list and the choice as they were. Asked before the host was listed,
    /// it opens once it is; after a listing failed, the host is listed again first.
    @objc package func newTerminal() {
        switch listing {
        case .listed: break
        case .listing:
            asked += 1
            return
        case .waiting, .failed:
            asked += 1
            return list()
        }
        let folder = model.folderForNew(home: home, hostNames: hostNames, isFolder: knownFolder)
        let session = Place.thisMac(folder: folder).newSessionName
        guard open(LocalTerminals.Terminal(session: session, folder: folder), start: .open, points: chosen?.terminal.fontPoints ?? FontLadder.standard) else { return }
        model.open(session, in: folder)
        changed()
        giveKeys()
    }

    /// Terminal `session` chosen, from its row or the Window menu: shown, given the keys unless `givingKeys` is false (a row
    /// reached by the arrow keys, which stay with the list).
    package func choose(_ session: String, givingKeys: Bool = true) {
        if model.chosen != session || cloud != nil {
            cloud = nil
            model.choose(session)
            changed()
        }
        if givingKeys { giveKeys() }
    }

    /// Terminal `session` named `name` by the person, from its row; a name of nothing but spaces clears it. Kept between launches.
    package func rename(_ session: String, to name: String) {
        let before = model
        model.rename(session, to: name)
        if model != before { changed() }
    }

    /// Show Next or Show Previous Terminal, `step` along the list.
    package func step(_ step: Int) {
        model.step(step)
        changed()
        giveKeys()
    }

    /// Close on terminal `session` (its row's ×, its menu, ⌘W on the one chosen): asking first where its program may still be
    /// running, naming it where it is not the one shown.
    package func close(_ session: String) {
        guard let pane = panes[session], let window else { return }
        guard pane.mayEndAProgram else { return end(pane) }
        let title = rows.first { $0.session == session }?.title
        let question = session == model.chosen || title == nil ? "Close this terminal?" : "Close \(title ?? "")?"
        Confirmation.ask(question, detail: "The program running in it will end. Quitting Sail instead leaves every terminal running.", action: TerminalsWords.close, on: window) { [weak self] close in
            if close, let pane = self?.panes[session] { self?.end(pane) }
        }
    }

    /// Ends `pane`'s session at the host: it goes once the host says its session ended, or had; unconfirmed, it says so where it
    /// is and offers End again and Close anyway.
    private func end(_ pane: TerminalPane) {
        guard let task = pane.end() else { return remove(pane) }
        pane.showEnding()
        Task { [weak self, weak pane] in
            let outcome = await task.value
            guard let self, let pane, panes[pane.name] === pane else { return }
            guard !outcome.closesTab, case let .unconfirmed(why) = outcome else { return remove(pane) }
            pane.showUnended(why, endAgain: { [weak self, weak pane] in pane.map { self?.end($0) } }, closeAnyway: { [weak self, weak pane] in
                pane.map { self?.remove($0) }
            })
        }
    }

    private func remove(_ pane: TerminalPane) {
        guard panes[pane.name] === pane else { return }
        let wasChosen = model.chosen == pane.name
        pane.detach()
        pane.removeFromSuperview()
        panes[pane.name] = nil
        model.close(pane.name)
        changed()
        if wasChosen { giveKeys() }
    }

    /// The place shows: the terminal shown takes the keys.
    package func shown() {
        giveKeys()
    }

    /// The Cloud threads whose terminals are kept.
    var cloudThreads: [String] {
        Array(cloudTerminals.keys)
    }

    private func giveKeys() {
        guard !isHiddenOrHasHiddenAncestor, !keysElsewhere() else { return }
        guard cloud == nil else {
            cloudTerminal?.focus()
            return
        }
        guard let pane = chosen else { return }
        window?.makeFirstResponder(pane.terminal)
    }

    // MARK: A Cloud session

    /// Cloud session `session` shown in the canvas, on its thread's terminal, made for the thread once and kept, and told its
    /// computer as `computer` says; a session its terminal holds shows as it was, asking nothing. The thread shown before keeps its
    /// terminal hidden while it holds a pane. Given the keys unless `givingKeys` is false (its row reached by the arrow keys, which
    /// stay with the list). Nothing opens while no one is signed in.
    package func showCloud(_ session: CloudSession, computer: ChannelThread.Computer?, givingKeys: Bool) {
        guard let machine else { return }
        let before = latest
        let terminal = cloudTerminals[session.thread] ?? makeCloud(session.thread, machine: machine)
        (latest, cloud) = (session.thread, session)
        if let before, before != session.thread { prune(before) }
        tellCloud(computer)
        terminal.attach(session.session, takingKeys: givingKeys)
        showFiles()
        changed()
        if givingKeys { giveKeys() }
    }

    private func makeCloud(_ thread: String, machine: ThreadMachine) -> ThreadTerminal {
        let made = ThreadTerminal(
            thread: thread, machine: machine, memory: SessionMemory(defaults: defaults), current: { [weak self] in self?.current(thread) == true },
            look: look, mono: mono, titleFont: titleFont
        )
        made.userInterfaceLayoutDirection = userInterfaceLayoutDirection
        made.frame = canvas
        made.isHidden = true
        made.onLetGo = { [weak self] in self?.prune(thread) }
        addSubview(made, positioned: .below, relativeTo: banner.superview === self ? banner : nil)
        cloudTerminals[thread] = made
        return made
    }

    /// Thread `thread`'s terminal and Files let go where it is not the latest and its terminal holds no pane any more.
    private func prune(_ thread: String) {
        guard thread != latest, cloudTerminals[thread]?.panes.isEmpty == true else { return }
        endCloud(thread)
    }

    /// The Cloud session's computer told its terminal as the store holds it, `computer`, which says since when it runs; where the
    /// store holds no such thread (nil), read from the server, the newest read's answer alone taken, while the same thread shows.
    package func tellCloud(_ computer: ChannelThread.Computer?) {
        guard let thread = latest, cloudTerminals[thread] != nil else { return }
        if let computer { return tell(computer, of: thread) }
        guard let client = machine?.signedIn()?.client else { return }
        computerReads += 1
        let read = computerReads
        Task { [weak self] in
            let answer: ThreadComputer
            do throws(SailError) {
                answer = try await client.send(.threadComputer(thread))
            } catch {
                return
            }
            guard let self, read == computerReads, latest == thread else { return }
            tell(ChannelThread.Computer(
                kind: answer.kind, state: answer.state, templateVersion: answer.templateVersion, templateCurrent: answer.templateCurrent, since: answer.since
            ), of: thread)
        }
    }

    /// Kept thread `thread`'s terminal and Files told its computer as the store holds it now, shown or hidden: a hidden pane's
    /// reconnect waits on it as a shown one's does.
    func tell(_ computer: ChannelThread.Computer, of thread: String) {
        guard let terminal = cloudTerminals[thread] else { return }
        toldComputers[thread] = computer
        filesOf[thread]?.told(computer)
        terminal.told(computer)
    }

    /// Every Cloud session let go: no one is signed in, or another sign-in or company took the store's place. Their sessions live on
    /// at the runner.
    package func endCloud() {
        Set(cloudTerminals.keys).union(filesOf.keys).forEach { endCloud($0) }
    }

    /// Thread `thread`'s terminal and Files let go, its sessions living on at the runner: its session opened in its thread (Open
    /// thread), or its last pane let go while another thread shows.
    package func endCloud(_ thread: String) {
        filesOf.removeValue(forKey: thread).map(end)
        toldComputers[thread] = nil
        if let terminal = cloudTerminals.removeValue(forKey: thread) {
            terminal.end()
            terminal.removeFromSuperview()
        }
        if latest == thread { latest = nil }
        guard cloud?.thread == thread else { return }
        cloud = nil
        changed()
    }

    /// The person signed in again: each Cloud session, ended for want of their sign-in, attaches again.
    func signedInAgain() {
        cloudTerminals.values.forEach { $0.signedInAgain() }
    }

    // MARK: The Files beside a Cloud session

    /// The header's Files, View ▸ Show Files or Escape in the tree: the Files beside the Cloud session shown, or put away, kept on
    /// this Mac; shown, the tree takes the keys as they come.
    @objc package func toggleFiles() {
        guard cloud != nil else { return }
        filesShown.toggle()
        defaults.set(filesShown, forKey: Self.filesKey)
        if !filesShown, cloudFiles?.holdsKeys == true { cloudTerminal?.focus() }
        showFiles()
        changed()
        if filesShown { cloudFiles?.focus() }
    }

    /// The Files as the Cloud session and the person leave them: made for the session's thread the first time they show (another
    /// thread's ended first), shown or hidden.
    private func showFiles() {
        guard let cloud, filesShown, let machine else {
            filesOf.values.forEach { $0.isHidden = true }
            return
        }
        if filesOf[cloud.thread] == nil {
            let made = ThreadFiles(
                thread: cloud.thread, machine: machine, holder: self, current: { [weak self] in self?.current(cloud.thread) == true },
                dividing: "the terminal and the file", look: look, mono: mono, titleFont: titleFont
            )
            made.userInterfaceLayoutDirection = userInterfaceLayoutDirection
            made.onArrived = { [weak made] in made?.arrived() }
            addSubview(made, positioned: .below, relativeTo: filesDivider)
            filesOf[cloud.thread] = made
            made.told(toldComputers[cloud.thread])
            made.start()
        }
        for (thread, files) in filesOf {
            files.isHidden = thread != cloud.thread
        }
    }

    /// `files` let go with their thread; their connection and drops end.
    private func end(_ files: ThreadFiles) {
        files.end()
        files.removeFromSuperview()
    }

    /// The Files' open file's unsaved text, if any: what quitting, signing out and letting the Cloud session go ask about.
    var unsavedFile: FilePane? {
        cloudFiles?.unsavedFile
    }

    /// Before the Files are let go (another thread's session, Open thread, a quit, a sign-out): their unsaved file asks Save,
    /// Discard or Cancel, as a thread's Files' do; `leave` runs once it is saved or discarded, at once with nothing unsaved.
    func askToLeaveFiles(then leave: @escaping @MainActor () -> Void, otherwise: @escaping @MainActor () -> Void) {
        guard let cloudFiles, cloudFiles.unsavedFile != nil else { return leave() }
        cloudFiles.askToLeave(then: leave, otherwise: otherwise)
    }

    /// Whether the Files stand beside the terminal now.
    package var filesBeside: Bool {
        cloud != nil && filesShown && cloudFiles != nil
    }

    @objc private func openTheThread() {
        if let cloud { onOpenThread(cloud) }
    }

    /// View ▸ Show Latency on the chosen terminal.
    @objc func toggleLatency(_ sender: Any?) {
        chosen?.toggleLatency(sender)
    }

    /// The Mac woke or reaches its network again: every terminal whose connection is down tries now, the hidden ones too.
    func reached() {
        panes.values.forEach { $0.reconnect() }
        cloudTerminals.values.forEach { $0.reached() }
        filesOf.values.forEach { $0.reached() }
    }

    /// Quitting: what is kept written now, and every terminal detached, this Mac's and the Cloud's, its session living on at the host.
    func detachAll() {
        write()
        panes.values.forEach { $0.detach() }
        cloudTerminals.values.forEach { $0.end() }
    }

    /// `sentence` said in the place's banner, in `tone`, for ten seconds from when the place next shows (at once where it shows),
    /// unless something else is told meanwhile: the host's own (another copy's host handed over), or why a terminal could not be
    /// opened. The newer replaces the older, whose time leaves it said.
    package func tell(_ sentence: String, tone: BannerTone = .info) {
        told += 1
        held = (sentence, tone)
        sayHeld()
    }

    /// The sentence held, said now and timed from now, where the place shows.
    private func sayHeld() {
        guard let held, window != nil, !isHiddenOrHasHiddenAncestor else { return }
        self.held = nil
        banner.show(held.sentence, tone: held.tone)
        let telling = told, wait = toldWait
        Task { [weak self] in
            await wait(.seconds(Look.Timing.told))
            guard let self, told == telling else { return }
            banner.hide()
        }
    }

    override package func viewDidUnhide() {
        super.viewDidUnhide()
        sayHeld()
    }

    override package func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        sayHeld()
    }

    /// What the banner says now, nil while it says nothing.
    package var bannerSays: String? {
        banner.isHidden ? nil : banner.shown
    }

    /// What the place has told: said in the banner now, or held until it shows; nil for nothing. What the drive reads.
    package var tells: String? {
        held?.sentence ?? bannerSays
    }

    // MARK: Panes

    /// `terminal`'s pane at `points`, made and added once; false, told why, where it cannot be made.
    private func open(_ terminal: LocalTerminals.Terminal, start: TerminalPane.Start, points: Double) -> Bool {
        let made = Pane.local(session: terminal.session, in: terminal.folder)
        let pane: TerminalPane
        do throws(ShellError) {
            if let makePane {
                pane = try makePane(made, start, points)
            } else {
                pane = try TerminalPane(made, start: start, host: host, runner: nil, person: "", fonts: fonts, points: points, mono: mono, look: look, reconnectWait: reconnectWait)
            }
        } catch {
            tell(Said.sentence(error.description), tone: .error)
            return false
        }
        pane.onEvent = { [weak self] pane, event in self?.handle(event, from: pane) }
        pane.onRefused = { [weak pane] words in _ = pane?.tell(words) }
        pane.terminal.contextMenu = { [weak self, session = terminal.session] in self?.menu(for: session) }
        pane.terminal.whileHidden.wait = hiddenWait
        pane.isHidden = true
        pane.frame = canvas
        addSubview(pane, positioned: .below, relativeTo: banner.superview === self ? banner : nil)
        panes[terminal.session] = pane
        pane.begin()
        return true
    }

    /// What a terminal's session said: a title or a folder that changes what is listed, an end, an attach after one. One that
    /// changes nothing (a program setting the same title again) draws nothing.
    private func handle(_ event: SessionEvent, from pane: TerminalPane) {
        let before = model
        switch event {
        case let .screen(.title(title)):
            model.title(title, of: pane.name)
        case let .screen(.workingDirectory(folder)):
            if let path = ReportedFolder.path(folder, hostNames: hostNames) { folders[path] = nil }
            model.report(folder, of: pane.name)
        case let .phase(.ended(.ended(reason))) where Ending.closesPane(reason: reason, lived: ContinuousClock.now - pane.opened):
            return remove(pane)
        case let .phase(.ended(end)) where end != .closed:
            model.ended(Self.said(end, at: Date()), of: pane.name)
        case .phase(.attached) where model.terminal(pane.name)?.ended != nil:
            model.ended(nil, of: pane.name)
        default:
            break
        }
        if model != before { changed() }
    }

    /// Whether `path` is a folder here, asked of the disk once until a shell reports it again.
    private func knownFolder(_ path: String) -> Bool {
        if let known = folders[path] { return known }
        let found = isFolder(path)
        folders[path] = found
        return found
    }

    /// When a session of this Mac ended, its terminal kept, as `locale` tells the time, and how, unless its program exited 0:
    /// "Ended 11:02", "Ended 11:02 AM · exit 3".
    static func said(_ end: SessionEnd, at date: Date, locale: Locale = .autoupdatingCurrent) -> String {
        let how: String? = if case let .ended(reason) = end, reason.hasPrefix("exited("), reason.hasSuffix(")") {
            reason == "exited(0)" ? nil : "exit " + reason.dropFirst("exited(".count).dropLast()
        } else {
            end.description
        }
        return Said.ended(date, how: how, locale: locale)
    }

    /// This Mac's name as `hostname` says it, read from the kernel: `ProcessInfo.hostName` asks the network, which can hold the
    /// main thread for seconds. A shell's folder report names it; it is sent nowhere.
    nonisolated package static let hostName: String = {
        var name = [CChar](repeating: 0, count: 256)
        gethostname(&name, name.count)
        return String(decoding: name.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }()

    nonisolated static func isFolder(_ path: String) -> Bool {
        var folder: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &folder) && folder.boolValue
    }

    // MARK: Drawing

    /// The list, the choice or a row's words changed: the rows made again, what is kept written on the next turn, the canvas
    /// drawn, the side panel told.
    private func changed() {
        rows = model.rows(home: home, hostNames: hostNames, isFolder: knownFolder)
        keep()
        say()
        onChange()
    }

    /// Keeps the list as it stands, once the host was listed, so a launch whose listing failed forgets nothing: written on the next
    /// turn, once, however many changes come in this one.
    private func keep() {
        guard listing == .listed, !keeping else { return }
        keeping = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.write() }
        }
    }

    private func write() {
        keeping = false
        guard listing == .listed else { return }
        let now = model.kept
        guard now != kept else { return }
        kept = now
        if let data = try? JSONEncoder().encode(now) { defaults.set(data, forKey: Self.keptKey) }
    }

    /// The terminal shown, the others hidden, under its header: the Cloud session, with Open thread; else this Mac's chosen one;
    /// with none, what the place says in its place.
    private func say() {
        for (session, pane) in panes {
            pane.isHidden = cloud != nil || session != model.chosen
        }
        let cloudShown = cloudTerminal.map { !$0.isHidden } ?? false
        for (thread, terminal) in cloudTerminals {
            terminal.isHidden = cloud?.thread != thread
        }
        if cloud != nil, !cloudShown { cloudTerminal?.arrived() }
        openThread.isHidden = cloud == nil
        filesButton.isHidden = cloud == nil
        filesButton.held = filesBeside
        filesDivider.isHidden = !filesBeside
        if let cloudFiles, cloudFiles.isHidden == filesBeside {
            if !filesBeside, cloudFiles.holdsKeys { window?.makeFirstResponder(chosen?.terminal) }
            cloudFiles.isHidden = !filesBeside
        }
        if let cloud {
            header.words = cloudWords(cloud).map { ($0.place, $0.session) } ?? (TerminalsWords.cloud, "")
        } else {
            header.words = rows.first { $0.session == model.chosen }.map { ($0.title, $0.detail) }
        }
        header.isHidden = header.words == nil
        header.look = look
        unsay()
        if cloud == nil, model.terminals.isEmpty { sayEmpty() }
        needsLayout = true
    }

    /// The Cloud session's words said again: its row renamed, or its computer's title read.
    package func relabel() {
        guard cloud != nil else { return }
        say()
    }

    private func sayEmpty() {
        switch listing {
        case .waiting, .listing:
            return
        case let .failed(why, command):
            let again = SailButton(Said.tryAgain, kind: .secondary, size: .small, look: look, target: self, action: #selector(tryAgain))
            show(Banner(.error, title: TerminalsWords.unreached, line: why, command: command, action: again, mono: mono, look: look))
        case .listed:
            show(EmptyState(
                icon: .terminal, title: TerminalsWords.none, body: "",
                actions: [SailButton(TerminalsWords.newTerminal, kind: .primary, look: look, target: self, action: #selector(newTerminal))], look: look, titleFont: titleFont
            ))
        }
    }

    private func show(_ state: NSView) {
        state.userInterfaceLayoutDirection = userInterfaceLayoutDirection
        addSubview(state)
        said = state
    }

    private func unsay() {
        said?.removeFromSuperview()
        said = nil
    }

    /// What the place says in a terminal's place: its title (the failed listing's with its sentence and command) and its button,
    /// nil while a terminal shows.
    package var saying: (title: String, button: NSButton?)? {
        switch said {
        case let state as EmptyState: (state.title.stringValue, state.actions.first)
        case let failed as Banner: (failed.accessibilityLabel() ?? "", failed.action)
        default: nil
        }
    }

    /// Why the listing failed, as the place says it, while it does: its sentence, the command it offers to copy, Try again.
    package var failure: Banner? {
        said as? Banner
    }

    /// Where a terminal stands: all of it under the header line.
    private var canvas: NSRect {
        NSRect(x: 0, y: ChannelHeaderMeasure.height, width: Double(bounds.width), height: max(Double(bounds.height) - ChannelHeaderMeasure.height, 0))
    }

    override package func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        header.frame = NSRect(x: 0, y: 0, width: Double(bounds.width), height: ChannelHeaderMeasure.height)
        let button = openThread.fittingSize, inset = ChannelHeaderMeasure.leading, side = ThreadHeaderMeasure.control.height
        let rightToLeft = userInterfaceLayoutDirection == .rightToLeft, width = Double(bounds.width)
        let buttonAt = rightToLeft ? inset : width - inset - Double(button.width)
        openThread.frame = NSRect(x: buttonAt, y: (ChannelHeaderMeasure.height - Double(button.height)) / 2, width: Double(button.width), height: Double(button.height))
        let filesAt = rightToLeft ? buttonAt + Double(button.width) + ThreadHeaderMeasure.controlGap : buttonAt - ThreadHeaderMeasure.controlGap - side
        filesButton.frame = filesButton.frame(forAlignmentRect: NSRect(x: filesAt, y: (ChannelHeaderMeasure.height - side) / 2, width: side, height: side))
        header.reserved = openThread.isHidden ? 0 : Double(button.width) + inset + side + ThreadHeaderMeasure.controlGap
        let room = canvas
        for pane in panes.values where pane.frame != room {
            pane.frame = room
        }
        let files = filesBeside ? min(ThreadDrawers.files.clamped(filesWidth), Double(room.width) / 2) : 0
        let terminalRoom = NSRect(x: rightToLeft ? Double(room.minX) + files : Double(room.minX), y: Double(room.minY), width: Double(room.width) - files, height: Double(room.height))
        for terminal in cloudTerminals.values where terminal.frame != terminalRoom {
            terminal.frame = terminalRoom
        }
        let filesAtX = rightToLeft ? Double(room.minX) : Double(room.maxX) - files
        if let cloudFiles, filesBeside { cloudFiles.frame = NSRect(x: filesAtX, y: Double(room.minY), width: files, height: Double(room.height)) }
        let line = rightToLeft ? filesAtX + files : filesAtX
        filesDivider.frame = PaneDivider.strip(at: line, height: Double(room.height)).offsetBy(dx: 0, dy: Double(room.minY))
        switch said {
        case let state as EmptyState: ChannelsView.centre(state, in: bounds)
        case let failed as Banner:
            let width = max(min(ChannelsView.cardWidth, Double(bounds.width) - 2 * Look.Space.l), 0), height = failed.height(width: width)
            failed.frame = NSRect(x: (Double(bounds.width) - width) / 2, y: (Double(bounds.height) - height) / 2, width: width, height: height)
        default: break
        }
    }

    override package func draw(_: NSRect) {
        NSColor(look.surface).setFill()
        bounds.fill()
    }

    private func relook() {
        layer?.backgroundColor = NSColor(look.surface).cgColor
        banner.look = look
        header.look = look
        (said as? EmptyState)?.look = look
        (said as? Banner)?.look = look
        panes.values.forEach { $0.look = look }
        cloudTerminals.values.forEach { $0.look = look }
        filesOf.values.forEach { $0.look = look }
        openThread.look = look
        filesButton.look = look
        filesDivider.look = look
        needsDisplay = true
    }
}

/// The Terminals place's one quiet header line: the chosen terminal's title, then where it is in the tertiary ink, cut at its end
/// where the line is short, a hairline along its foot. Drawn, mirrored right to left.
@MainActor
package final class TerminalsHeader: NSView {
    package var words: (title: String, detail: String)? {
        didSet { needsDisplay = true }
    }

    package var look: Look = .light {
        didSet { needsDisplay = true }
    }

    /// The room at its trailing end its words leave for a control over it (Open thread).
    package var reserved = 0.0 {
        didSet { if reserved != oldValue { needsDisplay = true } }
    }

    override package var isFlipped: Bool {
        true
    }

    /// What it says, as drawn: the title strong, where it is after it.
    var said: NSAttributedString {
        let line = NSMutableAttributedString()
        guard let words else { return line }
        line.append(Draw.text(words.title, .interface(ChannelHeaderMeasure.title), look.text))
        if !words.detail.isEmpty { line.append(Draw.text(" · " + words.detail, .interface(.small), look.textTertiary)) }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        style.alignment = userInterfaceLayoutDirection == .rightToLeft ? .right : .left
        line.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: line.length))
        return line
    }

    override package func draw(_: NSRect) {
        NSColor(look.surface).setFill()
        bounds.fill()
        let words = said, tall = Double(words.size().height), inset = ChannelHeaderMeasure.leading
        let room = max(Double(bounds.width) - 2 * inset - reserved, 0), start = userInterfaceLayoutDirection == .rightToLeft ? inset + reserved : inset
        words.draw(with: NSRect(x: start, y: (Double(bounds.height) - tall) / 2, width: room, height: tall), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        NSColor(look.separator).setFill()
        NSRect(x: 0, y: Double(bounds.height) - Look.hairline, width: Double(bounds.width), height: Look.hairline).fill()
    }
}

/// What the Terminals place and its rows say, each once.
package enum TerminalsWords {
    package static let terminals = "Terminals", newTerminal = "New terminal", close = ThreadWords.close, rename = "Rename"
    /// The heads of the two sections, and what the Cloud's says under it while they load, or where none runs.
    package static let thisMac = "This Mac", cloud = "Cloud", loading = PanelWords.loading, noneInTheCloud = "No Cloud terminals running"
    /// A Cloud session's way from Terminals to its thread in Home.
    package static let openThread = "Open thread"
    /// The place with no terminal, and one whose listing failed, with what it offers.
    package static let none = "No terminals on this Mac", unreached = "Sail can’t reach this Mac’s terminals"
    /// A terminal whose end the host did not confirm offers these.
    package static let endAgain = "End again", closeAnyway = "Close anyway"
    /// The head of this Mac's terminals: this Mac as its person knows it, its name in System Settings read as it is now, never
    /// asked of the network, else its host name.
    package static var mac: String {
        LocalWords.macName(computer: SCDynamicStoreCopyComputerName(nil, nil) as String?, host: TerminalsView.hostName)
    }
}

/// Terminals holds a Cloud session's thread's Files beside its terminal: Start does nothing here, where only a running computer's
/// session is listed; Reveal in Terminal pastes into the session shown and gives it the keys; a closed file gives the keys to the
/// tree, else the terminal; Escape in the tree puts the Files away.
extension TerminalsView: ThreadFilesHolder {
    func startComputer() {}

    func pasteTarget() -> (@MainActor (String) -> Void)? {
        guard let terminal = cloudTerminal?.pane?.terminal, terminal.link != nil else { return nil }
        return { [weak self, weak terminal] text in
            guard let terminal else { return }
            terminal.paste(text: text)
            self?.window?.makeFirstResponder(terminal)
        }
    }

    func filesClosedFile(_ files: ThreadFiles) {
        files.needsLayout = true
        files.layoutSubtreeIfNeeded()
        guard let list = files.stage?.panel?.list, !list.isHiddenOrHasHiddenAncestor, window?.makeFirstResponder(list) == true else {
            cloudTerminal?.focus()
            return
        }
    }

    func filesDismissed() {
        toggleFiles()
    }
}
