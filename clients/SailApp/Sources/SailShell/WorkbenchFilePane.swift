import AppKit
import SailControls
import SailFiles
import SailLook
import SailTerminalWire
import SailWorkbench

/// A workspace tab's file pane (``FilePane``, its ``FilesStage``'s): one a tab, at the terminals'
/// trailing side behind a divider that drags, its width remembered per workspace on this Mac. Where
/// the tab cannot give both sides their least, the pane takes the terminals' place; moving the keys
/// to a terminal puts it back behind, its text kept, and moving them to the pane brings it forward.
/// The keys move between the tree, the terminals and the pane by the commands that move them
/// between panes; ⌘W in the pane closes the file, never a terminal. A zoomed terminal hides the pane
/// until the zoom ends. Hiding the files panel leaves the pane open, and its connection with it. As
/// the pane slides in or out, the terminals beside it are laid out once, as the slide ends; another
/// file opened over it takes its place with the terminals left as they are.
extension WorkbenchView {
    static let filePaneWidthsKey = "files.paneWidths"
    /// The least the pane keeps; the terminals keep ``filesBeside``.
    static let filePaneLeast = 320.0

    private var filePaneWidths: [String: Double] {
        get { defaults.dictionary(forKey: Self.filePaneWidthsKey) as? [String: Double] ?? [:] }
        set { defaults.set(newValue, forKey: Self.filePaneWidthsKey) }
    }

    /// A ⌘-click on a path in workspace terminal `pane` (its row's `text`, the 1-based character
    /// `column`): looked for on the workspace (``TerminalPath/Lookup``: the folder the terminal last
    /// reported, then the root) (M17); the first file found opened in the tab's file pane at its
    /// line, the file already open only going there; a folder, none found, a refusal or the
    /// connection not had, the terminal's own card says so (M18). Nothing is typed into it. A
    /// terminal whose shell is on another machine (``Pane/elsewhere``) offers no path.
    func openTerminalPath(in text: String, at column: Int, from pane: TerminalPane) {
        guard let found = TerminalPath.find(in: text, at: column), let shell = model.panes[pane.id], !shell.elsewhere,
              let tab = model.tabs.first(where: { $0.layout.leaves.contains(pane.id) }), let view = tabViews[tab.id], let place = workspace(of: tab)
        else { return }
        let panel = files(of: tab, in: view) ?? view.stage.makePanel(place)
        let cwd = Self.reportedPath(shell.reportedFolder)
        panel.lookUp(found.path, cwd: cwd) { [weak self, weak view, weak pane] next in
            guard let self else { return }
            switch next {
            case let .found(path, entry):
                view?.stage.showFile(path, entry, line: found.line)
            case let .said(words):
                if pane?.tell(words) != true { tell(words) }
            case .ask, .nothing:
                break
            }
            connectFiles()
        }
        connectFiles()
    }

    /// The path a workspace's shell reported as its folder (OSC 7): as written when absolute, else
    /// the path of its `file://` URL, whatever host the workspace names.
    static func reportedPath(_ reported: String) -> String? {
        if reported.hasPrefix("/") { return reported }
        guard reported.hasPrefix("file://") else { return nil }
        let rest = reported.dropFirst("file://".count)
        guard let slash = rest.firstIndex(of: "/") else { return nil }
        return String(rest[slash...]).removingPercentEncoding
    }

    /// The selected tab's file pane, when it holds the keys, or when nothing in the window does and
    /// the keys were last in it: ⌘W then closes the file, never a terminal.
    var filePaneHoldingKeys: FilePane? {
        model.selectedTab.flatMap { tabViews[$0.id]?.stage.paneHoldingKeys }
    }

    /// How much of the tab's width the file pane and its divider take beside the terminals: none
    /// when it has none, is hidden by a zoom, or takes the terminals' place in a narrow tab.
    func filePaneGive(of tab: Tab, in view: TabView, panelWidth: Double) -> Double {
        guard view.stage.pane != nil, tab.zoomed == nil, let key = workspace(of: tab)?.key else { return 0 }
        let total = Double(view.bounds.width) - panelWidth
        guard total >= Self.filePaneLeast + Self.filesBeside + DividerLine.width else { return 0 }
        let wanted = filePaneWidths[key] ?? total / 2
        return min(max(wanted, Self.filePaneLeast), total - Self.filesBeside - DividerLine.width) + DividerLine.width
    }

    /// Places the tab's file pane and its divider beside the terminals' `room` (the bounds already
    /// shifted for both sides), or over it where `give` is none; frames only, as in a layout pass.
    /// While it slides in, the terminals keep the room they had (`held` of `give` taken from it) and
    /// the pane stands at its place over them, its divider hidden until the slide ends.
    func placeFilePane(of tab: Tab, in view: TabView, room: CGSize, give: Double, held: Double) {
        let stage = view.stage
        guard let pane = stage.pane else { return }
        let width = Double(room.width), height = Double(room.height), rightToLeft = userInterfaceLayoutDirection == .rightToLeft
        guard tab.zoomed == nil else {
            pane.isHidden = true
            stage.divider.isHidden = true
            return
        }
        pane.covering = give == 0
        pane.onShowTerminal = { [weak self, weak view] in
            guard let self, let view, let tab = self.model.selectedTab else { return }
            self.keysToTerminal(tab.focused, in: view)
        }
        guard give > 0 else {
            pane.isHidden = !stage.paneInFront
            stage.divider.isHidden = true
            let frame = NSRect(x: 0, y: 0, width: width, height: height)
            if pane.frame != frame { pane.frame = frame }
            return
        }
        pane.isHidden = false
        stage.divider.isHidden = stage.slide != nil
        let paneWidth = give - DividerLine.width, edge = width - give + held
        let paneFrame = NSRect(x: rightToLeft ? -held : edge + DividerLine.width, y: 0, width: paneWidth, height: height)
        let dividerFrame = NSRect(x: rightToLeft ? give - held - DividerLine.width : edge, y: 0, width: DividerLine.width, height: height)
        if pane.frame != paneFrame { pane.frame = paneFrame }
        if stage.divider.frame != dividerFrame { stage.divider.frame = dividerFrame }
        stage.divider.look = look
        stage.divider.onDrag = { [weak self, weak view] delta in
            guard let self, let view, let tab = self.model.tabs.first(where: { self.tabViews[$0.id] === view }), let key = self.workspace(of: tab)?.key else { return }
            let now = Double(view.stage.pane?.frame.width ?? 0)
            self.filePaneWidths[key] = now + (rightToLeft ? delta : -delta)
            self.apply()
        }
    }

    /// Next or previous among the terminals in reading order, the file pane and the tree: answers
    /// whether the keys moved to or from the tree or the pane, leaving the terminals' own moves to
    /// the workbench.
    func moveKeysAmongSides(next: Bool) -> Bool {
        guard let tab = model.selectedTab, let view = tabViews[tab.id] else { return false }
        let tree = filesHoldTheKeys, pane = filePaneHoldingKeys != nil
        let leaves = tab.layout.leaves, stage = view.stage, treeShown = stage.panel.map { !$0.isHidden } ?? false
        if pane {
            if next, treeShown, let panel = stage.panel { window?.makeFirstResponder(panel.list) } else { keysToTerminal(next ? leaves.first : tab.focused, in: view) }
            return true
        }
        if tree {
            if next { keysToTerminal(leaves.first, in: view) } else if stage.pane != nil { stage.focusPane() } else { keysToTerminal(leaves.last, in: view) }
            return true
        }
        if next, tab.focused == leaves.last, stage.pane != nil {
            stage.focusPane()
            return true
        }
        if next, tab.focused == leaves.last, treeShown, let panel = stage.panel {
            window?.makeFirstResponder(panel.list)
            return true
        }
        if !next, tab.focused == leaves.first, treeShown, let panel = stage.panel {
            window?.makeFirstResponder(panel.list)
            return true
        }
        return false
    }

    /// A move toward a side, the file pane and then the tree standing at the terminals' trailing
    /// side: from the pane toward the terminals goes to the focused terminal and away to the tree;
    /// from the tree toward them to the pane, else the focused terminal; from a terminal at the
    /// trailing edge, to the pane, else the tree.
    func moveKeysTowardSide(_ direction: Direction, focusMoved: Bool) -> Bool {
        guard let tab = model.selectedTab, let view = tabViews[tab.id], direction == .left || direction == .right else { return false }
        let trailing = (direction == .right) != (userInterfaceLayoutDirection == .rightToLeft)
        let stage = view.stage, tree = stage.panel.flatMap { $0.isHidden ? nil : $0 }
        if filePaneHoldingKeys != nil {
            if !trailing { keysToTerminal(tab.focused, in: view) } else if let tree { window?.makeFirstResponder(tree.list) }
            return true
        }
        if filesHoldTheKeys {
            guard !trailing else { return true }
            if stage.pane != nil { stage.focusPane() } else { keysToTerminal(tab.focused, in: view) }
            return true
        }
        guard !focusMoved, trailing else { return false }
        if stage.pane != nil {
            stage.focusPane()
            return true
        }
        if let tree {
            window?.makeFirstResponder(tree.list)
            return true
        }
        return false
    }

    func keysToTerminal(_ id: PaneID?, in view: TabView) {
        view.stage.paneInFront = false
        if let id { change { $0.focus(id) } } else { apply() }
        if let terminal = focused { window?.makeFirstResponder(terminal.terminal) }
    }

    /// Shows tab `id`, as a question about its file pane is asked over it.
    func show(_ id: TabID) {
        change { $0.select(id) }
    }

    /// The unsaved file panes, each with its tab: what quitting asks about, one at a time.
    var unsavedFilePanes: [(TabID, FilePane)] {
        model.tabs.compactMap { tab in tabViews[tab.id]?.stage.pane.flatMap { $0.unsaved ? (tab.id, $0) : nil } }
    }
}

/// What the drive reads of the selected tab's file pane.
/// Every field costs nothing in the file's size, a test holding it so: the drive reads it while it
/// times a load, and a probe that slows what it measures hides the figures. What would cost the
/// file's size is read only when asked (``theirs``, ``WorkbenchView/fileLines``).
package struct FilePaneShown {
    package let view: NSView
    package let editor: NSTextView
    /// The text, bridged from the view's storage, not copied.
    package let text: String
    package let clean: Bool
    package let editable: Bool
    package let note: String?
    package let sentence: String?
    /// The quiet line over an image, and the image's view.
    package let facts: String?
    package let image: ImageView
    /// It slides in or out still.
    package let sliding: Bool
    let readTheirs: @MainActor () -> String?

    /// The workspace's bytes the pane holds for Compare, as text, decoded when asked.
    @MainActor package var theirs: String? {
        readTheirs()
    }
}

extension WorkbenchView {
    package var filePaneShown: FilePaneShown? {
        guard let stage = model.selectedTab.flatMap({ tabViews[$0.id]?.stage }), let pane = stage.pane else { return nil }
        return FilePaneShown(view: pane, editor: pane.editor, text: pane.editor.string, clean: !pane.unsaved, editable: pane.editor.isEditable, note: pane.noteWords, sentence: pane.sentenceWords, facts: pane.factsWords, image: pane.image, sliding: stage.slide != nil, readTheirs: { [weak pane] in pane?.theirs?.text })
    }

    /// The line a ⌘-click took the selected tab's file pane to, and the line its caret is on: asked
    /// apart from ``filePaneShown``, which the drive reads while it times a load.
    package var fileLines: (at: Int?, caret: Int)? {
        guard let pane = model.selectedTab.flatMap({ tabViews[$0.id]?.stage.pane }) else { return nil }
        return (pane.atLine, pane.caretLine)
    }

    /// Opens `path` from the selected tab's tree into its file pane, as ⏎ on its row does.
    package func openFile(at path: String) -> Bool {
        guard let panel = model.selectedTab.flatMap({ tabViews[$0.id]?.stage.panel }) else { return false }
        return panel.openFile(FileName(path))
    }

    /// The file pane's ×, as pressed: an unsaved pane asks first.
    package func closeFile() -> Bool {
        guard let pane = model.selectedTab.flatMap({ tabViews[$0.id]?.stage.pane }) else { return false }
        pane.closePressed()
        return true
    }

    /// ⌘S in the selected tab's file pane.
    package func saveFile() -> Bool {
        guard let pane = model.selectedTab.flatMap({ tabViews[$0.id]?.stage.pane }) else { return false }
        pane.saveDocument(nil)
        return true
    }

    /// The selected tab's terminal pane focused, and its file pane: what the look check watches.
    package var fileAndTerminal: (terminal: TerminalPane, pane: NSView)? {
        guard let terminal = focused, let pane = model.selectedTab.flatMap({ tabViews[$0.id]?.stage.pane }) else { return nil }
        return (terminal, pane)
    }

    /// Compare, as its button is pressed on the one line.
    package func compareFile() -> Bool {
        guard let stage = model.selectedTab.flatMap({ tabViews[$0.id]?.stage }), let pane = stage.pane, let theirs = pane.theirs else { return false }
        stage.compare(pane, theirs: theirs, again: false)
        return true
    }

    /// The conflict sheet's actions, as its buttons are titled; none while no sheet is up.
    package var sheetOffers: [String] {
        (window?.attachedSheet as? ConflictSheet)?.buttons.map(\.title) ?? []
    }

    /// The conflict sheet's heading, nil while none is up.
    package var sheetHeading: String? {
        (window?.attachedSheet as? ConflictSheet)?.headingWords
    }

    /// The sheet up over the window: a new one is another object.
    package var sheetUp: NSWindow? {
        window?.attachedSheet
    }

    /// Presses the conflict sheet's button titled `title`.
    package func pressSheet(_ title: String) -> Bool {
        guard let button = (window?.attachedSheet as? ConflictSheet)?.buttons.first(where: { $0.title == title }) else { return false }
        button.performClick(nil)
        return true
    }
}
