import AppKit
import SailControls
import SailDesign
import SailKitTestSupport
import SailLook
@testable import SailShell
import Testing

/// The window's band in a window never shown: where its controls stand at widths and right to left,
/// what the place line says, the places the shell visits and Back and Forward walk through the
/// paths a click takes, the sidebar toggle in each section, the Go menu and its keys, and what the
/// jump field lists. Terminals are opened on a ``FakeRunnerDoor`` playing this Mac's host.
@MainActor @Suite struct WindowBandTests {
    init() {
        ExitWatch.install()
    }

    static let side = Look.Size.controlSmall

    /// DESIGN.md's window: the band the title row, its first control 12 pt after the buttons, the
    /// place line no narrower than 160 pt; the Company Rail 52 pt with its company's 30 pt tile, the 28 pt avatar and a 2 pt bar
    /// beside the company shown; the side panel's navigation rows 30 pt.
    @Test func theWindowsMeasuresAreDesignsOwn() {
        #expect(ShellApp.titleRow == NSWindow.titleRow && WindowBand.gap == Look.Space.m && PlaceLine.least == 160 && PlaceLine.height == Look.Size.controlSmall)
        #expect(Rail.width == 52 && ShellMeasure.tile == 30 && ShellMeasure.avatar == 28 && ShellMeasure.indicator == 2 && ShellMeasure.navRow == 30)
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

    /// At the usual window the place line is as wide as reads well, centred over the content, Back
    /// and Forward just before it; narrow, it gives way to its least and never meets the toggle or
    /// passes the band's end.
    @Test(arguments: [(1100.0, 200.0 ... 1100.0), (900, 300 ... 900), (420, 0 ... 420), (300, 0 ... 300)])
    func theControlsStandApartAtEveryWidth(_ width: Double, _ over: ClosedRange<Double>) {
        let laid = WindowBand.laid(width: width, leading: WindowBand.gap, over: over, button: Self.side)
        let line = laid.line, wanted = min(Look.readableWidth, over.upperBound - over.lowerBound - 2 * Look.Space.x3l)
        #expect(laid.sidebar == WindowBand.gap)
        #expect(laid.back >= laid.sidebar + Self.side + WindowBand.gap - 0.01, "\(width): Back at \(laid.back) meets the toggle")
        #expect(abs(laid.forward - (laid.back + Self.side + WindowBand.navGap)) < 0.01 && abs(line.lowerBound - (laid.forward + Self.side + WindowBand.lineGap)) < 0.01)
        #expect(line.upperBound <= width - WindowBand.gap + 0.01, "\(width): the line \(line) passes the band's end")
        if wanted >= PlaceLine.least, line.upperBound - line.lowerBound >= wanted - 0.01 {
            #expect(abs((line.lowerBound + line.upperBound) / 2 - (over.lowerBound + over.upperBound) / 2) < 0.5, "\(width): the line \(line) is not centred over \(over)")
        } else {
            #expect(line.upperBound - line.lowerBound <= max(wanted, PlaceLine.least) + 0.01, "\(width): the line \(line) grew past what it wants")
        }
    }

    /// Laid in a band, its controls stand where ``WindowBand/laid`` says, centred in the row, and
    /// right to left mirrored; its empty part hit-tests to nothing, its controls to themselves, and
    /// neither the place line nor a button moves the window.
    @Test(arguments: [NSUserInterfaceLayoutDirection.leftToRight, .rightToLeft])
    func theBandLaysItsControlsAndLeavesItsEmptyPartToTheTitleBar(_ direction: NSUserInterfaceLayoutDirection) throws {
        let band = WindowBand(look: .light, mono: try LabelFont(directory: LookTests.fonts))
        band.userInterfaceLayoutDirection = direction
        band.frame = NSRect(x: 0, y: 0, width: 900, height: ShellApp.titleRow)
        band.layoutSubtreeIfNeeded()
        let laid = WindowBand.laid(width: 900, leading: WindowBand.gap, over: nil, button: Self.side)
        let rightToLeft = direction == .rightToLeft
        func leadingX(_ view: NSView) -> Double {
            let box = (view as? SailButton).map { $0.alignmentRect(forFrame: $0.frame) } ?? view.frame
            return rightToLeft ? 900 - Double(box.maxX) : Double(box.minX)
        }
        #expect(abs(leadingX(band.sidebar) - laid.sidebar) < 0.5 && abs(leadingX(band.back) - laid.back) < 0.5 && abs(leadingX(band.forward) - laid.forward) < 0.5)
        #expect(abs(leadingX(band.line) - laid.line.lowerBound) < 0.5 && abs(Double(band.line.frame.midY) - ShellApp.titleRow / 2) < 0.5, "\(direction): the line \(band.line.frame)")
        #expect(band.hitTest(NSPoint(x: 450, y: 2)) == nil && band.hitTest(NSPoint(x: rightToLeft ? 899 : 1, y: 19)) == nil, "the empty band took a click")
        let middle = NSPoint(x: band.line.frame.midX, y: band.line.frame.midY)
        #expect(band.hitTest(middle) === band.line && !band.line.mouseDownCanMoveWindow && !band.back.mouseDownCanMoveWindow && !band.sidebar.mouseDownCanMoveWindow)
        #expect(band.sidebar.tip != nil && band.back.tip != nil && band.forward.tip != nil && band.line.tip != nil, "an icon button has no tooltip")
    }

    /// The section's controls stand at the band's trailing end, `gap` in from it and a cluster's gap apart, at every width and with
    /// none to three of them; the place line ends a group's gap before the first, giving way to them before they give way to it, and
    /// never meets Back.
    @Test func theSectionsControlsStandAtTheEndAndThePlaceLineGivesWay() {
        for count in 0 ... 3 {
            for width in stride(from: 300.0, through: 1600, by: 25) {
                let over = (width / 4) ... width
                let laid = WindowBand.laid(width: width, leading: WindowBand.gap, over: over, button: Self.side, trailing: count), plain = WindowBand.laid(width: width, leading: WindowBand.gap, over: over, button: Self.side)
                #expect(laid.trailing.count == count, "\(width) \(count)")
                for (index, x) in laid.trailing.enumerated() {
                    #expect(abs(x - (width - WindowBand.gap - Double(count - index) * Self.side - Double(count - 1 - index) * WindowBand.controlsGap)) < 0.01, "\(width) \(count): \(laid.trailing)")
                }
                if let first = laid.trailing.first {
                    #expect(laid.line.upperBound <= first - WindowBand.lineGap + 0.01, "\(width) \(count): the line \(laid.line) meets the controls at \(first)")
                } else {
                    #expect(laid.line == plain.line && laid.back == plain.back, "\(width): with none it lays as before")
                }
                #expect(laid.back >= laid.sidebar + Self.side + WindowBand.gap - 0.01 || laid.line.upperBound - laid.line.lowerBound <= 0.01, "\(width) \(count): Back at \(laid.back) meets the toggle")
                #expect(laid.line.upperBound - laid.line.lowerBound <= plain.line.upperBound - plain.line.lowerBound + 0.01, "\(width) \(count): the line grew")
            }
        }
        let laid = WindowBand.laid(width: 1200, leading: WindowBand.gap, over: 300 ... 1200, button: Self.side, trailing: 3)
        #expect(laid.trailing == [1096.0, 1128, 1160] && WindowBand.controlsGap == Look.Space.xs)
    }

    /// The controls a section sets are the band's, laid where ``WindowBand/laid`` says, those hidden left out, mirrored right to
    /// left; set again, those no longer set leave it.
    @Test(arguments: [NSUserInterfaceLayoutDirection.leftToRight, .rightToLeft])
    func theBandLaysTheSectionsControls(_ direction: NSUserInterfaceLayoutDirection) throws {
        let mono = try LabelFont(directory: LookTests.fonts)
        let band = WindowBand(look: .light, mono: mono), actions = ThreadActions(look: .light, mono: mono)
        actions.drawers = [.terminal, .files]
        actions.task = ThreadTask(said: nil, offers: [.addToBoard])
        band.userInterfaceLayoutDirection = direction
        band.frame = NSRect(x: 0, y: 0, width: 900, height: ShellApp.titleRow)
        band.trailing = actions.buttons
        band.layoutSubtreeIfNeeded()
        let laid = WindowBand.laid(width: 900, leading: WindowBand.gap, over: nil, button: Self.side, trailing: 3), rightToLeft = direction == .rightToLeft
        for (button, x) in zip(actions.buttons, laid.trailing) {
            let box = button.alignmentRect(forFrame: button.frame)
            #expect(button.superview === band && abs((rightToLeft ? 900 - Double(box.maxX) : Double(box.minX)) - x) < 0.5 && abs(Double(box.midY) - ShellApp.titleRow / 2) < 0.5, "\(button.title) at \(box)")
            #expect(button.userInterfaceLayoutDirection == direction && band.hitTest(NSPoint(x: box.midX, y: box.midY)) === button)
        }
        let line = band.line.frame
        #expect(rightToLeft ? Double(line.minX) >= 900 - laid.trailing[0] + WindowBand.lineGap - 0.5 : Double(line.maxX) <= laid.trailing[0] - WindowBand.lineGap + 0.5, "the line \(line)")
        let more = actions.more
        actions.drawers = []
        band.trailing = actions.buttons
        #expect(actions.files.superview == nil && actions.terminal.superview == nil && more.superview === band)
        band.trailing = []
        #expect(more.superview == nil && band.subviews.allSatisfy { !($0 === more) })
    }

    /// The place line says the place's parts, the last in full ink, a chevron between.
    @Test func thePlaceLineSaysThePartsTheLastStrong() throws {
        let line = PlaceLine(look: .light, mono: try LabelFont(directory: LookTests.fonts))
        line.parts = ["# app", "Fix the flaky upload test"]
        #expect(line.said.string == "# app \(ShellWords.between) Fix the flaky upload test")
        let last = line.said.attribute(.foregroundColor, at: line.said.length - 1, effectiveRange: nil) as? NSColor
        #expect(last == NSColor(Look.light.text) && line.accessibilityValue() as? String == line.said.string)
    }

    /// While it is the jump field the place line is no element of its own to VoiceOver, which reads the field, and says nothing on
    /// hover; back, it is the button saying Jump to Place again.
    @Test func thePlaceLineStandsAsideWhileItIsTheField() throws {
        let line = PlaceLine(look: .light, mono: try LabelFont(directory: LookTests.fonts))
        #expect(line.isAccessibilityElement() && line.tip == ShellWords.jump)
        line.editing = true
        #expect(!line.isAccessibilityElement() && line.tip == nil, "the line stands as a button over the field being typed in")
        line.editing = false
        #expect(line.isAccessibilityElement() && line.tip == ShellWords.jump && line.accessibilityHelp() == ShellWords.jump)
    }

    /// The side panel's Inbox says its open items to VoiceOver, and nothing more while none is open.
    @Test func theInboxRowSaysItsCountToVoiceOver() throws {
        let sidebar = ChannelsSidebar(look: .light, mono: try LabelFont(directory: LookTests.fonts), defaults: Support.defaults())
        func voice() -> String? {
            sidebar.list.entries.lazy.compactMap { if case let .item(item) = $0, item.id == ChannelsSidebar.inbox { item.voice } else { nil } }.first
        }
        sidebar.show(.channels([]), inbox: 3, chosen: nil)
        #expect(voice() == "\(InboxWords.inbox), \(InboxWords.open(3))")
        sidebar.show(.channels([]), inbox: 0, chosen: nil)
        #expect(voice() == InboxWords.inbox)
    }

    /// Places visited, settled, are the history: Terminals with each terminal chosen, then the Account; Back and Forward walk them
    /// through the side panel and the terminal's own choice, a terminal closed is passed; neither is offered at its end.
    @Test func backAndForwardWalkThePlacesAndTheTerminals() async throws {
        let door = try FakeRunnerDoor(thisMac: true)
        defer { door.stop() }
        let (shell, sessions) = try await Self.terminals(2, at: door)
        shell.show(.terminals(sessions[1]))
        shell.settle()
        shell.channels.sidebar.onTerminal(sessions[0], false)
        shell.settle()
        shell.show(.account)
        shell.settle()
        #expect(shell.history.entries.suffix(3) == [.terminals(sessions[1]), .terminals(sessions[0]), .account], "\(shell.history.entries)")
        #expect(shell.band.back.isEnabled && !shell.band.forward.isEnabled)
        #expect(shell.band.line.parts == [Rail.Item.account.title])
        shell.goBack(nil)
        shell.settle()
        let first = try #require(shell.terminals.rows.first { $0.session == sessions[0] }).title
        #expect(shell.section == .work && shell.terminals.model.chosen == sessions[0] && shell.band.line.parts == [TerminalsWords.terminals, first])
        shell.goBack(nil)
        shell.settle()
        #expect(shell.terminals.model.chosen == sessions[1] && shell.band.forward.isEnabled)
        #expect(shell.history.entries.suffix(3) == [.terminals(sessions[1]), .terminals(sessions[0]), .account], "walking pushed: \(shell.history.entries)")
        TerminalsAtADoor.close(sessions[0], in: shell.terminals, window: shell.window)
        try #require(await Support.until(10) { shell.terminals.model.terminals.map(\.session) == [sessions[1]] }, "the terminal never closed")
        shell.goForward(nil)
        shell.settle()
        #expect(shell.section == .account, "Forward did not pass the terminal closed: \(String(describing: shell.currentPlace))")
        #expect(!shell.band.forward.isEnabled)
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

    /// The band moving into full screen, or out, while the jump field is open leaves the field
    /// first, the keys given back; a field the window will not give the keys to stays shut.
    @Test func theBandMovingLeavesTheJumpField() throws {
        let shell = try Support.shell(.light)
        shell.placeTheBand()
        shell.jump(nil)
        try #require(shell.jumpField.isOpen && shell.band.line.editing, "⌘K opened no field in the band")
        shell.placeTheBand(fullScreen: true)
        #expect(!shell.jumpField.isOpen && !shell.band.line.editing && shell.window.firstResponder !== shell.band.line.field.currentEditor())
        shell.band.line.field.isEnabled = false
        shell.jump(nil)
        #expect(!shell.jumpField.isOpen && !shell.band.line.editing, "a field that cannot take the keys was left open")
    }

    /// With nothing visited the jump field opens with no list, and still watches what leaves it, while it is open and only then:
    /// the window giving up the keys, and a press outside the line; ended, it holds the keys from no terminal.
    @Test func theJumpFieldWithNoListStillLeaves() async throws {
        let shell = try Support.shell(.light)
        shell.placeTheBand()
        let left = Notification.Name("jump-\(UUID().uuidString)")
        shell.jumpField.keysLeft = left
        shell.jump(nil)
        try #require(shell.jumpField.isOpen && !shell.jumpField.picker.isOpen, "⌘K opened no field, or a list with nothing visited")
        #expect(shell.jumpField.watching && shell.terminals.keysElsewhere())
        NotificationCenter.default.post(name: left, object: shell.window)
        #expect(await Support.until { !shell.jumpField.isOpen }, "the window gave up the keys and the field stayed open")
        #expect(!shell.jumpField.watching && !shell.band.line.editing && !shell.terminals.keysElsewhere())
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
        shell.placeTheBand()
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
        #expect(!shell.jumpField.isOpen && !shell.band.line.editing && !shell.terminals.keysElsewhere(), "\(move) left the jump field open")
    }

    /// Into full screen and out twice: each time back, the band's controls stand where its place
    /// beside the window buttons puts them, laid again from where it now stands in the window.
    @Test func theBandsControlsFollowItInAndOutOfFullScreenTwice() throws {
        let shell = try Support.shell(.light)
        let band = shell.band
        shell.placeTheBand()
        for round in 1 ... 2 {
            shell.placeTheBand(fullScreen: true)
            band.layoutSubtreeIfNeeded()
            shell.placeTheBand(fullScreen: false)
            shell.fitTheBand(fullScreen: false)
            band.layoutSubtreeIfNeeded()
            let start = Double(band.convert(NSPoint.zero, to: nil).x), width = Double(band.bounds.width), span = shell.contentSpan()
            let laid = WindowBand.laid(width: width, leading: band.leading, over: (span.lowerBound - start) ... (span.upperBound - start), button: Self.side)
            let toggle = band.sidebar.alignmentRect(forFrame: band.sidebar.frame), line = band.line.frame
            #expect(abs(Double(toggle.minX) - laid.sidebar) < 0.5 && abs(Double(line.minX) - laid.line.lowerBound) < 0.5,
                    "round \(round): the toggle at \(toggle.minX), the line at \(line.minX), not \(laid.sidebar) and \(laid.line.lowerBound), the band from \(start)")
        }
    }

    /// Tab and Shift-Tab in the jump field move along its list, never the keys out of it.
    @Test func tabMovesAlongTheList() throws {
        let shell = try Support.shell(.light)
        for command in [#selector(NSResponder.insertTab(_:)), #selector(NSResponder.insertBacktab(_:))] {
            #expect(shell.jumpField.control(shell.band.line.field, textView: NSTextView(), doCommandBy: command), "\(command) left the field")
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

    /// The band's sidebar toggle is ⌘\'s: Channels hides its sidebar and shows it again, the threads
    /// taking its room, the toggle saying what it will do; in the account it is off with why.
    @Test func theSidebarToggleHidesChannelsSidebarAndSaysWhatItWillDo() throws {
        let (shell, _, _) = try ChannelsViewTests.shell()
        shell.flow.show(AccountPaneTests.someone)
        shell.showWork()
        shell.settle()
        let view = shell.channels
        view.frame = NSRect(x: 0, y: 0, width: ChannelsViewTests.card, height: 600)
        view.layoutSubtreeIfNeeded()
        #expect(shell.band.sidebar.isEnabled && shell.band.sidebar.title == ShellWords.hideSidebar)
        shell.band.sidebar.performClick(nil)
        view.layoutSubtreeIfNeeded()
        #expect(view.tucked && view.sidebar.isHidden && view.threads.frame.minX == 0, "the sidebar did not give its room: \(view.threads.frame)")
        #expect(shell.band.sidebar.title == ShellWords.showSidebar && shell.sidebarCommand.enabled)
        shell.toggleSidebar(nil)
        view.layoutSubtreeIfNeeded()
        #expect(!view.tucked && !view.sidebar.isHidden && view.threads.frame.minX == view.sidebar.frame.maxX)
        shell.show(.account)
        shell.settle()
        #expect(!shell.band.sidebar.isEnabled && shell.band.sidebar.why != nil, "the account's toggle is on, or mute")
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
