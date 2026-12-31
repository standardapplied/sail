import AppKit
import SailAccount
import SailAPI
import SailControls
import SailFiles
import SailLook
import SailRenderer
import SailSession
import SailTerminal
import SailTerminalView


/// The main menu, AppKit's, and what its items do and whether each acts now. Every key of it is the shortcut registry's
/// (``Keys``, DESIGN-SYSTEM.md section 6a), each item holding its key only where it fires (``SystemMenu/keyed(_:fires:)``).
extension ShellApp {
    func menu() -> NSMenu {
        let submenu = SystemMenu.submenu, hidden = SystemMenu.hidden
        func keyed(_ action: KeyAction, _ selector: Selector, target: AnyObject? = nil) -> NSMenuItem {
            SystemMenu.item(action, selector: selector, target: target)
        }
        func plain(_ title: String, _ selector: Selector, target: AnyObject? = nil) -> NSMenuItem {
            SystemMenu.item(title, modifiers: [], action: selector, target: target)
        }
        let app: [NSMenuItem] = [
            plain("About \(Self.title)", #selector(ShellApp.showAbout(_:)), target: self),
            plain("Check for Updates", #selector(ShellApp.checkForUpdates(_:)), target: self), .separator(),
            keyed(.settings, #selector(ShellApp.showSettings(_:)), target: self),
            plain("Change Server", #selector(ShellApp.changeServer(_:)), target: self),
            plain("Sign Out", #selector(ShellApp.signOut(_:)), target: self), .separator(),
            SystemMenu.item(.hide, title: "Hide \(Self.title)", selector: #selector(NSApplication.hide(_:))),
            SystemMenu.item(.quit, title: "Quit \(Self.title)", selector: #selector(NSApplication.terminate(_:))),
        ]
        let file: [NSMenuItem] = [
            keyed(.newThread, #selector(ShellApp.newThread(_:)), target: self), keyed(.newChannel, #selector(ShellApp.newChannel(_:)), target: self),
            keyed(.newTerminal, #selector(ShellApp.newTerminal(_:)), target: self),
            plain(TerminalsWords.newTerminalInFolderItem, #selector(ShellApp.newTerminalInFolder(_:)), target: self),
            plain(TerminalsWords.newWorkspaceItem, #selector(ShellApp.newWorkspace(_:)), target: self), .separator(),
            keyed(.newFile, #selector(FilesPanel.newFile(_:))), keyed(.newFolder, #selector(FilesPanel.newFolder(_:))),
            keyed(.rename, #selector(ShellApp.rename(_:)), target: self),
            plain(TerminalsWords.renameTerminalItem, #selector(ShellApp.renameTerminal(_:)), target: self), plain("Reveal in Terminal", #selector(FilesPanel.revealInTerminal(_:))),
            SystemMenu.item(.download, title: FilesPanel.download, selector: #selector(FilesPanel.downloadFiles(_:))), keyed(.delete, #selector(FilesPanel.deleteFiles(_:))),
            .separator(),
            keyed(.save, #selector(FilePane.saveDocument(_:))),
            keyed(.closeTab, #selector(ShellApp.closeTab(_:)), target: self),
            keyed(.closeWindow, #selector(NSWindow.performClose(_:))),
        ]
        let find = Command.find.item(target: nil)
        find.tag = NSTextFinder.Action.showFindInterface.rawValue
        let edit: [NSMenuItem] = [Command.undo.item(target: nil), Command.redo.item(target: nil), .separator()]
            + [Command.cut, .copy, .paste, .selectAll].map { $0.item(target: nil) } + [.separator(), find]
        let format: [NSMenuItem] = ComposerFormat.allCases.enumerated().flatMap { index, format -> [NSMenuItem] in
            let item = keyed(format.key, #selector(ShellApp.formatText(_:)), target: self)
            item.tag = index
            return format.startsGroup ? [.separator(), item] : [item]
        }
        let view: [NSMenuItem] = [
            keyed(.bigger, #selector(TerminalView.increaseFontSize(_:))), hidden(keyed(.biggerAlias, #selector(TerminalView.increaseFontSize(_:)))),
            keyed(.smaller, #selector(TerminalView.decreaseFontSize(_:))), keyed(.actualSize, #selector(TerminalView.resetFontSize(_:))), .separator(),
            keyed(.latency, #selector(ShellApp.toggleLatency(_:)), target: self), .separator(),
            keyed(.preview, #selector(FilePane.toggleMarkdown(_:))),
            keyed(.sidebar, #selector(ShellApp.toggleSidebar(_:)), target: self), hidden(keyed(.sidebarAlias, #selector(ShellApp.toggleSidebar(_:)), target: self)),
            .separator(),
        ] + Destination.allCases.map { destination in
            let shows = keyed(destination.key, #selector(ShellApp.showDestination(_:)), target: self)
            shows.representedObject = destination.rawValue
            return shows
        } + [.separator()] + ThreadPart.allCases.enumerated().compactMap { index, part in
            part.key.map { key in
                let shows = keyed(key, #selector(ShellApp.showThreadPart(_:)), target: self)
                shows.tag = index
                return shows
            }
        } + [keyed(.expandTerminal, #selector(ShellApp.expandTerminal(_:)), target: self)]
        let go: [NSMenuItem] = [
            keyed(.back, #selector(ShellApp.goBack(_:)), target: self), keyed(.forward, #selector(ShellApp.goForward(_:)), target: self), .separator(),
            SystemMenu.item(.jump, title: ShellWords.jumpItem, selector: #selector(ShellApp.jump(_:)), target: self),
        ]
        var windows: [NSMenuItem] = [
            keyed(.minimize, #selector(NSWindow.performMiniaturize(_:))), .separator(),
            keyed(.previousView, #selector(ShellApp.showPreviousView(_:)), target: self),
            keyed(.nextView, #selector(ShellApp.showNextView(_:)), target: self), .separator(),
        ] + splitItems()
        windowShipped = windows.count
        windows += listed()
        let windowItem = submenu("Window", windows)
        windowMenu = windowItem.submenu
        return SystemMenu.menu("", [submenu(Self.title, app), submenu("File", file), submenu("Edit", edit), submenu("Format", format), submenu("View", view), submenu(ShellWords.go, go), windowItem])
    }

    /// Window's split items (DESIGN-SYSTEM.md section 6a): Split Right and Split Down, Zoom Split, then Select Split and Resize
    /// Split, each a submenu of its keys, the direction's word alone in it. In the Window menu, as the arrangement of what the window
    /// shows, beside Show Previous and Next View, which step through the same terminals.
    private func splitItems() -> [NSMenuItem] {
        func keyed(_ action: KeyAction, _ selector: Selector, title: String? = nil, tag: Int = 0) -> NSMenuItem {
            let made = SystemMenu.item(action, title: title, selector: selector, target: self)
            made.tag = tag
            return made
        }
        let ways: [(KeyAction, KeyAction, String)] = [
            (.selectSplitLeft, .moveDividerLeft, "Left"), (.selectSplitRight, .moveDividerRight, "Right"),
            (.selectSplitAbove, .moveDividerUp, "Above"), (.selectSplitBelow, .moveDividerDown, "Below"),
        ]
        let select = ways.enumerated().map { index, way in keyed(way.0, #selector(ShellApp.selectSplit(_:)), title: way.2, tag: index) }
        let resize = [keyed(.equalizeSplits, #selector(ShellApp.equalizeSplits(_:))), .separator()]
            + ways.enumerated().map { index, way in keyed(way.1, #selector(ShellApp.moveDivider(_:)), tag: index) }
        return [
            keyed(.splitRight, #selector(ShellApp.splitRight(_:))), keyed(.splitDown, #selector(ShellApp.splitDown(_:))),
            keyed(.zoomSplit, #selector(ShellApp.zoomSplit(_:))),
            SystemMenu.submenu(ShellWords.selectSplit, select), SystemMenu.submenu(ShellWords.resizeSplit, resize),
        ]
    }

    /// The directions of Select Split's and Move Divider's items, by their tags.
    static let splitWays: [SplitLayout.Direction] = [.left, .right, .up, .down]

    /// Window ▸ Split Right (⌘D) and Split Down (⇧⌘D): this Mac's terminal shown split, a new terminal in its folder taking the new
    /// half (``TerminalsView/split(_:)``).
    @objc func splitRight(_: Any?) {
        terminals.split(.sideBySide)
    }

    @objc func splitDown(_: Any?) {
        terminals.split(.stacked)
    }

    /// Window ▸ Zoom Split (⇧⌘Return): the focused split filling the place, or giving the room back.
    @objc func zoomSplit(_: Any?) {
        terminals.zoomSplit()
    }

    /// Window ▸ Resize Split ▸ Equalize Splits (⌃⌘=).
    @objc func equalizeSplits(_: Any?) {
        terminals.equalizeSplits()
    }

    /// Window ▸ Select Split ▸ Left, Right, Above, Below (⌥⌘ and an arrow).
    @objc func selectSplit(_ sender: NSMenuItem) {
        guard Self.splitWays.indices.contains(sender.tag) else { return }
        terminals.selectSplit(Self.splitWays[sender.tag])
    }

    /// Window ▸ Resize Split ▸ Move Divider Left, Right, Up, Down (⌃⌘ and an arrow).
    @objc func moveDivider(_ sender: NSMenuItem) {
        guard Self.splitWays.indices.contains(sender.tag) else { return }
        terminals.moveDivider(Self.splitWays[sender.tag])
    }

    /// Which split command a Window item is, nil for any other item.
    static func splitCommand(of item: NSMenuItem) -> SplitCommand? {
        switch item.action {
        case #selector(splitRight(_:)), #selector(splitDown(_:)): .split
        case #selector(zoomSplit(_:)): .zoom
        case #selector(equalizeSplits(_:)): .equalize
        case #selector(selectSplit(_:)): .select
        case #selector(moveDivider(_:)): .resize
        default: nil
        }
    }

    /// What marks the Window menu's items for the terminals, so a relisting removes only those.
    static let listedTerminal = NSUserInterfaceItemIdentifier("sail.listedTerminal")

    /// A terminal as the Window menu lists it: its title, what choosing it opens (this Mac's session, or a Cloud session), and
    /// whether it is the one shown.
    struct ListedTerminal: Equatable {
        let title: String
        let opens: Opens
        let shown: Bool

        enum Opens: Equatable {
            case mac(String)
            case cloud(CloudSession)
        }
    }

    /// The terminals in Terminals' side panel's order: this Mac's, then each Cloud session listed.
    var listedTerminals: [ListedTerminal] {
        let mac = terminals.rows.map { ListedTerminal(title: $0.title, opens: .mac($0.session), shown: terminals.cloud == nil && $0.session == terminals.model.chosen) }
        return mac + channels.terminalsPanel.cloud.rows.map { row in
            ListedTerminal(title: row.listedTitle, opens: .cloud(row.place), shown: terminals.cloud == row.place)
        }
    }

    /// The terminals as the Window menu lists them after its own items, signed in or not: a separator, then each, the first eight
    /// on ⌘1 to ⌘8 and the hidden ⌘9 for the last (the registry's, firing only while Terminals shows), the one shown ticked.
    func listed() -> [NSMenuItem] {
        let listed = listedTerminals
        guard let last = listed.last else { return [] }
        func item(_ terminal: ListedTerminal, _ made: NSMenuItem) -> NSMenuItem {
            made.representedObject = terminal.opens
            made.state = terminal.shown ? .on : .off
            return made
        }
        let made = listed.enumerated().map { index, terminal in
            item(terminal, index < 8
                ? SystemMenu.item(.pickTerminal(index + 1), title: terminal.title, selector: #selector(chooseTerminal(_:)), target: self)
                : SystemMenu.item(terminal.title, modifiers: [], action: #selector(chooseTerminal(_:)), target: self))
        }
        let nine = SystemMenu.hidden(item(last, SystemMenu.item(.pickTerminal(9), title: last.title, selector: #selector(chooseTerminal(_:)), target: self)))
        nine.state = .off
        let separator = NSMenuItem.separator()
        separator.identifier = Self.listedTerminal
        return [separator] + made + [nine]
    }

    /// Whether `item` is one ``listed()`` made.
    package static func isListed(_ item: NSMenuItem) -> Bool {
        if item.identifier == listedTerminal { return true }
        if case .pickTerminal? = SystemMenu.action(of: item) { return true }
        return item.action == #selector(chooseTerminal(_:))
    }

    /// The Window menu's terminals listed again where they were, as they are now; any other item stays as it is.
    func listTerminals() {
        let now = listedTerminals
        guard let windowMenu, listedRows != now else { return }
        listedRows = now
        let at = windowMenu.items.firstIndex(where: Self.isListed) ?? min(windowShipped, windowMenu.items.count)
        windowMenu.items.filter(Self.isListed).forEach(windowMenu.removeItem)
        for (offset, item) in listed().enumerated() { windowMenu.insertItem(item, at: at + offset) }
    }

    /// A terminal of the Window menu's: Terminals shown with it chosen, this Mac's or a Cloud session.
    @objc func chooseTerminal(_ sender: NSMenuItem) {
        guard let opens = sender.representedObject as? ListedTerminal.Opens else { return }
        comeForward()
        jumpField.shut()
        switch opens {
        case let .mac(session): show(.terminals(session))
        case let .cloud(session):
            showWork()
            channels.openTerminal(session)
        }
    }

    /// File ▸ New Thread: Home shown, a new thread written in the channel chosen, as Home's compose button does.
    @objc func newThread(_: Any?) {
        comeForward()
        show(Destination.home)
        channels.channelsPanel.onNewThread()
    }

    /// File ▸ New Channel: Home shown, New Channel asked, as the Channels head's `+` does.
    @objc func newChannel(_: Any?) {
        comeForward()
        show(Destination.home)
        channels.channelsPanel.onNewChannel()
    }

    /// File ▸ New Terminal: Terminals shown, a terminal opened in it, as the side panel's `+` there opens one.
    @objc func newTerminal(_: Any?) {
        comeForward()
        jumpField.shut()
        showWork()
        channels.newTerminal()
    }

    /// File ▸ New Terminal in Folder…: Terminals shown, the system's folder chooser asked, a terminal opened in the folder chosen,
    /// as This Mac's `+` menu's New terminal in folder… does. No key: ⌘T makes a plain terminal in one.
    @objc func newTerminalInFolder(_: Any?) {
        comeForward()
        jumpField.shut()
        showWork()
        channels.newTerminalInFolder()
    }

    /// File ▸ New Workspace: Terminals shown, New workspace asked, as the Cloud head's `+` does. No key.
    @objc func newWorkspace(_: Any?) {
        comeForward()
        jumpField.shut()
        showWork()
        channels.askForNewWorkspace()
    }

    /// File ▸ Close (⌘W), the tab convention (section 6a, principle 4), as ``closing`` decides: the file open in the Files holding
    /// the keys, in it or in its tree, closed as its × does (an unsaved one asks first); else the terminal in front, closed as its
    /// own Close does (this Mac's ended, asking first where a program runs; a Cloud session in Terminals put away, the place
    /// showing its neighbour; a thread's Terminal drawer closed, its session living on); else nothing while a company or
    /// Terminals show; else the window. Settings, while it holds the keys, is a window of no tabs: it closes.
    @objc func closeTab(_: Any?) {
        switch closing {
        case .file: _ = filesHoldingKeys?.closeFile()
        case .terminal where inTerminals: terminals.closeShown()
        case .terminal: channels.pane.close(.terminal)
        case .window: (settings.holdsKeys ? settings.window : window).performClose(nil)
        case .nothing: break
        }
    }

    /// What ⌘W closes now (``Closing``).
    var closing: Closing {
        guard !settings.holdsKeys else { return .window }
        let drawer = !channels.terminalsChosen && shown(window) && channels.pane.shows(.terminal) && !channels.pane.isHiddenOrHasHiddenAncestor
        return Closing.of(
            fileHoldsKeys: filesHoldingKeys?.filePaneShown != nil, terminalInFront: inTerminals && terminals.shownID != nil || drawer,
            workShows: inTerminals || !welcoming
        )
    }

    /// The Files that hold the keys, in their tree or their file, where some do.
    var filesHoldingKeys: FilesBeside? {
        (window.firstResponder as? NSView).flatMap { held in sequence(first: held, next: \.superview).lazy.compactMap { $0 as? FilesBeside }.first }
    }

    /// File ▸ Rename (F2), the Files list's: sent on to it, so the menu validates it here, where its key is let go while no list
    /// holds the keys (a terminal's F2 reaches its shell).
    @objc func rename(_ sender: Any?) {
        NSApp.sendAction(#selector(FilesPanel.renameFile(_:)), to: nil, from: sender)
    }

    /// File ▸ Rename Terminal, and a double-click on the terminals header's title: the terminal shown renamed in place in its row, the
    /// side panel shown first where it is put away. Keyless: F2 is Rename's, in a list.
    @objc func renameTerminal(_: Any?) {
        guard inTerminals, let row = channels.terminalsPanel.renamable else { return }
        if model.sidePanelHidden { toggleSidebar(nil) }
        channels.terminalsPanel.beginRename(row)
    }

    /// The window shows and Settings is not in front of it: what the keys and the menus do to a place of it, they do now.
    var inFront: Bool {
        shown(window) && !settings.holdsKeys
    }

    /// A command that shows something in the window, chosen while Settings holds the keys: the window comes forward to show it.
    private func comeForward() {
        if settings.holdsKeys { bringForward(window) }
    }

    /// Terminals shows in the window shown.
    var inTerminals: Bool {
        channels.terminalsChosen && inFront
    }

    /// View ▸ Show Terminals and Terminals from the welcome: Terminals shown, as its row in the side panel does.
    @objc func showTerminals(_: Any?) {
        jumpField.shut()
        showWork()
        channels.showTerminals()
    }

    /// View ▸ Show Home, Inbox, Tasks and Terminals (⌥⌘1 to ⌥⌘4): the destination shown, as the rail's does.
    @objc func showDestination(_ sender: Any?) {
        guard let destination = Self.destination(of: sender as? NSMenuItem) else { return }
        comeForward()
        show(destination)
    }

    /// The destination a View item shows.
    static func destination(of item: NSMenuItem?) -> Destination? {
        (item?.representedObject as? String).flatMap(Destination.init(rawValue:))
    }

    /// View ▸ Show Inbox, kept for the welcome and the tests: the person's inbox shown, as its row in the side panel does.
    @objc func showInbox(_: Any?) {
        show(Destination.inbox)
    }

    /// Window ▸ Show Previous and Show Next View (⇧⌘[ and ⇧⌘]): the place's sibling view before or after the one shown, wrapping
    /// (section 6a, principle 3): Terminals' terminals in list order, the Inbox's tabs, a channel page's views.
    @objc func showPreviousView(_: Any?) {
        stepView(-1)
    }

    @objc func showNextView(_: Any?) {
        stepView(1)
    }

    private func stepView(_ by: Int) {
        jumpField.shut()
        switch siblings {
        case .terminals: terminals.step(by)
        case .inbox: channels.inboxPanel.choose(Self.stepped(channels.inboxPanel.tab, by: by))
        case .channel: _ = channels.pick(Self.stepped(channels.part.tab, by: by, among: ChannelPart.tabs))
        case nil: return
        }
    }

    /// `value` stepped `by` among `all`, its cases where none are given, wrapping.
    static func stepped<Value: CaseIterable & Equatable>(_ value: Value, by: Int, among all: [Value] = Array(Value.allCases)) -> Value {
        let at = all.firstIndex(of: value) ?? 0
        return all[((at + by) % all.count + all.count) % all.count]
    }

    /// Which sibling views the place shown has to step through, if any.
    enum Siblings {
        case terminals, inbox, channel
    }

    var siblings: Siblings? {
        guard inFront, window.attachedSheet == nil else { return nil }
        if channels.terminalsChosen { return terminals.model.terminals.count > 1 ? .terminals : nil }
        if channels.inboxChosen { return .inbox }
        return !channels.elsewhere && channels.header != nil ? .channel : nil
    }

    /// View ▸ Show Latency: the chosen terminal's figures over it, or hidden.
    @objc func toggleLatency(_ sender: Any?) {
        terminals.toggleLatency(sender)
    }

    /// ⌥⌘T and ⌥⌘F, View ▸ Show Terminal and Show Files: the open thread's part opened beside its conversation, or closed where it
    /// is open, as its header's button does.
    @objc func showThreadPart(_ sender: Any?) {
        guard let part = Self.threadPart(of: sender as? NSMenuItem) else { return }
        if part == .files, filesInTerminals { return terminals.toggleFiles() }
        _ = channels.pane.toggle(part)
    }

    /// ⌥⌘E, View ▸ Expand Terminal: the open thread's Terminal takes the whole canvas, or gives it back, as its drawer's Expand does.
    @objc func expandTerminal(_: Any?) {
        channels.pane.toggleExpanded()
    }

    /// Format's items (⌘B, ⌘I and the rest of the composer's formats, DESIGN-SYSTEM.md section 6a): the format done in the composer
    /// that holds the keys, as its formatting row's button does it.
    @objc func formatText(_ sender: NSMenuItem) {
        guard let format = Self.format(of: sender), let field = window.firstResponder as? ComposerField else { return }
        field.composer?.format(format)
    }

    /// The format a Format item does, by its place among them.
    static func format(of item: NSMenuItem?) -> ComposerFormat? {
        item.flatMap { ComposerFormat.allCases.indices.contains($0.tag) ? ComposerFormat.allCases[$0.tag] : nil }
    }

    /// Where the keys fire now (``KeyContext``): the window always; Terminals, a thread, the place's sibling views, and what holds
    /// the keys: an open file, the Files list, a terminal, the composer. While Settings holds them, a form of it alone.
    var keyContexts: Set<KeyContext> {
        var active: Set<KeyContext> = [.everywhere]
        guard !settings.holdsKeys else { return settings.configure.formShown == nil ? active : active.union([.form]) }
        if inTerminals { active.insert(.terminals) }
        if shown(window), !channels.pane.isHiddenOrHasHiddenAncestor { active.insert(.thread) }
        if siblings != nil { active.insert(.siblings) }
        let held = (window.firstResponder as? NSView).map { Array(sequence(first: $0, next: \.superview)) } ?? []
        if held.contains(where: { $0 is FilePane }) { active.insert(.fileOpen) }
        if held.contains(where: { $0 is FilesPanel }) { active.formUnion([.filesList, .list]) }
        if held.first is TerminalView { active.insert(.terminalFocused) }
        if held.first is ComposerField { active.insert(.composer) }
        return active
    }

    /// View ▸ Show Files acts on the Files beside a Cloud session, not a thread's: Terminals shows in the window shown.
    var filesInTerminals: Bool {
        inTerminals
    }

    /// The thread's part a View item opens, by its place among them.
    static func threadPart(of item: NSMenuItem?) -> ThreadPart? {
        item.flatMap { ThreadPart.allCases.indices.contains($0.tag) ? ThreadPart.allCases[$0.tag] : nil }
    }

    /// ⌘\, View ▸ Show Sidebar, and the band's sidebar toggle: the side panel hidden or shown again. The jump field, whose line
    /// moves with the content beside the side panel, is left first.
    @objc package func toggleSidebar(_: Any?) {
        model.sheetUp = window.attachedSheet != nil
        guard sidebarCommand.enabled else { return }
        jumpField.leave()
        let panelHeld = (KeyHolder.of(window.firstResponder) as? NSView).map { held in
            window.contentView.map(held.isDescendant(of:)) == true && !held.isDescendant(of: panes)
        } == true
        panes.glideNext(opening: model.sidePanelHidden)
        Motion.busy(for: (model.sidePanelHidden ? Look.Pane.sidePanel.enter : Look.Pane.sidePanel.exit) * Motion.shared.pace)
        model.toggleSidePanel()
        if panelHeld, model.sidePanelHidden { channels.giveKeys() }
    }

    /// What ⌘\ says and does now: whether it hides the sidebar, not shows it, and the true reason when it does nothing.
    var sidebarCommand: ShellModel.SidebarCommand {
        settings.holdsKeys ? .off(ShellWords.settingsInFront) : model.sidebarCommand
    }
}

extension ShellApp: NSMenuItemValidation {
    /// Every item says whether it acts now, and holds its key only where the registry says it fires (``keyContexts``), so a chord
    /// that does nothing here goes on to what holds the keys. View ▸ ⌘\\ says what it will do, and is off, with its reason, where
    /// it does nothing; the destinations are on while their rail offers them and no sheet is up, the one shown ticked; Show
    /// Terminal and Show Files are on only for the owner of the thread shown in the window shown, and no sheet, while Sail asks the
    /// server or the part is open to close, each saying Hide while its part is open and why it is off where Sail does not ask the
    /// server; Expand Terminal while the thread shown offers its Terminal the whole canvas, saying Collapse while it fills it. File
    /// ▸ New Thread and New Channel are on where Home's own buttons are, New Terminal with no sheet, New Terminal in Folder… with no
    /// sheet and no folder being looked at, New Workspace where the Cloud head's `+` is; Close says what it closes;
    /// Format's items are on while a composer holds the keys and its words are the person's to change, each ticked while the
    /// selection has its format and off, saying why, where it can do nothing;
    /// Window's terminals (⌘1 to ⌘9, Terminals only) and Show Previous and Next View while there are sibling views to go to. Sail
    /// ▸ Settings… is off, with its reason, while no one is signed in; Check for Updates is off, with its reason, for a build that is no release or while no one is signed in; Change Server and
    /// Sign Out are off where there is no session to forget or a person's action is under way. While Settings holds the keys, Back and
    /// Forward are its own, what acts on a place of the window is off, and nothing acts under a sheet of either's.
    public func validateMenuItem(_ item: NSMenuItem) -> Bool {
        SystemMenu.keyed(item, fires: keyContexts)
        let settled = !settings.holdsKeys || settings.window.attachedSheet == nil
        let free = window.attachedSheet == nil && settled, signedIn = !welcoming && flow.standing != nil
        switch item.action {
        case #selector(changeServer(_:)), #selector(signOut(_:)):
            return flow.canSignOut
        case #selector(showSettings(_:)):
            item.toolTip = flow.standing == nil ? SettingsWords.signInFirst : nil
            return flow.standing != nil
        case #selector(checkForUpdates(_:)):
            item.toolTip = updatesOff
            return updatesOff == nil
        case #selector(downloadFiles(_:)):
            item.title = FilesPanel.download
            return false
        case #selector(showDestination(_:)):
            guard let destination = Self.destination(of: item) else { return false }
            item.state = channels.destination == destination ? .on : .off
            let offered = destination == .terminals || (signedIn && channels.store?.me != nil)
            return offered && shown(window) && free
        case #selector(showThreadPart(_:)):
            return validateThreadPart(item, free: free)
        case #selector(expandTerminal(_:)):
            item.title = channels.pane.expands.expanded ? "Collapse Terminal" : "Expand Terminal"
            return channels.pane.expands.enabled && inFront && !channels.pane.isHiddenOrHasHiddenAncestor && free
        case #selector(goBack(_:)), #selector(goForward(_:)):
            let back = item.action == #selector(goBack(_:))
            if settings.holdsKeys { return settled && (back ? settings.model.canGoBack : settings.model.canGoForward) }
            return free && !asking && history.can(back ? -1 : 1, restorable)
        case #selector(jump(_:)):
            return shown(window) && free
        case #selector(newThread(_:)):
            item.toolTip = channels.channelsPanel.newThreadOff
            return signedIn && shown(window) && channels.channelsPanel.newThreadOff == nil && free
        case #selector(newChannel(_:)):
            return signedIn && shown(window) && channels.channelsPanel.createsChannels && free
        case #selector(newTerminal(_:)), #selector(chooseTerminal(_:)):
            return free
        case #selector(newTerminalInFolder(_:)):
            return free && !terminals.choosingFolder
        case #selector(newWorkspace(_:)):
            let panel = channels.terminalsPanel
            item.toolTip = panel.offersWorkspaces ? panel.newWorkspaceOff : nil
            return signedIn && panel.offersWorkspaces && panel.newWorkspaceOff == nil && free
        case #selector(closeTab(_:)):
            let closing = closing
            item.title = closing.title
            return closing.acts && (settings.holdsKeys ? settled : free)
        case #selector(renameTerminal(_:)):
            return inTerminals && free && channels.terminalsPanel.renamable != nil
        case #selector(rename(_:)):
            return keyContexts.contains(.list) && NSApp.target(forAction: #selector(FilesPanel.renameFile(_:))) != nil
        case #selector(toggleLatency(_:)):
            return inTerminals && terminals.chosen != nil && free
        case #selector(showPreviousView(_:)), #selector(showNextView(_:)):
            return siblings != nil
        case #selector(splitRight(_:)), #selector(splitDown(_:)), #selector(zoomSplit(_:)), #selector(equalizeSplits(_:)), #selector(selectSplit(_:)), #selector(moveDivider(_:)):
            guard let command = Self.splitCommand(of: item) else { return false }
            let off = command.off(inTerminals && free ? terminals.splitShown : .none)
            if command == .zoom { item.title = off == nil && terminals.model.shownSplit?.zoomed != nil ? ShellWords.unzoomSplit : Keys.binding(.zoomSplit).title }
            item.toolTip = off
            return off == nil
        case #selector(formatText(_:)):
            guard let format = Self.format(of: item), let field = window.firstResponder as? ComposerField, field.isEditable, free else {
                item.state = .off
                item.toolTip = nil
                return false
            }
            let off = field.off(format)
            item.state = field.has(format) ? .on : .off
            item.toolTip = off
            return off == nil
        case #selector(toggleSidebar(_:)):
            let command = sidebarCommand
            item.title = command.hides ? ShellWords.hideSidebarItem : ShellWords.showSidebarItem
            item.toolTip = command.reason
            return command.enabled
        default:
            return true
        }
    }

    /// View ▸ Show Terminal and Show Files: on for the owner of the thread shown, or Files beside the terminal shown in Terminals;
    /// off, each lets go of its key, so the chord goes on to whatever holds the keys, a terminal among them.
    private func validateThreadPart(_ item: NSMenuItem, free: Bool) -> Bool {
        guard let part = Self.threadPart(of: item), let key = part.key else { return false }
        let chord = Keys.chord(key).key
        if part == .files, filesInTerminals {
            let on = (terminals.cloud != nil || terminals.chosen != nil) && free
            item.title = "\(terminals.filesBeside ? "Hide" : "Show") \(part.said)"
            item.toolTip = nil
            item.keyEquivalent = on ? chord : ""
            return on
        }
        let offered = channels.pane.offers(part)
        let on = offered.enabled && inFront && !channels.pane.isHiddenOrHasHiddenAncestor && free
        item.title = "\(offered.open ? "Hide" : "Show") \(part.said)"
        item.toolTip = offered.why
        item.keyEquivalent = on ? chord : ""
        return on
    }
}
