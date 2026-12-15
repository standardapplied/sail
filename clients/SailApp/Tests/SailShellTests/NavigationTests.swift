import AppKit
import SailControls
import SailDesign
import SailKitTestSupport
import SailLook
@testable import SailShell
import Testing

/// How the window moves, in a window never shown: the places the shell visits and Back and Forward walk through the paths a click
/// takes, restoring the destination and its side panel; ⌘\ in each section; the Go menu and its keys; and what the jump field
/// lists. Terminals are opened on a ``FakeRunnerDoor`` playing this Mac's host.
@MainActor @Suite struct NavigationTests {
    init() {
        ExitWatch.install()
    }

    /// The shell signed in on a host the door plays, its terminals listed and `count` opened by File ▸ New Terminal, each
    /// attached: their sessions, in the order they are listed.
    static func terminals(_ count: Int, at door: FakeRunnerDoor) async throws -> (ShellApp, [String]) {
        let (shell, _, _) = try ChannelsViewTests.shell(host: TerminalsAtADoor.host(at: door))
        shell.flow.show(AccountPaneTests.someone)
        let terminals = shell.terminals
        terminals.restore()
        try #require(await Support.until(10) { terminals.listing == .listed }, "the host was never listed: \(terminals.listing)")
        for _ in 0 ..< count {
            shell.newTerminal(nil)
        }
        try #require(await Support.until(10) { terminals.panes.count == count && terminals.panes.values.allSatisfy(\.attachedOnce) }, "the terminals did not attach")
        return (shell, terminals.model.terminals.map(\.session))
    }

    /// The search line says Search and the company, as a field's placeholder in the tertiary ink, and says it to VoiceOver; the
    /// jump field it turns into has the same words as its placeholder.
    @Test func theSearchLineSaysTheCompany() throws {
        let line = SearchLine(look: .light, mono: try LabelFont(directory: LookTests.fonts))
        #expect(line.words == "Search Sail" && line.accessibilityLabel() == ShellWords.searchLine)
        line.company = "Harbor Works"
        #expect(line.said.string == "Search Harbor Works" && line.accessibilityValue() as? String == "Search Harbor Works")
        let ink = line.said.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
        #expect(ink == NSColor(Look.light.textTertiary) && line.field.placeholderAttributedString?.string == "Search Harbor Works")
    }

    /// While it is the jump field the search line is no element of its own to VoiceOver, which reads the field, and says nothing on
    /// hover; back, it is the button saying Jump to Place again.
    @Test func theSearchLineStandsAsideWhileItIsTheField() throws {
        let line = SearchLine(look: .light, mono: try LabelFont(directory: LookTests.fonts))
        #expect(line.isAccessibilityElement() && line.tip == ShellWords.jump)
        line.editing = true
        #expect(!line.isAccessibilityElement() && line.tip == nil, "the line stands as a button over the field being typed in")
        line.editing = false
        #expect(line.isAccessibilityElement() && line.tip == ShellWords.jump && line.accessibilityHelp() == ShellWords.jump)
    }

    /// Places visited, settled, are the history: Terminals with each terminal chosen, then the Account; Back and Forward walk them
    /// through the side panel and the terminal's own choice, a terminal closed is passed; neither is offered at its end.
    @Test func backAndForwardWalkThePlacesAndTheTerminals() async throws {
        let door = try FakeRunnerDoor(thisMac: true)
        defer { door.stop() }
        let (shell, sessions) = try await Self.terminals(2, at: door)
        shell.show(.terminals(sessions[1]))
        shell.settle()
        shell.channels.terminalsPanel.onChoose(sessions[0], false)
        shell.settle()
        shell.show(.account)
        shell.settle()
        #expect(shell.history.entries.suffix(3) == [.terminals(sessions[1]), .terminals(sessions[0]), .account], "\(shell.history.entries)")
        #expect(shell.model.canGoBack && !shell.model.canGoForward)
        #expect(shell.words(of: shell.currentPlace ?? .inbox) == [RailWords.account] && shell.model.chosen == nil)
        shell.goBack(nil)
        shell.settle()
        let first = try #require(shell.terminals.rows.first { $0.session == sessions[0] }).title
        #expect(shell.section == .work && shell.terminals.model.chosen == sessions[0] && shell.words(of: shell.currentPlace ?? .inbox) == [TerminalsWords.terminals, first])
        #expect(shell.model.chosen == .terminals && shell.model.sidePanel == .terminals && shell.model.showsSidePanel)
        shell.goBack(nil)
        shell.settle()
        #expect(shell.terminals.model.chosen == sessions[1] && shell.model.canGoForward)
        #expect(shell.history.entries.suffix(3) == [.terminals(sessions[1]), .terminals(sessions[0]), .account], "walking pushed: \(shell.history.entries)")
        TerminalsAtADoor.close(sessions[0], in: shell.terminals, window: shell.window)
        try #require(await Support.until(10) { shell.terminals.model.terminals.map(\.session) == [sessions[1]] }, "the terminal never closed")
        shell.goForward(nil)
        shell.settle()
        #expect(shell.section == .account, "Forward did not pass the terminal closed: \(String(describing: shell.currentPlace))")
        #expect(!shell.model.canGoForward)
    }

    /// Terminals visited with none open, then with one open there, is passed by Back: showing it would show the one open, so Back
    /// would go nowhere.
    @Test func terminalsWithNoneOpenIsPassedOnceOneIs() async throws {
        let door = try FakeRunnerDoor(thisMac: true)
        defer { door.stop() }
        let (shell, _, _) = try ChannelsViewTests.shell(host: TerminalsAtADoor.host(at: door))
        shell.flow.show(AccountPaneTests.someone)
        shell.terminals.restore()
        try #require(await Support.until(10) { shell.terminals.listing == .listed })
        shell.show(.account)
        shell.settle()
        shell.showTerminals(nil)
        shell.settle()
        #expect(shell.history.current == .terminals(nil))
        shell.newTerminal(nil)
        let session = try #require(shell.terminals.model.chosen)
        shell.settle()
        #expect(shell.history.current == .terminals(session) && shell.restorable(.terminals(nil)) == nil)
        shell.goBack(nil)
        shell.settle()
        #expect(shell.section == .account, "Back stopped on Terminals with none open: \(String(describing: shell.currentPlace))")
    }

    /// A check that finds the same person again keeps the places; signing out forgets them.
    @Test func theHistoryIsThePersonsAcrossChecks() throws {
        let shell = try Support.shell(.light)
        shell.flow.show(AccountPaneTests.someone)
        shell.show(.account)
        shell.settle()
        shell.showTerminals(nil)
        shell.settle()
        let kept = shell.history.entries
        shell.flow.show(AccountPaneTests.someone)
        shell.settle()
        #expect(Array(shell.history.entries.prefix(kept.count)) == kept, "a check of the same person forgot \(kept)")
        shell.flow.show(nil)
        #expect(!shell.history.entries.contains(.account), "signing out kept the places: \(shell.history.entries)")
    }

    /// With nothing visited the jump field opens with no list, and still watches what leaves it, while it is open and only then:
    /// the window giving up the keys, and a press outside the line; ended, it holds the keys from no terminal.
    @Test func theJumpFieldWithNoListStillLeaves() async throws {
        let shell = try Support.shell(.light)
        shell.window.displayIfNeeded()
        let left = Notification.Name("jump-\(UUID().uuidString)")
        shell.jumpField.keysLeft = left
        shell.jump(nil)
        try #require(shell.jumpField.isOpen && !shell.jumpField.picker.isOpen, "⌘K opened no field, or a list with nothing visited")
        #expect(shell.jumpField.watching && shell.terminals.keysElsewhere())
        NotificationCenter.default.post(name: left, object: shell.window)
        #expect(await Support.until { !shell.jumpField.isOpen }, "the window gave up the keys and the field stayed open")
        #expect(!shell.jumpField.watching && !shell.line.editing && !shell.terminals.keysElsewhere())
        shell.jump(nil)
        let outside = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown, location: NSPoint(x: 5, y: 5), modifierFlags: [], timestamp: 0, windowNumber: shell.window.windowNumber, context: nil, eventNumber: 0,
            clickCount: 1, pressure: 1
        ))
        shell.jumpField.clickedAnywhere(outside)
        #expect(await Support.until { !shell.jumpField.isOpen }, "a press outside the line left the field open")
        #expect(!shell.jumpField.watching && !shell.terminals.keysElsewhere())
    }

    /// The window moving on while the jump field is open shuts it, so nothing is left editing and the terminals take the keys
    /// again: View ▸ Show Terminals (⇧⌘T), Account (⌘,), View ▸ Show Inbox (⇧⌘I) from Terminals, View ▸ Show Board (⌥⌘2), the
    /// sidebar toggle (⌘\), Window ▸ Show Previous and Show Next Terminal, and signing out, from a channel's place or from
    /// Terminals.
    @Test(arguments: ["terminals", "account", "inbox", "board", "sidebar", "previous", "next", "signOut", "signOutInTerminals"])
    func theWindowMovingOnShutsTheJumpField(_ move: String) throws {
        let (shell, _, _) = try ChannelsViewTests.shell()
        shell.flow.show(AccountPaneTests.someone)
        if ["inbox", "signOutInTerminals"].contains(move) { shell.showTerminals(nil) } else { shell.showWork() }
        shell.window.displayIfNeeded()
        shell.jump(nil)
        try #require(shell.jumpField.isOpen && shell.terminals.keysElsewhere())
        switch move {
        case "terminals": shell.showTerminals(nil)
        case "account": shell.showAccount(nil)
        case "inbox": shell.showInbox(nil)
        case "board":
            let board = NSMenuItem()
            board.tag = try #require(ChannelPart.allCases.firstIndex(of: .board))
            shell.showChannelPart(board)
        case "sidebar": shell.toggleSidebar(nil)
        case "previous": shell.showPreviousTerminal(nil)
        case "next": shell.showNextTerminal(nil)
        default: shell.flow.show(nil)
        }
        #expect(!shell.jumpField.isOpen && !shell.line.editing && !shell.terminals.keysElsewhere(), "\(move) left the jump field open")
    }

    /// Tab and Shift-Tab in the jump field move along its list, never the keys out of it.
    @Test func tabMovesAlongTheList() throws {
        let shell = try Support.shell(.light)
        for command in [#selector(NSResponder.insertTab(_:)), #selector(NSResponder.insertBacktab(_:))] {
            #expect(shell.jumpField.control(shell.line.field, textView: NSTextView(), doCommandBy: command), "\(command) left the field")
        }
    }

    /// Go ▸ Back and Forward hold ⌘[ and ⌘] wherever the window is, on only where they lead somewhere; Jump to Place holds ⌘K,
    /// and Go comes before Window.
    @Test func theGoMenuHoldsItsKeys() throws {
        let (shell, _, _) = try ChannelsViewTests.shell()
        shell.flow.show(AccountPaneTests.someone)
        shell.shown = { _ in true }
        let menu = shell.menu()
        let go = try #require(menu.items.first { $0.title == ShellWords.go }?.submenu)
        let back = try #require(go.items.first { $0.title == ShellWords.back }), forward = try #require(go.items.first { $0.title == ShellWords.forward })
        let jump = try #require(go.items.first { $0.title == ShellWords.jumpItem })
        #expect(jump.keyEquivalent == "k" && jump.keyEquivalentModifierMask == .command && shell.validateMenuItem(jump))
        let titles = menu.items.map(\.title)
        #expect(titles.firstIndex(of: ShellWords.go).map { $0 < (titles.firstIndex(of: "Window") ?? 0) } == true, "Go does not come before Window")
        shell.show(.account)
        shell.settle()
        #expect(!shell.validateMenuItem(back) && back.keyEquivalent == "[" && !shell.validateMenuItem(forward) && forward.keyEquivalent == "]")
        shell.showTerminals(nil)
        shell.settle()
        #expect(shell.validateMenuItem(back) && back.keyEquivalent == "[" && !shell.validateMenuItem(forward) && forward.keyEquivalent == "]", "in Terminals Back lost ⌘[")
        shell.goBack(back)
        shell.settle()
        #expect(shell.section == .account && !shell.validateMenuItem(back) && shell.validateMenuItem(forward))
    }

    /// ⌘\ and the band's toggle: Home hides its side panel and shows it again, the toggle saying what it will do; in the Inbox,
    /// which has none, and in the account it is off with why, and so while a sheet asks.
    @Test func theSidebarToggleHidesTheSidePanelAndSaysWhatItWillDo() throws {
        let (shell, _, _) = try ChannelsViewTests.shell()
        shell.flow.show(AccountPaneTests.someone)
        shell.showWork()
        shell.settle()
        let model = shell.model
        #expect(shell.sidebarCommand == ShellModel.SidebarCommand(hides: true, reason: nil) && model.showsSidePanel)
        shell.sidebar()
        #expect(model.sidePanelHidden && !model.showsSidePanel && shell.sidebarCommand == ShellModel.SidebarCommand(hides: false, reason: nil))
        shell.toggleSidebar(nil)
        #expect(!model.sidePanelHidden && model.showsSidePanel)
        shell.show(.inbox)
        shell.settle()
        #expect(shell.sidebarCommand == .off(ShellWords.noSidebar) && model.sidePanel == nil)
        shell.toggleSidebar(nil)
        #expect(!model.sidePanelHidden, "⌘\\ acted where there is no side panel")
        shell.show(.account)
        shell.settle()
        #expect(shell.sidebarCommand == .off(ShellWords.accountHasNoSidebar))
        shell.show(.home)
        let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        shell.window.beginSheet(sheet)
        #expect(model.sheetUp && shell.sidebarCommand == .off(ShellWords.sheetOpen))
        shell.toggleSidebar(nil)
        #expect(!model.sidePanelHidden, "⌘\\ acted under a sheet")
        shell.window.endSheet(sheet)
        #expect(!model.sheetUp && shell.sidebarCommand.enabled)
    }

    /// The jump field lists the terminals and channels the app holds, grouped by kind under their eyebrows, each leading with its
    /// kind's icon; before anything is typed, the places visited newest first; typed words matching nothing say so, and that
    /// searching all of Sail comes later.
    @Test func theJumpFieldListsWhatTheAppHolds() async throws {
        let door = try FakeRunnerDoor(thisMac: true)
        defer { door.stop() }
        let (shell, sessions) = try await Self.terminals(1, at: door)
        let title = try #require(shell.terminals.rows.first).title
        let targets = shell.jumpTargets()
        #expect(targets.contains(JumpTarget(.terminal, title, context: TerminalsWords.terminals, place: .terminals(sessions[0]))), "the open terminal is not listed: \(targets)")
        let ranked = Jump.rank(targets, String(title.prefix(3)), age: { _ in nil })
        let items = JumpField.items(ranked, recent: false)
        #expect(items.first?.head == ShellWords.terminals && items.first?.row.title == title && items.first?.row.lead == .icon(.terminal))
        shell.settle()
        shell.show(.account)
        shell.settle()
        #expect(shell.recentTargets().map(\.place) == [.terminals(sessions[0])], "\(shell.recentTargets())")
        #expect(JumpField.items(shell.recentTargets(), recent: true).first?.head == ShellWords.recent)
        #expect(JumpField.nothing.title == ShellWords.nothingMatches && JumpField.nothing.about == ShellWords.searchLater && JumpField.nothing.dimmed)
    }

    /// A jump through the field shows the place by its click's path and settles there as a visit; a terminal closed since it was
    /// listed is said gone.
    @Test func aJumpShowsThePlaceAndIsAVisit() async throws {
        let door = try FakeRunnerDoor(thisMac: true)
        defer { door.stop() }
        let (shell, sessions) = try await Self.terminals(2, at: door)
        let titles = shell.terminals.rows.map(\.title)
        shell.show(.account)
        shell.settle()
        shell.jumpField.onGo(JumpTarget(.terminal, titles[0], context: TerminalsWords.terminals, place: .terminals(sessions[0])))
        shell.settle()
        #expect(shell.section == .work && shell.channels.terminalsChosen && shell.terminals.model.chosen == sessions[0] && shell.history.current == .terminals(sessions[0]))
        let closed = JumpTarget(.terminal, titles[1], context: TerminalsWords.terminals, place: .terminals(sessions[1]))
        TerminalsAtADoor.close(sessions[1], in: shell.terminals, window: shell.window)
        try #require(await Support.until(10) { shell.terminals.model.terminals.map(\.session) == [sessions[0]] }, "the terminal never closed")
        #expect(!shell.shows(closed), "a terminal closed since it was listed would be jumped to")
        let gone = JumpField.gone(closed.title)
        #expect(gone.title == ShellWords.gone(closed.title).title && gone.about == ShellWords.gone(closed.title).about && gone.dimmed, "the field says nothing of a place gone")
    }
}
