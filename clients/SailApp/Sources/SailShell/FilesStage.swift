import AppKit
import SailAPI
import SailControls
import SailFiles
import SailLook
import SailTerminal
import SailTerminalWire

/// What a ``FilesStage`` is given by the view it stands in, and what it tells that view. The host
/// places the stage's views and decides when its connection is followed; the stage asks it only
/// for what it cannot know of itself: who is signed in, where things go, and how the keys and the
/// layout move around it.
@MainActor
protocol FilesStageHost: AnyObject {
    /// Who is signed in now, as the tickets a panel, a drop or a download asks: asked as each is
    /// made, so none holds a sign-in of its own; nil while no one is.
    var filesTickets: (any TicketSource)? { get }
    /// Where the stage's drops and downloads go: the runner, through those tickets, or this Mac's own disk.
    var filesDoor: Door { get }
    /// The folder each workspace's panel was rooted at, by ``FilesPlace/key``: a panel made again
    /// for that workspace starts there.
    var filesRoots: [String: FileName] { get set }
    /// How a panel's connection waits between its attempts after a drop.
    var reconnectWait: @Sendable (Duration) async throws -> Void { get }
    /// How the drops wait before a toast says one runs, asked as they are made.
    var dropWait: @Sendable (Duration) async throws -> Void { get }
    /// Where downloads land, asked at each.
    var downloadsFolder: String { get }
    /// Whether a person sees `window` now: a file pane slides only where one does.
    var windowSeen: @MainActor (NSWindow?) -> Bool { get }
    /// Starts a workspace for the panel's Start, answering nil once started or what refused it.
    var startWorkspace: @MainActor (_ project: String, _ name: String) async -> [String]? { get }
    /// Whether the panel of workspace `name` offers Start where its connection finds it stopped: not where only another way
    /// starts it (a thread's computer, outside its thread).
    func starts(_ name: String) -> Bool
    /// Shows files of this Mac, by path, chosen in Finder.
    var showInFinder: @MainActor ([String]) -> Void { get }

    /// What pastes text at the cursor of the terminal the host keeps beside `stage`, giving it the
    /// keys; nil while there is none to paste into.
    func pasteTarget(beside stage: FilesStage) -> (@MainActor (String) -> Void)?
    /// `stage`'s panel has a new root, or a new reason Up One Level is off: its head says it again.
    func filesHeadChanged(in stage: FilesStage)
    /// `stage` opened or closed a file: its connection is opened or closed as it is wanted now
    /// (``FilesStage/wantsConnection``).
    func filesFollowingChanged(in stage: FilesStage)
    /// `stage` is to be drawn again, the keys moved as the host moves them: its file came forward,
    /// or its file's slide out ended.
    func filesRedraw(_ stage: FilesStage)
    /// `stage`'s file slid in: it is placed again, the keys left where they are.
    func filesSlid(in stage: FilesStage)
    /// `stage`'s file closed: the keys go back to the host's own.
    func filesGaveUpKeys(in stage: FilesStage)
    /// Escape in `stage`'s panel.
    func filesDismissed(in stage: FilesStage)
    /// `stage`'s drops and downloads changed: what says them says them again.
    func dropsChanged(in stage: FilesStage)
    /// A drop of `stage`'s is in place, each of its items under the name it has now.
    func drop(_ request: DropRequest, landedAs names: [FileName], in stage: FilesStage)
}

/// What the app gives every thread's files stage alike: how a connection waits between its attempts after a drop, how drops
/// wait before a toast says one runs, where downloads land, whether a person sees a window, how Finder shows files of this Mac,
/// where the Markdown mode is kept and the person's home. The shell holds the app's (``standard`` until a test or the drive sets
/// its own) and hands them to a thread as they stand at each ask.
package struct FilesSupply {
    package var reconnectWait: @Sendable (Duration) async throws -> Void
    package var dropWait: @Sendable (Duration) async throws -> Void
    package var downloadsFolder: String
    package var windowSeen: @MainActor (NSWindow?) -> Bool
    package var showInFinder: @MainActor ([String]) -> Void
    package var defaults: UserDefaults
    package var home: String

    /// The app's own: the wall clock, this Mac's Downloads folder, the window's occlusion, Finder, the standard defaults and home.
    @MainActor package static var standard: FilesSupply {
        FilesSupply(
            reconnectWait: { try await Task.sleep(for: $0) }, dropWait: { try await Task.sleep(for: $0) },
            downloadsFolder: FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first?.path ?? NSHomeDirectory() + "/Downloads",
            windowSeen: { $0?.occlusionState.contains(.visible) == true },
            showInFinder: { NSWorkspace.shared.activateFileViewerSelecting($0.map { URL(filePath: $0) }) }, defaults: .standard, home: NSHomeDirectory()
        )
    }
}

/// A workspace's files as one stage: its files panel (``FilesPanel``), once made for a place, the
/// file pane (``FilePane``) open from it, the divider before the pane and the pane's slide, and the
/// drops and downloads (``Drops``) taken into the workspace and out of it. It holds its views in the
/// view it stands in (``stand(in:)``) and never frames them: its host places them, beside whatever
/// it keeps there or over it, and is told when they are to be placed again (``FilesStageHost``).
///
/// The pane slides in as it opens and out as it closes (``FileSlide``); another file opened over
/// it takes its place with no slide. An unsaved pane on another file asks first (M47). A Markdown
/// file opens in Preview or Raw as the person last chose on this Mac, Preview at first.
@MainActor
final class FilesStage {
    private weak var host: (any FilesStageHost)?
    /// The panel, once made, for the place it was made for (``FilesPanel/place``).
    private(set) var panel: FilesPanel?
    /// The file pane, while a file is open, and the divider before it.
    private(set) var pane: FilePane?
    let divider: DividerLine
    /// Whether the pane is in front where it takes the place of what the host keeps beside it.
    var paneInFront = true
    /// The pane's slide in or out, while it moves.
    private(set) var slide: FileSlide?
    /// Its drops and downloads, once it took one (``dropsMade()``).
    private(set) var drops: Drops?
    var look: Look {
        didSet {
            panel?.look = look
            pane?.look = look
            divider.look = look
        }
    }

    /// The direction its panel and its pane lay out in, and its slide moves by.
    var userInterfaceLayoutDirection = NSUserInterfaceLayoutDirection.leftToRight {
        didSet {
            panel?.userInterfaceLayoutDirection = userInterfaceLayoutDirection
            pane?.userInterfaceLayoutDirection = userInterfaceLayoutDirection
        }
    }

    /// The view its views stand in.
    private weak var room: NSView?
    private let mono: LabelFont
    private let titles: TitleFont
    /// Where the Markdown mode is kept.
    private let defaults: UserDefaults
    /// The person's home, by which a workspace of this Mac's files are read.
    private let home: String
    /// What a covering pane's button says.
    private let behind: String

    /// `dividing` names what its divider stands between, as VoiceOver says it ("the terminals and
    /// the file"), and `behind` what a pane covering its host's own views says to bring them forward
    /// (``FileHeader/showTerminal``).
    init(
        host: any FilesStageHost, look: Look, mono: LabelFont, titles: TitleFont, defaults: UserDefaults, home: String, dividing: String,
        behind: String = FileHeader.showTerminal
    ) {
        self.host = host
        self.behind = behind
        divider = DividerLine(between: dividing)
        self.look = look
        self.mono = mono
        self.titles = titles
        self.defaults = defaults
        self.home = home
    }

    /// Its views stand in `room` from now on: the divider at once, hidden, the panel and the pane
    /// as they are made, the pane under the panel's edge.
    func stand(in room: NSView) {
        self.room = room
        divider.isHidden = true
        room.addSubview(divider)
    }

    /// Where its drops and downloads go, as its host says; no one's runner while it has no host.
    private var door: Door {
        host?.filesDoor ?? Self.unsigned
    }

    /// A runner's door no one is signed in to.
    static let unsigned = Door.runner(FilesPanel.Unsigned())

    // MARK: The panel

    /// Makes the panel for `place`, hidden for the host to place: from the root that workspace was
    /// last opened at, a runner's workspace as whoever is signed in now.
    @discardableResult
    func makePanel(_ place: FilesPlace) -> FilesPanel {
        let panel: FilesPanel
        switch place {
        case let .runner(project, name):
            panel = FilesPanel(
                project: project, workspace: name, root: host?.filesRoots[place.key], tickets: host?.filesTickets, look: look, mono: mono, titleFont: titles,
                reconnectWait: host?.reconnectWait ?? WallClock.sleep
            )
        case let .thisMac(root):
            panel = FilesPanel(thisMacAt: root, home: home, look: look, mono: mono, titleFont: titles)
        }
        panel.onRoot = { [weak self] root in
            guard let self else { return }
            host?.filesRoots[place.key] = root
            host?.filesHeadChanged(in: self)
        }
        panel.onUpOff = { [weak self] in
            guard let self else { return }
            host?.filesHeadChanged(in: self)
        }
        panel.onStart = { [weak self] project, name in await self?.host?.startWorkspace(project, name) }
        if case let .runner(_, name) = place { panel.starts = host?.starts(name) ?? true }
        panel.pasteInTerminal = { [weak self] in
            guard let self else { return nil }
            return host?.pasteTarget(beside: self)
        }
        panel.onDismiss = { [weak self] in
            guard let self else { return }
            host?.filesDismissed(in: self)
        }
        panel.onDrop = { [weak self] request in self?.dropsMade().add(request) }
        panel.onDownload = { [weak self] paths in
            guard let self, let host else { return }
            switch place {
            case let .runner(project, name): dropsMade().download(DownloadRequest(project: project, workspace: name, paths: paths, folder: host.downloadsFolder))
            case .thisMac: host.showInFinder(paths.map(\.shown))
            }
        }
        panel.onOpenFile = { [weak self] path, entry in self?.openFile(path, entry) }
        panel.isHidden = true
        panel.edge.isHidden = true
        panel.userInterfaceLayoutDirection = userInterfaceLayoutDirection
        room?.addSubview(panel.shadowView)
        room?.addSubview(panel)
        room?.addSubview(panel.edge)
        self.panel = panel
        return panel
    }

    /// The panel put away with its open file, which only reads: its connection ended and its views
    /// gone, for a panel of another place to be made in its stead.
    func putAway() {
        if let pane {
            pane.forgetUndo()
            pane.removeFromSuperview()
            self.pane = nil
            divider.isHidden = true
        }
        guard let panel else { return }
        panel.close()
        panel.shadowView.removeFromSuperview()
        panel.edge.removeFromSuperview()
        panel.removeFromSuperview()
        self.panel = nil
    }

    /// Whether it wants its connection whether or not its panel is shown: a file is open, which
    /// speaks over it, or a terminal path is being looked for.
    var wantsConnection: Bool {
        pane != nil || panel?.lookingUp == true
    }

    /// Whether its panel holds the keys: drawing the host again leaves them there.
    var treeHoldsKeys: Bool {
        guard let panel, !panel.isHidden, let responder = room?.window?.firstResponder as? NSView else { return false }
        return responder.isDescendant(of: panel)
    }

    /// The host is done with it: its connection ended and its drops with it.
    func end() {
        panel?.close()
        endDrops()
    }

    // MARK: The file pane

    /// Opens `path`, as the person chose it, into the pane (``showFile(_:_:line:sliding:)``): a
    /// ⌘-click still being looked for is given up, so its find never closes or questions a file
    /// opened since.
    func openFile(_ path: FileName, _ entry: FileEntry) {
        panel?.giveUpLookup()
        showFile(path, entry)
    }

    /// Shows `path` in the pane, at `line` when given: an unsaved pane on another file asks first
    /// (M47), and the answer opens this file alone, leaving any ⌘-click made since to its own
    /// lookup. A file that takes another's place does not slide (`sliding` off): one pane goes and
    /// the other stands in the same turn, so what stands beside them is never laid out wide and
    /// narrow again.
    func showFile(_ path: FileName, _ entry: FileEntry, line: Int? = nil, sliding: Bool = true) {
        guard let panel else { return }
        slide?.finish()
        if let pane {
            if pane.path == path {
                if let line { pane.go(toLine: line) }
                return focusPane()
            }
            return pane.askToLeave(then: { [weak self, weak pane] in
                pane?.finishClosing(replaced: true)
                self?.showFile(path, entry, line: line, sliding: false)
            })
        }
        let pane = FilePane(path: path, entry: entry, workspace: panel.workspace, look: look, mono: mono, titles: titles, behind: behind)
        pane.wantsLayer = true
        pane.mode = MarkdownMode.stored(in: defaults)
        pane.onMode = { [defaults] mode in mode.store(in: defaults) }
        pane.userInterfaceLayoutDirection = userInterfaceLayoutDirection
        pane.send = { [weak panel] frames in panel?.send(frames) }
        pane.downloadTitle = panel.place.onThisMac ? FilesPanel.showInFinder : FilesPanel.download
        pane.onDownload = { [weak panel, weak pane] in
            guard let panel, let pane else { return }
            panel.onDownload([pane.path])
        }
        pane.onWatched = { [weak panel] watched in panel?.watchFile(watched) }
        pane.onUnsaved = { [weak panel, weak pane] unsaved in panel?.unsaved = unsaved ? pane?.path : nil }
        pane.onClose = { [weak self, weak panel, weak pane] replaced in
            panel?.unsaved = nil
            panel?.watchFile(nil)
            panel?.filePane = nil
            guard let self, let pane else { return }
            guard !replaced else {
                pane.removeFromSuperview()
                self.pane = nil
                return
            }
            slide(pane, opening: false) { [weak self, weak pane] in
                pane?.removeFromSuperview()
                guard let self else { return }
                self.pane = nil
                divider.isHidden = true
                host?.filesFollowingChanged(in: self)
                host?.filesRedraw(self)
            }
            divider.isHidden = true
            host?.filesGaveUpKeys(in: self)
        }
        pane.onCompare = { [weak self, weak pane] theirs, again in
            guard let self, let pane else { return }
            compare(pane, theirs: theirs, again: again)
        }
        panel.filePane = pane
        room?.addSubview(pane, positioned: .below, relativeTo: panel.edge)
        self.pane = pane
        host?.filesFollowingChanged(in: self)
        pane.open()
        if let line { pane.go(toLine: line) }
        slide(pane, opening: true, sliding: sliding) { [weak self] in
            guard let self else { return }
            host?.filesSlid(in: self)
        }
        focusPane()
        slide?.start(rightToLeft: userInterfaceLayoutDirection == .rightToLeft)
    }

    /// `pane` slides in or out (``FileSlide``), any slide under way put at its end first; `end`
    /// runs as it ends, at once where it does not slide (`sliding` off), motion is reduced or the
    /// window is not seen.
    private func slide(_ pane: FilePane, opening: Bool, sliding: Bool = true, then end: @escaping @MainActor () -> Void) {
        slide?.finish()
        guard sliding, !Motion.shared.reduced, host?.windowSeen(room?.window) == true else { return end() }
        slide = FileSlide(pane, opening: opening) { [weak self] in
            self?.slide = nil
            end()
        }
        if !opening { slide?.start(rightToLeft: userInterfaceLayoutDirection == .rightToLeft) }
    }

    /// The keys to the pane, brought forward where it takes the place of what stands beside it.
    func focusPane() {
        guard let pane else { return }
        paneInFront = true
        host?.filesRedraw(self)
        room?.window?.makeFirstResponder(pane.keyView)
    }

    /// The pane, when it holds the keys, or when nothing in the window does and the keys were last
    /// in it: ⌘W then closes the file.
    var paneHoldingKeys: FilePane? {
        guard let pane, !pane.isHidden else { return nil }
        let holder = room?.window?.firstResponder
        if let view = holder as? NSView { return view.isDescendant(of: pane) ? pane : nil }
        return pane.heldKeysLast ? pane : nil
    }

    /// Before the stage goes: the pane's unsaved text asks first, then `leave` goes on.
    func askToLeave(then leave: @escaping @MainActor () -> Void) {
        guard let pane else { return leave() }
        pane.askToLeave(then: leave)
    }

    /// The conflict sheet over the window: `theirs` and the pane's text side by side; Keep Mine,
    /// Keep Theirs, Cancel, with no default (M27, M48). Its choices act on the version it shows,
    /// whatever the workspace read while it was up; nil `theirs` is a deleted file.
    func compare(_ pane: FilePane, theirs: OpenFile.Theirs?, again: Bool) {
        guard let window = room?.window else { return }
        let sheet = ConflictSheet(name: pane.name, theirs: theirs?.text ?? "", theirsRead: pane.theirsRead, yours: pane.editor.string, deleted: theirs == nil, again: again, look: look, mono: mono, titleFont: titles)
        sheet.onChoice = { [weak pane, weak window, weak sheet] choice in
            if let sheet { window?.endSheet(sheet) }
            switch choice {
            case .keepMine: if let theirs { pane?.keepMine(against: theirs) }
            case .keepTheirs: if let theirs { pane?.keepTheirs(theirs) }
            case .saveAnyway: pane?.saveAnyway()
            case .discard: pane?.discardPressed()
            case .cancel: break
            }
        }
        window.beginSheet(sheet)
    }

    // MARK: Drops and downloads

    /// Its drops, made at the first ask: each drop and download through the runner's door as
    /// whoever is signed in as it starts.
    func dropsMade() -> Drops {
        if let drops { return drops }
        let made = Drops(
            quiet: .seconds(Look.Timing.dropQuiet), start: { [weak self] in FileDrop($0, door: self?.door ?? Self.unsigned, on: .mac) },
            fetch: { [weak self] in FileDownload($0, door: self?.door ?? Self.unsigned, on: .mac) }, sleep: host?.dropWait ?? Door.wallClock
        )
        made.onChange = { [weak self] in
            guard let self else { return }
            host?.dropsChanged(in: self)
        }
        made.onLanded = { [weak self] request, names in
            guard let self else { return }
            host?.drop(request, landedAs: names, in: self)
        }
        drops = made
        return made
    }

    /// Its drops ended, every job with them, and forgotten.
    func endDrops() {
        drops?.end()
        drops = nil
    }
}

/// What the drive reads and does of a stage's file, as a person would.
extension FilesStage {
    /// The file pane open.
    var paneShown: FilePaneShown? {
        guard let pane else { return nil }
        return FilePaneShown(
            view: pane, editor: pane.editor, text: pane.editor.string, clean: !pane.unsaved, editable: pane.editor.isEditable, note: pane.noteWords, sentence: pane.sentenceWords,
            facts: pane.factsWords, image: pane.image, sliding: slide != nil, settled: pane.settled, holdsText: pane.holdsText, readTheirs: { [weak pane] in pane?.theirs?.text }
        )
    }

    /// Opens `path` from the tree into the pane, as ⏎ on its row does.
    func openFile(at path: String) -> Bool {
        panel?.openFile(FileName(path)) ?? false
    }

    /// ⌘S in the pane.
    func saveFile() -> Bool {
        guard let pane else { return false }
        pane.saveDocument(nil)
        return true
    }

    /// The pane's ×, as pressed: an unsaved pane asks first.
    func closeFile() -> Bool {
        guard let pane else { return false }
        pane.closePressed()
        return true
    }
}

/// Where a stage's files are: a workspace on the runner, a thread's computer; or this Mac's own disk, every folder of it, from
/// `root`, as a terminal of this Mac's walks it.
enum FilesPlace: Equatable {
    case runner(project: String, name: String)
    case thisMac(root: FileName)

    /// What it is remembered by on this Mac: the project and the workspace's name; this Mac's disk by its top, "/", which no
    /// project's name is.
    var key: String {
        switch self {
        case let .runner(project, name): "\(project)/\(name)"
        case .thisMac: "/"
        }
    }

    var onThisMac: Bool {
        if case .thisMac = self { true } else { false }
    }
}

/// A file pane's slide: in from the files panel's side as it opens, out toward it as it closes,
/// in `Look.Timing.slide` easing out, clipped to the pane's own place so it never passes over the panel;
/// its header in the bar fades with it. ``finish()`` puts it at its end at once: when the motion
/// ends (its completion), or when another open or close comes first.
@MainActor
final class FileSlide {
    private static let key = "slide"
    let opening: Bool
    private weak var pane: FilePane?
    private var ending: (@MainActor () -> Void)?

    init(_ pane: FilePane, opening: Bool, then end: @escaping @MainActor () -> Void) {
        self.pane = pane
        self.opening = opening
        ending = end
    }

    /// Whether it is under way: begun, and not yet at its end.
    var moving: Bool {
        ending != nil && pane?.layer?.animation(forKey: Self.key) != nil
    }

    /// The motion from the pane's place now, its width toward the trailing side (the left, right
    /// to left), under a mask held where the pane stands.
    func start(rightToLeft: Bool) {
        guard let pane, let layer = pane.layer, let header = pane.header.layer else { return finish() }
        let distance = Double(pane.bounds.width) * (rightToLeft ? -1 : 1), mask = CAShapeLayer()
        mask.frame = layer.bounds
        mask.path = CGPath(rect: layer.bounds, transform: nil)
        layer.mask = mask
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in MainActor.assumeIsolated { self?.finish() } }
        layer.add(motion("transform.translation.x", shown: 0, hidden: distance), forKey: Self.key)
        mask.add(motion("transform.translation.x", shown: 0, hidden: -distance), forKey: Self.key)
        header.add(motion("opacity", shown: 1, hidden: 0), forKey: Self.key)
        CATransaction.commit()
    }

    /// The slide at its end: the motion taken off, then what ends it.
    func finish() {
        guard let ending else { return }
        self.ending = nil
        pane?.layer?.mask = nil
        pane?.layer?.removeAnimation(forKey: Self.key)
        pane?.header.layer?.removeAnimation(forKey: Self.key)
        ending()
    }

    private func motion(_ path: String, shown: Double, hidden: Double) -> CABasicAnimation {
        let motion = CABasicAnimation(keyPath: path)
        motion.fromValue = opening ? hidden : shown
        motion.toValue = opening ? shown : hidden
        motion.duration = Look.Timing.slide
        motion.timingFunction = CAMediaTimingFunction(name: .easeOut)
        motion.fillMode = .both
        motion.isRemovedOnCompletion = false
        return motion
    }
}

/// The 1 pt line between the terminals and the file pane, on a strip as wide as the pointer's hit
/// area, which drags: its colour its layer's, so a change of look paints nothing. Over an edge that
/// draws its own line (the files panel's) it is the strip alone, `lined` off; a double-click asks
/// for the side's own width again.
@MainActor
final class DividerLine: NSView {
    static let width = 6.0
    var onDrag: @MainActor (Double) -> Void = { _ in }
    var onReset: @MainActor () -> Void = {}
    var look = Look.light {
        didSet { line.layer?.backgroundColor = NSColor(look.separator).cgColor }
    }

    private let line = NSView()
    private var last: Double?

    init(between: String, lined: Bool = true) {
        super.init(frame: .zero)
        line.wantsLayer = true
        line.layer?.backgroundColor = NSColor(look.separator).cgColor
        line.isHidden = !lined
        addSubview(line)
        setAccessibilityElement(true)
        setAccessibilityRole(.splitter)
        setAccessibilityLabel("Divider between \(between)")
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        nil
    }

    override func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        line.frame = NSRect(x: (Double(bounds.width) - 1) / 2, y: 0, width: 1, height: Double(bounds.height))
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .resizeLeftRight)
    }

    override func mouseDown(with event: NSEvent) {
        last = Double(event.locationInWindow.x)
        if event.clickCount == 2 { onReset() }
    }

    override func mouseDragged(with event: NSEvent) {
        let at = Double(event.locationInWindow.x)
        if let last { onDrag(at - last) }
        last = at
    }

    override func mouseUp(with _: NSEvent) {
        last = nil
    }
}

/// What a toast says of a drop or a download (``Drops``), and what its action does: a thread's Files' toasts say them so.
@MainActor
enum DropToast {
    static func says(_ said: DropSaid) -> Toast.Says {
        switch said.kind {
        case let .copying(fraction): Toast.Says(.working(fraction), words: said.words, detail: said.detail, action: "Stop")
        case .copied: Toast.Says(.done, words: said.words, detail: said.detail)
        case .downloaded: Toast.Says(.done, words: said.words, detail: said.detail, action: FilesPanel.showInFinder)
        case let .failed(again): Toast.Says(.failed, words: said.words, detail: said.detail, action: again ? Said.tryAgain : nil)
        }
    }

    /// The action of job `id`'s toast among `drops`: Stop while it runs, Show in Finder (by `showInFinder`) once a download is
    /// here, Try Again once it failed.
    static func act(_ id: Int, in drops: Drops?, showInFinder: @MainActor ([String]) -> Void) {
        guard let drops, let job = drops.jobs.first(where: { $0.id == id }) else { return }
        switch job.said.kind {
        case .copying: drops.stop(id)
        case let .downloaded(paths): showInFinder(paths)
        case .failed: drops.tryAgain(id)
        case .copied: break
        }
    }
}
