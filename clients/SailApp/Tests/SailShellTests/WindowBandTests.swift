import AppKit
import SailControls
import SailDesign
import SailKitTestSupport
import SailLook
@testable import SailShell
import SailWorkbench
import Testing

/// The window's band in a window never shown: where its controls stand at widths and right to left,
/// what the place line says, the places the shell visits and Back and Forward walk through the
/// paths a click takes, the sidebar toggle in each section, the Go menu and its keys, and what the
/// jump field lists.
@MainActor @Suite struct WindowBandTests {
    init() {
        ExitWatch.install()
    }

    static let side = Look.Size.controlSmall

    /// DESIGN.md's window: the band the title row, its first control 12 pt after the buttons, the
    /// place line no narrower than 160 pt; the rail 72 pt with 36 pt tiles and a 16 pt count; the
    /// sheet's corner a box's.
    @Test func theWindowsMeasuresAreDesignsOwn() {
        #expect(ShellApp.titleRow == NSWindow.titleRow && WindowBand.gap == Look.Space.m && PlaceLine.least == 160 && PlaceLine.height == Look.Size.controlSmall)
        #expect(Rail.width == 72 && Rail.tile == Look.Size.controlLarge && Rail.badge == Look.Space.l && Rail.points == 20)
        #expect(ShellApp.sheetCorner == Look.Corner.panel && ShellApp.tabsIn - TabButton.foot == ShellApp.sheetCorner)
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

    /// The rail's Inbox says its open items to VoiceOver as the sidebar's row does, and nothing while none is open.
    @Test func theRailsInboxSaysItsCountToVoiceOver() throws {
        let rail = Rail(look: .light, items: Rail.Item.shown(channels: true))
        let inbox = try #require(rail.button(.inbox))
        rail.inboxOpen = 3
        #expect(inbox.accessibilityValue() as? String == InboxWords.open(3))
        rail.inboxOpen = 0
        #expect(inbox.accessibilityValue() as? String == nil)
    }

    /// Sections visited as the rail chooses them, settled, are the history; Back and Forward walk
    /// them through the rail and the tab's own selection, the tab gone is passed; neither is offered
    /// at its end; a sheet stops both.
    @Test func backAndForwardWalkTheSectionsAndTheTabs() async throws {
        let shell = try WorkbenchLookTests.shell(.light)
        shell.flow.show(AccountPaneTests.someone)
        let bench = shell.thisMac
        let first = bench.model.newTab(session: "mac-api", place: .thisMac(folder: "/"))
        let second = bench.model.newTab(session: "mac-notes", place: .thisMac(folder: "/"))
        bench.apply()
        let tabs = bench.model.tabs.map(\.id)
        try #require(tabs.count == 2 && bench.model.selected == tabs[1], "\(first) \(second)")
        shell.select(.sessions)
        shell.settle()
        bench.strip.onSelect(tabs[0])
        shell.settle()
        shell.select(.account)
        shell.settle()
        #expect(shell.history.entries.suffix(3) == [.sessions(tabs[1]), .sessions(tabs[0]), .account], "\(shell.history.entries)")
        #expect(shell.band.back.isEnabled && !shell.band.forward.isEnabled)
        #expect(shell.band.line.parts == [Rail.Item.account.title])
        shell.goBack(nil)
        shell.settle()
        #expect(shell.section == .sessions && bench.model.selected == tabs[0] && shell.band.line.parts == [Rail.Item.sessions.title, bench.model.title(of: tabs[0])])
        shell.goBack(nil)
        shell.settle()
        #expect(bench.model.selected == tabs[1] && shell.band.forward.isEnabled)
        #expect(shell.history.entries.suffix(3) == [.sessions(tabs[1]), .sessions(tabs[0]), .account], "walking pushed: \(shell.history.entries)")
        _ = bench.model.closeTab(tabs[0])
        bench.apply()
        shell.goForward(nil)
        shell.settle()
        #expect(shell.section == .account, "Forward did not pass the tab closed: \(String(describing: shell.currentPlace))")
        #expect(!shell.band.forward.isEnabled)
    }

    /// A section visited with nothing chosen, then with something chosen there, is passed by Back:
    /// showing it would show what is chosen, so Back would go nowhere.
    @Test func aSectionWithNothingChosenIsPassedOnceSomethingIs() throws {
        let shell = try WorkbenchLookTests.shell(.light)
        let bench = shell.thisMac
        shell.flow.show(AccountPaneTests.someone)
        shell.select(.account)
        shell.settle()
        shell.select(.sessions)
        shell.settle()
        #expect(shell.history.current == .sessions(nil))
        _ = bench.model.newTab(session: "mac-api", place: .thisMac(folder: "/"))
        bench.apply()
        shell.settle()
        let tab = try #require(bench.model.tabs.first?.id)
        #expect(shell.history.current == .sessions(tab) && shell.restorable(.sessions(nil)) == nil)
        shell.goBack(nil)
        shell.settle()
        #expect(shell.section == .account, "Back stopped on Sessions with nothing chosen: \(String(describing: shell.currentPlace))")
    }

    /// A check that finds the same person again keeps the places; signing out forgets them.
    @Test func theHistoryIsThePersonsAcrossChecks() throws {
        let shell = try WorkbenchLookTests.shell(.light)
        shell.flow.show(AccountPaneTests.someone)
        shell.select(.account)
        shell.settle()
        shell.select(.sessions)
        shell.settle()
        let kept = shell.history.entries
        shell.flow.show(AccountPaneTests.someone)
        shell.settle()
        #expect(Array(shell.history.entries.prefix(kept.count)) == kept, "a check of the same person forgot \(kept)")
        shell.flow.show(nil)
        #expect(!shell.history.entries.contains(.account), "signing out kept the places: \(shell.history.entries)")
    }

    /// A double-click on what stands for the title bar does what System Settings says: zoom unless
    /// it says to minimize or to do nothing, the older switch too.
    @Test func aDoubleClickDoesWhatSystemSettingsSays() {
        #expect(TitleBarClick.action(said: nil, minimizes: false) == .zoom && TitleBarClick.action(said: nil, minimizes: true) == .minimize)
        for (said, wanted) in [("Maximize", TitleBarClick.Action.zoom), ("Fill", .zoom), ("Minimize", .minimize), ("None", .nothing)] {
            #expect(TitleBarClick.action(said: said, minimizes: true) == wanted, "\(said)")
        }
    }

    /// ⌘[ reaches what shows: Go ▸ Back by its key in Sessions selects the previous split, as Window's
    /// item does; outside Sessions Window's Select Previous and Next Split are off and let their keys go
    /// to Go ▸ Back and Forward, and select nothing, go nowhere. The band's Back in Sessions still goes
    /// back.
    @Test func theSquareBracketsReachWhatShowsWhicheverItemTookThem() throws {
        let shell = try WorkbenchLookTests.shell(.light)
        shell.flow.show(AccountPaneTests.someone)
        shell.byAKey = { true }
        let bench = shell.thisMac
        shell.select(.account)
        shell.settle()
        _ = bench.model.newTab(session: "mac-api", place: .thisMac(folder: "/"))
        bench.setFrameSize(NSSize(width: 1000, height: 600))
        bench.apply()
        let split = bench.model.split(.sideBySide, session: "mac-2", place: .thisMac(folder: "/"), in: bench.room, minimum: CGSize(width: 100, height: 100), scale: 2)
        let second = try #require(split)
        bench.apply()
        shell.select(.sessions)
        shell.settle()
        #expect(bench.model.focusedPane?.id == second)
        shell.goBack(NSMenuItem())
        #expect(bench.model.focusedPane?.id != second && shell.section == .sessions, "Back's key in Sessions left the splits alone or went back")
        shell.goBack(shell.band.back)
        shell.settle()
        #expect(shell.section == .account, "the band's Back in Sessions did not go back")
        shell.goForward(shell.band.forward)
        shell.settle()
        shell.select(.account)
        shell.settle()
        let previous = NSMenuItem(title: "", action: #selector(WorkbenchView.selectPreviousSplit(_:)), keyEquivalent: "[")
        let next = NSMenuItem(title: "", action: #selector(WorkbenchView.selectNextSplit(_:)), keyEquivalent: "]")
        #expect(!bench.validateMenuItem(previous) && previous.keyEquivalent.isEmpty && !bench.validateMenuItem(next) && next.keyEquivalent.isEmpty, "Window's splits keep ⌘[ or ⌘] outside Sessions")
        bench.selectPreviousSplit(previous)
        shell.settle()
        #expect(shell.section == .account, "Window's Select Previous Split outside Sessions went back")
        shell.select(.sessions)
        #expect(bench.validateMenuItem(previous) && previous.keyEquivalent == "[" && bench.validateMenuItem(next) && next.keyEquivalent == "]", "in Sessions the splits lost their keys")
    }

    /// The band moving into full screen, or out, while the jump field is open leaves the field
    /// first, the keys given back; a field the window will not give the keys to stays shut.
    @Test func theBandMovingLeavesTheJumpField() throws {
        let shell = try WorkbenchLookTests.shell(.light)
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
        let shell = try WorkbenchLookTests.shell(.light)
        shell.placeTheBand()
        let left = Notification.Name("jump-\(UUID().uuidString)")
        shell.jumpField.keysLeft = left
        shell.jump(nil)
        try #require(shell.jumpField.isOpen && !shell.jumpField.picker.isOpen, "⌘K opened no field, or a list with nothing visited")
        #expect(shell.jumpField.watching && shell.thisMac.keysElsewhere())
        NotificationCenter.default.post(name: left, object: shell.window)
        #expect(await RunnerTabTests.until { !shell.jumpField.isOpen }, "the window gave up the keys and the field stayed open")
        #expect(!shell.jumpField.watching && !shell.band.line.editing && !shell.thisMac.keysElsewhere())
        shell.jump(nil)
        let outside = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown, location: NSPoint(x: 5, y: 5), modifierFlags: [], timestamp: 0, windowNumber: shell.window.windowNumber, context: nil, eventNumber: 0,
            clickCount: 1, pressure: 1
        ))
        shell.jumpField.clickedAnywhere(outside)
        #expect(await RunnerTabTests.until { !shell.jumpField.isOpen }, "a press outside the line left the field open")
        #expect(!shell.jumpField.watching && !shell.thisMac.keysElsewhere())
    }

    /// The window moving on while the jump field is open shuts it, so nothing is left editing and the terminals take the keys
    /// again: another section from the rail, Account (⌘,), View ▸ Show Inbox (⇧⌘I), View ▸ Show Board (⌥⌘2), the sidebar toggle
    /// (⌃⌘S), and signing out, from Channels or from Sessions, which signing out leaves shown.
    @Test(arguments: ["sessions", "account", "inbox", "board", "sidebar", "signOut", "signOutInSessions"])
    func theWindowMovingOnShutsTheJumpField(_ move: String) throws {
        let (shell, _, _) = try ChannelsViewTests.shell(channels: true)
        shell.flow.show(AccountPaneTests.someone)
        shell.select(move == "signOutInSessions" ? .sessions : .channels)
        shell.placeTheBand()
        shell.jump(nil)
        try #require(shell.jumpField.isOpen && shell.thisMac.keysElsewhere())
        switch move {
        case "sessions": shell.rail.onSelect(.sessions)
        case "account": shell.showAccount(nil)
        case "inbox": shell.showInbox(nil)
        case "board":
            let board = NSMenuItem()
            board.tag = try #require(ChannelPart.allCases.firstIndex(of: .board))
            shell.showChannelPart(board)
        case "sidebar": shell.toggleSidebar(nil)
        default: shell.flow.show(nil)
        }
        #expect(!shell.jumpField.isOpen && !shell.band.line.editing && !shell.thisMac.keysElsewhere(), "\(move) left the jump field open")
    }

    /// Into full screen and out twice: each time back, the band's controls stand where its place
    /// beside the window buttons puts them, laid again from where it now stands in the window.
    @Test func theBandsControlsFollowItInAndOutOfFullScreenTwice() throws {
        let shell = try WorkbenchLookTests.shell(.light)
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
        let shell = try WorkbenchLookTests.shell(.light)
        for command in [#selector(NSResponder.insertTab(_:)), #selector(NSResponder.insertBacktab(_:))] {
            #expect(shell.jumpField.control(shell.band.line.field, textView: NSTextView(), doCommandBy: command), "\(command) left the field")
        }
    }

    /// The Inbox's count stands at its tile's top trailing corner, on the left right to left.
    @Test func theInboxsCountMirrors() throws {
        let rail = Rail(look: .light, items: Rail.Item.shown(channels: true))
        rail.inboxOpen = 2
        rail.frame = NSRect(x: 0, y: 0, width: Rail.width, height: 400)
        rail.layoutSubtreeIfNeeded()
        let ltr = try #require(rail.badgeBox)
        rail.userInterfaceLayoutDirection = .rightToLeft
        let rtl = try #require(rail.badgeBox)
        #expect(ltr.midX > Rail.width / 2 && rtl.midX < Rail.width / 2 && abs((ltr.midX + rtl.midX) - Rail.width) < 0.5, "the count at \(ltr) and right to left \(rtl)")
    }

    /// Go ▸ Back and Forward hold ⌘[ and ⌘] but in Sessions, whose splits keep the keys, and are on
    /// only where they lead somewhere; Jump to Place holds ⌘K.
    @Test func theGoMenuHoldsItsKeysButInSessions() throws {
        let shell = try WorkbenchLookTests.shell(.light)
        shell.shown = { _ in true }
        let menu = shell.menu()
        let go = try #require(menu.items.first { $0.title == ShellWords.go }?.submenu)
        let back = try #require(go.items.first { $0.title == ShellWords.back }), forward = try #require(go.items.first { $0.title == ShellWords.forward })
        let jump = try #require(go.items.first { $0.title == ShellWords.jump })
        #expect(jump.keyEquivalent == "k" && jump.keyEquivalentModifierMask == .command && shell.validateMenuItem(jump))
        let titles = menu.items.map(\.title)
        #expect(titles.firstIndex(of: ShellWords.go).map { $0 < (titles.firstIndex(of: "Window") ?? 0) } == true, "Go does not come before Window, whose splits share ⌘[")
        shell.select(.workspaces)
        shell.settle()
        #expect(!shell.validateMenuItem(back) && back.keyEquivalent == "[" && !shell.validateMenuItem(forward) && forward.keyEquivalent == "]")
        shell.select(.sessions)
        shell.settle()
        let offForward = shell.validateMenuItem(forward)
        #expect(shell.validateMenuItem(back) && back.keyEquivalent.isEmpty && !offForward && forward.keyEquivalent.isEmpty, "in Sessions Back keeps ⌘[")
        #expect(shell.band.back.tooltip?.showsHint == false || shell.band.back.namesKey == false, "Back names ⌘[ in Sessions")
    }

    /// The band's sidebar toggle is ⌃⌘S's: Channels hides its sidebar and shows it again, the threads
    /// taking its room, the toggle saying what it will do; in the account it is off with why.
    @Test func theSidebarToggleHidesChannelsSidebarAndSaysWhatItWillDo() throws {
        let (shell, _, _) = try ChannelsViewTests.shell(channels: true)
        shell.flow.show(AccountPaneTests.someone)
        shell.select(.channels)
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
        shell.select(.account)
        shell.settle()
        #expect(!shell.band.sidebar.isEnabled && shell.band.sidebar.why != nil, "the account's toggle is on, or mute")
    }

    /// The jump field lists the tabs and channels the app holds, grouped by kind under their
    /// eyebrows, each leading with its kind's icon; before anything is typed, the places visited
    /// newest first; typed words matching nothing say so, and that searching all of Sail comes later.
    @Test func theJumpFieldListsWhatTheAppHolds() throws {
        let shell = try WorkbenchLookTests.shell(.light)
        let bench = shell.thisMac
        _ = bench.model.newTab(session: "mac-api", place: .thisMac(folder: "/"))
        bench.apply()
        let tab = try #require(bench.model.tabs.first?.id)
        let title = bench.model.title(of: tab)
        let targets = shell.jumpTargets()
        #expect(targets.contains(JumpTarget(.tab, title, place: .sessions(tab))), "the open tab is not listed: \(targets)")
        let ranked = Jump.rank(targets, String(title.prefix(3)), age: { _ in nil })
        let items = JumpField.items(ranked, recent: false)
        #expect(items.first?.head == ShellWords.tabs && items.first?.row.title == title && items.first?.row.lead == .icon(.terminal))
        shell.select(.sessions)
        shell.settle()
        shell.select(.workspaces)
        shell.settle()
        #expect(shell.recentTargets().map(\.place) == [.sessions(tab)], "\(shell.recentTargets())")
        #expect(JumpField.items(shell.recentTargets(), recent: true).first?.head == ShellWords.recent)
        #expect(JumpField.nothing.title == ShellWords.nothingMatches && JumpField.nothing.about == ShellWords.searchLater && JumpField.nothing.dimmed)
    }

    /// A jump through the field shows the place by its click's path and settles there as a visit.
    @Test func aJumpShowsThePlaceAndIsAVisit() throws {
        let shell = try WorkbenchLookTests.shell(.light)
        let bench = shell.thisMac
        _ = bench.model.newTab(session: "mac-api", place: .thisMac(folder: "/"))
        _ = bench.model.newTab(session: "mac-notes", place: .thisMac(folder: "/"))
        bench.apply()
        let tabs = bench.model.tabs.map(\.id)
        shell.select(.workspaces)
        shell.settle()
        shell.jumpField.onGo(JumpTarget(.tab, bench.model.title(of: tabs[0]), place: .sessions(tabs[0])))
        shell.settle()
        #expect(shell.section == .sessions && bench.model.selected == tabs[0] && shell.history.current == .sessions(tabs[0]))
        let closed = JumpTarget(.tab, bench.model.title(of: tabs[1]), place: .sessions(tabs[1]))
        _ = bench.model.closeTab(tabs[1])
        bench.apply()
        #expect(!shell.shows(closed), "a tab closed since it was listed would be jumped to")
        let gone = JumpField.gone(closed.title)
        #expect(gone.title == ShellWords.gone(closed.title).title && gone.about == ShellWords.gone(closed.title).about && gone.dimmed, "the field says nothing of a place gone")
    }
}
