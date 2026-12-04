import AppKit
import SailAPI
import SailControls
import SailLook
import SailTerminal
import SailWorkbench
import SystemConfiguration

/// A workspace of this Mac's, its page in Workspaces, drawn in the page skeleton as a project's is:
/// its name with its folder under it in mono, New Shell and ⋯ (Show in Finder, Copy Path, and Remove
/// from Sail but on Home) at the top right, then SHELLS: a row per terminal opened in it (its title,
/// "Shell 2" for the tab "sail 2", the panel's square and Running or how it ended) and the foot's keys
/// while a row is chosen; with none open, the empty state with New Shell. Its folder gone, the empty
/// state offers Choose Folder and Remove in its place, and no New Shell; one Sail may not read says
/// so over its rows, with Open Settings while this Mac's privacy keeps Sail out. While New Shell
/// waits on the folder's look its button is in flight. It draws the workbench's panes as it is told
/// them and keeps none of its own; narrower than its wide rows leave a name room for, New Shell is
/// its icon and Open loses its ⏎.
@MainActor
package final class LocalWorkspaceView: NSView {
    enum Act: Equatable {
        case open(PaneID), end(PaneID), newShell(String), showInFinder(String), copyPath(String), remove(String), chooseFolder(String), openSettings, listAgain
    }

    static let endSession = "End Session", unlisted = "Couldn’t list this Mac’s shells", tryAgain = "Try Again", listing = "Listing", opening = "Opening", adding = "Adding",
        choosing = "Choosing", removing = "Removing"

    /// Why Remove from Sail asked nothing: this Mac's shells, which it ends, could not be listed,
    /// for the reason `why` says.
    static func notRemoved(_ workspace: String, why: String) -> String {
        "\(why) So \(workspace) was not removed."
    }

    /// Why this Mac's terminals could not be listed, and the command in those words that ends
    /// what stops them, offered to copy.
    struct Why: Equatable {
        var words: String
        var command: String?
    }

    /// This Mac's terminals as the page knows them: still being listed, listed, their listing failed
    /// and why, or listed again after it failed.
    enum Terminals: Equatable {
        case listing, listed([LocalSession]), unlisted(Why), listingAgain(Why)

        /// The terminals listed; none until they are.
        var rows: [LocalSession] {
            if case let .listed(sessions) = self { sessions } else { [] }
        }

        /// Why they could not be listed, while they are not.
        var why: Why? {
            switch self {
            case let .unlisted(why), let .listingAgain(why): why
            case .listing, .listed: nil
            }
        }

        var listingAgain: Bool {
            if case .listingAgain = self { true } else { false }
        }
    }

    /// What the page tells of the person's last act: why a folder was not taken; that a Remove from
    /// Sail of the workspace named asked nothing, this Mac's shells unlisted; that shells of a
    /// workspace removed may still run.
    enum Told: Equatable {
        case refused(String), notRemoved(String, why: Why), mayStillRun(String)

        @MainActor var words: String {
            switch self {
            case let .refused(words), let .mayStillRun(words): words
            case let .notRemoved(workspace, why): LocalWorkspaceView.notRemoved(workspace, why: why.words)
            }
        }

        /// The command its words offer to copy.
        var command: String? {
            if case let .notRemoved(_, why) = self { why.command } else { nil }
        }

        /// Whether it says this Mac's shells could not be listed, whichever workspace it names.
        var unlisted: Bool {
            if case .notRemoved = self { true } else { false }
        }
    }

    /// What the page shows: a workspace, its terminals, whether New Shell or Choose Folder waits on
    /// a folder's look, what it tells of the last act, and whether it is being removed.
    struct Shown: Equatable {
        var workspace: LocalWorkspace
        var terminals: Terminals
        var opening = false
        var told: Told?
        var choosing = false
        var removing = false
    }

    /// This Mac as its person knows it, read from the system's configuration each time it is asked,
    /// never asked of the network, and sent nowhere.
    package static func macName() -> String {
        LocalWords.macName(computer: SCDynamicStoreCopyComputerName(nil, nil) as String?, host: WorkbenchView.hostName)
    }

    /// What `workspace`'s ⋯ and its panel row's right-click menu offer, each told to `on`: Show in
    /// Finder while its folder is there, Copy Path, and, but on Home or while it is `busy` (being
    /// removed, or moved to a folder chosen still looked at), Remove from Sail.
    static func menu(_ workspace: LocalWorkspace, busy: Bool, on: @escaping @MainActor (Act) -> Void) -> [SailList.Action] {
        let path = workspace.path
        let finder = workspace.presence == .notFound ? [] : [SailList.Action(LocalWords.showInFinder, onRow: false) { on(.showInFinder(path)) }]
        return finder + [SailList.Action(LocalWords.copyPath, onRow: false) { on(.copyPath(path)) }]
            + (workspace.isHome || busy ? [] : [SailList.Action(LocalWords.removeFromSail, onRow: false, startsGroup: true, destructive: true) { on(.remove(path)) }])
    }

    var on: @MainActor (Act) -> Void = { _ in }
    /// Where the pointer is in the window, when the one holding the page knows better than the
    /// window server (a test); nil, the window server says.
    var pointer: (@MainActor () -> NSPoint?)?
    var look: Look {
        didSet { relook() }
    }

    package let list: SailList
    package let skeleton: PageColumn
    package let newShell: SailButton
    let newShellIcon: SailButton
    /// ⋯ at the top right, holding ``menu(_:busy:on:)``.
    package let more: SailButton
    private let frameView: ListFrame
    private let mono: LabelFont
    private let titleFont: TitleFont
    /// What it was told last: drawn again in a new look or width.
    private(set) var shown: Shown?
    /// The name of the workspace it shows, as the drive reads it.
    package var workspaceName: String? {
        shown?.workspace.name
    }
    /// The foot names its keys: a row is chosen in the list holding the keys.
    private var footShows = false
    /// Drawn since the pointer was last read, and where the head's buttons were then, in the window.
    private var drawn = false, placed: [NSRect] = []
    /// The shells the list last drew, and the workspace, look and width it drew them in; nil while it
    /// draws none.
    private var drawnShells: DrawnShells?

    private struct DrawnShells {
        let sessions: [LocalSession]
        let workspace: String
        let look: Look
        let narrow: Bool
    }
    private(set) var narrow = false {
        didSet { if narrow != oldValue { redraw() } }
    }

    /// The actions column of a wide row (Open with its ⏎, then ⋯) and of a narrow one (no ⏎),
    /// measured, so every row's state stands at one x.
    private lazy var columns = (wide: actionsColumn(returnKey: true), narrow: actionsColumn(returnKey: false))

    init(look: Look, mono: LabelFont, titleFont: TitleFont) {
        self.look = look
        self.mono = mono
        self.titleFont = titleFont
        list = SailList(rowStyle: .list, look: look, mono: mono)
        frameView = ListFrame(scrolling: list, look: look)
        newShell = SailButton(LocalWords.newShell, kind: .secondary, icon: .plus, look: look, target: nil, action: nil)
        newShellIcon = SailButton(icon: .plus, label: LocalWords.newShell, kind: .secondary, look: look, target: nil, action: nil)
        more = SailButton(icon: .more, label: "More", kind: .quiet, look: look, target: MenuOpener.shared, action: #selector(MenuOpener.open(_:)))
        skeleton = PageColumn(buttons: [newShell, newShellIcon, more])
        super.init(frame: .zero)
        newShell.keyEquivalent = "t"
        newShell.keyEquivalentModifierMask = .command
        newShellIcon.shortcut("t", modifiers: .command, mono: mono)
        for button in [newShell, newShellIcon] {
            button.target = self
            button.action = #selector(openShell(_:))
        }
        list.onChoose = { [weak self] _ in self?.showKeys() }
        list.onKeys = { [weak self] in self?.showKeys() }
        skeleton.fill(self)
        skeleton.foot([], look: look, mono: mono)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    /// Laid out after a drawing, or with its head's buttons moved, its buttons answer the pointer
    /// where they now are: one that appeared or moved under a still pointer (New Shell as the first
    /// shell is listed, Choose Folder as the folder goes) lights, as AppKit tells nothing of a
    /// pointer that did not move. Any other pass reads nothing.
    override public func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        skeleton.layoutSubtreeIfNeeded()
        let before = placed
        placed = [newShell, newShellIcon, more].map { $0.convert($0.bounds, to: nil) }
        guard drawn || placed != before else { return }
        drawn = false
        Hover.read(under: self, at: Hover.pointer(in: window, placed: pointer))
    }

    /// Drawn narrow or wide by its own width, drawn again only when that changes.
    override public func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        fit()
    }

    private func fit() {
        if bounds.width > 0 { narrow = Double(bounds.width) < wide }
    }

    /// The least width drawn wide: the wide row's columns, insets and frame, and 150 pt for a name.
    private var wide: Double {
        2 * PageColumn.padding.sides + 2 * Look.hairline + RowStyle.list.leading + RowStyle.list.trailing + stateColumn + columns.wide + ProjectView.nameLeast
    }

    /// The states' column, set before any shell ends, so no ending moves it. It keeps the clock's
    /// 12- or 24-hour form it was set in, as every ending said keeps its own: the app follows no
    /// change of that form while it runs, so an ending said after one is cut at its end.
    private lazy var stateColumn = Self.stateColumn(look: look)

    /// The states' column: as wide as the widest state the app says, Running or its widest exit
    /// ("Ended 12:59 PM · exit 255", its hour of two figures in either half of the day, as this Mac
    /// tells the time), with the square before it, a workspace's state column at least, so every
    /// such state is drawn whole and stands at one x; an ending in the host's own words, longer, is
    /// cut at its end.
    static func stateColumn(look: Look) -> Double {
        let day = Calendar.current.startOfDay(for: Date(timeIntervalSinceReferenceDate: 0))
        let exits = [59.0, 779].map { minutes in LocalWords.state(ended: WorkbenchView.said(.ended("exited(255)"), at: day.addingTimeInterval(minutes * 60))) }
        return ([LocalWords.running] + exits).map { WorkspaceLine.saidWidth($0, look: look) }.reduce(WorkspaceLine.stateColumn, max)
    }

    /// Draws `shown`; the same again draws nothing.
    func render(_ shown: Shown) {
        guard self.shown != shown else { return }
        self.shown = shown
        let was = narrow
        fit()
        if narrow == was { redraw() }
    }

    /// What the page tells of the last act, in a banner: why not, in the error's tone, with Try
    /// Again when it says the shells could not be listed; that shells may still run, as a warning.
    private func banner(_ told: Told, tryAgain again: Bool) -> Banner {
        if case .mayStillRun = told { return Banner(.warning, title: told.words, look: look) }
        return Banner(.error, title: told.words, command: told.command, action: again ? tryAgain() : nil, mono: mono, look: look)
    }

    /// What the page says in its rows' place: why no row shows, nothing while they are listed or listing.
    static func instead(_ terminals: Terminals) -> String? {
        switch terminals {
        case .listing: nil
        case let .unlisted(why), let .listingAgain(why): why.words
        case let .listed(sessions): sessions.isEmpty ? LocalWords.noShells : nil
        }
    }

    /// A session of `workspace` as a person reads it: its row title and its state ("Shell 2 ·
    /// Running", "Shell 3 · Ended 12:07 AM · exit 3").
    static func said(_ session: LocalSession, in workspace: String) -> String {
        "\(LocalWords.row(session.title, in: workspace)) · \(LocalWords.state(ended: session.ended))"
    }

    /// Everything the page says now, a line each, as the drive reads it.
    var text: [String] {
        guard let shown else { return [] }
        let workspace = shown.workspace
        var lines = [workspace.name, LocalWords.place(workspace)] + [shown.told?.words, workspace.pageNote].compactMap(\.self)
        guard workspace.presence != .notFound else { return lines }
        lines += Self.instead(shown.terminals).map { [$0] } ?? shown.terminals.rows.map { Self.said($0, in: workspace.name) }
        return lines
    }

    private func redraw() {
        guard let shown else { return }
        drawn = true
        needsLayout = true
        let workspace = shown.workspace, offers = workspace.offers, rows = shown.terminals.rows
        skeleton.name(workspace.name, lede: LocalWords.place(workspace), whole: workspace.path, mono: workspace.isHome ? nil : mono, narrow: narrow, look: look, titleFont: titleFont)
        let shells = offers.contains(.newShell) && !rows.isEmpty
        newShell.isHidden = narrow || !shells
        newShellIcon.isHidden = !narrow || !shells
        for button in [newShell, newShellIcon] {
            button.fly(shown.removing ? Self.removing : shown.opening ? Self.opening : nil)
        }
        more.menu = RowMenu(Self.menu(workspace, busy: shown.removing || shown.choosing) { [weak self] act in self?.on(act) }, look: look)
        var views: [NSView] = [skeleton.head]
        let saysWhy = shown.terminals.why != nil && shown.told?.unlisted == true
        if let told = shown.told { views += [PageColumn.spacer(PageColumn.listGap), banner(told, tryAgain: saysWhy)] }
        if let note = workspace.pageNote, workspace.presence != .notFound {
            let settings = offers.contains(.openSettings) ? button(LocalWords.openSettings, kind: .secondary, size: .small, action: #selector(openSettings(_:))) : nil
            views += [PageColumn.spacer(PageColumn.listGap), Banner(.warning, title: note, action: settings, look: look)]
        }
        let drew = drawnShells
        drawnShells = nil
        switch (workspace.presence, shown.terminals) {
        case (.notFound, _): views += [PageColumn.spacer(PageColumn.listGap), PageColumn.framed(goneState(workspace, choosing: shown.choosing, removing: shown.removing), look: look)]
        case (_, .listing): break
        case let (_, .unlisted(why)), let (_, .listingAgain(why)):
            if !saysWhy { views += [PageColumn.spacer(PageColumn.listGap), Banner(.error, title: why.words, command: why.command, action: tryAgain(), mono: mono, look: look)] }
        case (_, .listed([])): views += [PageColumn.spacer(PageColumn.listGap), PageColumn.framed(emptyState(opening: shown.opening), look: look)]
        case let (_, .listed(sessions)):
            list.actionsColumn = narrow ? columns.narrow : columns.wide
            list.returnKeyShown = !narrow
            let entries = fill(sessions, in: workspace.name, over: drew)
            frameView.height = entries.indices.reduce(0.0) { $0 + Double(list.tableView(list, heightOfRow: $1)) }
            views += [PageColumn.spacer(PageColumn.listGap), frameView, PageColumn.spacer(PageColumn.footGap), skeleton.foot]
        }
        skeleton.show(views)
        showKeys()
        needsLayout = true
    }

    /// No shell open: the project page's empty state, its one action New Shell, in flight while it waits.
    private func emptyState(opening: Bool) -> EmptyState {
        let action = SailButton(LocalWords.newShell, kind: .primary, icon: .plus, look: look, target: self, action: #selector(openShell(_:)))
        action.shortcut("t", modifiers: .command, mono: mono)
        action.fly(opening ? Self.opening : nil)
        return EmptyState(icon: .terminal, title: LocalWords.noShells, body: "", actions: [action], look: look, titleFont: titleFont)
    }

    /// Its folder gone: Choose Folder and Remove, and Home neither; while it is `removing`, neither,
    /// and it says Removing; while the folder chosen is looked at (`choosing`), Choose Folder alone.
    private func goneState(_ workspace: LocalWorkspace, choosing: Bool, removing: Bool) -> EmptyState {
        let actions = removing ? [] : workspace.offers.compactMap { offer -> SailButton? in
            switch offer {
            case .chooseFolder:
                let choose = button(offer.words, kind: .primary, action: #selector(chooseFolder(_:)))
                choose.fly(choosing ? Self.choosing : nil)
                return choose
            case .remove: return choosing ? nil : button(offer.words, kind: .secondary, action: #selector(remove(_:)))
            case .newShell, .openSettings: return nil
            }
        }
        return EmptyState(icon: .folder, title: LocalWords.folderNotFound, body: removing ? Self.removing : "", actions: actions, look: look, titleFont: titleFont)
    }

    /// Try Again on the page's one banner saying its shells could not be listed, in flight while they
    /// are listed again.
    private func tryAgain() -> SailButton {
        let again = button(Self.tryAgain, kind: .secondary, size: .small, action: #selector(listAgain(_:)))
        again.fly(shown?.terminals.listingAgain == true ? Self.listing : nil)
        return again
    }

    private func button(_ title: String, kind: ButtonKind, size: ButtonSize = .regular, action: Selector) -> SailButton {
        SailButton(title, kind: kind, size: size, look: look, target: self, action: action)
    }

    @objc private func openSettings(_: Any?) {
        on(.openSettings)
    }

    @objc private func chooseFolder(_: Any?) {
        shown.map { on(.chooseFolder($0.workspace.path)) }
    }

    @objc private func remove(_: Any?) {
        shown.map { on(.remove($0.workspace.path)) }
    }

    @objc private func listAgain(_: Any?) {
        on(.listAgain)
    }

    /// The list's rows for `sessions` of `workspace`, drawn: filled afresh for another workspace, in
    /// another look or at another width; else only the rows that differ from those `drew` drew are
    /// made again (``SailList/apply(_:changed:)``), so a shell starting or ending never takes another
    /// row's Open or ⋯ from under a press.
    private func fill(_ sessions: [LocalSession], in workspace: String, over drew: DrawnShells?) -> [SailList.Entry] {
        let entries: [SailList.Entry] = [.head(LocalWords.shells, count: sessions.count)] + sessions.map { .item(item($0, in: workspace)) }
        let now = DrawnShells(sessions: sessions, workspace: workspace, look: look, narrow: narrow)
        if let drew, drew.workspace == workspace, drew.look == look, drew.narrow == narrow {
            list.apply(entries, changed: Self.changed(from: drew, to: now))
        } else {
            list.entries = entries
        }
        drawnShells = now
        return entries
    }

    /// The ids of the rows `now` draws otherwise than `drew`: a shell whose title or state changed,
    /// and the head when its count changed.
    private static func changed(from drew: DrawnShells, to now: DrawnShells) -> Set<String> {
        let was = Dictionary(drew.sessions.map { ($0.pane, $0) }, uniquingKeysWith: { first, _ in first })
        let rows = now.sessions.filter { session in was[session.pane].map { $0 != session } ?? false }
        let head = drew.sessions.count == now.sessions.count ? nil : SailList.id(.head(LocalWords.shells, count: now.sessions.count))
        return Set(rows.map { rowID($0.pane) } + [head].compactMap(\.self))
    }

    /// The row of the shell in pane `pane`.
    static func rowID(_ pane: PaneID) -> String {
        "\(pane.value)"
    }

    private func item(_ session: LocalSession, in workspace: String) -> SailList.Item {
        let pane = session.pane, title = LocalWords.row(session.title, in: workspace)
        let line = WorkspaceLine(
            title, below: "", cut: .byTruncatingTail, state: session.ended == nil ? .running : .ended, said: LocalWords.state(ended: session.ended), saidWidth: stateColumn, whose: nil,
            ownerTip: nil, narrow: narrow, look: look, mono: mono
        )
        let actions = [
            SailList.Action("Open") { [weak self] in self?.on(.open(pane)) },
            SailList.Action(Self.endSession, key: "w", modifiers: .command, onRow: false) { [weak self] in self?.on(.end(pane)) },
        ]
        return SailList.Item(id: Self.rowID(pane), name: title, voice: Self.said(session, in: workspace).replacingOccurrences(of: " · ", with: ", "), content: line, actions: actions)
    }

    /// The foot's keys, each named only while it acts on the chosen row: a row chosen and the list
    /// holding the keys (``SailList/holdsKeys``), asked again whenever either changes.
    private func showKeys() {
        let working = list.chosen != nil && list.holdsKeys
        guard working != footShows else { return }
        footShows = working
        skeleton.foot(working ? Self.keys : [], look: look, mono: mono)
    }

    /// The keys as the foot names them, as a project's foot does.
    static let keys = [(key: "⏎", words: "Open"), (key: "⌘T", words: "New"), (key: "⌘W", words: LocalWorkspaceView.endSession)]

    private func relook() {
        list.look = look
        frameView.look = look
        for button in [newShell, newShellIcon, more] {
            button.look = look
        }
        skeleton.foot(footShows ? Self.keys : [], look: look, mono: mono)
        redraw()
    }

    /// The widest actions a row shows, Open (with ⏎ when `returnKey`) and ⋯, measured with the gap before them.
    private func actionsColumn(returnKey: Bool) -> Double {
        let open = SailButton("Open", kind: .primary, size: .small, look: look, target: nil, action: nil)
        if returnKey { open.shortcut("\r", mono: mono) }
        return WorkspaceLine.actionsColumn([open, SailButton(icon: .more, label: "More", size: .small, look: look, target: nil, action: nil)])
    }

    /// New Shell, its icon or ⌘T: a shell in this workspace, once its folder's look says it is there;
    /// nothing while it is removed.
    @objc private func openShell(_: Any?) {
        guard let shown, !shown.opening, !shown.removing else { return }
        on(.newShell(shown.workspace.path))
    }
}
