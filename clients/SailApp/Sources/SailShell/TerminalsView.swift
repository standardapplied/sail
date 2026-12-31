import AppKit
import SailPanels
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
import SailVT

/// The Terminals place's canvas: this Mac's terminals (``LocalTerminals``), the chosen one filling it on its own ground, edge to
/// edge, under one quiet header line saying its title and where it is, where that informs; the side panel lists them all. With
/// none, one empty state offers New terminal. A Cloud session chosen in the side panel shows in its place (``showCloud(_:computer:givingKeys:)``),
/// on the thread's terminal its Terminal drawer hosts (``ThreadTerminal``), which says in its place why it cannot show (held
/// elsewhere, its computer not running, the sign-in ended, the attach refused), the header saying `# channel › thread · session`
/// with Open thread at its end. Each terminal is a ``TerminalPane`` on this Mac's host (``LocalHost``), made once and kept attached while
/// another terminal or another place shows, so its program runs on and its screen is current when it shows again. They are the
/// person's own shells: no sign-in is asked for, and signing out leaves them attached. A Cloud session's pane is the app's one
/// (``CloudPanes``), borrowed by its thread's terminal here as by the thread's Terminal drawer, never attached twice: the thread
/// shown last keeps its terminal and Files, and every other thread whose terminal still holds a pane keeps them hidden; signing out,
/// another sign-in or company, and quitting let every one go.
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
    /// Where a terminal's shell is and what runs in front of it, read from the system, and how that read waits for output to go
    /// quiet: a test's own.
    var shells: any ShellReading = SystemShells()
    var shellWait: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    /// Each terminal's watch of its shell (``ShellWatch``), by its session.
    private var shellWatches: [String: ShellWatch] = [:]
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
    /// The place's header row: the terminal shown, and, for a Cloud session, Files and Open thread.
    package let header: TerminalsHeader
    private let banner: Card
    /// What makes a Cloud session's terminal: what a thread's Terminal is made with, while someone is signed in.
    var machine: ThreadMachine?
    /// Who hears what this Mac's terminals ask of the person (``TerminalAlerts``); a Cloud session's is its machine's.
    var alerts: TerminalAlerts?
    /// Whether the store holds thread `id` live with no gap, as a thread's Terminal asks of its computer.
    var current: @MainActor (String) -> Bool = { _ in false }
    /// What the header says of a Cloud session: where it is and its title; nil while its row is not listed.
    var cloudWords: @MainActor (CloudSession) -> TerminalsPanelModel.CloudWords? = { _ in nil }
    /// Open thread pressed on the Cloud session shown.
    var onOpenThread: @MainActor (CloudSession) -> Void = { _ in }
    /// The header's title double-clicked on the terminal shown, or File ▸ Rename Terminal: its row's rename begun in the side panel.
    var onRenameShown: @MainActor () -> Void = {}
    /// The header's `# channel` pressed on the Cloud session shown: the channel's page.
    var onOpenChannel: @MainActor (CloudSession) -> Void = { _ in }
    /// The Cloud rows the side panel lists, by their ids, in its order: with this Mac's, what the place shows once the terminal it
    /// shows closes (``TerminalChoice``).
    var cloudOrder: @MainActor () -> [String] = { [] }
    /// This app's hold on a Cloud session changed: a pane of a thread shown here attached, or was borrowed or let go.
    var onHeld: @MainActor () -> Void = {}
    /// A Cloud session's host reported the program in front of it: thread, session, and its names (two empty: the shell).
    var onCloudProgram: @MainActor (_ thread: String, _ session: String, _ argv0: String, _ argv1: String) -> Void = { _, _, _, _ in }
    /// A Cloud row, by its id, to show in the place: the neighbour of a terminal that closed.
    var onShowCloud: @MainActor (String) -> Void = { _ in }
    /// What the header says of a new Cloud session until it attaches and is listed: its thread's channel and title.
    private var opening: (channel: String?, thread: String)?
    /// The Cloud session the canvas shows, nil while this Mac's terminal (or none) shows.
    package private(set) var cloud: CloudSession?
    /// The thread of the Cloud session shown last, whose terminal and Files show with it, kept while this Mac's shows.
    private(set) var latest: String?
    /// Each Cloud thread's terminal kept, by thread: the latest's, and every other's that still holds a pane, hidden.
    private(set) var cloudTerminals: [String: ThreadTerminal] = [:]
    /// The Cloud terminal shown, as the drive reads it.
    package var cloudPane: TerminalPane? {
        cloudTerminal?.pane
    }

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

    /// This Mac's files beside its terminals (``MacFiles``), made the first time they show beside one, rooted at its folder and
    /// following the folder of the terminal shown as its shell says it changes; the terminal and the folder last followed.
    private(set) var macFiles: MacFiles?
    private var followed: (session: String, folder: String)?
    /// The shadow the Files cast where they float over a terminal too narrow to stand beside.
    private let filesShadow: ShadowView

    /// The Files of the terminal shown: the Cloud session's thread's, else this Mac's while one of its terminals shows.
    var shownFiles: FilesBeside? {
        cloud != nil ? cloudFiles : chosen == nil ? nil : macFiles
    }

    /// The Files of the terminal shown, as the drive reads and works them.
    package var filesShowing: (any FilesShowing)? {
        shownFiles
    }
    package private(set) var filesShown: Bool
    let filesDivider: PaneDivider
    private var filesWidth: Double
    /// The folder each workspace's tree was rooted at this launch, so Files made again start there.
    var filesRoots: [String: FileName] = [:]
    /// Where whether the Files show is kept on this Mac.
    package static let filesKey = "terminals.files", filesWidthKey = "terminals.files.width"
    /// What the place says in a terminal's place: the empty state, or why the listing failed.
    private var said: NSView?
    /// Terminals asked for while the host was being listed, opened once it answers, in the order asked: each in the folder chosen
    /// for it, nil for where the chosen terminal is then.
    private var asked: [String?] = []
    /// A folder being chosen for a new terminal, or looked at once chosen: nothing more is asked until it answers.
    package private(set) var choosingFolder = false
    /// Why the folder last chosen for a new terminal made none, said under This Mac's rows until a terminal is next asked for.
    package private(set) var refusedFolder: String?
    /// The system's folder chooser as a sheet on the window, folders only, opening at `start`: the folder chosen, nil for Cancel.
    /// A test's and the drive's own answers in its place: the system's panel runs outside the app.
    package var chooseFolder: @MainActor (_ start: String, _ window: NSWindow, _ answer: @escaping @MainActor (String?) -> Void) -> Void = TerminalsView.folderChooser
    /// How a chosen folder is looked at on the disk, off the main thread: a test's own.
    var checkFolder: @Sendable (_ path: String, _ home: String) async -> Result<String, ChosenFolder.Refusal> = { ChosenFolder.check($0, home: $1) }
    /// What is kept now, so an unchanged list is not written again; a write asked for the next turn.
    private var kept: LocalTerminals.Kept?
    private var keeping = false
    /// Whether each folder a shell reported is a folder here, asked once a report: a title report asks the disk nothing.
    private var folders: [String: Bool] = [:]
    /// The sentence told and not yet said, held until the place shows.
    private var held: (sentence: String, tone: BannerTone)?
    private var told = 0
    /// The shown split's dividers, one a divider of its layout, made as it shows and let go as it goes.
    private var dividers: [SplitDivider] = []
    /// The room this Mac's terminals stood in at the last layout, from the view's top left: what a split is laid out in.
    package private(set) var terminalRoom = NSRect.zero
    /// How many changes of a split's geometry were asked to be kept: only the last, once it settles, writes.
    private var settling = 0
    /// How long a change of a split's geometry waits before it is kept, so a drag or a held key writes once: a test's to hold.
    var settleWait: @MainActor () async -> Void = { try? await Task.sleep(for: .seconds(Look.Timing.panel)) }
    /// Whether the person asked for less motion, and whether they see the window, which the Files coming and going follow; a test
    /// gives one of its own.
    var motion = Motion.shared
    /// How the Files the person is putting away leave, while they are put away (``toggleFiles()``): nil, at once.
    private var filesLeaving: Leg?

    init(host: LocalHost, fonts: TerminalFonts, look: Look, mono: LabelFont, titleFont: TitleFont, defaults: UserDefaults, home: String) {
        self.host = host
        self.fonts = fonts
        self.look = look
        self.mono = mono
        self.titleFont = titleFont
        self.defaults = defaults
        self.home = home
        banner = Card(look: look, mono: mono)
        header = TerminalsHeader(look: look, mono: mono)
        filesShown = defaults.bool(forKey: Self.filesKey)
        filesShadow = ShadowView(.floating, look: look)
        let remembered = RememberedWidth(key: Self.filesWidthKey, span: ThreadDrawers.files, defaults: defaults)
        filesDivider = PaneDivider(remembered, edge: .leading, label: ThreadWords.width(of: ThreadPart.files.said), look: look)
        filesWidth = remembered.width
        super.init(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        wantsLayer = true
        addSubview(header)
        header.onFiles = { [weak self] in self?.toggleFiles() }
        header.onOpenThread = { [weak self] in self?.openTheThread() }
        header.onSplitRight = { [weak self] in self?.splitRight(nil) }
        header.onSplitDown = { [weak self] in self?.splitDown(nil) }
        header.onClose = { [weak self] in self?.closeShown() }
        header.onRename = { [weak self] in self?.onRenameShown() }
        header.onChannel = { [weak self] in
            guard let self, let cloud else { return }
            onOpenChannel(cloud)
        }
        filesDivider.isHidden = true
        filesShadow.isHidden = true
        addSubview(filesShadow)
        filesDivider.width = { [weak self] in self?.filesWidth ?? 0 }
        filesDivider.onResize = { [weak self] width in
            self?.filesWidth = width
            self?.needsLayout = true
        }
        addSubview(filesDivider)
        banner.stand(in: self, .above, header, held: [
            banner.centerXAnchor.constraint(equalTo: centerXAnchor),
            banner.topAnchor.constraint(equalTo: topAnchor, constant: HeaderMeasure.height + Look.Space.l),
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

    /// Whether the terminal shown has a row the side panel can rename: this Mac's chosen one, or a Cloud session its listing holds.
    package var canRenameShown: Bool {
        cloud.map { cloudWords($0) != nil } ?? (chosen != nil)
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
        asked = []
        if listing == .listed { waiting.forEach { newTerminal(at: $0) } }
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
        newTerminal(at: nil)
    }

    /// New terminal in folder…: the system's folder chooser as a sheet on the window, opening at the folder of the terminal
    /// shown; the folder chosen looked at on the disk, then a terminal opened there as New terminal opens one (asked before the
    /// host was listed, it opens there once it is). Cancel makes nothing; a folder that cannot be used makes nothing and says why
    /// under This Mac's rows. Nothing is asked while a sheet is up or a folder chosen is still looked at.
    package func newTerminalInFolder() {
        guard let window, window.attachedSheet == nil, !choosingFolder else { return }
        choosingFolder = true
        chooseFolder(chosenFolder, window) { [weak self] path in
            guard let self else { return }
            guard let path else {
                choosingFolder = false
                return
            }
            let home = home, check = checkFolder
            Task { [weak self] in
                let checked = await check(path, home)
                guard let self else { return }
                choosingFolder = false
                switch checked {
                case let .success(folder): newTerminal(at: folder)
                case let .failure(why):
                    refusedFolder = why.description
                    onChange()
                }
            }
        }
    }

    /// A new terminal in `folder`, nil for the chosen terminal's folder, else the home; asked before the host was listed, kept
    /// with its folder until it is.
    private func newTerminal(at chosenFolder: String?) {
        if refusedFolder != nil {
            refusedFolder = nil
            onChange()
        }
        switch listing {
        case .listed: break
        case .listing:
            asked.append(chosenFolder)
            return
        case .waiting, .failed:
            asked.append(chosenFolder)
            return list()
        }
        let folder = chosenFolder ?? model.folderForNew(home: home, hostNames: hostNames, isFolder: knownFolder)
        let session = Place.thisMac(folder: folder).newSessionName
        guard open(LocalTerminals.Terminal(session: session, folder: folder), start: .open, points: chosen?.terminal.fontPoints ?? FontLadder.standard) else { return }
        model.open(session, in: folder)
        changed()
        giveKeys()
    }

    /// The system's folder chooser, as ``chooseFolder`` runs it in the app: a sheet on `window`, folders only, one, a new folder
    /// allowed, opening at `start`.
    static func folderChooser(_ start: String, _ window: NSWindow, _ answer: @escaping @MainActor (String?) -> Void) {
        let chooser = NSOpenPanel()
        chooser.canChooseFiles = false
        chooser.canChooseDirectories = true
        chooser.allowsMultipleSelection = false
        chooser.canCreateDirectories = true
        chooser.directoryURL = URL(fileURLWithPath: start, isDirectory: true)
        chooser.beginSheetModal(for: window) { response in
            answer(response == .OK ? chooser.url?.path : nil)
        }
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

    // MARK: Splits

    /// The sessions of this Mac's terminals the canvas shows: the chosen one's split, all of it (the zoomed one alone while one is),
    /// else the chosen one; none while a Cloud session shows.
    package var shownSessions: Set<String> {
        guard cloud == nil, let chosen = model.chosen else { return [] }
        guard let split = model.shownSplit else { return [chosen] }
        return split.zoomed.map { [$0] } ?? Set(split.sessions)
    }

    /// What the split commands act on now (``SplitCommand``): a Cloud session, this Mac's terminal in a split of so many, or none.
    package var splitShown: SplitCommand.Shown {
        if cloud != nil { return .cloud }
        guard listing == .listed, let chosen = model.chosen, panes[chosen] != nil else { return .none }
        return .mac(panes: model.shownSplit?.sessions.count ?? 1, zoomed: model.shownSplit?.zoomed != nil)
    }

    /// The least a split's terminal may be, at the largest text among `sessions`' terminals: ``leastGrid`` cells and the terminal's
    /// padding, in points.
    func least(_ sessions: [String]) -> SplitLayout.Size {
        Self.least(of: sessions.compactMap { panes[$0]?.terminal.metrics })
    }

    /// The fewest columns and rows a split's terminal keeps: a split, a divider's drag or a key leaving one smaller is refused.
    static let leastGrid = GridSize(columns: 10, rows: 3)

    static func least(of metrics: [CellMetrics]) -> SplitLayout.Size {
        metrics.reduce(SplitLayout.Size.zero) { least, cells in
            SplitLayout.Size(
                width: max(least.width, Double(leastGrid.columns * cells.width + 2 * cells.padding.width) / cells.scale),
                height: max(least.height, Double(leastGrid.rows * cells.height + 2 * cells.padding.height) / cells.scale)
            )
        }
    }

    /// The display's pixels to a point, which every split's edge is rounded to.
    private var scale: Double {
        Double(window?.backingScaleFactor ?? 2)
    }

    /// The room a split is laid out in: this Mac's terminals' room at the last layout, as a size.
    private var splitSize: SplitLayout.Size {
        SplitLayout.Size(width: Double(terminalRoom.width), height: Double(terminalRoom.height))
    }

    /// Split Right (⌘D) and Split Down (⇧⌘D), from the Window menu or the terminal's own: the chosen terminal of this Mac's halved,
    /// a new terminal taking the new half, opened in its folder (where its shell said it is, else where it opened), at its text
    /// size, chosen and given the keys. Refused, with the system's beep and nothing changed, where a half would be under the least
    /// a terminal keeps, or no terminal of this Mac's shows.
    @objc package func splitRight(_: Any?) {
        split(.sideBySide)
    }

    @objc package func splitDown(_: Any?) {
        split(.stacked)
    }

    package func split(_ axis: SplitLayout.Axis) {
        guard SplitCommand.split.off(splitShown) == nil, let chosen else { return beep() }
        let folder = model.folderForNew(home: home, hostNames: hostNames, isFolder: knownFolder)
        let session = Place.thisMac(folder: folder).newSessionName
        var next = model
        let minimum = least((model.shownSplit?.sessions ?? [chosen.name]))
        guard next.split(axis, opening: session, in: folder, size: splitSize, minimum: minimum, scale: scale) else { return beep() }
        let frame = next.shownSplit?.frames(in: splitSize, scale: scale).panes[session].map { place($0) }
        guard open(LocalTerminals.Terminal(session: session, folder: folder), start: .open, points: chosen.terminal.fontPoints, frame: frame) else { return }
        model = next
        changed()
        giveKeys()
    }

    /// A command refused: the system's alert sound, as a Mac says a key that does nothing (a test's to hear).
    var beep: @MainActor () -> Void = { NSSound.beep() }

    /// Terminal `session` took the keys (a click in it, or the keys given it): where it is one of the shown split's and not the
    /// one chosen, it is now, its row chosen and the Files beside following it.
    private func focused(_ session: String) {
        guard cloud == nil, model.chosen != session, shownSessions.contains(session), window?.firstResponder === panes[session]?.terminal else { return }
        model.choose(session)
        changed()
    }

    /// `body` done to the shown split; what it changes drawn, and kept once it settles. A change of the terminal chosen is told
    /// the side panel, and the keys follow it.
    private func changeSplit(_ body: (inout SplitView) -> Void) {
        let before = model
        model.changeSplit(body)
        guard model != before else { return }
        if model.chosen != before.chosen || model.shownSplit?.zoomed != before.shownSplit?.zoomed {
            changed()
            giveKeys()
        } else {
            say()
        }
        keepSoon()
    }

    /// Window ▸ Select Split (⌥⌘ and an arrow): the split's terminal past the focused one's edge that way given the keys; at an
    /// edge, the beep.
    package func selectSplit(_ direction: SplitLayout.Direction) {
        guard SplitCommand.select.off(splitShown) == nil else { return beep() }
        var moved = false
        changeSplit { moved = $0.moveFocus(direction, in: splitSize, scale: scale) }
        if !moved { beep() }
    }

    /// Window ▸ Zoom Split (⇧⌘Return): the focused split's terminal fills the place, or gives the room back.
    package func zoomSplit() {
        guard SplitCommand.zoom.off(splitShown) == nil else { return beep() }
        changeSplit { $0.toggleZoom() }
    }

    /// Window ▸ Equalize Splits (⌃⌘=), and a double-click on a divider: each terminal of the split an equal share.
    package func equalizeSplits() {
        guard SplitCommand.equalize.off(splitShown) == nil, let split = model.shownSplit else { return beep() }
        let minimum = least(split.sessions)
        changeSplit { $0.equalize(in: splitSize, minimum: minimum, scale: scale) }
    }

    /// How far Window ▸ Move Divider (⌃⌘ and an arrow) moves the focused terminal's nearest divider, in points.
    package static let dividerStep = 10.0

    /// Window ▸ Move Divider: the focused terminal's nearest divider across `direction`'s axis moved ``dividerStep`` that way; with
    /// none to move, or at the least a terminal keeps, the beep.
    package func moveDivider(_ direction: SplitLayout.Direction) {
        guard SplitCommand.resize.off(splitShown) == nil, let split = model.shownSplit else { return beep() }
        let minimum = least(split.sessions)
        var moved = false
        changeSplit { moved = $0.moveDivider(direction, by: Self.dividerStep, in: splitSize, minimum: minimum, scale: scale) }
        if !moved { beep() }
    }

    /// The divider at `path` dragged to `position` along its axis, live: the terminals beside it resize as the room of any does.
    private func dragDivider(_ path: [SplitLayout.Side], to position: Double) {
        guard let split = model.shownSplit else { return }
        let minimum = least(split.sessions)
        changeSplit { $0.drag(path, to: position, in: splitSize, minimum: minimum, scale: scale) }
    }

    /// A rect of the split's room as one of this view's.
    private func place(_ rect: SplitLayout.Rect) -> NSRect {
        NSRect(x: Double(terminalRoom.minX) + rect.x, y: Double(terminalRoom.minY) + rect.y, width: rect.width, height: rect.height)
    }

    /// What a split keeps written once its changes settle (``settleWait`` after the last): a drag or a held key writes once.
    private func keepSoon() {
        settling += 1
        let settle = settling, wait = settleWait
        Task { [weak self] in
            await wait()
            guard let self, settle == settling else { return }
            keep()
        }
    }

    /// The shown split's frames laid out in `room`, fitted to a room too small for its shares (``SplitView/fit(in:minimum:scale:)``)
    /// without changing them: each of its terminals placed, its dividers made or let go, standing over the terminals.
    private func laySplit(in room: NSRect) -> [String: NSRect] {
        guard cloud == nil, let split = model.shownSplit, room.width > 0, room.height > 0 else {
            placeDividers([])
            return [:]
        }
        // Fitted for this room only: the shares the person made stay in the model and are kept, and come back as the room grows.
        var fitted = split
        fitted.fit(in: splitSize, minimum: least(split.sessions), scale: scale)
        if fitted.focused != split.focused {
            let room = fitted.focused
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.model.shownSplit?.holds(room) == true, self.model.chosen != room else { return }
                    self.model.choose(room)
                    self.changed()
                    self.giveKeys()
                }
            }
        }
        let frames = fitted.frames(in: splitSize, scale: scale)
        placeDividers(frames.dividers)
        return frames.panes.mapValues(place)
    }

    private func placeDividers(_ wanted: [SplitLayout.Divider]) {
        while dividers.count > wanted.count {
            dividers.removeLast().removeFromSuperview()
        }
        while dividers.count < wanted.count, let first = wanted.first {
            let made = SplitDivider(first, look: look)
            made.onDrag = { [weak self] path, position in self?.dragDivider(path, to: position) }
            made.onEqualize = { [weak self] in self?.equalizeSplits() }
            made.onNudge = { [weak self] path, steps in
                guard let self, let divider = model.shownSplit?.frames(in: splitSize, scale: scale).dividers.first(where: { $0.path == path }) else { return }
                dragDivider(path, to: (divider.axis == .sideBySide ? divider.line.minX : divider.line.minY) + Double(steps) * Self.dividerStep)
            }
            dividers.append(made)
        }
        let top = subviews.lastIndex { $0 is TerminalPane }.map { subviews[$0] }
        for (index, divider) in dividers.enumerated() {
            divider.setAccessibilityIdentifier(ShellIDs.splitDivider(index))
            divider.place(wanted[index], at: terminalRoom.origin)
            // Over every terminal, whose edge its grip overlaps: a terminal made after it is added under it again.
            let at = subviews.firstIndex(of: divider), over = top.flatMap { subviews.firstIndex(of: $0) } ?? -1
            if at.map({ $0 < over }) ?? true { addSubview(divider, positioned: .above, relativeTo: top) }
        }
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

    /// `pane` gone from the place, its session over: its row leaves the list, and, where it was shown, the neighbouring terminal
    /// shows in its place (``TerminalChoice``), this Mac's or a Cloud session, else the place's empty state.
    private func remove(_ pane: TerminalPane) {
        guard panes[pane.name] === pane else { return }
        let shown = cloud == nil && model.chosen == pane.name
        let next = shown ? model.next(afterClosing: pane.name, in: order) : nil
        pane.detach()
        pane.removeFromSuperview()
        panes[pane.name] = nil
        shellWatches.removeValue(forKey: pane.name)?.end()
        model.close(pane.name)
        changed()
        guard shown else { return }
        show(next)
    }

    /// Every row of the side panel, by its id, in its order: this Mac's terminals, then the Cloud's sessions.
    private var order: [String] {
        rows.map(\.session) + cloudOrder()
    }

    /// Row `id` shown in the place of a terminal that closed, given the keys as the closed one held them: one of this Mac's chosen,
    /// a Cloud session opened where the place shows (out of sight, nothing is opened behind the person's back: the place shows this
    /// Mac's chosen terminal when it next shows); none, the place's empty state.
    private func show(_ id: String?) {
        guard let id else {
            if cloud != nil { (cloud, opening) = (nil, nil) }
            changed()
            return giveKeys()
        }
        if model.terminal(id) != nil { return choose(id) }
        guard !isHiddenOrHasHiddenAncestor else {
            if cloud != nil { (cloud, opening) = (nil, nil) }
            return changed()
        }
        onShowCloud(id)
    }

    /// ⌘W on the terminal shown (File ▸ Close Terminal): one of this Mac's closed as its row's Close closes it, asking first where
    /// its program may still run; a Cloud session put away, as nothing of the app's closes one but its own end: the place shows
    /// its neighbour, the session living on at the runner, its pane kept, and its row listed still.
    package func closeShown() {
        if let cloud { return show(TerminalChoice.after(closing: cloud.id, in: order)) }
        guard let session = chosen?.name else { return }
        close(session)
    }

    /// The Cloud session `session` of thread `thread`, shown here, ended by its program's own end: its pane gone, the neighbouring
    /// terminal shown in its place, its row leaving the list as the server's next listing no longer holds it.
    private func cloudClosed(_ session: String, of thread: String) {
        guard let cloud, cloud.thread == thread, cloud.session == session || cloud.session.isEmpty else { return }
        show(TerminalChoice.after(closing: cloud.id, in: order))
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

    /// New terminal in Cloud thread `thread` of channel `channel`, from its sub-head in the side panel: a new session opened on the
    /// thread's terminal and shown in place, as a chosen Cloud session shows; the place names the session once it attaches. In a sandbox
    /// just asked to start (`starts`), it opens once that runs.
    package func newCloudSession(thread: String, channel: String, said: (channel: String?, thread: String), computer: ChannelThread.Computer?, starts: Bool = false) {
        guard let machine else { return }
        let before = latest
        let terminal = cloudTerminals[thread] ?? makeCloud(thread, machine: machine)
        (latest, cloud, opening) = (thread, CloudSession(thread: thread, channel: channel, session: ""), said)
        if let before, before != thread { prune(before) }
        tellCloud(computer)
        if starts { terminal.openNewOnceRunning() } else { terminal.openNew() }
        showFiles()
        changed()
    }

    /// The thread last shown whose terminal waits for its sandbox to run, to open a new session in it; nil, none does.
    package var awaiting: String? {
        latest.flatMap { cloudTerminals[$0]?.awaited == .new ? $0 : nil }
    }

    /// The Cloud session shown named once its new session attaches.
    private func named(_ terminal: ThreadTerminal, of thread: String) {
        guard let cloud, cloud.thread == thread, cloud.session.isEmpty, let name = terminal.shown?.name else { return }
        self.cloud = CloudSession(thread: thread, channel: cloud.channel, session: name)
        opening = nil
        changed()
    }

    private func makeCloud(_ thread: String, machine: ThreadMachine) -> ThreadTerminal {
        let made = ThreadTerminal(
            thread: thread, machine: machine, memory: SessionMemory(defaults: defaults), holder: self, current: { [weak self] in self?.current(thread) == true },
            look: look, mono: mono, titleFont: titleFont
        )
        made.userInterfaceLayoutDirection = userInterfaceLayoutDirection
        made.frame = canvas
        made.isHidden = true
        made.onLetGo = { [weak self] in self?.prune(thread) }
        made.onClosed = { [weak self] session in self?.cloudClosed(session, of: thread) }
        made.onProgram = { [weak self] session, argv0, argv1 in self?.onCloudProgram(thread, session, argv0, argv1) }
        made.onFolder = { [weak self, weak made] in
            guard let path = made?.shownFolder.flatMap({ ReportedFolder.path($0, hostNames: nil) }) else { return }
            self?.filesOf[thread]?.follow(FileName(path))
        }
        made.onSessions = { [weak self, weak made] in
            if let made { self?.named(made, of: thread) }
            self?.onHeld()
        }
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
                if let self, read == computerReads, latest == thread { cloudTerminals[thread]?.unread(error) }
                return
            }
            guard let self, read == computerReads, latest == thread else { return }
            tell(ChannelThread.Computer(answer), of: thread)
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

    // MARK: The Files beside a terminal

    /// The header's Files, View ▸ Show Files (⌥⌘F) or Escape in the tree: the Files beside the terminal shown, this Mac's or a
    /// Cloud session's, or put away, kept on this Mac; shown, the tree takes the keys as they come, and put away, the terminal.
    ///
    /// They move as the design moves Files beside a terminal (``Look/Pane/drawer``), laid out once at their final place: the
    /// terminal takes its new width at once, so its grid changes once, at the start, and the Files slide and fade in beside it, or
    /// fade out lifted over it while it already has its room.
    @objc package func toggleFiles() {
        guard cloud != nil || chosen != nil else { return }
        filesShown.toggle()
        defaults.set(filesShown, forKey: Self.filesKey)
        if !filesShown, shownFiles?.holdsKeys == true { giveKeys() }
        let moves = motion.sees(window), toward = userInterfaceLayoutDirection == .rightToLeft ? -1.0 : 1.0
        filesLeaving = moves && !filesShown ? Leg.of(.drawer, .pane, entering: false, toward: toward, width: 0, reduced: motion.reduced) : nil
        showFiles()
        changed()
        needsLayout = true
        layoutSubtreeIfNeeded()
        filesLeaving = nil
        guard filesShown else { return }
        if moves, let files = shownFiles, !files.isHidden {
            let leg = Leg.of(.drawer, .pane, entering: true, toward: toward, width: 0, reduced: motion.reduced)
            for view in [files, filesDivider, filesShadow] where !view.isHidden {
                view.wantsLayer = true
                view.layer.map { Motion.play(leg, on: $0, motion: motion) }
            }
        }
        shownFiles?.focus()
    }

    /// The Files as the terminal shown and the person leave them: a Cloud session's made for its thread the first time they show,
    /// this Mac's made once, at the folder of its terminal shown; the others hidden.
    private func showFiles() {
        showMacFiles()
        guard let cloud, filesShown, let machine else {
            filesOf.values.forEach { Motion.show($0, false, leaving: filesLeaving) }
            return
        }
        let wanted = filesOf[cloud.thread] == nil && !isHiddenOrHasHiddenAncestor
        if wanted, let borrowed = machine.keptFiles.borrow(cloud.thread, by: self) {
            take(borrowed, of: cloud.thread)
        } else if wanted {
            let made = ThreadFiles(
                thread: cloud.thread, machine: machine, holder: self, current: { [weak self] in self?.current(cloud.thread) == true },
                look: look, mono: mono, titleFont: titleFont
            )
            machine.keptFiles.keep(made)
            take(made, of: cloud.thread)
            made.told(toldComputers[cloud.thread])
            if let path = cloudTerminals[cloud.thread]?.shownFolder.flatMap({ ReportedFolder.path($0, hostNames: nil) }) { made.follow(FileName(path)) }
            made.start()
        }
        for (thread, files) in filesOf {
            Motion.show(files, thread == cloud.thread, leaving: filesLeaving)
        }
    }

    /// This Mac's Files, made the first time they show beside one of its terminals, rooted at its folder, and shown while one of
    /// its terminals shows with Files on.
    private func showMacFiles() {
        let shows = cloud == nil && chosen != nil && filesShown
        if shows, macFiles == nil {
            let folder = chosenFolder
            let made = MacFiles(
                root: FileName(folder), host: host.address, holder: self, supply: { [weak self] in self?.machine?.files() ?? .standard }, look: look, mono: mono,
                titleFont: titleFont
            )
            made.userInterfaceLayoutDirection = userInterfaceLayoutDirection
            made.onArrived = { [weak made] in made?.arrived() }
            addSubview(made, positioned: .below, relativeTo: filesDivider)
            macFiles = made
            followed = model.shown.map { ($0.session, folder) }
            made.start()
        }
        if let macFiles { Motion.show(macFiles, shows, leaving: filesLeaving) }
    }

    /// The folder this Mac's terminal shown is in, as its shell last said, else where it opened; the home with none shown.
    private var chosenFolder: String {
        model.folderForNew(home: home, hostNames: hostNames, isFolder: knownFolder)
    }

    /// This Mac's Files follow the folder of its terminal shown where it changed since they last did: its shell said another that
    /// is a folder here, or another terminal shows (at the folder its shell said, else where it opened); a report naming no folder
    /// here (a shell on another machine) moves nothing, and a folder the person opened by hand stays until the next change.
    private func followChosen() {
        guard cloud == nil, let macFiles, chosen != nil, let terminal = model.shown else { return }
        let reported = ReportedFolder.path(terminal.reported, hostNames: hostNames).flatMap { knownFolder($0) ? $0 : nil }
        let another = followed?.session != terminal.session
        guard let folder = reported ?? (another ? terminal.folder : nil), another || folder != followed?.folder else { return }
        followed = (terminal.session, folder)
        macFiles.follow(FileName(folder))
    }

    /// Thread `thread`'s Files beside its Cloud session shown here, shown where they are put away; nil while another shows.
    func filesBesideCloud(of thread: String) -> ThreadFiles? {
        guard cloud?.thread == thread else { return nil }
        if !filesShown { toggleFiles() }
        return filesOf[thread]
    }

    /// This Mac's Files beside its terminal shown, shown where they are put away: a path ⌘-clicked on `pane` opened in them, from
    /// the folder its shell is in.
    private func openHere(_ path: TerminalPath, from pane: TerminalPane) {
        guard cloud == nil, model.chosen == pane.name || model.shownSplit?.holds(pane.name) == true else { return }
        if model.chosen != pane.name { choose(pane.name) }
        if !filesShown { toggleFiles() }
        macFiles?.open(path, cwd: chosenFolder, from: pane)
    }

    /// `files` let go with their thread here: given back to the app's kept Files (``CloudFiles``), parked and still connected.
    private func end(_ files: ThreadFiles) {
        guard let machine else {
            files.end()
            return files.removeFromSuperview()
        }
        machine.keptFiles.giveBack(files, by: self)
    }

    /// Thread `thread`'s Files, borrowed from the app's kept ones, placed beside the terminal and answering to this place.
    private func take(_ files: ThreadFiles, of thread: String) {
        files.userInterfaceLayoutDirection = userInterfaceLayoutDirection
        files.onArrived = { [weak files] in files?.arrived() }
        files.look = look
        files.isHidden = true
        addSubview(files, positioned: .below, relativeTo: filesDivider)
        filesOf[thread] = files
    }

    /// The Files' open file's unsaved text, if any: the Cloud session's thread's, else this Mac's; what quitting, signing out and
    /// letting the Cloud session go ask about.
    var unsavedFile: FilePane? {
        cloudFiles?.unsavedFile ?? macFiles?.unsavedFile
    }

    /// Before a quit or a sign-out: the Files' unsaved files ask Save, Discard or Cancel, as a thread's Files' do, the Cloud's
    /// first, then this Mac's; `leave` runs once each is saved or discarded, at once with nothing unsaved.
    func askToLeaveFiles(then leave: @escaping @MainActor () -> Void, otherwise: @escaping @MainActor () -> Void) {
        askToLeaveCloudFiles(then: { [weak self] in
            guard let macFiles = self?.macFiles, macFiles.unsavedFile != nil else { return leave() }
            macFiles.askToLeave(then: leave, otherwise: otherwise)
        }, otherwise: otherwise)
    }

    /// Before the Cloud session's Files are let go (another thread's session, Open thread): their unsaved file asks first.
    func askToLeaveCloudFiles(then leave: @escaping @MainActor () -> Void, otherwise: @escaping @MainActor () -> Void) {
        guard let cloudFiles, cloudFiles.unsavedFile != nil else { return leave() }
        cloudFiles.askToLeave(then: leave, otherwise: otherwise)
    }

    /// Whether the Files stand beside the terminal shown now (or float over it).
    package var filesBeside: Bool {
        filesShown && shownFiles != nil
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
        macFiles?.reached()
    }

    /// Quitting: what is kept written now, and every terminal detached, this Mac's and the Cloud's, its session living on at the host.
    func detachAll() {
        write()
        panes.values.forEach { $0.detach() }
        shellWatches.values.forEach { $0.end() }
        shellWatches = [:]
        cloudTerminals.values.forEach { $0.end() }
        macFiles?.end()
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
        watchShells()
        showFiles()
        Task { @MainActor [weak self] in self?.cloudTerminal?.resume() }
    }

    override package func viewDidHide() {
        super.viewDidHide()
        watchShells()
    }

    /// Each terminal's shell watch told whether it is in sight: the ones shown, while the place shows.
    private func watchShells() {
        for (session, watch) in shellWatches {
            watch.shows(panes[session].map { !$0.isHiddenOrHasHiddenAncestor } ?? false)
        }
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
    private func open(_ terminal: LocalTerminals.Terminal, start: TerminalPane.Start, points: Double, frame: NSRect? = nil) -> Bool {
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
        pane.wire(PaneWiring(
            onEvent: { [weak self] pane, event in self?.handle(event, from: pane) }, onSignIn: {},
            onClose: { [weak self] pane in self?.close(pane.name) }, onOpenAgain: { $0.openAgain() },
            // This Mac's terminal types a drop's own paths and uploads nothing (``TerminalPane/take(_:dropped:)``).
            onDrop: { _ in },
            onRefused: nil,
            menu: { [weak self, session = terminal.session] in self?.menu(for: session) },
            openPath: { [weak self] found, pane in self?.openHere(found, from: pane) }
        ))
        pane.terminal.whileHidden.wait = hiddenWait
        alerts?.follow(pane, as: terminal.session)
        let watch = ShellWatch(session: terminal.session, reader: shells)
        watch.wait = shellWait
        watch.onFolder = { [weak self, weak pane] folder in
            guard let self, let pane else { return }
            report(folder, of: pane)
        }
        watch.onProgram = { [weak self, session = terminal.session] arguments in self?.change { $0.read(arguments, of: session) } }
        shellWatches[terminal.session] = watch
        pane.terminal.onInput = { [weak watch] in watch?.typedIn() }
        pane.onOutput = { [weak watch] in watch?.output() }
        pane.terminal.onFocus = { [weak self, session = terminal.session] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.focused(session) } }
        }
        pane.setAccessibilityIdentifier(ShellIDs.shownTerminal(terminal.session))
        pane.isHidden = true
        pane.frame = frame ?? canvas
        addSubview(pane, positioned: .below, relativeTo: banner.superview === self ? banner : nil)
        panes[terminal.session] = pane
        pane.begin()
        return true
    }

    /// What a terminal's session said: a title or a folder that changes what is listed, an end, an attach after one. One that
    /// changes nothing (a program setting the same title again) draws nothing.
    private func handle(_ event: SessionEvent, from pane: TerminalPane) {
        if let folder = SessionFolder.told(by: event) {
            if case .screen(.workingDirectory) = event { shellWatches[pane.name]?.reported() }
            return report(folder, of: pane)
        }
        let before = model
        switch event {
        case let .screen(.title(title)):
            model.title(title, of: pane.name)
        case let .screen(.program(app)):
            model.announce(app, of: pane.name)
        case .screen(.shellMarked):
            shellWatches[pane.name]?.marked()
        case let .phase(.ended(end)) where Ending.closes(end, lived: ContinuousClock.now - pane.opened):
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

    /// `body` done to the model, drawn again where it changed what is listed.
    private func change(_ body: (inout LocalTerminals) -> Void) {
        let before = model
        body(&model)
        if model != before { changed() }
    }

    /// Terminal `pane`'s shell is in `folder`, as it said (OSC 7), its host read it (`Cwd`) or the system says
    /// (``ShellFolderWatch``): what is listed and the Files beside it follow.
    private func report(_ folder: String, of pane: TerminalPane) {
        let before = model
        if let path = ReportedFolder.path(folder, hostNames: hostNames) { folders[path] = nil }
        model.report(folder, of: pane.name)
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

    /// How the Files stand by a terminal in a room `width` wide, at the width the person `chosen` for the tree (clamped to its
    /// own): beside it while the terminal keeps its least beside them; else floating over it, at most the room's width. With a
    /// file standing in them at the width the person chose for it (`file`), it stands as a column of its own between the terminal
    /// and the tree where ``FilesColumn/fileWidth(room:least:chosen:)`` finds room (`file` its width, in `width`); else over the
    /// tree (`file` 0).
    struct FilesLaid: Equatable {
        let width: Double
        let floats: Bool
        var file = 0.0
    }

    /// `least` is the least the terminals keep beside the Files: one terminal's, or a split's, side by side (``splitLeast(_:least:)``).
    static func filesLaid(width: Double, chosen: Double, file: Double? = nil, least: Double = ThreadDrawers.terminal.least) -> FilesLaid {
        let wanted = ThreadDrawers.files.clamped(chosen)
        guard width >= least + ThreadDrawers.files.least else { return FilesLaid(width: min(wanted, width), floats: true) }
        let tree = min(wanted, width - least)
        guard let file, let beside = FilesColumn.fileWidth(room: width - tree, least: least, chosen: file) else { return FilesLaid(width: tree, floats: false) }
        return FilesLaid(width: tree + beside, floats: false, file: beside)
    }

    /// The least width this Mac's terminals shown keep beside the Files: a terminal's own, or a split's (``splitLeast(_:least:)``).
    private var terminalsLeast: Double {
        guard cloud == nil, let split = model.shownSplit, split.zoomed == nil else { return ThreadDrawers.terminal.least }
        return Self.splitLeast(split.layout, least: least(split.sessions).width)
    }

    /// The least width a split keeps beside the Files: a terminal's least once, or as many of a split's least terminals as stand
    /// side by side, with the dividers between them, where that is more.
    static func splitLeast(_ layout: SplitLayout, least: Double) -> Double {
        let across = layout.weight(along: .sideBySide)
        return max(ThreadDrawers.terminal.least, across * least + (across - 1) * SplitLayout.dividerWidth)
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
        let shown = shownSessions
        for (session, pane) in panes {
            // Hidden first, or washed first: a wash changes with no fade where it is out of sight.
            let hides = cloud != nil || !shown.contains(session)
            if hides { pane.isHidden = true }
            pane.dimmed = !hides && shown.count > 1 && session != model.chosen
            if !hides { pane.isHidden = false }
        }
        watchShells()
        let cloudShown = cloudTerminal.map { !$0.isHidden } ?? false
        for (thread, terminal) in cloudTerminals {
            terminal.isHidden = cloud?.thread != thread
        }
        if cloud != nil, !cloudShown { cloudTerminal?.arrived() }
        showMacFiles()
        followChosen()
        let cloudFilesShow = cloud != nil && filesBeside
        if let cloudFiles, cloudFiles.isHidden == cloudFilesShow, !Motion.isLeaving(cloudFiles) || cloudFilesShow {
            if !cloudFilesShow, cloudFiles.holdsKeys { giveKeys() }
            Motion.show(cloudFiles, cloudFilesShow, leaving: filesLeaving)
        }
        if let cloud {
            let words = cloudWords(cloud) ?? opening.map { TerminalsPanelModel.CloudWords(channel: $0.channel, thread: $0.thread, session: "", program: .shell) }
            let program = words?.program ?? .shell
            header.words = TerminalsHeader.Words(
                glyph: .mark(.line(program.icon), said: program.said), channel: words?.channel, title: words?.thread ?? TerminalsWords.cloud, detail: words?.session ?? ""
            )
        } else {
            header.words = rows.first { $0.session == model.chosen }.map { row in TerminalsHeader.Words(glyph: row.glyph, title: row.title, detail: row.detail) }
        }
        header.files = cloud == nil && chosen == nil ? nil : filesBeside
        header.opensThread = cloud != nil
        header.splits = cloud == nil && chosen != nil
        header.renames = canRenameShown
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
            show(EmptyState(title: TerminalsWords.none, body: "", action: Kit.EmptyAction(TerminalsWords.newTerminal, primary: true) { [weak self] in self?.newTerminal() }, look: look, titleFont: titleFont))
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
    package var saying: (title: String, button: String?, press: (@MainActor () -> Void)?)? {
        switch said {
        case let state as EmptyState: return (state.title, state.action?.title, state.action?.press)
        case let failed as Banner:
            var press: (@MainActor () -> Void)?
            if let button = failed.action { press = { button.performClick(nil) } }
            return (failed.accessibilityLabel() ?? "", failed.action?.title, press)
        default: return nil
        }
    }

    /// Why the listing failed, as the place says it, while it does: its sentence, the command it offers to copy, Try again.
    package var failure: Banner? {
        said as? Banner
    }

    /// Where a terminal stands: all of it under the header line.
    private var canvas: NSRect {
        NSRect(x: 0, y: HeaderMeasure.height, width: Double(bounds.width), height: max(Double(bounds.height) - HeaderMeasure.height, 0))
    }

    override package func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        header.frame = NSRect(x: 0, y: 0, width: Double(bounds.width), height: HeaderMeasure.height)
        let rightToLeft = userInterfaceLayoutDirection == .rightToLeft
        let room = canvas
        let standing = shownFiles.flatMap { $0.standsAFile ? $0.fileChosen : nil }
        let laid = filesBeside ? Self.filesLaid(width: Double(room.width), chosen: filesWidth, file: standing, least: terminalsLeast) : FilesLaid(width: 0, floats: false)
        shownFiles?.fileWidth = laid.file > 0 ? laid.file : nil
        let files = laid.width, kept = laid.floats ? 0 : files
        let terminalRoom = NSRect(x: rightToLeft ? Double(room.minX) + kept : Double(room.minX), y: Double(room.minY), width: Double(room.width) - kept, height: Double(room.height))
        self.terminalRoom = terminalRoom
        let split = laySplit(in: terminalRoom)
        for (session, pane) in panes {
            let frame = split[session] ?? terminalRoom
            if pane.frame != frame { pane.frame = frame }
        }
        for terminal in cloudTerminals.values where terminal.frame != terminalRoom {
            terminal.frame = terminalRoom
        }
        let filesAtX = rightToLeft ? Double(room.minX) : Double(room.maxX) - files
        let filesFrame = NSRect(x: filesAtX, y: Double(room.minY), width: files, height: Double(room.height))
        if let shownFiles, filesBeside { shownFiles.frame = filesFrame }
        shownFiles?.stage?.panel?.floating = laid.floats
        Motion.show(filesShadow, filesBeside && laid.floats, leaving: filesLeaving)
        if filesBeside, laid.floats { filesShadow.frame = filesFrame }
        Motion.show(filesDivider, filesBeside && !laid.floats, leaving: filesLeaving)
        let line = rightToLeft ? filesAtX + files : filesAtX, tree = rightToLeft ? line - laid.file : line + laid.file
        if filesBeside { filesDivider.frame = PaneDivider.strip(at: tree, height: Double(room.height)).offsetBy(dx: 0, dy: Double(room.minY)) }
        shownFiles?.place(fileDivider: filesBeside && laid.file > 0 ? line : nil, in: self, top: Double(room.minY), height: Double(room.height))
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
        macFiles?.look = look
        filesShadow.look = look
        filesDivider.look = look
        dividers.forEach { $0.look = look }
        needsDisplay = true
    }
}

/// What the Terminals place and its rows say, each once.
package enum TerminalsWords {
    package static let terminals = "Terminals", newTerminal = "New terminal", close = ThreadWords.close, rename = "Rename"
    /// A terminal not listed, as a notification of it is titled.
    package static let terminal = "Terminal"
    /// A terminal in a folder the person chooses, in the window and in the menu bar's File menu (macOS title case there).
    package static let newTerminalInFolder = "New terminal in folder…", newTerminalInFolderItem = "New Terminal in Folder…"
    package static let newSession = "New terminal in this thread", newSessionItem = "New session", running = "Running", ended = "Ended"
    /// The heads of the two sections, and what the Cloud's says under it while they load, or where the person has no sandbox.
    package static let thisMac = "This Mac", cloud = "Cloud", loading = PanelWords.loading, noneInTheCloud = "No Cloud terminals"
    /// New workspace as the menu bar's File menu says it (macOS title case there).
    package static let newWorkspaceItem = "New Workspace"
    /// Why no workspace can be made yet: it belongs to a channel, and the person has none.
    package static let noChannelYet = "Create a channel first."
    /// A Cloud session's way from Terminals to its thread in Home.
    package static let openThread = "Open thread"
    /// The place with no terminal, and one whose listing failed, with what it offers.
    package static let none = "No terminals on this Mac", unreached = "Sail can’t reach this Mac’s terminals"
    /// A terminal whose end the host did not confirm offers these.
    package static let endAgain = "End again", closeAnyway = "Close anyway"
    /// The terminal's menu's split items, as every word inside the window, in sentence case; and how VoiceOver names a divider.
    package static let renameTerminalItem = "Rename Terminal"
    package static let closeTip = "Close", renameHint = "Double-click to rename"
    package static let splitRight = "Split right", splitDown = "Split down", zoomSplit = "Zoom split", unzoomSplit = "Show all splits"
    package static let splitDividerSideBySide = "Divider between splits side by side", splitDividerStacked = "Divider between stacked splits"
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

    /// A thread's Files gone to its thread's drawer, or ended: no longer beside its session here until borrowed back as they next
    /// show (``showFiles()``).
    func filesTaken(_ taken: ThreadFiles) {
        filesOf = filesOf.filter { $0.value !== taken }
    }

    func pasteTarget() -> (@MainActor (String) -> Void)? {
        guard let terminal = cloud != nil ? cloudTerminal?.pane?.terminal : chosen?.terminal, terminal.link != nil else { return nil }
        return { [weak self, weak terminal] text in
            guard let terminal else { return }
            terminal.paste(text: text)
            self?.window?.makeFirstResponder(terminal)
        }
    }

    func filesClosedFile(_ files: FilesBeside) {
        files.needsLayout = true
        files.layoutSubtreeIfNeeded()
        guard let list = files.stage?.panel?.list, !list.isHiddenOrHasHiddenAncestor, window?.makeFirstResponder(list) == true else {
            giveKeys()
            return
        }
    }

    func filesDismissed() {
        toggleFiles()
    }

    func filesStandingChanged(_ files: FilesBeside) {
        if files === shownFiles { needsLayout = true }
    }
}
