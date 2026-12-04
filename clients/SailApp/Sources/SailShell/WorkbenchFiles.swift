import AppKit
import SailAPI
import SailControls
import SailFiles
import SailLook
import SailTerminal
import SailTerminalWire
import SailWorkbench

/// A workspace tab's files panel (``FilesPanel``): at the tab's trailing edge under the bar, which
/// heads it, beside its terminals and an open file, or over them in a tab too narrow to give the
/// terminals their least room beside its least. Its inner edge drags its width, kept on this Mac,
/// and a double-click there gives it back its own.
/// ⌃⌘S shows and hides it, remembered per workspace on this Mac. A tab of this Mac's shows its
/// workspace's folder, read from this Mac's disk. A folder opened as the root, or walked up to,
/// stays the root of that workspace's panel while the app runs.
extension WorkbenchView {
    static let filesShownKey = "files.shown"
    static let filesWidthKey = "files.width"
    /// The least the terminals keep beside the panel; under it the panel floats over them.
    static let filesBeside = 320.0

    /// The workspace the selected tab's terminals are in.
    var selectedWorkspace: FilesPlace? {
        model.selectedTab.flatMap(workspace(of:))
    }

    /// The workspace whose files `tab` shows, and its bar names: its focused pane's on the runner,
    /// or the workspace of this Mac's holding the folder that pane opened in, as it is now.
    func workspace(of tab: Tab) -> FilesPlace? {
        guard let pane = model.panes[tab.focused] else { return nil }
        switch pane.place {
        case let .workspace(project, name): return .runner(project: project, name: name)
        case .thisMac: return model.localWorkspace(of: pane).map(FilesPlace.local)
        }
    }

    private var filesShown: Set<String> {
        get { Set(defaults.stringArray(forKey: Self.filesShownKey) ?? []) }
        set { defaults.set(newValue.sorted(), forKey: Self.filesShownKey) }
    }

    /// The panel's width as last dragged, between its least and most.
    var filesWidth: Double {
        get { FilesPanel.clamped(defaults.object(forKey: Self.filesWidthKey) as? Double ?? FilesPanel.width.standard) }
        set { defaults.set(FilesPanel.clamped(newValue), forKey: Self.filesWidthKey) }
    }

    /// How wide the panel stands in `view` and whether it floats: beside the terminals as wide as
    /// kept while they keep their least beside it, else over them as wide as kept up to its own
    /// width, the tab allowing.
    func filesSpan(in view: TabView) -> (width: Double, floating: Bool) {
        let tab = Double(view.bounds.width), room = tab - Self.filesBeside
        return room < FilesPanel.width.least ? (min(filesWidth, Self.filesFloatingMost(in: tab)), true) : (min(filesWidth, room), false)
    }

    /// The widest a panel floats in a tab `tab` wide: its own width, so it never covers the whole
    /// tab's terminals.
    private static func filesFloatingMost(in tab: Double) -> Double {
        min(FilesPanel.width.standard, tab)
    }

    /// Whether the selected tab's files panel is shown.
    var filesPanelShown: Bool {
        guard let place = selectedWorkspace else { return false }
        return filesShown.contains(place.key)
    }

    /// ⌃⌘S (the View item or its key) in a workspace's tab: its files panel shown, the tree taking
    /// the keys, or put away, the keys back in the pane; remembered for that workspace.
    @objc func toggleFiles(_: Any?) {
        if let panel = flipFiles() { window?.makeFirstResponder(panel.list) }
    }

    /// The bar's Files: the same, but shown it leaves the keys where they were, in the terminal or
    /// the composer, as a click on a sidebar's toggle does.
    @objc func pressFiles() {
        _ = flipFiles()
    }

    /// The selected tab's files panel shown or put away, remembered for its workspace: the panel
    /// when now shown.
    private func flipFiles() -> FilesPanel? {
        guard let tab = model.selectedTab, let key = workspace(of: tab)?.key, let view = tabViews[tab.id] else { return nil }
        if filesShown.contains(key) { filesShown.remove(key) } else { filesShown.insert(key) }
        apply()
        return filesPanelShown ? view.files : nil
    }

    /// Whether the selected tab's files panel holds the keys: drawing the workbench again leaves them
    /// there, so a change in the terminals never takes them from the tree.
    var filesHoldTheKeys: Bool {
        guard let tab = model.selectedTab, let panel = tabViews[tab.id]?.files, !panel.isHidden,
              let responder = window?.firstResponder as? NSView else { return false }
        return responder.isDescendant(of: panel)
    }

    /// Escape puts away a panel floating over the terminals.
    func dismissFloatingFiles() {
        guard let tab = model.selectedTab, let view = tabViews[tab.id], view.files?.floating == true else { return }
        toggleFiles(nil)
        if let focused { window?.makeFirstResponder(focused.terminal) }
    }

    /// What View ▸ ⌃⌘S says and does in this section now: its title, and why it does nothing when
    /// it does nothing.
    var filesCommand: (title: String, enabled: Bool, reason: String?) {
        guard model.selectedTab != nil, selectedWorkspace != nil else { return ("Show Files", false, "Open a workspace's terminal to see its files.") }
        return (filesPanelShown ? "Hide Files" : "Show Files", true, nil)
    }

    /// Makes each workspace tab's files panel the first time it is to show, and again once the
    /// tab is in another workspace: outside any layout pass, so a pass only places it.
    func prepareFiles() {
        for tab in model.tabs {
            guard let view = tabViews[tab.id], files(of: tab, in: view) == nil, let place = workspace(of: tab), filesShown.contains(place.key) else { continue }
            makeFiles(place, in: view)
        }
    }

    /// `tab`'s files panel while it shows the workspace the tab is in now. One made for another (a
    /// folder added that holds the tab, focus moved across a split of two workspaces, two folders
    /// of one name told apart, a folder chosen in a gone one's place) is put away with its open
    /// file, which only reads, and the new workspace's panel is shown where that one was.
    func files(of tab: Tab, in view: TabView) -> FilesPanel? {
        guard let panel = view.files else { return nil }
        let place = workspace(of: tab)
        if let place, panel.place.shows(place) { return panel }
        if let place, filesShown.contains(panel.place.key) { filesShown.insert(place.key) }
        if let pane = view.filePane {
            pane.removeFromSuperview()
            view.filePane = nil
            view.fileDivider.isHidden = true
        }
        panel.close()
        panel.shadowView.removeFromSuperview()
        panel.edge.removeFromSuperview()
        panel.removeFromSuperview()
        view.files = nil
        return nil
    }

    /// Connects the selected tab's files panel when shown and ends every other's connection, before
    /// the workbench is laid out, so the ticket's round trip runs while the terminals are laid out
    /// narrower beside it.
    /// Only files on screen are followed: the section shown, the window up and not in the Dock.
    /// `away` says the window went (closed or to the Dock, true) or came back (false), and holds.
    func connectFiles(away: Bool? = nil) {
        if let away { filesAway = away }
        let onScreen = !filesAway && !isHidden && window?.isMiniaturized != true
        for tab in model.tabs {
            guard let panel = tabViews[tab.id]?.files else { continue }
            let wanted = tabViews[tab.id]?.filePane != nil || panel.lookingUp || workspace(of: tab).map { filesShown.contains($0.key) } == true
            let shown = onScreen && tab.id == model.selected && wanted
            if shown { panel.open() } else { panel.close() }
        }
    }

    /// Places `tab`'s files panel in `view` at its trailing edge, after the open file's `trailing`
    /// room, and answers the room left to its terminals: frames only, as it runs inside the
    /// workbench's layout. The terminals start at the tab's leading edge; right to left the tab
    /// view's bounds start at the far edge of what stands beside them, so their frames, the
    /// dividers and a drag on them stay in the workbench's own coordinates.
    func placeFiles(of tab: Tab, in view: TabView, trailing: Double = 0) -> CGSize {
        let size = view.bounds.size, rightToLeft = userInterfaceLayoutDirection == .rightToLeft, (width, floating) = filesSpan(in: view)
        let shown = workspace(of: tab).map { filesShown.contains($0.key) } ?? false
        guard shown, let panel = view.files else {
            if let panel = view.files, !panel.isHidden {
                panel.isHidden = true
                panel.shadowView.isHidden = true
                panel.edge.isHidden = true
            }
            if Double(view.bounds.origin.x) != (rightToLeft ? -trailing : 0) { view.setBoundsOrigin(NSPoint(x: rightToLeft ? -trailing : 0, y: 0)) }
            return CGSize(width: max(Double(size.width) - trailing, 0), height: Double(size.height))
        }
        let beside = floating ? 0 : width
        panel.floating = floating
        if panel.isHidden { panel.isHidden = false }
        if panel.edge.isHidden { panel.edge.isHidden = false }
        if panel.shadowView.isHidden == floating { panel.shadowView.isHidden = !floating }
        let shift = rightToLeft ? -(trailing + beside) : 0
        if Double(view.bounds.origin.x) != shift { view.setBoundsOrigin(NSPoint(x: shift, y: 0)) }
        let frame = clear(NSRect(x: rightToLeft ? shift : Double(size.width) - width, y: 0, width: width, height: Double(size.height)), of: tab.id)
        if panel.frame != frame { panel.frame = frame }
        if panel.shadowView.frame != frame { panel.shadowView.frame = frame }
        let inner = rightToLeft ? Double(frame.maxX) : Double(frame.minX), strip = NSRect(x: inner - DividerLine.width / 2, y: 0, width: DividerLine.width, height: Double(size.height))
        if panel.edge.frame != strip { panel.edge.frame = strip }
        panel.edge.onDrag = { [weak self, weak view] delta in
            guard let self, let view else { return }
            dragFiles(by: rightToLeft ? delta : -delta, in: view)
        }
        panel.edge.onReset = { [weak self] in
            self?.filesWidth = FilesPanel.width.standard
            self?.apply()
        }
        return CGSize(width: max(Double(size.width) - trailing - beside, 0), height: Double(size.height))
    }

    /// The panel `delta` wider, as far as its least and most allow and the tab leaves the
    /// terminals and an open file beside it their least.
    private func dragFiles(by delta: Double, in view: TabView) {
        guard let tab = model.tabs.first(where: { tabViews[$0.id] === view }) else { return }
        let (width, floating) = filesSpan(in: view), whole = Double(view.bounds.width)
        let file = filePaneGive(of: tab, in: view, panelWidth: filesBesideWidth(of: tab, in: view)) > 0 ? Self.filePaneLeast + DividerLine.width : 0
        filesWidth = min(width + delta, floating ? Self.filesFloatingMost(in: whole) : whole - Self.filesBeside - file)
        apply()
    }

    /// How wide the files panel stands beside the terminals in `tab`: none when hidden or floating.
    func filesBesideWidth(of tab: Tab, in view: TabView) -> Double {
        guard let place = workspace(of: tab), filesShown.contains(place.key), view.files != nil else { return 0 }
        let (width, floating) = filesSpan(in: view)
        return floating ? 0 : width
    }

    /// Up One Level in the panel's head: the selected tab's tree rooted at its root's folder.
    @objc func filesUp() {
        guard let tab = model.selectedTab, let panel = tabViews[tab.id]?.files, let up = panel.tree.up else { return }
        panel.reroot(up)
    }

    @discardableResult
    func makeFiles(_ place: FilesPlace, in view: TabView) -> FilesPanel {
        let panel: FilesPanel
        switch place {
        case let .runner(project, name):
            let tickets = signedIn().map { SignedInTickets(for: $0.handle, current: signedIn) }
            panel = FilesPanel(project: project, workspace: name, root: filesRoots[place.key], tickets: tickets, look: look, mono: labels, titleFont: titles, reconnectWait: reconnectWait)
        case let .local(workspace):
            panel = FilesPanel(local: workspace, root: filesRoots[place.key], home: locals.home, look: look, mono: labels, titleFont: titles)
        }
        panel.onRoot = { [weak self] root in
            self?.filesRoots[place.key] = root
            self?.showBar()
        }
        panel.onUpOff = { [weak self] in self?.showBar() }
        panel.onStart = { [weak self] project, name in await self?.startWorkspace(project, name) }
        panel.pasteInTerminal = { [weak self, weak view] in
            guard let self, let view, let tab = model.tabs.first(where: { self.tabViews[$0.id] === view }), let terminal = panes[tab.focused]?.terminal,
                  terminal.link != nil else { return nil }
            return { [weak self, weak terminal] text in
                guard let terminal else { return }
                terminal.paste(text: text)
                self?.window?.makeFirstResponder(terminal)
            }
        }
        panel.onDismiss = { [weak self] in self?.dismissFloatingFiles() }
        panel.onDrop = { [weak self, weak view] request in
            guard let self, let view, let tab = model.tabs.first(where: { self.tabViews[$0.id] === view }) else { return }
            drops(of: tab.id).add(request)
        }
        panel.onDownload = { [weak self, weak view] paths in
            guard let self, let view, let tab = model.tabs.first(where: { self.tabViews[$0.id] === view }), case let .runner(project, name) = panel.place else { return }
            drops(of: tab.id).download(DownloadRequest(project: project, workspace: name, paths: paths, folder: downloadsFolder))
        }
        panel.onShowInFinder = { [weak self] in self?.showInFinder($0) }
        panel.onOpenFile = { [weak self, weak view] path, entry in
            if let view { self?.openFile(path, entry, in: view) }
        }
        panel.isHidden = true
        panel.edge.isHidden = true
        panel.userInterfaceLayoutDirection = userInterfaceLayoutDirection
        view.addSubview(panel.shadowView)
        view.addSubview(panel)
        view.addSubview(panel.edge)
        view.files = panel
        return panel
    }
}

/// Where a tab's files are: a workspace's on the runner, or a workspace of this Mac's folder.
enum FilesPlace: Equatable {
    case runner(project: String, name: String)
    case local(LocalWorkspace)

    var isLocal: Bool {
        if case .local = self { true } else { false }
    }

    /// What it is remembered by on this Mac: the project and the workspace's name, or the folder,
    /// which starts with "/" as no project's name does.
    var key: String {
        switch self {
        case let .runner(project, name): "\(project)/\(name)"
        case let .local(workspace): workspace.path
        }
    }

    /// Whether a panel made for this place shows `other` as it is: the same workspace by the same
    /// name, whether or not its folder is there now.
    func shows(_ other: FilesPlace) -> Bool {
        switch (self, other) {
        case let (.local(made), .local(now)): made.path == now.path && made.name == now.name
        default: self == other
        }
    }
}

/// What the drive reads of the selected tab's files panel: its views, its line and rows, and when
/// it last heard a listing and a change and drew a row, on the main thread's media clock.
package struct FilesShown {
    /// The strip over its inner edge that drags its width.
    package let edge: NSView
    package let list: SailList
    package let scroll: NSScrollView
    package let button: NSButton
    package let words: String?
    package let rows: [FileTree.Row]
    package let new: Set<String>
    package let listingHeard: (path: String, at: Double)?
    package let changeHeard: [String: Double]
    package let openedAt: Double?
    package let admittedAt: Double?
    package let lastDrawn: (at: Double, path: String, new: Bool)
    /// When each entry was first drawn marked new.
    package let newDrawn: [String: Double]
    /// Tree rows drawn and their names built, in all.
    package let draws: Int
    package let namesBuilt: Int
    /// The main thread's own CPU in tree rows' draws, in all and the most one took, in ns.
    package let drawCPU: (total: UInt64, most: UInt64)
}

extension WorkbenchView {
    /// Whether the tree rows count their drawing, and the lists their making, for the drive: off in
    /// the app.
    package static var filesMeasuring: Bool {
        get { TreeRowCell.measuring }
        set {
            TreeRowCell.measuring = newValue
            SailList.measuring = newValue
            PanePhases.measuring = newValue
        }
    }

    package var filesOnScreen: FilesShown? {
        guard let tab = model.selectedTab, let panel = tabViews[tab.id]?.files, !panel.isHidden else { return nil }
        return FilesShown(
            edge: panel.edge, list: panel.list, scroll: panel.scroll, button: panel.line.button, words: panel.shownLine?.words, rows: panel.tree.rows, new: Set(panel.shownNew.map(\.key)),
            listingHeard: panel.listingHeard, changeHeard: panel.changeHeard, openedAt: panel.openedAt, admittedAt: panel.admittedAt, lastDrawn: TreeRowCell.lastDrawn, newDrawn: TreeRowCell.newDrawn,
            draws: TreeRowCell.draws, namesBuilt: TreeRowCell.namesBuilt, drawCPU: TreeRowCell.drawCPU
        )
    }
}

/// What the drive does in the selected tab's files panel as a person would: a row's action as its
/// menu item runs it, a name typed and ⏎, rows dropped as a drag drops them, the delete question
/// answered; and what it reads back.
extension WorkbenchView {
    private var shownFiles: FilesPanel? {
        model.selectedTab.flatMap { tabViews[$0.id]?.files }.flatMap { $0.isHidden ? nil : $0 }
    }

    /// The row whose path under the root is `name`, else the first row named so: a name moved out
    /// of a folder is found where it is now, not where its folder's listing still has it.
    private func filesPath(named name: String) -> FileName? {
        guard let tree = shownFiles?.tree else { return nil }
        let rows = tree.rows.filter { $0.kind != .note }, exact = FileName(tree.root.shown + "/" + name)
        return rows.first { $0.path == exact }?.path ?? rows.first { $0.name == name }?.path
    }

    /// The tree's list and row `name`'s id in it, for a step that clicks the row as a person does.
    package func filesRow(named name: String) -> (list: SailList, id: String)? {
        guard let panel = shownFiles, let path = filesPath(named: name) else { return nil }
        return (panel.list, path.key)
    }

    /// Whether the open name field holds the keys; false with no field open.
    package var filesNameHoldsKeys: Bool {
        shownFiles?.nameRow?.holdsKeys == true
    }

    /// The open name field's box, where a person clicks to type in it; nil with no field open.
    package var filesNameBox: NSView? {
        shownFiles?.nameRow?.field.field
    }

    /// Row `name`'s action `title`, run as its menu item runs it; false with no such row or action,
    /// or one that cannot be done now.
    package func filesAct(_ title: String, on name: String) -> Bool {
        guard let panel = shownFiles, let path = filesPath(named: name), let action = panel.rowActions(path).first(where: { $0.title == title }), action.enabled() else {
            return false
        }
        action.run()
        return true
    }

    /// The rows of these names chosen together; false when one is not shown.
    package func filesChoose(_ names: [String]) -> Bool {
        guard let panel = shownFiles else { return false }
        let rows = names.compactMap { name in filesPath(named: name).flatMap { path in panel.tree.rows.firstIndex { $0.path == path } } }
        guard rows.count == names.count else { return false }
        panel.list.selectRowIndexes(IndexSet(rows), byExtendingSelection: false)
        return true
    }

    /// `name` typed into the open name field, and ⏎; false with no field open.
    package func filesName(_ name: String) -> Bool {
        guard let field = shownFiles?.nameRow else { return false }
        field.field.field.stringValue = name
        field.onCommit()
        return true
    }

    /// The open name field's sentence ("" with none said), nil with no field open.
    package var filesNameSays: String? {
        shownFiles?.naming.map { $0.refusal ?? "" }
    }

    /// Rows `names` dropped into folder `into` ("" the root), as a drag within the tree drops them.
    package func filesDrop(_ names: [String], into: String) -> Bool {
        guard let panel = shownFiles else { return false }
        let paths = names.compactMap(filesPath(named:))
        guard paths.count == names.count, into.isEmpty || filesPath(named: into) != nil else { return false }
        panel.drop(paths.map(\.key), into: into.isEmpty ? "" : filesPath(named: into)?.key ?? "")
        return true
    }

    /// Files of this Mac at `paths` dropped on row `name` ("" past the rows), as a drag from Finder
    /// drops them.
    package func filesDrop(files paths: [String], on name: String) -> Bool {
        guard let panel = shownFiles, let into = panel.landing(name.isEmpty ? nil : filesPath(named: name)?.key) else { return false }
        panel.drop(files: paths, into: into)
        return true
    }

    /// Row `name` drawn as the row a drag over it would drop into; "" draws none so.
    package func filesTarget(_ name: String) -> Bool {
        guard let panel = shownFiles else { return false }
        panel.list.enumerateAvailableRowViews { row, _ in row.isTargetForDropOperation = false }
        guard !name.isEmpty else { return true }
        guard let path = filesPath(named: name), let index = panel.tree.rows.firstIndex(where: { $0.path == path }),
              let row = panel.list.rowView(atRow: index, makeIfNecessary: false) else { return false }
        row.isTargetForDropOperation = true
        row.needsDisplay = true
        return true
    }

    /// The pointer held over row `name`, the row drawn as under it; "" gives the pointer back.
    package func filesHover(_ name: String) -> Bool {
        guard let panel = shownFiles else { return false }
        let path = filesPath(named: name)
        guard name.isEmpty || path != nil else { return false }
        panel.list.point(at: path?.key)
        return true
    }

    /// Whether row `name`'s ⋯ is shown whole.
    package func filesActionsShown(_ name: String) -> Bool {
        guard let panel = shownFiles, let path = filesPath(named: name) else { return false }
        return panel.list.actionsShown(path.key)
    }

    /// Row `name`'s context menu, as a right-click asks it, and where it pops up.
    package func filesMenu(_ name: String) -> (menu: NSMenu, row: NSView)? {
        guard let panel = shownFiles, let path = filesPath(named: name), let index = panel.tree.rows.firstIndex(where: { $0.path == path }),
              let row = panel.list.rowView(atRow: index, makeIfNecessary: true), let event = NSEvent.mouseEvent(
                  with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window?.windowNumber ?? 0, context: nil, eventNumber: 0,
                  clickCount: 1, pressure: 1
              ), let menu = row.menu(for: event) else { return nil }
        return (menu, row)
    }

    /// The panel's question's title while it asks: Delete's, or a drop's whose names are taken.
    package var filesQuestion: String? {
        shownFiles?.question?.title.stringValue
    }

    /// The panel's question answered by its button titled `title`.
    package func filesAnswer(_ title: String) -> Bool {
        guard let question = shownFiles?.question, let button = [question.confirm, question.cancel].first(where: { $0.title == title }) else { return false }
        button.performClick(nil)
        return true
    }
}
