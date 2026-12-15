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

/// The way out of every state of the connection: Change Server and Sign Out in the user menu and in the menu bar, while the
/// launch's check waits on the control plane and while it is out of reach, and what each does.
@MainActor @Suite struct WayOutTests {
    init() {
        ExitWatch.install()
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
        try #require(shell.waiting && shell.flow.checks > 0)
        return (shell, transport)
    }

    @Test func signOutWhileAskingShowsTheWelcomeBackAndTheLateAnswerChangesNothing() async throws {
        let vault = MemoryVaultOf(Self.session())
        let (shell, transport) = try await Self.checkingShell(vault: vault)
        defer { shell.window.orderOut(nil) }
        shell.signOut(nil)
        #expect(!shell.waiting && !shell.welcome.isHidden && shell.welcome.welcome.screen == .back && shell.welcome.text == "Welcome back, Uday\n127.0.0.1:7979", "\(shell.welcome.text)")
        let held = try vault.session(for: AccountFlowTests.plane)
        #expect(held == nil && shell.flow.standing == nil)
        transport.release()
        await shell.checking?.value
        #expect(shell.flow.standing == nil && !shell.welcome.isHidden && shell.welcome.welcome.screen == .back && shell.welcome.text == "Welcome back, Uday\n127.0.0.1:7979" && shell.channels.welcomes, "the late answer left \(shell.welcome.text)")
    }

    @Test func changeServerWhileAskingShowsTheAddressSelected() async throws {
        let vault = MemoryVaultOf(Self.session())
        let (shell, transport) = try await Self.checkingShell(vault: vault)
        defer { shell.window.orderOut(nil) }
        shell.changeServer(nil)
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

    /// Out of reach, the user menu's Sign Out and Change Server leave as they do while checking.
    @Test(arguments: ["Sign out", "Change server"])
    func outOfReachTheUserMenuLeavesAsWhileChecking(_ title: String) async throws {
        let vault = MemoryVaultOf(Self.session())
        let shell = try await Self.standingOutOfReach(vault: vault)
        defer { shell.window.orderOut(nil) }
        try Self.choose(title, in: shell)
        let held = try vault.session(for: AccountFlowTests.plane)
        #expect(shell.flow.standing == nil && !shell.welcome.isHidden && held == nil)
        #expect(shell.welcome.welcome.screen == (title == "Sign out" ? .back : .address), "the welcome shows \(shell.welcome.welcome.screen)")
    }

    @Test func theUserMenuWhileCheckingListsTheTwoWaysOutUnderOneDivider() async throws {
        let (shell, transport) = try await Self.checkingShell(vault: MemoryVaultOf(Self.session()))
        defer { shell.window.orderOut(nil) }
        try UserMenuTests.open(shell, shell.flow.menuContent)
        let view = shell.userMenu.picker.list
        #expect(UserMenuTests.rows(view) == ["Checking", "Light", "Dark", "System", "Change server", "Sign out"] && view.dividers.count == 2, "\(UserMenuTests.rows(view)) under \(view.dividers.count) dividers")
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

    @Test(arguments: ["Sign out", "Change server"])
    func choosingFromTheUserMenuWhileCheckingLeaves(_ title: String) async throws {
        let (shell, transport) = try await Self.checkingShell(vault: MemoryVaultOf(Self.session()))
        defer { shell.window.orderOut(nil) }
        try Self.choose(title, in: shell)
        #expect(!shell.userMenu.isOpen && shell.flow.standing == nil && !shell.waiting && shell.welcome.welcome.screen == (title == "Sign out" ? .back : .address))
        transport.release()
        await shell.checking?.value
    }

    @Test func theMenuBarOffersChangeServerAboveSignOutOnlyWhereThereIsASessionToForget() async throws {
        let signedOut = try Support.shell(.light)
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
        let signedIn = try Support.shell(.light)
        signedIn.flow.show(AccountPaneTests.someone)
        let standing = try enabled(signedIn)
        #expect(standing == [true, true], "signed in")
    }

    @Test func bothAreOffWhileAPersonsActionIsUnderWay() async throws {
        let transport = Held(RecordedServer([]), holding: "login/start")
        let shell = try Self.launched(transport, vault: MemoryVaultOf())
        defer { shell.window.orderOut(nil) }
        shell.flow.show(AccountPaneTests.someone)
        shell.account.signInAgainNow(nil)
        await transport.arrived(during: shell.flow.underWay)
        try #require(shell.flow.isActing)
        let app = try #require(shell.menu().items.first?.submenu)
        #expect(["Change Server", "Sign Out"].allSatisfy { title in app.items.first { $0.title == title }.map { !shell.validateMenuItem($0) } == true })
        transport.release()
        await shell.flow.underWay?.value
    }

    @Test func aRefusedSignOutWhereSomeoneStandsShowsTheAccountPaneSayingWhy() async throws {
        let shell = try Self.launched(Held(RecordedServer([]), holding: "never"), vault: StubbornVault())
        defer { shell.window.orderOut(nil) }
        shell.flow.show(AccountPaneTests.someone)
        shell.showWork()
        shell.signOut(nil)
        #expect(shell.section == .account && shell.flow.standing != nil && !shell.account.outSaid.isHidden && shell.told == nil, "the window shows \(shell.section)")
        shell.showWork()
        shell.changeServer(nil)
        #expect(shell.section == .account && shell.flow.standing != nil && shell.welcome.isHidden)
    }

    @Test(arguments: ["Sign out", "Change server"])
    func aRefusedSignOutWhileCheckingIsToldInASheetAndChangeServerChangesNothing(_ title: String) async throws {
        let (shell, transport) = try await Self.checkingShell(vault: StubbornVault())
        defer { shell.window.orderOut(nil) }
        let screen = shell.welcome.welcome.screen
        if title == "Sign out" { shell.signOut(nil) } else { shell.changeServer(nil) }
        let said = try #require(await AppUpdateOfferTests.sheetSays(shell), "no sheet told it")
        #expect(said[0] == "Sail could not sign out" && said[1].contains("User interaction is not allowed"), "\(said)")
        #expect(shell.waiting && shell.welcome.welcome.screen == screen && shell.section == .work)
        transport.release()
        await shell.checking?.value
    }
}
