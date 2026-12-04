import AppKit
import SailAPI
import SailControls
import SailLook
import SailWorkbench

/// The app's one left panel, as the approved navigation draws it, with the Workspaces section's
/// projects: a 46 pt header with the section's title over a hairline, then two groups to its
/// bottom edge: this Mac's, headed by its name with Add Workspace at its end, holding its workspaces
/// (Home first, each its glyph, its name, Not found while its folder is gone, its name and glyph
/// then in the tertiary ink, its + for New Shell, in flight beside Removing while it is removed,
/// and its right-click menu), and the control plane's projects under its host, as the panel's
/// project rows (disclosure, tile, name, its template's state when not ready).
/// An open project lists the person's own workspaces under it, 14 pt in, each with its state square
/// and its + for New Session (the row's under the pointer, else the chosen row's); then one quiet
/// row counting other people's, and a quiet line where its workspaces could not be listed. → opens
/// a project or goes to its first row, ← shuts it or goes to the project a row is under, Return
/// opens a workspace. Who is signed in and where is the user menu's to say. With no project it says
/// so under the control plane's head; before any is listed it shows skeleton rows there, and, when
/// none could be, why, with Try Again.
/// It is 236 pt by default; its trailing edge drags it between 200 and 360 pt, remembered on this Mac.
@MainActor
package final class LeftPanel: NSView {
    static let width = (standard: 236.0, least: 200.0, most: 360.0), header = Look.Size.bar
    /// The strip at its trailing edge that drags it, and the scroller's room there: its rows' margin.
    static let edge = RowStyle.sidebar.margin
    static let remembered = "leftPanel.width"

    /// A project chosen, or a workspace of this Mac's by its folder; also a project's row of other
    /// people's workspaces.
    var onChoose: @MainActor (String) -> Void = { _ in }
    /// Add Workspace, on this Mac's head at its end.
    var onAddWorkspace: @MainActor () -> Void = {}
    /// What a person does on a row of this Mac's: its + or its menu.
    var onLocal: @MainActor (LocalWorkspaceView.Act) -> Void = { _ in }
    /// This Mac's group: its name, and its workspaces, Home first.
    var local: (name: String, workspaces: [LocalWorkspace]) = (LocalWords.thisMac, [])
    /// This Mac's workspaces, by folder, removed from Sail while their shells end.
    var removing: Set<String> = []
    /// This Mac's workspace, by folder, moved to a folder chosen still looked at.
    var choosing: String?
    /// The person's own workspace (second) of a project (first) chosen.
    var onChooseRow: @MainActor (String, String) -> Void = { _, _ in }
    /// A project opened or shut.
    var onToggle: @MainActor (String) -> Void = { _ in }
    /// A workspace's + pressed.
    var onNewSession: @MainActor (String, String) -> Void = { _, _ in }
    /// Return on a workspace's row.
    var onOpen: @MainActor (String, String) -> Void = { _, _ in }
    /// Create Project, on the control plane's head at its end.
    var onCreate: @MainActor () -> Void = {}
    /// Try Again under the control plane's head, which could list no project.
    var onTryAgain: @MainActor () -> Void = {}
    /// Its look; a change redraws its words and rows in it.
    var look: Look {
        didSet { relook() }
    }

    package let list: SailList
    /// The projects scroll here, between the header and the bottom edge; its scroller sits clear of the
    /// drag edge, so a reach for the thumb never resizes the panel.
    package let scroll: QuietScrollView
    let heading = NSTextField(labelWithString: "Workspaces")
    /// "No projects yet." or "No project is open to you yet.", with none listed, or why none could be.
    let emptyLine = NSTextField(labelWithString: "")
    /// Under the empty line while no project could be listed and a workspace of this Mac's is shown, where
    /// no card offers its own: the projects asked again.
    package let tryAgain: SailButton
    /// Create Project, a quiet + at the end of the control plane's head, shown under the pointer,
    /// offered to those who may create and build a project once projects are listed.
    package let createProject: SailButton
    /// Add Workspace, a quiet + at the end of this Mac's head, shown under the pointer and while
    /// in flight, a folder chosen being looked at.
    package let addWorkspace: SailButton
    /// Skeleton rows, each a tile and a name, before any project is listed.
    private let skeletons: [(tile: Skeleton, name: Skeleton)]
    private let mono: LabelFont
    private(set) var widthConstraint: NSLayoutConstraint!
    private var projects: [WorkspacesModel.Project] = []
    private var headed: String?
    /// This Mac's group as drawn.
    private var drawnLocal: (name: String, workspaces: [LocalWorkspace])?
    private var drawnRemoving: Set<String> = []
    private var drawnChoosing: String?
    /// Create Project is on the control plane's head as drawn.
    private var offered = false
    /// The names are drawn in the secondary ink: what is shown failed to refresh.
    private var stale = false
    /// What it last showed, drawn again in a new look.
    private var shown: WorkspacesModel.Panel?
    /// What each row is, by its id, as it is drawn: a row whose kind changed is made again, and only
    /// it, this Mac's as the control plane's.
    private var kinds: [String: Kind] = [:]
    /// Its rows are being drawn from the model: a choice made so is the model's, told no one.
    private var drawing = false
    /// The row whose + opened New Session, its + drawn pressed while that is open.
    var opened: String? {
        didSet {
            guard opened != oldValue else { return }
            for id in [oldValue, opened].compactMap({ $0 }) { cell(id)?.held = id == opened }
        }
    }

    private enum Kind: Equatable {
        /// A project's row: its name, its template's mark, its disclosure (nil for none), and whether it is open.
        case project(String, mark: WorkspacesModel.Mark?, disclosure: Bool?, expanded: Bool)
        case workspace(String, WorkspacesModel.Workspace)
        /// A quiet row under a project, in its words: other people's, which chooses the project; or a note.
        case others(String, String)
        case note(String, String)
        /// This Mac's workspace: whether it is being removed, and whether its folder chosen is looked at.
        case local(LocalWorkspace, removing: Bool, choosing: Bool)
    }

    init(look: Look, mono: LabelFont) {
        self.look = look
        self.mono = mono
        list = SailList(rowStyle: .sidebar, look: look, mono: mono)
        scroll = QuietScrollView(look: look)
        skeletons = [70.0, 52, 88, 60, 74].map { (tile: Skeleton(width: TilePaint.side, height: TilePaint.side, look: look), name: Skeleton(width: $0, look: look)) }
        tryAgain = SailButton("Try Again", kind: .quiet, size: .small, look: look, target: nil, action: nil)
        createProject = SailButton(icon: .plus, label: "Create Project", kind: .quiet, size: .row, look: look, target: nil, action: nil)
        addWorkspace = SailButton(icon: .plus, label: LocalWords.addWorkspace, kind: .quiet, size: .row, look: look, target: nil, action: nil)
        super.init(frame: .zero)
        addWorkspace.target = self
        addWorkspace.action = #selector(add(_:))
        createProject.target = self
        createProject.action = #selector(create(_:))
        emptyLine.isHidden = true
        emptyLine.font = .interface(.small)
        emptyLine.textColor = NSColor(look.textTertiary)
        addSubview(emptyLine)
        tryAgain.isHidden = true
        tryAgain.target = self
        tryAgain.action = #selector(askAgain(_:))
        addSubview(tryAgain)
        for (tile, name) in skeletons {
            tile.isHidden = true
            name.isHidden = true
            addSubview(tile)
            addSubview(name)
        }
        heading.font = .interface(.body.weighted(.semibold))
        heading.textColor = NSColor(look.text)
        heading.translatesAutoresizingMaskIntoConstraints = false
        addSubview(heading)
        scroll.documentView = list
        scroll.scrollerInsets.right = Self.edge
        list.actionsColumn = Self.trackRoom
        addSubview(scroll)
        let width = UserDefaults.standard.object(forKey: Self.remembered) as? Double ?? Self.width.standard
        widthConstraint = widthAnchor.constraint(equalToConstant: Self.clamped(width))
        NSLayoutConstraint.activate([
            widthConstraint, heading.leadingAnchor.constraint(equalTo: leadingAnchor, constant: RowStyle.sidebarHead),
            heading.centerYAnchor.constraint(equalTo: topAnchor, constant: Self.header / 2),
        ])
        list.onChoose = { [weak self] id in if let id { self?.chose(id) } }
        list.onKey = { [weak self] event in self?.key(event) ?? false }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override public var isFlipped: Bool {
        true
    }

    /// What a project row keeps clear at its end, past its 6 pt inset, so its words never sit under
    /// the scroller's track, which runs to the drag edge.
    static let trackRoom = ScrollerStyle.track + edge - RowStyle.sidebar.margin - RowStyle.sidebar.trailing

    static func clamped(_ width: Double) -> Double {
        min(max(width, Self.width.least), Self.width.most)
    }

    private func relook() {
        heading.textColor = NSColor(look.text)
        scroll.look = look
        tryAgain.look = look
        createProject.look = look
        addWorkspace.look = look
        for (tile, name) in skeletons {
            tile.look = look
            name.look = look
        }
        emptyLine.textColor = NSColor(look.textTertiary)
        if let shown, drawnLocal != nil {
            list.recolour(rows(shown), look: look)
        } else {
            list.look = look
        }
        needsDisplay = true
    }

    /// `panel`'s rows as made in the look now: this Mac's group, the control plane's head, its
    /// projects.
    private func rows(_ panel: WorkspacesModel.Panel) -> [SailList.Entry] {
        kinds = [:]
        return localEntries + [.head(panel.controlPlane, count: nil, icon: .cloud, action: panel.creates ? createProject : nil)] + panel.projects.flatMap(entries)
    }

    /// Shows `panel`: this Mac's group, then the control plane's projects, its chosen one chosen;
    /// before they are listed, skeleton rows in their place, or why none could be with Try Again.
    /// Only rows that changed are made again (a folder added, removed, gone or back included), so a
    /// press on another row's control goes on; the rows are filled afresh only with the control
    /// plane's head changed, and in a new look they are recoloured where they stand. Its scroll view, as tall as the rows up to the room it has,
    /// is sized to new rows at once, not at the window's next layout pass, so a scroll before that
    /// pass reaches their end.
    func render(_ panel: WorkspacesModel.Panel) {
        shown = panel
        let failed = !panel.listed && panel.emptyLine != nil
        loading(!panel.listed && !failed)
        tryAgain.isHidden = !panel.tryAgain || panel.chosen.map(WorkspacesModel.isLocal) != true
        emptyLine.isHidden = panel.emptyLine == nil
        emptyLine.stringValue = panel.emptyLine ?? ""
        let was = list.chosen
        drawing = true
        defer { drawing = false }
        let head = panel.stale != stale || panel.controlPlane != headed || panel.creates != offered || drawnLocal == nil
        if head || panel.projects != projects || drawnLocal.map({ $0 != local }) ?? true || drawnRemoving != removing || drawnChoosing != choosing {
            projects = panel.projects
            stale = panel.stale
            headed = panel.controlPlane
            offered = panel.creates
            drawnLocal = local
            drawnRemoving = removing
            drawnChoosing = choosing
            let before = kinds
            let entries = rows(panel)
            if head {
                list.entries = entries
            } else {
                list.apply(entries, changed: Set(kinds.filter { id, kind in before[id].map { $0 != kind } ?? false }.keys))
            }
            needsLayout = true
            layoutSubtreeIfNeeded()
        }
        let chosen = chosenID(panel)
        if list.chosen != chosen {
            if was == chosen { list.select(chosen) } else { list.choose(chosen) }
        }
        needsLayout = true
    }

    /// The row chosen: the person's own workspace chosen while its project is open, else the project.
    private func chosenID(_ panel: WorkspacesModel.Panel) -> String? {
        guard let project = panel.chosen, let row = panel.chosenRow, panel.projects.first(where: { $0.name == project })?.expanded == true else { return panel.chosen }
        return Self.id(project, row)
    }

    /// A workspace's row id: its project's name and its own, which hold no slash.
    package static func id(_ project: String, _ workspace: String) -> String {
        project + "/" + workspace
    }

    /// The person chose row `id`: what it is, told on.
    private func chose(_ id: String) {
        guard !drawing else { return }
        switch kinds[id] {
        case let .workspace(project, workspace)?: onChooseRow(project, workspace.name)
        case let .others(project, _)?: onChoose(project)
        case .note?: break
        case .local?, .project?, nil: onChoose(id)
        }
    }

    @objc private func askAgain(_: Any?) {
        onTryAgain()
    }

    @objc private func create(_: Any?) {
        onCreate()
    }

    @objc private func add(_: Any?) {
        onAddWorkspace()
    }

    private func loading(_ loading: Bool) {
        for (tile, name) in skeletons {
            tile.isHidden = !loading
            name.isHidden = !loading
        }
        needsLayout = true
    }

    /// This Mac's head, its name cut at its end where long, with Add Workspace; then a row per
    /// workspace, by its folder, which no project's name starts as.
    private var localEntries: [SailList.Entry] {
        [.head(local.name, count: nil, icon: .laptop, action: addWorkspace, cut: .byTruncatingTail)] + local.workspaces.map { .item(row($0)) }
    }

    /// A workspace of this Mac's: its glyph and name, Not found while its folder is gone (glyph and
    /// name then quiet), else its + for New Shell; while it is removed, Removing in its note and its
    /// + in flight, whatever else it says; its right-click menu as its page's ⋯. Its cell is made when
    /// its row is, as a project's is, its + held or in flight as the panel is then.
    private func row(_ workspace: LocalWorkspace) -> SailList.Item {
        let path = workspace.path, leaving = removing.contains(path), look = look, mono = mono
        kinds[path] = .local(workspace, removing: leaving, choosing: choosing == path)
        let plus = workspace.offers.contains(.newShell) || leaving ? LocalWords.newShell : nil, note = leaving ? LocalWorkspaceView.removing : workspace.rowNote
        let onPlus: @MainActor () -> Void = { [weak self] in self?.onLocal(.newShell(path)) }
        let pressed: @MainActor () -> (held: Bool, asking: String?) = { [weak self] in
            (self?.opened == path, leaving ? LocalWorkspaceView.removing : self?.openingShell == path ? LocalWorkspaceView.opening : nil)
        }
        let voice = ([workspace.name] + [note].compactMap(\.self)).joined(separator: ", ")
        return SailList.Item(id: path, name: workspace.name, voice: voice, content: {
            let lead = SidebarRowCell.Lead.glyph(workspace.isHome ? .house : .folder, quiet: workspace.presence == .notFound)
            let cell = SidebarRowCell(workspace.name, lead: lead, note: note, plus: plus, look: look, mono: mono, onPlus: onPlus)
            let now = pressed()
            cell.held = now.held
            cell.asking = now.asking
            return cell
        }(), actions: LocalWorkspaceView.menu(workspace, busy: leaving || choosing == path) { [weak self] act in self?.onLocal(act) })
    }

    /// The workspace of this Mac's whose New Shell waits on its folder's look: its + in flight.
    var openingShell: String? {
        didSet {
            guard openingShell != oldValue else { return }
            for path in [oldValue, openingShell].compactMap({ $0 }) where !removing.contains(path) { cell(path)?.asking = path == openingShell ? LocalWorkspaceView.opening : nil }
        }
    }

    /// A project's rows: its own, then, while it is open, what it holds.
    private func entries(_ project: WorkspacesModel.Project) -> [SailList.Entry] {
        let open: Bool? = project.holds?.empty == true ? nil : project.expanded
        kinds[project.name] = .project(project.name, mark: project.mark, disclosure: open, expanded: project.expanded)
        var rows = [row(project, open: open)]
        if project.expanded, let holds = project.holds {
            rows += holds.yours.map { row($0, in: project.name) }
            if let others = holds.othersSaid { rows.append(quiet(others, id: project.name + "\u{0}others", kind: .others(project.name, others))) }
            if let failed = holds.failed { rows.append(quiet(failed, id: project.name + "\u{0}failed", kind: .note(project.name, failed))) }
        }
        return rows.map { .item($0) }
    }

    /// A project's row: its disclosure (`open`, nil for none, where it holds nothing), its tile, its
    /// name and its template's state in words while not ready; VoiceOver reads both.
    private func row(_ project: WorkspacesModel.Project, open: Bool?) -> SailList.Item {
        let template = Self.template(project.mark), look = look, mono = mono, stale = stale, name = project.name
        let voice = template.map { "\(project.name), \($0.label.lowercased())" } ?? project.name
        return SailList.Item(id: name, name: name, voice: voice, content: {
            let cell = SidebarRowCell(name, disclosure: open, template: template, look: look, mono: mono, onDisclose: { [weak self] in self?.onToggle(name) })
            cell.stale = stale
            return cell
        }())
    }

    /// One of the person's own workspaces under `project`: its state square, its name, its state in
    /// a word while it is not running, its + in the word's place, in flight while what starts in it
    /// is asked.
    private func row(_ workspace: WorkspacesModel.Workspace, in project: String) -> SailList.Item {
        let id = Self.id(project, workspace.name), look = look, mono = mono, state = RunState.of(workspace.state, busy: workspace.busy)
        kinds[id] = .workspace(project, workspace)
        let cell = SidebarRowCell(
            workspace.name, lead: .state(state), indent: RowStyle.indent, plus: workspace.newSession ? NewSessionWords.newSession : nil, look: look, mono: mono,
            onPlus: { [weak self] in self?.onNewSession(project, workspace.name) }
        )
        cell.held = id == opened
        cell.asking = workspace.askingAgents ? NewSessionWords.asking : nil
        return SailList.Item(id: id, name: workspace.name, voice: "\(workspace.name), \(state.label.lowercased())", content: cell)
    }

    /// A quiet row under a project: other people's workspaces counted, shut, which chooses the
    /// project; or why its workspaces are not listed, which cannot be chosen.
    private func quiet(_ words: String, id: String, kind: Kind) -> SailList.Item {
        let look = look, mono = mono, note: Bool = if case .note = kind { true } else { false }
        kinds[id] = kind
        return SailList.Item(
            id: id, name: words, voice: words, content: SidebarRowCell(words, lead: .words, indent: RowStyle.indent, disclosure: note ? nil : false, look: look, mono: mono),
            inert: note
        )
    }

    /// → opens a shut project or goes to its first row; ← shuts an open one or goes to the project a
    /// row is under; Return opens a workspace as its page's row does. Right to left the arrows swap.
    private func key(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .option, .control]).isEmpty, let id = list.chosen, let kind = kinds[id] else { return false }
        let rightToLeft = userInterfaceLayoutDirection == .rightToLeft
        let inward: UInt16 = rightToLeft ? 123 : 124, outward: UInt16 = rightToLeft ? 124 : 123
        switch (event.keyCode, kind) {
        case (inward, .project(let name, _, _, let expanded)):
            if !expanded { onToggle(name) } else if let first = next(after: id), kinds[first].map(Self.isUnder) == true { list.choose(first) }
            return true
        case (outward, .project(let name, _, _, true)):
            onToggle(name)
            return true
        case (outward, .workspace(let project, _)), (outward, .others(let project, _)):
            list.choose(project)
            return true
        case (36, .workspace(let project, let workspace)), (76, .workspace(let project, let workspace)):
            if workspace.primary != nil { onOpen(project, workspace.name) }
            return true
        default:
            return false
        }
    }

    /// The id of the row after `id`'s, nil at the end.
    private func next(after id: String) -> String? {
        let ids = list.entries.compactMap { entry -> String? in if case let .item(item) = entry { item.id } else { nil } }
        return ids.firstIndex(of: id).flatMap { ids.indices.contains($0 + 1) ? ids[$0 + 1] : nil }
    }

    /// A row under a project that can be chosen.
    private static func isUnder(_ kind: Kind) -> Bool {
        switch kind {
        case .workspace, .others: true
        case .project, .note, .local: false
        }
    }

    /// Where row `workspace` of `project` is in the window, nil while it is not shown.
    package func rowFrame(_ project: String, _ workspace: String) -> NSRect? {
        let id = Self.id(project, workspace)
        guard let row = list.entries.firstIndex(where: { if case let .item(item) = $0 { item.id == id } else { false } }) else { return nil }
        return list.convert(list.rect(ofRow: row), to: nil)
    }

    /// Add Workspace's + in flight under `word` while the folder chosen is added, shown so wherever
    /// the pointer is; nil, at rest, shown again only under the pointer.
    func adding(_ word: String?) {
        addWorkspace.fly(word)
        (addWorkspace.superview as? HeadCell)?.showAction()
    }

    /// Row `workspace`'s + of `project` while it shows: what opened its panel, which a click on toggles.
    package func plus(_ project: String, _ workspace: String) -> NSView? {
        cell(Self.id(project, workspace))?.plus.flatMap { $0.isHiddenOrHasHiddenAncestor ? nil : $0 }
    }

    /// Row `id`'s content while its row is made.
    private func cell(_ id: String) -> SidebarRowCell? {
        guard let row = list.entries.firstIndex(where: { if case let .item(item) = $0 { item.id == id } else { false } }),
              let cell = list.rowView(atRow: row, makeIfNecessary: false)?.view(atColumn: 0) as? NSView
        else { return nil }
        return Self.cells(in: cell).first
    }

    private static func cells(in view: NSView) -> [SidebarRowCell] {
        if let cell = view as? SidebarRowCell { return [cell] }
        return view.subviews.flatMap(cells)
    }

    static func template(_ mark: WorkspacesModel.Mark?) -> RunState? {
        switch mark {
        case .noTemplate: .noTemplate
        case .building: .building
        case .buildFailed: .buildFailed
        case nil: nil
        }
    }

    override public func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        let top = Self.header + Look.Space.xs
        let rows = Double(list.rect(ofRow: max(list.numberOfRows - 1, 0)).maxY)
        scroll.frame = NSRect(x: 0, y: top, width: Double(bounds.width) - Look.hairline, height: min(rows, max(Double(bounds.height) - top, 0)))
        list.frame = NSRect(x: 0, y: 0, width: Double(scroll.contentSize.width), height: rows)
        let under = top + rows
        emptyLine.frame = NSRect(x: RowStyle.sidebarHead, y: under + Look.Space.s, width: max(Double(bounds.width) - 2 * RowStyle.sidebarHead, 0), height: Double(emptyLine.intrinsicContentSize.height))
        let button = tryAgain.intrinsicContentSize, leftToRight = userInterfaceLayoutDirection != .rightToLeft
        let buttonX = leftToRight ? RowStyle.sidebarHead : Double(bounds.width) - RowStyle.sidebarHead - Double(button.width)
        tryAgain.frame = tryAgain.frame(forAlignmentRect: NSRect(x: buttonX, y: Double(emptyLine.frame.maxY) + Look.Space.s, width: Double(button.width), height: Double(button.height)))
        for (index, (tile, name)) in skeletons.enumerated() {
            let middle = under + (Double(index) + 0.5) * RowStyle.sidebar.height, bar = name.intrinsicContentSize
            tile.frame = NSRect(x: Self.tileX, y: middle - TilePaint.side / 2, width: TilePaint.side, height: TilePaint.side)
            name.frame = NSRect(x: Self.tileX + TilePaint.side + RowStyle.gap, y: middle - Double(bar.height) / 2, width: Double(bar.width), height: Double(bar.height))
        }
    }

    /// Where a project row's tile starts (the sidebar row's inset and its disclosure's 12 pt slot).
    static let tileX = RowStyle.sidebar.margin + RowStyle.sidebar.leading + RowStyle.disclosure + RowStyle.gap

    override public func draw(_: NSRect) {
        NSColor(Tint(look.surface)).setFill()
        bounds.fill()
        NSColor(look.separator).setFill()
        NSRect(x: 0, y: Self.header, width: Double(bounds.width), height: Look.hairline).fill()
        NSRect(x: Double(bounds.width) - Look.hairline, y: 0, width: Look.hairline, height: Double(bounds.height)).fill()
    }

    // MARK: The edge

    /// The drag edge takes the mouse over the rows too: the list runs to the panel's edge.
    override public func hitTest(_ point: NSPoint) -> NSView? {
        guard let superview, !isHidden else { return super.hitTest(point) }
        let at = convert(point, from: superview)
        return bounds.contains(at) && Double(at.x) >= Double(bounds.width) - Self.edge ? self : super.hitTest(point)
    }

    override public func resetCursorRects() {
        addCursorRect(NSRect(x: Double(bounds.width) - Self.edge, y: 0, width: Self.edge, height: Double(bounds.height)), cursor: .resizeLeftRight)
    }

    override public func mouseDown(with event: NSEvent) {
        let at = convert(event.locationInWindow, from: nil)
        guard Double(at.x) >= Double(bounds.width) - Self.edge else { return super.mouseDown(with: event) }
        let start = Double(event.locationInWindow.x), from = Double(widthConstraint.constant)
        while let next = window?.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]), next.type == .leftMouseDragged {
            resize(to: from + Double(next.locationInWindow.x) - start)
        }
        UserDefaults.standard.set(Double(widthConstraint.constant), forKey: Self.remembered)
    }

    /// The panel `width` wide, kept between its least and most.
    func resize(to width: Double) {
        widthConstraint.constant = Self.clamped(width)
    }
}
