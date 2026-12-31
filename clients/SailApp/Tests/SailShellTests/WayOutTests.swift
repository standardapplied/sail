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

/// The way out of every state of the connection: Change Server and Sign Out in the account's menu and in the menu bar, while the
/// launch's check waits on the control plane and while it is out of reach, and what each does.
@MainActor @Suite struct WayOutTests {
    init() {
        ExitWatch.install()
    }

    static let defaults = { WelcomeViewTests.signedInBefore() }

    static func launched(_ transport: any Transport, vault: any TokenVault) throws -> ShellApp {
        let shell = try WelcomeViewTests.shell(transport, defaults: defaults(), vault: vault)
        shell.window.orderFront(nil)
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

    /// Out of reach, the account's menu's Sign Out and Change Server leave as they do while checking.
    @Test(arguments: ["Sign out", "Change server"])
    func outOfReachTheAccountsMenuLeavesAsWhileChecking(_ title: String) async throws {
        let vault = MemoryVaultOf(Self.session())
        let shell = try await Self.standingOutOfReach(vault: vault)
        defer { shell.window.orderOut(nil) }
        try Self.choose(title, in: shell)
        let held = try vault.session(for: AccountFlowTests.plane)
        #expect(shell.flow.standing == nil && !shell.welcome.isHidden && held == nil)
        #expect(shell.welcome.welcome.screen == (title == "Sign out" ? .back : .address), "the welcome shows \(shell.welcome.welcome.screen)")
    }

    @Test func theAccountsMenuWhileCheckingOffersTheTwoWaysOut() async throws {
        let (shell, transport) = try await Self.checkingShell(vault: MemoryVaultOf(Self.session()))
        defer { shell.window.orderOut(nil) }
        #expect(shell.model.account.name == "Checking" && shell.model.account.items == [.changeServer, .signOut], "the account's menu says \(shell.model.account)")
        transport.release()
        await shell.checking?.value
    }

    /// The account's menu's item `title` chosen, as the menu chooses it, where the menu offers it.
    static func choose(_ title: String, in shell: ShellApp) throws {
        let item = try #require(UserMenuContent.Item(rawValue: title))
        try #require(shell.model.account.items.contains(item), "the account's menu offers \(shell.model.account.items)")
        shell.account(item)
    }

    @Test(arguments: ["Sign out", "Change server"])
    func choosingFromTheAccountsMenuWhileCheckingLeaves(_ title: String) async throws {
        let (shell, transport) = try await Self.checkingShell(vault: MemoryVaultOf(Self.session()))
        defer { shell.window.orderOut(nil) }
        try Self.choose(title, in: shell)
        #expect(shell.flow.standing == nil && !shell.waiting && shell.welcome.welcome.screen == (title == "Sign out" ? .back : .address))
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
        signedIn.flow.show(AccountModelTests.someone)
        let standing = try enabled(signedIn)
        #expect(standing == [true, true], "signed in")
    }

    @Test func bothAreOffWhileAPersonsActionIsUnderWay() async throws {
        let transport = Held(RecordedServer([]), holding: "login/start")
        let shell = try Self.launched(transport, vault: MemoryVaultOf())
        defer { shell.window.orderOut(nil) }
        shell.flow.show(AccountModelTests.someone)
        shell.account.signInAgainNow()
        await transport.arrived(during: shell.flow.underWay)
        try #require(shell.flow.isActing)
        let app = try #require(shell.menu().items.first?.submenu)
        #expect(["Change Server", "Sign Out"].allSatisfy { title in app.items.first { $0.title == title }.map { !shell.validateMenuItem($0) } == true })
        transport.release()
        await shell.flow.underWay?.value
    }

    @Test func aRefusedSignOutWhereSomeoneStandsShowsSettingsAccountSayingWhy() async throws {
        let shell = try Self.launched(Held(RecordedServer([]), holding: "never"), vault: StubbornVault())
        defer { shell.window.orderOut(nil) }
        shell.flow.show(AccountModelTests.someone)
        shell.showWork()
        let brought = Support.unshown(shell), account = ConfigurePlace(.account)
        shell.signOut(nil)
        #expect(brought.windows == [true] && shell.settings.model.place == account && shell.flow.standing != nil && !shell.account.signOutLines.isEmpty && shell.told == nil)
        shell.settings.configure.choose(.agents)
        shell.changeServer(nil)
        #expect(brought.windows == [true, true] && shell.settings.model.place == account && shell.flow.standing != nil && shell.welcome.isHidden)
    }

    @Test(arguments: ["Sign out", "Change server"])
    func aRefusedSignOutWhileCheckingIsToldInASheetAndChangeServerChangesNothing(_ title: String) async throws {
        let (shell, transport) = try await Self.checkingShell(vault: StubbornVault())
        defer { shell.window.orderOut(nil) }
        let screen = shell.welcome.welcome.screen
        if title == "Sign out" { shell.signOut(nil) } else { shell.changeServer(nil) }
        let said = try #require(await AppUpdateOfferTests.sheetSays(shell), "no sheet told it")
        #expect(said[0] == "Sail could not sign out" && said[1].contains("User interaction is not allowed"), "\(said)")
        #expect(shell.waiting && shell.welcome.welcome.screen == screen)
        transport.release()
        await shell.checking?.value
    }
}

/// A control plane that does not answer: each request waits until answered, then fails as the
/// network does, counting the checks of who is signed in asked (not the lists a sign-in starts).
final class OutOfReach: Transport, Sendable {
    private let state = Mutex<(asked: Int, gates: [Gate], arrivals: [Int: Gate])>((0, [], [:]))

    var asked: Int {
        state.withLock { $0.asked }
    }

    func send(_ request: HTTPRequest) async throws(SailError) -> HTTPResponse {
        let gate = Gate()
        let arrival = state.withLock { state -> Gate? in
            state.gates.append(gate)
            guard request.route.contains("whoami") else { return nil }
            state.asked += 1
            return state.arrivals[state.asked, default: Gate()]
        }
        arrival?.open()
        await gate.wait()
        throw .unreachable("The network connection was lost.")
    }

    /// Returns once the `count`th check has asked, or once `check`, which should ask it, ended
    /// without asking.
    func arrived(_ count: Int, during check: Task<Void, Never>) async {
        let arrival = state.withLock { state -> Gate in
            let gate = state.arrivals[count] ?? Gate()
            state.arrivals[count] = gate
            if state.asked >= count { gate.open() }
            return gate
        }
        await arrival.wait(during: check)
    }

    func open(_: HTTPRequest) async throws(SailError) -> HTTPStream {
        throw .unreachable("The network connection was lost.")
    }

    /// Every request waiting is answered: out of reach.
    func answer() {
        state.withLock { $0.gates }.forEach { $0.open() }
    }
}
