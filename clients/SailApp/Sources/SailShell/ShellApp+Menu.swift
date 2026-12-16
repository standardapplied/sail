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


/// The main menu, AppKit's, and what its items do and whether each acts now.
extension ShellApp {
    /// View ▸ Show Sidebar's key, ⌘\ as DESIGN-SYSTEM.md section 4 gives it, declared once: the menu binds it and the band's toggle
    /// names it, so the two cannot part.
    static let sidebarShortcut = (key: "\\", modifiers: NSEvent.ModifierFlags.command)
    static let sidebarKey = Shortcut.said(sidebarShortcut.key, command: true) ?? ""
    /// Go ▸ Back's and Forward's keys, declared once: the menu binds them and the band's buttons name them.
    static let backShortcut = "[", forwardShortcut = "]"
    static let backKey = Shortcut.said(backShortcut, command: true) ?? "", forwardKey = Shortcut.said(forwardShortcut, command: true) ?? ""

    func menu() -> NSMenu {
        let submenu = SystemMenu.submenu, hidden = SystemMenu.hidden
        func item(_ title: String, _ action: Selector, _ key: String, _ modifiers: NSEvent.ModifierFlags = .command, target: AnyObject? = nil) -> NSMenuItem {
            SystemMenu.item(title, key: key, modifiers: modifiers, action: action, target: target)
        }
        let app: [NSMenuItem] = [
            item("About \(Self.title)", #selector(ShellApp.showAbout(_:)), "", target: self),
            item("Check for Updates", #selector(ShellApp.checkForUpdates(_:)), "", target: self), .separator(),
            item("Account", #selector(ShellApp.showAccount(_:)), ",", target: self),
            item("Change Server", #selector(ShellApp.changeServer(_:)), "", target: self),
            item("Sign Out", #selector(ShellApp.signOut(_:)), "", target: self), .separator(),
            item("Quit \(Self.title)", #selector(NSApplication.terminate(_:)), "q"),
        ]
        let file: [NSMenuItem] = [
            Command.newTerminal.item(target: self), .separator(),
            item("New File", #selector(FilesPanel.newFile(_:)), "n", [.option, .command]), item("New Folder", #selector(FilesPanel.newFolder(_:)), "N", [.command, .shift]),
            item("Rename", #selector(FilesPanel.renameFile(_:)), FilesPanel.renameKey, []), item("Reveal in Terminal", #selector(FilesPanel.revealInTerminal(_:)), ""),
            item(FilesPanel.download, #selector(FilesPanel.downloadFiles(_:)), "S", [.command, .shift]), item("Delete", #selector(FilesPanel.deleteFiles(_:)), FilesPanel.deleteKey), .separator(),
            item("Save", #selector(FilePane.saveDocument(_:)), "s"),
            Command.closeTerminal.item(target: self),
            item("Close Window", #selector(NSWindow.performClose(_:)), "W", [.command, .shift]),
        ]
        let edit: [NSMenuItem] = [
            item("Cut", #selector(NSText.cut(_:)), "x"), Command.copy.item(target: nil), Command.paste.item(target: nil), Command.selectAll.item(target: nil),
        ]
        let view: [NSMenuItem] = [
            item("Bigger", #selector(TerminalView.increaseFontSize(_:)), "+"), hidden(item("Bigger", #selector(TerminalView.increaseFontSize(_:)), "=")),
            item("Smaller", #selector(TerminalView.decreaseFontSize(_:)), "-"),
            item("Actual Size", #selector(TerminalView.resetFontSize(_:)), "0"), .separator(),
            item("Show Latency", #selector(ShellApp.toggleLatency(_:)), "l", [.command, .option], target: self), .separator(),
            item("Show Preview", #selector(FilePane.toggleMarkdown(_:)), "P", [.command, .shift]),
            item(ShellWords.showSidebarItem, #selector(ShellApp.toggleSidebar(_:)), Self.sidebarShortcut.key, Self.sidebarShortcut.modifiers, target: self), .separator(),
            item("Show \(InboxWords.inbox)", #selector(ShellApp.showInbox(_:)), "I", [.command, .shift], target: self),
            item("Show \(TerminalsWords.terminals)", #selector(ShellApp.showTerminals(_:)), "T", [.command, .shift], target: self),
            item("Show \(ConfigureWords.configure)", #selector(ShellApp.showConfigure(_:)), "", target: self),
        ] + ChannelPart.allCases.enumerated().map { index, part in
            let shows = item("Show \(part.said)", #selector(ShellApp.showChannelPart(_:)), "\(index + 1)", [.command, .option], target: self)
            shows.tag = index
            return shows
        } + ThreadPart.allCases.enumerated().compactMap { index, part in
            part.keys.map { keys in
                let shows = item("Show \(part.said)", #selector(ShellApp.showThreadPart(_:)), keys.key, keys.modifiers, target: self)
                shows.tag = index
                return shows
            }
        } + [item("Expand Terminal", #selector(ShellApp.expandTerminal(_:)), "", target: self)]
        let go: [NSMenuItem] = [
            item(ShellWords.back, #selector(ShellApp.goBack(_:)), Self.backShortcut, target: self), item(ShellWords.forward, #selector(ShellApp.goForward(_:)), Self.forwardShortcut, target: self), .separator(),
            item(ShellWords.jumpItem, #selector(ShellApp.jump(_:)), "k", target: self),
        ]
        var windows: [NSMenuItem] = [
            item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"), .separator(),
            item("Show Previous Terminal", #selector(ShellApp.showPreviousTerminal(_:)), "{", [.command, .shift], target: self),
            item("Show Next Terminal", #selector(ShellApp.showNextTerminal(_:)), "}", [.command, .shift], target: self),
        ]
        windowShipped = windows.count
        windows += listed()
        let windowItem = submenu("Window", windows)
        windowMenu = windowItem.submenu
        return SystemMenu.menu("", [submenu(Self.title, app), submenu("File", file), submenu("Edit", edit), submenu("View", view), submenu(ShellWords.go, go), windowItem])
    }

    /// What marks the Window menu's items for the terminals, so a relisting removes only those.
    static let listedTerminal = NSUserInterfaceItemIdentifier("sail.listedTerminal")

    /// The terminals as the Window menu lists them after its own items, signed in or not: a separator, then each, the first eight
    /// on ⌘1 to ⌘8, and the hidden ⌘9 for the last, the one chosen ticked.
    func listed() -> [NSMenuItem] {
        let rows = terminals.rows
        guard let last = rows.last else { return [] }
        let made = rows.enumerated().map { index, row in
            let terminal = SystemMenu.item(row.title, key: index < 8 ? "\(index + 1)" : "", action: #selector(chooseTerminal(_:)), target: self)
            terminal.representedObject = row.session
            terminal.state = row.session == terminals.model.chosen ? .on : .off
            return terminal
        }
        let nine = SystemMenu.hidden(SystemMenu.item(last.title, key: "9", action: #selector(chooseTerminal(_:)), target: self))
        nine.representedObject = last.session
        let items = [.separator()] + made + [nine]
        items.forEach { $0.identifier = Self.listedTerminal }
        return items
    }

    /// The Window menu's terminals listed again where they were, as they are now; any other item stays as it is.
    func listTerminals() {
        let now = (terminals.rows, terminals.model.chosen)
        guard let windowMenu, listedRows.map({ $0.0 != now.0 || $0.1 != now.1 }) ?? true else { return }
        listedRows = now
        let at = windowMenu.items.firstIndex { $0.identifier == Self.listedTerminal } ?? min(windowShipped, windowMenu.items.count)
        windowMenu.items.filter { $0.identifier == Self.listedTerminal }.forEach(windowMenu.removeItem)
        for (offset, item) in listed().enumerated() { windowMenu.insertItem(item, at: at + offset) }
    }

    /// A terminal of the Window menu's: Terminals shown with it chosen.
    @objc func chooseTerminal(_ sender: NSMenuItem) {
        guard let session = sender.representedObject as? String else { return }
        jumpField.shut()
        show(.terminals(session))
    }

    /// File ▸ New Terminal (⌘T): Terminals shown, a terminal opened in it, as the side panel's `+` there opens one.
    @objc func newTerminal(_: Any?) {
        jumpField.shut()
        showWork()
        channels.newTerminal()
    }

    /// File ▸ Close Terminal (⌘W): the chosen terminal closed, as its row's Close does.
    @objc func closeTerminal(_: Any?) {
        guard let session = terminals.model.chosen else { return }
        terminals.close(session)
    }

    /// View ▸ Show Terminals (⇧⌘T): Terminals shown, as its row in the side panel does.
    @objc func showTerminals(_: Any?) {
        jumpField.shut()
        showWork()
        channels.showTerminals()
    }

    /// Window ▸ Show Previous and Show Next Terminal: the terminal before or after the one chosen, shown, the jump field shut first.
    @objc func showPreviousTerminal(_: Any?) {
        jumpField.shut()
        showWork()
        channels.showTerminals()
        terminals.step(-1)
    }

    @objc func showNextTerminal(_: Any?) {
        jumpField.shut()
        showWork()
        channels.showTerminals()
        terminals.step(1)
    }

    /// View ▸ Show Latency: the chosen terminal's figures over it, or hidden.
    @objc func toggleLatency(_ sender: Any?) {
        terminals.toggleLatency(sender)
    }

    /// ⌥⌘1 to ⌥⌘3 (a view a digit, in the switch's order), View ▸ Show Threads, Board and Environment: the channel shown switches to
    /// that view, as its header's switch does.
    @objc func showChannelPart(_ sender: Any?) {
        guard let part = Self.channelPart(of: sender as? NSMenuItem) else { return }
        if part != channels.part { jumpField.shut() }
        _ = channels.pick(part)
    }

    /// ⌥⌘T and ⌥⌘F, View ▸ Show Terminal and Show Files: the open thread's part opened beside its conversation, or closed where it
    /// is open, as its header's button does.
    @objc func showThreadPart(_ sender: Any?) {
        guard let part = Self.threadPart(of: sender as? NSMenuItem) else { return }
        if part == .files, filesInTerminals { return terminals.toggleFiles() }
        _ = channels.pane.toggle(part)
    }

    /// View ▸ Expand Terminal: the open thread's Terminal takes the whole canvas, or gives it back, as its drawer's Expand does.
    @objc func expandTerminal(_: Any?) {
        channels.pane.toggleExpanded()
    }

    /// View ▸ Show Files acts on the Files beside a Cloud session, not a thread's: Terminals shows in the window shown.
    var filesInTerminals: Bool {
        section == .work && channels.terminalsChosen && shown(window)
    }

    /// The thread's part a View item opens, by its place among them.
    static func threadPart(of item: NSMenuItem?) -> ThreadPart? {
        item.flatMap { ThreadPart.allCases.indices.contains($0.tag) ? ThreadPart.allCases[$0.tag] : nil }
    }

    /// View ▸ Show Configure: Configure shown on the page chosen last, as the rail's Configure does, the jump field shut first.
    @objc func showConfigure(_: Any?) {
        show(Destination.configure)
    }

    /// ⇧⌘I, View ▸ Show Inbox: the person's inbox shown, as its row in the side panel does, the jump field shut first.
    @objc func showInbox(_: Any?) {
        if !channels.inboxChosen { jumpField.shut() }
        showWork()
        channels.showInbox()
    }

    /// The channel view a View item shows, by its place among them.
    static func channelPart(of item: NSMenuItem?) -> ChannelPart? {
        item.flatMap { ChannelPart.allCases.indices.contains($0.tag) ? ChannelPart.allCases[$0.tag] : nil }
    }

    /// ⌘\, View ▸ Show Sidebar, and the band's sidebar toggle: the side panel hidden or shown again. The jump field, whose line
    /// moves with the content beside the side panel, is left first.
    @objc func toggleSidebar(_: Any?) {
        model.sheetUp = window.attachedSheet != nil
        guard sidebarCommand.enabled else { return }
        jumpField.leave()
        let panelHeld = (KeyHolder.of(window.firstResponder) as? NSView).map { held in
            window.contentView.map(held.isDescendant(of:)) == true && !held.isDescendant(of: panes)
        } == true
        model.toggleSidePanel()
        if panelHeld, model.sidePanelHidden { channels.giveKeys() }
    }

    /// What ⌘\ says and does now: whether it hides the sidebar, not shows it, and the true reason when it does nothing.
    var sidebarCommand: ShellModel.SidebarCommand {
        model.sidebarCommand
    }
}

extension ShellApp: NSMenuItemValidation {
    /// Every item says whether it acts now. View ▸ ⌘\ says what it will do, and is off, with its reason, where it does nothing;
    /// View ▸ Show Threads, Board and Environment are on only while a channel shows in the window shown and no sheet, the view shown
    /// ticked; View ▸ Show Inbox and Show Terminals while someone is signed in and the window shows with no sheet, ticked while each
    /// shows; View ▸ Show Terminal and Show Files are on only for the owner of the thread shown in the window shown, and no sheet,
    /// while Sail asks the server or the part is open to close, each saying Hide while its part is open, and why it is off where
    /// Sail does not ask the server; off, each lets go of its key (⌥⌘T, ⌥⌘F), so the chord goes on to whatever holds the keys, a
    /// terminal among them: AppKit asks the menu bar for its items' state before it matches a key, and an item that is off but
    /// keeps its key takes the chord and does nothing. View ▸ Expand Terminal is on while the thread shown offers its Terminal the whole canvas,
    /// saying Collapse while it fills it. This Mac's terminals need no sign-in: File ▸ New Terminal and View ▸ Show Terminals are
    /// on with no sheet, Show Terminals ticked while Terminals shows; Close Terminal and View ▸ Show Latency while Terminals shows a
    /// terminal; Window's terminals and Show Previous and Next Terminal while there are terminals to go to. Sail ▸ Check for Updates is off, with its reason, for a build that is no release or
    /// while no one is signed in; Sail ▸ Change Server and Sign Out are off where there is no session to forget or a person's
    /// action is under way; View ▸ Show Configure as Show Inbox is, ticked while Configure shows.
    public func validateMenuItem(_ item: NSMenuItem) -> Bool {
        let free = window.attachedSheet == nil, signedIn = !welcoming && flow.standing != nil
        let inTerminals = section == .work && channels.terminalsChosen && shown(window)
        switch item.action {
        case #selector(changeServer(_:)), #selector(signOut(_:)):
            return flow.canSignOut
        case #selector(checkForUpdates(_:)):
            item.toolTip = updatesOff
            return updatesOff == nil
        case #selector(downloadFiles(_:)):
            item.title = FilesPanel.download
            return false
        case #selector(showChannelPart(_:)):
            let part = Self.channelPart(of: item)
            item.state = !channels.elsewhere && channels.part == part ? .on : .off
            return section == .work && signedIn && shown(window) && !channels.elsewhere && channels.header?.parts != nil && free
        case #selector(showThreadPart(_:)):
            guard let part = Self.threadPart(of: item), let keys = part.keys else { return false }
            if part == .files, filesInTerminals {
                let on = terminals.cloud != nil && free
                item.title = "\(terminals.filesBeside ? "Hide" : "Show") \(part.said)"
                item.toolTip = nil
                item.keyEquivalent = on ? keys.key : ""
                return on
            }
            let offered = channels.pane.offers(part)
            let on = offered.enabled && shown(window) && !channels.pane.isHiddenOrHasHiddenAncestor && free
            item.title = "\(offered.open ? "Hide" : "Show") \(part.said)"
            item.toolTip = offered.why
            item.keyEquivalent = on ? keys.key : ""
            return on
        case #selector(expandTerminal(_:)):
            item.title = channels.pane.expands.expanded ? "Collapse Terminal" : "Expand Terminal"
            return channels.pane.expands.enabled && shown(window) && !channels.pane.isHiddenOrHasHiddenAncestor && free
        case #selector(goBack(_:)), #selector(goForward(_:)):
            return free && !asking && history.can(item.action == #selector(goBack(_:)) ? -1 : 1, restorable)
        case #selector(jump(_:)):
            return shown(window) && free
        case #selector(showInbox(_:)):
            item.state = section == .work && channels.inboxChosen ? .on : .off
            return signedIn && shown(window) && channels.store?.me != nil && free
        case #selector(showTerminals(_:)):
            item.state = section == .work && channels.terminalsChosen ? .on : .off
            return shown(window) && free
        case #selector(newTerminal(_:)), #selector(chooseTerminal(_:)):
            return free
        case #selector(closeTerminal(_:)), #selector(toggleLatency(_:)):
            return inTerminals && terminals.chosen != nil && free
        case #selector(showPreviousTerminal(_:)), #selector(showNextTerminal(_:)):
            return free && terminals.model.terminals.count > 1
        case #selector(showConfigure(_:)):
            item.state = section == .work && channels.configureChosen ? .on : .off
            return signedIn && shown(window) && channels.store?.me != nil && free
        case #selector(toggleSidebar(_:)):
            let command = sidebarCommand
            item.title = command.hides ? ShellWords.hideSidebarItem : ShellWords.showSidebarItem
            item.toolTip = command.reason
            return command.enabled
        default:
            return true
        }
    }
}
