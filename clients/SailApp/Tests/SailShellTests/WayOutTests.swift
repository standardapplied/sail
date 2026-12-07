import AppKit
import SailAPI
@testable import SailControls
import SailKitTestSupport
import SailLook
@testable import SailShell
import Synchronization
import Testing

/// A vault holding one session that will not forget it.
struct StubbornVault: TokenVault {
    func session(for _: ControlPlane) throws(VaultFailure) -> PasskeySession? {
        PasskeySession(sessionToken: "tok-uday", fde: "uday", expiresAt: Date(timeIntervalSinceNow: 3600))
    }

    func keep(_: PasskeySession, for _: ControlPlane) throws(VaultFailure) {}

    func forget(_: ControlPlane) throws(VaultFailure) {
        throw VaultFailure(status: "User interaction is not allowed. (-25308)")
    }
}

/// The way out of every state of the connection: Change Server and Sign Out on the card that waits
/// on the control plane, in the user menu and in the menu bar, and what each does.
@MainActor @Suite struct WayOutTests {
    init() {
        ExitWatch.install()
    }

    static let host = "sail.example.com", longHost = String(repeating: "long-host-", count: 8) + "example.com"

    static func asking(_ look: Look = .light, host: String = host, width: Double = 720, height: Double = 480, direction: NSUserInterfaceLayoutDirection = .leftToRight) throws -> (WorkspacesView, NSWindow) {
        let view = WorkspacesView(look: look, title: try TitleFont(directory: LookTests.fonts), mono: try LabelFont(directory: LookTests.fonts), locals: try LocalWorkspacesViewTests.locals())
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        view.waitForSignIn(at: host)
        if direction == .rightToLeft { AccountPaneTests.direct(view) }
        view.layoutSubtreeIfNeeded()
        return (view, window)
    }

    static func exits(in view: WorkspacesView) -> [SailButton] {
        WorkspacesViewTests.found(SailButton.self, in: view.card).filter { ["Change Server", "Sign Out"].contains($0.title) }
    }

    static func press(_ button: SailButton) {
        _ = button.sendAction(button.action, to: button.target)
    }

    static func button(_ title: String, in view: WorkspacesView) throws -> SailButton {
        try #require(WorkspacesViewTests.found(SailButton.self, in: view.card).first { $0.title == title }, "the card has no \(title): \(view.text)")
    }

    /// The row stands on whole points, so one of an odd width is half a point off the card's centre
    /// on a 1x screen, as CI's is.
    @Test(arguments: [Look.light, .dark])
    func theConnectingCardOffersChangeServerThenSignOutQuietly(_ look: Look) throws {
        let (view, window) = try Self.asking(look)
        defer { window.orderOut(nil) }
        let buttons = Self.exits(in: view), mark = try #require(view.card.subviews.first as? BrandMark)
        let row = try #require(view.card.subviews.last as? NSStackView)
        #expect(buttons.map(\.title) == ["Change Server", "Sign Out"] && buttons.allSatisfy { $0.kind == .quiet && $0.size == .regular && $0.look == look && $0.isEnabled })
        let boxes = buttons.map { $0.alignmentRect(forFrame: $0.frame) }
        #expect(near(boxes[1].minX - boxes[0].maxX, Look.Space.s), "the buttons stand at \(boxes)")
        #expect(near(mark.frame.minY - row.frame.maxY, Look.Space.xxl) && abs(row.frame.midX - view.card.bounds.midX) <= 0.5 && near(mark.frame.midX, view.card.bounds.midX), "the row at \(row.frame) under the mark at \(mark.frame)")
        #expect(view.text == "Workspaces\nConnecting to \(Self.host)")
    }

    @Test func theConnectingCardsButtonsSendTheirCallbacks() throws {
        let (view, window) = try Self.asking()
        defer { window.orderOut(nil) }
        var said: [String] = []
        view.onChangeServer = { said.append("change") }
        view.onSignOut = { said.append("out") }
        Self.press(try Self.button("Sign Out", in: view))
        Self.press(try Self.button("Change Server", in: view))
        #expect(said == ["out", "change"])
    }

    @Test func aChangeOfLookWhileAskingRepaintsTheButtonsAndKeepsTheMarkDrawing() throws {
        let motion = Motion.shared, was = motion.reduced
        defer { motion.reduced = was }
        motion.reduced = false
        let (view, window) = try Self.asking()
        defer { window.orderOut(nil) }
        let mark = try #require(view.card.subviews.first as? BrandMark), before = Self.exits(in: view)
        let cycle = try #require(mark.sigma.animation(forKey: BrandMark.drawKey), "the mark does not draw")
        view.look = .dark
        let after = Self.exits(in: view)
        #expect(view.card.subviews.first === mark && mark.sigma.animation(forKey: BrandMark.drawKey) === cycle, "the mark began its cycle again")
        #expect(after.count == 2 && zip(before, after).allSatisfy { $0 === $1 } && after.allSatisfy { $0.look == .dark }, "the buttons took \(after.map(\.look))")
    }

    @Test func theButtonsAreDimmedWhileAnActionOfTheAccountsIsUnderWay() throws {
        let (view, window) = try Self.asking()
        defer { window.orderOut(nil) }
        view.canLeave = false
        #expect(Self.exits(in: view).allSatisfy { !$0.isEnabled })
        view.waitForSignIn(at: Self.host)
        #expect(Self.exits(in: view).count == 2 && Self.exits(in: view).allSatisfy { !$0.isEnabled }, "a redraw enabled them")
        view.signedOut()
        view.waitForSignIn(at: "another.example.com")
        #expect(Self.exits(in: view).count == 2 && Self.exits(in: view).allSatisfy { !$0.isEnabled }, "a card made while the account acts has them enabled")
        view.canLeave = true
        #expect(Self.exits(in: view).allSatisfy { $0.isEnabled })
    }

    @Test(arguments: ["roomy", "least", "long host", "right to left"])
    func theConnectingCardHoldsAtTheLeastWindowRightToLeftAndWithALongHost(_ case: String) throws {
        let roomy = `case` == "roomy", rightToLeft = `case` == "right to left"
        let least = NSSize(width: WorkspacesViewTests.narrowestCard + Rail.width + 4, height: ShellApp.leastFrame.height - ShellApp.bandHeight - 4)
        let (view, window) = try Self.asking(
            host: `case` == "roomy" || `case` == "least" ? Self.host : Self.longHost, width: roomy ? 720 : Double(least.width), height: roomy ? 480 : Double(least.height),
            direction: rightToLeft ? .rightToLeft : .leftToRight
        )
        defer { window.orderOut(nil) }
        let buttons = Self.exits(in: view), mark = try #require(view.card.subviews.first as? BrandMark)
        let row = try #require(view.card.subviews.last as? NSStackView)
        try #require(buttons.count == 2)
        #expect(view.card.bounds.insetBy(dx: -0.5, dy: -0.5).contains(row.frame) && view.card.bounds.insetBy(dx: -0.5, dy: -0.5).contains(mark.frame), "the card \(view.card.bounds) holds the mark at \(mark.frame) and the row at \(row.frame)")
        #expect(!mark.frame.intersects(row.frame) && near(mark.frame.midX, view.card.bounds.midX))
        #expect(rightToLeft ? buttons[0].frame.minX > buttons[1].frame.minX : buttons[0].frame.minX < buttons[1].frame.minX, "the buttons run \(buttons.map(\.frame))")
        let passes = LayoutPasses.ran
        view.layoutSubtreeIfNeeded()
        #expect(LayoutPasses.said(since: passes) == nil, "a second pass laid out \(LayoutPasses.said(since: passes) ?? "")")
    }

    static func unreachable(width: Double = 1000) async throws -> (WorkspacesView, KeyWindow, RecordedServer) {
        let server = RecordedServer([])
        let (view, window) = try WorkspacesViewTests.view(server, width: width)
        view.shown()
        try #require(await RunnerTabTests.until { !view.card.isHidden && !view.card.subviews.isEmpty }, "\(view.text)")
        view.layoutSubtreeIfNeeded()
        return (view, window, server)
    }

    @Test(arguments: [Look.light, .dark])
    func theUnreachableCardOffersTryAgainThenChangeServerThenSignOut(_ look: Look) async throws {
        let (view, window, server) = try await Self.unreachable()
        defer { window.orderOut(nil) }
        view.look = look
        let empty = try #require(WorkspacesViewTests.found(EmptyState.self, in: view.card).first)
        #expect(empty.actions.map(\.title) == ["Try Again", "Change Server", "Sign Out"] && empty.actions.map(\.kind) == [.primary, .quiet, .quiet] && empty.actions.allSatisfy { $0.look == look })
        let again = view.tryAgain
        #expect(again === empty.actions.first && again.keyEquivalent == "r" && again.keyEquivalentModifierMask == .command)
        #expect(!WorkspacesViewTests.found(SailButton.self, in: view.card).contains { $0.title == "Open Account" })
        var said: [String] = []
        view.onChangeServer = { said.append("change") }
        view.onSignOut = { said.append("out") }
        Self.press(empty.actions[2])
        Self.press(empty.actions[1])
        #expect(said == ["out", "change"])
        let asked = await server.requests.count
        Self.press(again)
        await view.projectsAsked?.value
        let askedAgain = await server.requests.count
        #expect(askedAgain > asked, "Try Again asked nothing")
    }

    @Test func theUnreachableCardsActionsStandApartAtTheLeastWidth() async throws {
        let (view, window, _) = try await Self.unreachable(width: WorkspacesViewTests.narrowestCard + Rail.width + 4)
        defer { window.orderOut(nil) }
        let actions = try #require(WorkspacesViewTests.found(EmptyState.self, in: view.card).first).actions
        let frames = actions.map { $0.convert($0.bounds, to: view.card) }
        #expect(frames.allSatisfy { view.card.bounds.insetBy(dx: -0.5, dy: -0.5).contains($0) }, "the actions at \(frames) outside \(view.card.bounds)")
        for (index, one) in frames.enumerated() {
            for other in frames[(index + 1)...] { #expect(!one.insetBy(dx: 0.5, dy: 0.5).intersects(other.insetBy(dx: 0.5, dy: 0.5)), "\(one) over \(other)") }
        }
    }

    static let defaults = { WelcomeViewTests.signedInBefore() }

    static func launched(_ transport: any Transport, vault: any TokenVault) throws -> ShellApp {
        let shell = try WelcomeViewTests.shell(transport, defaults: defaults(), vault: vault)
        shell.window.orderFront(nil)
        UserMenuTests.own(shell)
        return shell
    }

    static func session() -> PasskeySession {
        PasskeySession(sessionToken: "tok-uday", fde: "uday", expiresAt: Date(timeIntervalSinceNow: 3600))
    }

    static func checkingShell(vault: any TokenVault) async throws -> (ShellApp, Held) {
        let transport = Held(RecordedServer([try Exchange("whoami")]), holding: "whoami")
        let shell = try Self.launched(transport, vault: vault)
        await transport.arrived(during: shell.checking)
        try #require(shell.workspaces.asking && shell.flow.checks > 0)
        return (shell, transport)
    }

    @Test func signOutWhileAskingShowsTheWelcomeBackAndTheLateAnswerChangesNothing() async throws {
        let vault = MemoryVaultOf(Self.session())
        let (shell, transport) = try await Self.checkingShell(vault: vault)
        defer { shell.window.orderOut(nil) }
        Self.press(try Self.button("Sign Out", in: shell.workspaces))
        #expect(!shell.workspaces.asking && !shell.welcome.isHidden && shell.welcome.welcome.screen == .back && shell.welcome.text == "Welcome back, Uday\n127.0.0.1:7979", "\(shell.welcome.text)")
        let held = try vault.session(for: AccountFlowTests.plane)
        #expect(held == nil && shell.flow.standing == nil)
        transport.release()
        await shell.checking?.value
        #expect(shell.flow.standing == nil && !shell.welcome.isHidden && shell.welcome.welcome.screen == .back && shell.welcome.text == "Welcome back, Uday\n127.0.0.1:7979" && shell.workspaces.isHidden, "the late answer left \(shell.welcome.text)")
    }

    @Test func changeServerWhileAskingShowsTheAddressSelected() async throws {
        let vault = MemoryVaultOf(Self.session())
        let (shell, transport) = try await Self.checkingShell(vault: vault)
        defer { shell.window.orderOut(nil) }
        Self.press(try Self.button("Change Server", in: shell.workspaces))
        let field = shell.welcome.addressField.field, editor = field.currentEditor() as? NSTextView
        #expect(shell.welcome.welcome.screen == .address && field.stringValue == "http://127.0.0.1:7979" && !shell.welcome.isHidden)
        #expect(editor?.selectedRange() == NSRange(location: 0, length: 21) && shell.window.firstResponder === editor, "selected \(String(describing: editor?.selectedRange()))")
        let held = try vault.session(for: AccountFlowTests.plane)
        #expect(held == nil)
        transport.release()
        await shell.checking?.value
        #expect(shell.flow.standing == nil && shell.welcome.welcome.screen == .address && field.stringValue == "http://127.0.0.1:7979", "the late answer left \(shell.welcome.text)")
    }

    static func standingOutOfReach(vault: any TokenVault) async throws -> ShellApp {
        let transport = OutOfReach()
        let shell = try Self.launched(transport, vault: vault)
        await transport.arrived(1, during: try #require(shell.checking))
        transport.answer()
        await shell.checking?.value
        try #require(shell.flow.standing != nil && shell.flow.checks == 0, "no one stands")
        return shell
    }

    @Test(arguments: ["Sign Out", "Change Server"])
    func theUnreachableCardLeavesAsTheConnectingOneDoes(_ title: String) async throws {
        let vault = MemoryVaultOf(Self.session())
        let shell = try await Self.standingOutOfReach(vault: vault)
        defer { shell.window.orderOut(nil) }
        try #require(await RunnerTabTests.until { WorkspacesViewTests.found(SailButton.self, in: shell.workspaces.card).contains { $0.title == title } }, "\(shell.workspaces.text)")
        Self.press(try Self.button(title, in: shell.workspaces))
        let held = try vault.session(for: AccountFlowTests.plane)
        #expect(shell.flow.standing == nil && !shell.welcome.isHidden && held == nil)
        #expect(shell.welcome.welcome.screen == (title == "Sign Out" ? .back : .address), "the welcome shows \(shell.welcome.welcome.screen)")
    }

    @Test func theUserMenuWhileCheckingListsAppearanceThenTheTwoWaysOutUnderOneDivider() async throws {
        let (shell, transport) = try await Self.checkingShell(vault: MemoryVaultOf(Self.session()))
        defer { shell.window.orderOut(nil) }
        try UserMenuTests.open(shell, shell.flow.menuContent)
        let view = shell.userMenu.picker.list
        #expect(UserMenuTests.rows(view) == ["Checking", "Appearance", "Change Server", "Sign Out"] && view.dividers.count == 2, "\(UserMenuTests.rows(view)) under \(view.dividers.count) dividers")
        shell.userMenu.close()
        transport.release()
        await shell.checking?.value
    }

    static func choose(_ title: String, in shell: ShellApp) throws {
        try UserMenuTests.open(shell, shell.flow.menuContent, withKeys: true)
        let view = shell.userMenu.picker.list
        for _ in 0 ..< 6 where UserMenuTests.highlighted(view) != title { try UserMenuTests.press(UserMenuTests.down, in: shell) }
        try #require(UserMenuTests.highlighted(view) == title, "the keys reached \(UserMenuTests.highlighted(view))")
        try UserMenuTests.press(UserMenuTests.enter, in: shell)
    }

    @Test(arguments: ["Sign Out", "Change Server"])
    func choosingFromTheUserMenuWhileCheckingDoesWhatTheCardDoes(_ title: String) async throws {
        let (shell, transport) = try await Self.checkingShell(vault: MemoryVaultOf(Self.session()))
        defer { shell.window.orderOut(nil) }
        try Self.choose(title, in: shell)
        #expect(!shell.userMenu.isOpen && shell.flow.standing == nil && !shell.workspaces.asking && shell.welcome.welcome.screen == (title == "Sign Out" ? .back : .address))
        transport.release()
        await shell.checking?.value
    }

    @Test func theMenuBarOffersChangeServerAboveSignOutOnlyWhereThereIsASessionToForget() async throws {
        let signedOut = try WorkbenchLookTests.shell(.light)
        let titles = try #require(signedOut.menu().items.first?.submenu).items.map(\.title)
        let at = try #require(titles.firstIndex(of: "Change Server"))
        #expect(titles[at + 1] == "Sign Out")
        func enabled(_ shell: ShellApp) throws -> [Bool] {
            let app = try #require(shell.menu().items.first?.submenu)
            return try ["Change Server", "Sign Out"].map { title in
                let item = try #require(app.items.first { $0.title == title })
                return item.target === shell && shell.validateMenuItem(item)
            }
        }
        let off = try enabled(signedOut)
        #expect(off == [false, false], "signed out")
        let (checking, transport) = try await Self.checkingShell(vault: MemoryVaultOf(Self.session()))
        defer { checking.window.orderOut(nil) }
        let during = try enabled(checking)
        #expect(during == [true, true], "checking")
        transport.release()
        await checking.checking?.value
        let signedIn = try WorkbenchLookTests.shell(.light)
        signedIn.flow.show(AccountPaneTests.someone)
        let standing = try enabled(signedIn)
        #expect(standing == [true, true], "signed in")
    }

    @Test func bothAreOffWhileAPersonsActionIsUnderWayAndTheCardsButtonsAreDimmed() async throws {
        let transport = Held(RecordedServer([]), holding: "login/start")
        let shell = try Self.launched(transport, vault: MemoryVaultOf())
        defer { shell.window.orderOut(nil) }
        shell.flow.show(AccountPaneTests.someone)
        shell.account.signInAgainNow(nil)
        await transport.arrived(during: shell.flow.underWay)
        try #require(shell.flow.isActing)
        let app = try #require(shell.menu().items.first?.submenu)
        #expect(["Change Server", "Sign Out"].allSatisfy { title in app.items.first { $0.title == title }.map { !shell.validateMenuItem($0) } == true } && !shell.workspaces.canLeave)
        transport.release()
        await shell.flow.underWay?.value
    }

    @Test func aRefusedSignOutWhereSomeoneStandsShowsTheAccountPaneSayingWhy() async throws {
        let shell = try Self.launched(Held(RecordedServer([]), holding: "never"), vault: StubbornVault())
        defer { shell.window.orderOut(nil) }
        shell.flow.show(AccountPaneTests.someone)
        shell.select(.workspaces)
        shell.signOut(nil)
        #expect(shell.rail.selected == .account && shell.flow.standing != nil && !shell.account.outSaid.isHidden && shell.told == nil, "the window shows \(String(describing: shell.rail.selected))")
        shell.select(.workspaces)
        shell.changeServer(nil)
        #expect(shell.rail.selected == .account && shell.flow.standing != nil && shell.welcome.isHidden)
    }

    @Test(arguments: ["Sign Out", "Change Server"])
    func aRefusedSignOutWhileCheckingIsToldInASheetAndChangeServerChangesNothing(_ title: String) async throws {
        let (shell, transport) = try await Self.checkingShell(vault: StubbornVault())
        defer { shell.window.orderOut(nil) }
        let screen = shell.welcome.welcome.screen
        Self.press(try Self.button(title, in: shell.workspaces))
        let said = try #require(await AppUpdateOfferTests.sheetSays(shell), "no sheet told it")
        #expect(said[0] == "Sail could not sign out" && said[1].contains("User interaction is not allowed"), "\(said)")
        #expect(shell.workspaces.asking && shell.welcome.welcome.screen == screen && shell.rail.selected == .workspaces)
        transport.release()
        await shell.checking?.value
    }
}
