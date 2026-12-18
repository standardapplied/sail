import AppKit
import Foundation
import SailAPI
import SailControls
import SailKitTestSupport
import SailLook
import SailDesign
import SailTerminal
@testable import SailShell
import Testing

/// Terminals as a place of the shell's, its terminals on a host ``FakeRunnerDoor`` plays, the shell never shown: what the window
/// can show again of each place (``ShellApp/restorable(_:)``), the band's words, the jump field's targets and Recent, Back to a
/// terminal, the menu bar's items for the terminals and when each is on, and the channel kept as the last one open.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) struct TerminalsShellTests {
    init() {
        ExitWatch.install()
    }

    /// The shell on a host at a door of its own, signed in, the side panel shown over a store the bench answers, the person read
    /// with app and its first page answered, and the host listed; the window said to show.
    static func shell() async throws -> (ShellApp, ChannelsViewTests.Bench, FakeRunnerDoor) {
        let door = try FakeRunnerDoor(thisMac: true)
        let (shell, _, _) = try ChannelsViewTests.shell(host: TerminalsPlaceTests.host(at: door))
        shell.shown = { _ in true }
        shell.flow.show(AccountModelTests.someone)
        shell.showWork()
        let bench = try ChannelsViewTests.Bench(view: shell.channels)
        try await bench.launch()
        try await bench.answerChannel()
        shell.terminals.restore()
        try #require(await Support.until(10) { shell.terminals.listing == .listed }, "the host was never listed: \(shell.terminals.listing)")
        shell.settle()
        return (shell, bench, door)
    }

    /// File ▸ New Terminal, once Terminals lists it: its session.
    static func opened(_ shell: ShellApp) async throws -> String {
        let before = shell.terminals.model.terminals.count
        shell.newTerminal(nil)
        try #require(await Support.until(10) { shell.terminals.model.terminals.count == before + 1 }, "New Terminal opened none")
        return try #require(shell.terminals.model.terminals.last).session
    }

    /// Whether the menu bar's item for `action` (with `tag`) is on now, and its state and tooltip as validated.
    static func validated(_ shell: ShellApp, _ action: Selector) -> (on: Bool, state: NSControl.StateValue, tip: String?) {
        let item = NSMenuItem(title: "", action: action, keyEquivalent: "")
        let on = shell.validateMenuItem(item)
        return (on, item.state, item.toolTip)
    }

    /// View ▸ Show `destination` as the menu validates it.
    static func validated(_ shell: ShellApp, _ destination: Destination) -> (on: Bool, state: NSControl.StateValue, tip: String?) {
        let item = NSMenuItem(title: "", action: #selector(ShellApp.showDestination(_:)), keyEquivalent: "")
        item.representedObject = destination.rawValue
        let on = shell.validateMenuItem(item)
        return (on, item.state, item.toolTip)
    }

    /// File ▸ Close's title as the menu validates it: what ⌘W closes now.
    /// What File ▸ Close says now, and "(off)" after it where it does nothing.
    static func closes(_ shell: ShellApp) -> String {
        let item = NSMenuItem(title: "", action: #selector(ShellApp.closeTab(_:)), keyEquivalent: "")
        let on = shell.validateMenuItem(item)
        return item.title + (on ? "" : " (off)")
    }

    /// Window's split items: off, saying why, with no terminal of this Mac's shown (another place, or none yet); Split Right and
    /// Down on once one shows, the split's own items off, saying it is not split, until it is; then on, Zoom Split saying Show All
    /// Splits while the split is zoomed. Split Right by the menu bar opens the split.
    @Test func theSplitItemsAreOnWhereThisMacsTerminalShows() async throws {
        let (shell, _, _) = try await Self.shell()
        let right = #selector(ShellApp.splitRight(_:)), zoom = #selector(ShellApp.zoomSplit(_:)), select = #selector(ShellApp.selectSplit(_:))
        #expect(Self.validated(shell, right) == (false, .off, SplitCommand.noneReason))
        let session = try await Self.opened(shell)
        #expect(Self.validated(shell, right) == (true, .off, nil) && Self.validated(shell, #selector(ShellApp.splitDown(_:))).on)
        #expect(Self.validated(shell, zoom) == (false, .off, SplitCommand.aloneReason) && !Self.validated(shell, select).on)
        shell.splitRight(nil)
        try #require(await Support.until(10) { shell.terminals.model.terminals.count == 2 }, "Split Right opened none")
        #expect(shell.terminals.model.shownSplit?.sessions.first == session)
        for action in [zoom, select, #selector(ShellApp.equalizeSplits(_:)), #selector(ShellApp.moveDivider(_:))] {
            #expect(Self.validated(shell, action) == (true, .off, nil), "\(action) is off")
        }
        shell.zoomSplit(nil)
        let item = NSMenuItem(title: "", action: zoom, keyEquivalent: "")
        #expect(shell.validateMenuItem(item) && item.title == ShellWords.unzoomSplit)
        shell.show(.inbox)
        #expect(Self.validated(shell, right) == (false, .off, SplitCommand.noneReason))
    }

    /// Signed out, the window can show Terminals again, which need no sign-in, and none of its other places; signed in, the
    /// Account always, the Inbox and a channel once the person is read and the channel is theirs, Terminals with none chosen only
    /// while there is no terminal, and a terminal while it is open.
    @Test func whatEachPlaceRestoresTo() async throws {
        let (signedOut, _, _) = try ChannelsViewTests.shell()
        for place in [WindowPlace.account, .inbox(nil), .terminals("mac-gone"), .channel(Wire.channel, part: .threads, thread: nil)] {
            #expect(signedOut.restorable(place) == nil, "signed out, \(place) can be shown")
        }
        #expect(signedOut.restorable(.terminals(nil)) == .terminals(nil))
        let (shell, _, _) = try await Self.shell()
        let app = WindowPlace.channel(Wire.channel, part: .board, thread: nil), other = WindowPlace.channel("00000000-0000-7000-8000-000000000099", part: .threads, thread: nil)
        #expect(shell.restorable(.account) == .account && shell.restorable(.inbox(nil)) == .inbox(nil) && shell.restorable(app) == app && shell.restorable(other) == nil)
        #expect(shell.restorable(.terminals(nil)) == .terminals(nil) && shell.restorable(.terminals("mac-gone")) == nil)
        let session = try await Self.opened(shell)
        #expect(shell.restorable(.terminals(session)) == .terminals(session) && shell.restorable(.terminals(nil)) == nil && shell.restorable(.terminals("mac-gone")) == nil)
    }

    /// Terminals is a place: New Terminal shows it with the new terminal chosen, the band says "Terminals" and its title, the jump
    /// field lists each terminal under Terminals, Recent lists it once the window has moved on, and Back goes to it again.
    @Test func terminalsIsAPlaceTheBandTheJumpFieldAndBackKnow() async throws {
        let (shell, _, _) = try await Self.shell()
        let channel = WindowPlace.channel(Wire.channel, part: .threads, thread: nil)
        #expect(shell.words(of: .terminals(nil)) == [TerminalsWords.terminals])
        let session = try await Self.opened(shell)
        shell.settle()
        #expect(shell.currentPlace == .terminals(session) && shell.channels.terminalsChosen && shell.section == .work)
        #expect(shell.words(of: .terminals(session)) == [TerminalsWords.terminals, LocalWords.home])
        #expect(shell.model.chosen == .terminals && shell.model.chosen == .terminals)
        let target = JumpTarget(.terminal, LocalWords.home, context: TerminalsWords.terminals, place: .terminals(session))
        #expect(shell.jumpTargets().last == target && shell.shows(target))
        shell.show(channel)
        shell.settle()
        #expect(shell.currentPlace == channel && !shell.channels.terminalsChosen)
        #expect(shell.recentTargets().first == target, "\(shell.recentTargets())")
        shell.goBack(nil)
        shell.settle()
        #expect(shell.currentPlace == .terminals(session) && shell.channels.terminalsChosen && shell.terminals.model.chosen == session)
        shell.goForward(nil)
        shell.settle()
        shell.jump(to: target)
        shell.settle()
        #expect(shell.currentPlace == .terminals(session))
    }

    /// File ▸ New Terminal and View ▸ Show Terminals are on signed in, signed out and while the launch's check is out, Show
    /// Terminals ticked while Terminals shows; Close Terminal and Show Latency only while Terminals shows a terminal, Close off
    /// otherwise while a company or Terminals show, and Close Window only on the welcome (section 6a, principle 4); Show Previous
    /// and Next Terminal while there are two to go between; Show Inbox and Show Configure only signed in, once the person is read.
    @Test func theTerminalsItemsAreOnOnlyWhereTheyAct() async throws {
        let (signedOut, _, _) = try ChannelsViewTests.shell()
        signedOut.shown = { _ in true }
        let (checking, _, _) = try ChannelsViewTests.shell(defaults: WelcomeViewTests.signedInBefore())
        checking.shown = { _ in true }
        checking.land()
        try #require(checking.waiting, "the launch's check is not out")
        for shell in [signedOut, checking] {
            for action in [#selector(ShellApp.newTerminal(_:)), #selector(ShellApp.chooseTerminal(_:))] {
                #expect(Self.validated(shell, action).on, "\(shell.waiting ? "checking" : "signed out"), \(action) is off")
            }
            #expect(Self.validated(shell, .terminals).on)
            #expect(Self.closes(shell) == (shell.waiting ? "Close (off)" : "Close Window") && !Self.validated(shell, .configure).on, "\(Self.closes(shell))")
        }
        #expect(!Self.validated(signedOut, .inbox).on)
        let (shell, _, _) = try await Self.shell()
        #expect(Self.validated(shell, #selector(ShellApp.newTerminal(_:))).on && Self.validated(shell, #selector(ShellApp.chooseTerminal(_:))).on)
        #expect(Self.validated(shell, .terminals) == (true, .off, nil))
        #expect(Self.closes(shell) == "Close (off)" && !Self.validated(shell, #selector(ShellApp.toggleLatency(_:))).on)
        #expect(Self.validated(shell, .configure) == (true, .off, nil))
        _ = try await Self.opened(shell)
        #expect(Self.validated(shell, .terminals) == (true, .on, nil))
        #expect(Self.closes(shell) == "Close Terminal" && Self.validated(shell, #selector(ShellApp.toggleLatency(_:))).on)
        #expect(!Self.validated(shell, #selector(ShellApp.showNextView(_:))).on && !Self.validated(shell, #selector(ShellApp.showPreviousView(_:))).on)
        _ = try await Self.opened(shell)
        #expect(Self.validated(shell, #selector(ShellApp.showNextView(_:))).on && Self.validated(shell, #selector(ShellApp.showPreviousView(_:))).on)
        shell.show(.inbox)
        #expect(Self.validated(shell, .terminals) == (true, .off, nil) && Self.closes(shell) == "Close (off)")
        let noChannel = try ChannelsViewTests.shell().0
        noChannel.shown = { _ in true }
        noChannel.flow.show(AccountModelTests.someone)
        #expect(Self.validated(noChannel, .configure) == (false, .off, nil))
    }

    /// File ▸ Rename Terminal, with no key: on while a terminal that can be renamed shows in Terminals, off with none and in any other
    /// place; it begins the rename of the terminal's row in the side panel, putting the side panel back first where it is put away.
    @Test func renameTerminalIsOnWhileARenamableTerminalShowsAndRenamesItsRow() async throws {
        let (shell, _, _) = try await Self.shell()
        let rename = #selector(ShellApp.renameTerminal(_:))
        let file = try #require(shell.menu().items.first { $0.title == "File" }?.submenu)
        let item = try #require(file.items.first { $0.action == rename })
        #expect(item.title == "Rename Terminal" && item.keyEquivalent.isEmpty, "a keyless item in title case")
        let renameFile = try #require(file.items.firstIndex { $0.action == #selector(ShellApp.rename(_:)) })
        #expect(file.items.firstIndex(of: item) == renameFile + 1, "beside Rename")
        #expect(!Self.validated(shell, rename).on)
        let session = try await Self.opened(shell)
        try #require(await Support.until(10) { shell.channels.terminalsPanel.renamable == session }, "the side panel never chose \(session)")
        #expect(Self.validated(shell, rename).on)
        shell.model.toggleSidePanel()
        shell.renameTerminal(nil)
        #expect(shell.channels.terminalsPanel.renaming == session && !shell.model.sidePanelHidden, "the rename did not bring the side panel back")
        _ = shell.channels.terminalsPanel.endRename(session, typed: nil)
        shell.terminals.header.onRename()
        #expect(shell.channels.terminalsPanel.renaming == session, "the header's double-click began no rename")
        _ = shell.channels.terminalsPanel.endRename(session, typed: nil)
        shell.show(.inbox)
        #expect(!Self.validated(shell, rename).on)
        shell.renameTerminal(nil)
        #expect(shell.channels.terminalsPanel.renaming == nil, "a rename began where no terminal shows")
    }

    /// The Window menu lists the terminals after its own items: a separator, then each by its title on ⌘1 onward, the one chosen
    /// ticked, and a hidden ⌘9 for the last; choosing one shows Terminals with it chosen.
    @Test func theWindowMenuListsTheTerminals() async throws {
        let (shell, _, _) = try await Self.shell()
        let first = try await Self.opened(shell), second = try await Self.opened(shell)
        let window = try #require(shell.menu().items.last?.submenu)
        let listed = Array(window.items.drop { $0.action != #selector(ShellApp.showNextView(_:)) }.dropFirst().filter(ShellApp.isListed))
        #expect(window.items.filter { !ShellApp.isListed($0) && !$0.isSeparatorItem }.suffix(5).map(\.title) == ["Split Right", "Split Down", "Zoom Split", "Select Split", "Resize Split"])
        #expect(listed.map(\.title) == ["", LocalWords.home, "\(LocalWords.home) 2", "\(LocalWords.home) 2"] && listed.first?.isSeparatorItem == true)
        #expect(listed.map(\.keyEquivalent) == ["", "1", "2", "9"], "keyed as the registry declares them")
        #expect(listed.map(\.isHidden) == [false, false, false, true])
        #expect(listed.map(\.state) == [.off, .off, .on, .off] && listed.dropFirst().map { $0.representedObject as? ShellApp.ListedTerminal.Opens } == [.mac(first), .mac(second), .mac(second)])
        shell.show(.inbox)
        shell.chooseTerminal(listed[1])
        #expect(shell.channels.terminalsChosen && shell.terminals.model.chosen == first && shell.currentPlace == .terminals(first))
    }

    /// ⌘1 to ⌘9 pick terminals only while Terminals shows (DESIGN-SYSTEM.md section 6a): there the listed item holds its key and
    /// the place's sibling views are its terminals; in the Inbox it lets the key go, and ⇧⌘] steps the Inbox's tabs instead.
    @Test func theTerminalsKeysFireOnlyInTerminals() async throws {
        let (shell, _, _) = try await Self.shell()
        _ = try await Self.opened(shell)
        _ = try await Self.opened(shell)
        let window = try #require(shell.menu().items.last?.submenu)
        let first = try #require(window.items.first { SystemMenu.action(of: $0) == .pickTerminal(1) })
        #expect(shell.keyContexts.isSuperset(of: [.everywhere, .terminals, .siblings]) && shell.siblings == .terminals)
        _ = shell.validateMenuItem(first)
        #expect(first.keyEquivalent == "1")
        shell.show(.inbox)
        _ = shell.validateMenuItem(first)
        #expect(first.keyEquivalent.isEmpty && !shell.keyContexts.contains(.terminals) && shell.siblings == .inbox)
        let tab = shell.channels.inboxPanel.tab
        shell.showNextView(nil)
        #expect(shell.channels.inboxPanel.tab == ShellApp.stepped(tab, by: 1) && shell.channels.inboxPanel.tab != tab)
    }

    /// The channel shown is kept as the last one open, for this person on this control plane; the Inbox and Terminals shown after it
    /// keep it.
    @Test func theChannelShownIsKeptAsTheLastOneOpen() async throws {
        let (shell, _, _) = try await Self.shell()
        let key = ShellApp.lastChannelKey(plane: AccountModelTests.someone.controlPlane.named, handle: "uday")
        #expect(key == "sail.lastChannel 127.0.0.1:7979 uday" && shell.defaults.string(forKey: key) == Wire.channel)
        shell.show(.inbox)
        shell.settle()
        shell.showTerminals(nil)
        shell.settle()
        #expect(shell.currentPlace == .terminals(nil) && shell.defaults.string(forKey: key) == Wire.channel)
    }

    /// Signed out, the window is the rail, the side panel titled Sail with Terminals alone (no Inbox, no Channels, no New Thread),
    /// and the welcome in the canvas, its quiet link opening Terminals; there New Terminal opens a terminal, listed in the side
    /// panel, the jump field and the Window menu, the band saying where. Choosing Sign In in the user menu shows the welcome again.
    @Test func signedOutTheTerminalsAreAPlaceOfTheirOwn() async throws {
        let door = try FakeRunnerDoor(thisMac: true)
        let (shell, _, _) = try ChannelsViewTests.shell(host: TerminalsPlaceTests.host(at: door))
        shell.shown = { _ in true }
        shell.showWork()
        let window = try #require(shell.menu().items.last?.submenu)
        let view = shell.channels
        #expect(shell.welcoming && view.signedOut && view.welcomes && !view.isHidden && !shell.welcome.isHidden && shell.currentPlace == nil)
        #expect(shell.model.chosen == nil)
        #expect(shell.model.offered == [.terminals] && shell.model.chosen == nil && shell.model.railCompany == nil)
        shell.welcome.openTerminals(nil)
        #expect(view.terminalsChosen && shell.welcome.isHidden && !view.terminals.isHidden && shell.currentPlace == .terminals(nil))
        #expect(shell.model.chosen == .terminals && shell.model.showsSidePanel && shell.model.chosen == .terminals)
        shell.terminals.restore()
        try #require(await Support.until(10) { shell.terminals.listing == .listed }, "the host was never listed: \(shell.terminals.listing)")
        let session = try await Self.opened(shell)
        shell.settle()
        #expect(view.terminalsPanel.mac == TerminalsWords.mac && view.terminalsPanel.rows.map { "\($0.session): \($0.title), \($0.detail)" } == ["\(session): \(LocalWords.home), "])
        #expect(shell.words(of: shell.currentPlace ?? .account) == [TerminalsWords.terminals, LocalWords.home] && shell.restorable(.terminals(session)) == .terminals(session))
        #expect(shell.jumpTargets() == [JumpTarget(.terminal, LocalWords.home, context: TerminalsWords.terminals, place: .terminals(session))])
        #expect(window.items.contains { $0.representedObject as? ShellApp.ListedTerminal.Opens == .mac(session) && $0.keyEquivalent == "1" }, "the Window menu lists \(window.items.map(\.title))")
        shell.account(.signIn)
        #expect(view.welcomes && !shell.welcome.isHidden && shell.currentPlace == nil && shell.terminals.panes.count == 1)
    }

    /// Signing in shows the Inbox and the channels beside Terminals; signing out from Terminals shows the welcome, the terminals
    /// still attached and listed; the kept list is this Mac's, whoever signs in.
    @Test func signingOutLeavesTheTerminalsAttached() async throws {
        let (shell, _, door) = try await Self.shell()
        let session = try await Self.opened(shell)
        #expect(shell.model.offered == Destination.allCases && shell.model.chosen == .terminals)
        shell.flow.show(nil)
        #expect(shell.channels.welcomes && !shell.welcome.isHidden && shell.terminals.panes[session] != nil && shell.terminals.model.terminals.map(\.session) == [session])
        #expect(door.attached(session), "signing out detached the terminal")
        shell.flow.show(CompanyTests.admin)
        #expect(shell.terminals.model.terminals.map(\.session) == [session] && door.attached(session), "another person's sign-in took the terminals")
    }

    /// Signing out while the launch's check is out ends the wait: the welcome shows, and the late answer changes nothing.
    @Test func signingOutWhileTheCheckIsOutShowsTheWelcome() async throws {
        let transport = Held(RecordedServer([try Exchange("whoami")]), holding: "whoami")
        let shell = try WelcomeViewTests.shell(transport, defaults: WelcomeViewTests.signedInBefore(), vault: MemoryVaultOf(WayOutTests.session()))
        await transport.arrived(during: shell.checking)
        try #require(shell.waiting && shell.flow.checks > 0 && !shell.channels.welcomes)
        shell.signOut(nil)
        #expect(!shell.waiting && shell.welcoming && shell.channels.welcomes && !shell.welcome.isHidden)
        transport.release()
        await shell.checking?.value
        #expect(shell.flow.standing == nil && shell.channels.welcomes && !shell.welcome.isHidden, "the late answer left the welcome")
    }

    /// The Window menu made before any terminal lists them in place as they come, change and go: after its own items, the one chosen
    /// ticked, every other item left as it was.
    @Test func theWindowMenuListsTheTerminalsAgainInPlace() async throws {
        let (shell, bench, _) = try await Self.shell()
        let menu = shell.menu(), window = try #require(menu.items.last?.submenu)
        let own = window.items.map(\.title)
        let first = try await Self.opened(shell), second = try await Self.opened(shell)
        shell.settle()
        #expect(Array(window.items.prefix(own.count)).map(\.title) == own)
        let listed = Array(window.items.dropFirst(own.count))
        #expect(listed.map(\.title) == ["", LocalWords.home, "\(LocalWords.home) 2", "\(LocalWords.home) 2"] && listed.dropFirst().map { $0.representedObject as? ShellApp.ListedTerminal.Opens } == [.mac(first), .mac(second), .mac(second)])
        #expect(listed.map(\.state) == [.off, .off, .on, .off])
        shell.terminals.choose(first)
        #expect(Array(window.items.dropFirst(own.count)).map(\.state) == [.off, .on, .off, .off] && window.items.count == own.count + 4)
        shell.terminals.close(second)
        if let sheet = bench.window.attachedSheet { bench.window.endSheet(sheet, returnCode: .alertFirstButtonReturn) }
        #expect(await Support.until(10) { window.items.count == own.count + 3 }, "the closed terminal stayed listed: \(window.items.map(\.title))")
        #expect(Array(window.items.prefix(own.count)).map(\.title) == own)
    }

    /// A person's sign-in lands, once their channels are read, on the channel they last had open on this Mac, though it is not
    /// their first; where they moved meanwhile, it stays.
    @Test(arguments: [false, true])
    func aSignInLandsOnTheLastChannelOnceRead(moved: Bool) async throws {
        let defaults = Support.defaults()
        defaults.set(Wire.channel, forKey: ShellApp.lastChannelKey(plane: AccountModelTests.someone.controlPlane.named, handle: "uday"))
        let (shell, desk, _) = try ChannelsViewTests.shell(defaults: defaults)
        shell.shown = { _ in true }
        shell.flow.show(AccountModelTests.someone, byAPerson: true)
        #expect(shell.landing && shell.channels.inboxChosen)
        if moved { shell.showTerminals(nil) }
        let other: [String: Any] = ["id": "00000000-0000-7000-8000-000000000099", "name": "design", "agents_paused": false, "unread": false]
        let asked = try #require(await desk.asked.next(), "the person was never read")
        try #require(asked.line == "GET /v1/me")
        asked.answer(try Wire.answer("me", seq: 0) { $0["channels"] = [other, ChannelsViewTests.app] })
        #expect(await Support.until { !shell.landing }, "the window never landed")
        #expect(shell.currentPlace == (moved ? .terminals(nil) : .channel(Wire.channel, part: .threads, thread: nil)), "\(String(describing: shell.currentPlace))")
    }

    /// A person's sign-in that lands on their Inbox reads its first page once: chosen as the side panel leaves its signed-out
    /// state, it is opened once the store's first read of the person, which reads every open piece again, has answered.
    @Test func aSignInThatLandsOnTheInboxReadsItOnce() async throws {
        let (shell, desk, _) = try ChannelsViewTests.shell(inbox: true)
        shell.shown = { _ in true }
        shell.land()
        try #require(shell.welcoming && shell.channels.welcomes && !shell.channels.isHiddenOrHasHiddenAncestor)
        shell.flow.show(AccountModelTests.someone, byAPerson: true)
        #expect(shell.channels.inboxChosen && shell.channels.place == .inbox(nil))
        let answering = Task { @MainActor in
            while let asked = await desk.asked.next() {
                switch asked.line {
                case "GET /v1/me": asked.answer(try Wire.answer("me", seq: 0) { $0["channels"] = [ChannelsViewTests.app] })
                case InboxPanelTests.first: asked.answer(try Wire.answer("inbox", seq: 0))
                default: asked.answer(try Wire.answer("channel-threads", seq: 0))
                }
            }
        }
        defer { answering.cancel() }
        let opened = try #require(await desk.opened.next(), "the stream was never opened: \(desk.gets)")
        opened.write(Wire.hello(), Wire.live(cursor: 0))
        #expect(await Support.until { !shell.landing && shell.channels.store?.inbox?.items.isEmpty == false }, "the Inbox was never held: \(desk.gets)")
        #expect(shell.currentPlace == .inbox(nil), "\(String(describing: shell.currentPlace))")
        #expect(desk.gets.count { $0 == InboxPanelTests.first } == 1, "the Inbox was read twice: \(desk.gets)")
    }

    /// A row of the side panel as a test reads it.
    static func said(_ entry: SailList.Entry) -> String {
        switch entry {
        case let .head(words, _, _, _, _): words
        case let .item(item): "\(item.id): \(item.voice)"
        }
    }
}
