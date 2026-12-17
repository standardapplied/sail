import AppKit
import Foundation
import SailAPI
import SailChat
import SailKitTestSupport
import SailLook
@testable import SailShell
import SailFiles
import SailTerminal
import Synchronization
import Testing

/// uday's session as the Keychain gives it up after a wake: readable; locked, until the Mac is
/// unlocked; refused for a fault that waiting does not mend; or gone.
final class WakingVault: TokenVault, Sendable {
    enum Held: Sendable {
        case readable, locked, faulty, gone
    }

    static let fault = "The user name or passphrase you entered is not correct. (-25293)"
    private let held = Mutex(Held.readable)

    func set(_ now: Held) {
        held.withLock { $0 = now }
    }

    func session(for _: ControlPlane) throws(VaultFailure) -> PasskeySession? {
        switch held.withLock({ $0 }) {
        case .readable: PasskeySession(sessionToken: "tok-uday", fde: "uday", expiresAt: Date(timeIntervalSinceNow: 30 * 86_400))
        case .locked: throw VaultFailure(status: "User interaction is not allowed. (-25308)", locked: true)
        case .faulty: throw VaultFailure(status: Self.fault)
        case .gone: nil
        }
    }

    func keep(_: PasskeySession, for _: ControlPlane) throws(VaultFailure) {}

    func forget(_: ControlPlane) throws(VaultFailure) {}
}

/// A wake ends no thread's terminal for its sign-in: while the Keychain is still locked a reconnect's ticket fails as a call not
/// sent, which it tries again. Only the server's word that the sign-in ended ends one so, and its Sign In signs in again at once,
/// after which it attaches again.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct WakeTests {
    init() {
        ExitWatch.install()
    }

    /// The recorded answers a shell signed in, and signing in again, is given.
    static let signingIn = ["whoami", "passkey-login-start", "passkey-login-finish"]
    /// What a terminal says of a sign-in the server ended.
    static let ended = ["Your sign-in ended.", "Your sessions on the runner kept running.", "Sign in again with your passkey."]

    /// `route` answered as `golden` refused a session the server ended.
    static func ending(_ route: String, _ golden: String = "refusal-missing-bearer-token") throws -> Exchange {
        let refusal = try Exchange(golden)
        let parts = route.split(separator: " ", maxSplits: 1).map(String.init)
        return Exchange(method: parts[0], path: parts[1], status: refusal.status, body: refusal.body)
    }

    /// A shell at `desk` signed in as uday: the launch's check answered.
    static func signedIn(_ desk: Desk) async throws -> ShellApp {
        let shell = try WelcomeViewTests.shell(desk, defaults: WelcomeViewTests.reached(), vault: OneSession(fde: "uday", lasts: AccountModelTests.month))
        await shell.checking?.value
        try #require(shell.flow.standing != nil, "the launch's check found no one")
        return shell
    }

    static func phases(_ panes: [TerminalPane]) -> String {
        panes.map { "\($0.session?.state.phase as Any)" }.joined(separator: ", ")
    }

    static let thread = ThreadPaneTests.asking
    static let threadTickets = "POST /v1/threads/\(thread)/terminal:ticket"

    /// The thread's computer running, as the store tells it to `watch` and as its owner's read of it answers on `desk`.
    static func running(_ watch: ComputerWatch, on desk: Desk) async throws {
        watch.tell(ChannelThread.Computer(kind: .known(.workspace), state: .known(.running), since: Date(timeIntervalSince1970: 1_800_000_000)))
        let body: [String: Any] = [
            "kind": "workspace", "state": "running", "since": "2027-01-15T08:00:00.000Z", "project": "acme", "workspace": "try", "schema_version": 1,
        ]
        await desk.answer(Exchange(method: "GET", path: "/v1/threads/\(thread)/computer", status: 200, body: try JSONSerialization.data(withJSONObject: body)))
    }

    /// A thread's terminal made with `shell`'s own machine, its reconnects waiting for a ring.
    static func threadTerminal(_ shell: ShellApp) throws -> ThreadTerminal {
        var machine = try #require(shell.channels.pane.machine)
        machine.reconnectWait = Support.unending
        return ThreadTerminal(
            thread: thread, machine: machine, memory: SessionMemory(defaults: Support.defaults()), holder: TerminalHolderSpy.shared, current: { false }, look: .light, mono: try LabelFont(directory: LookTests.fonts), titleFont: try TitleFont(directory: LookTests.fonts)
        )
    }

    /// A thread's terminal, while the Keychain is locked after a wake, is no sign-out either: a
    /// reconnect's ticket fails as a call not sent, which the session tries again, and a terminal
    /// opened then says it cannot open yet, offering Try Again.
    @Test func aThreadsTerminalWhileTheKeychainIsLockedIsNoSignOut() async throws {
        let desk = try Desk(Self.signingIn), vault = WakingVault()
        let shell = try WelcomeViewTests.shell(desk, defaults: WelcomeViewTests.reached(), vault: vault)
        await shell.checking?.value
        let machine = try #require(shell.channels.pane.machine), watch = ComputerWatch(current: { false })
        try await Self.running(watch, on: desk)
        let tickets = ThreadTickets(
            thread: Self.thread, handle: "uday", first: TerminalTicket(ticket: "tkt", address: "127.0.0.1:1", expiresAt: Date()), files: false, watch: watch,
            current: machine.signedIn
        )
        _ = try await tickets.ticket(for: .attach(session: "s1"))
        vault.set(.locked)
        do {
            _ = try await tickets.ticket(for: .attach(session: "s1"))
            Issue.record("a reconnect's ticket was asked with the Keychain locked")
        } catch {
            if case .unsendable = error {} else { Issue.record("a reconnect's ticket failed as \(error)") }
        }
        let terminal = try Self.threadTerminal(shell)
        terminal.start()
        await terminal.asking?.value
        #expect(terminal.saidTitle == "Sail can’t open this thread’s terminal" && terminal.said?.action?.title == Said.tryAgain, "\(terminal.saidTitle ?? "nothing")")
    }

    /// A thread's terminal whose reconnect's ticket the server refuses for an ended sign-in ends so,
    /// offering Sign In, which signs in at once; signed in again, it attaches again.
    @Test func aThreadsTerminalItsSignInEndedAttachesAgainOnceSignedIn() async throws {
        let desk = try Desk(Self.signingIn), door = try FakeRunnerDoor(person: "uday")
        let shell = try await Self.signedIn(desk)
        let body: [String: Any] = [
            "ticket": "tkt_not_issued", "address": door.address, "expires_at": "2030-01-01T00:00:00.000Z", "session": "s1", "start": "attach",
            "place": ["project": "acme", "workspace": "try"], "schema_version": 1,
        ]
        await desk.answer(Exchange(method: "POST", path: "/v1/threads/\(Self.thread)/terminal:ticket", status: 201, body: try JSONSerialization.data(withJSONObject: body)))
        let listed: [String: Any] = ["computer": ["state": "running"], "sessions": [Any](), "schema_version": 1]
        await desk.answer(Exchange(method: "GET", path: "/v1/threads/\(Self.thread)/terminal/sessions", status: 200, body: try JSONSerialization.data(withJSONObject: listed)))
        let terminal = try Self.threadTerminal(shell)
        try await Self.running(terminal.watch, on: desk)
        terminal.start()
        await terminal.asking?.value
        let pane = try #require(terminal.pane, "\(terminal.saidTitle ?? "nothing")")
        defer { terminal.end() }
        try #require(await Support.until { pane.session?.state.phase == .reconnecting(attempt: 2) }, "\(Self.phases([pane]))")

        await desk.answer(try Self.ending(Self.threadTickets, "refusal-invalid-bearer-token"))
        await desk.forget("GET /v1/whoami")
        await desk.hold("GET /v1/whoami")
        terminal.reached()
        let ended = Self.ended.joined(separator: " ")
        #expect(await Support.until { pane.status.says == ended && pane.status.offers == ["Sign in"] }, "\(Self.phases([pane]))")
        try #require(await Support.until { shell.flow.ending != nil }, "the end asked no check")
        let ending = shell.flow.ending
        await desk.arrived(during: ending)
        await desk.release()
        await ending?.value
        try #require(shell.flow.standing != nil)

        await desk.forget(Self.threadTickets)
        try await desk.answer("whoami")
        #expect(pane.press("Sign in"))
        let signingIn = try #require(shell.flow.underWay, "Sign In started no sign-in")
        await signingIn.value
        terminal.signedInAgain()
        #expect(await Support.until { terminal.pane === pane && pane.session?.state.phase == .reconnecting(attempt: 2) }, "\(Self.phases([pane]))")
    }

    /// Sign In pressed while the launch's check is out signs in once it answers that the sign-in
    /// ended, where it only showed the check's wait.
    @Test func signInWhileTheLaunchsCheckIsOutSignsInOnceItAnswers() async throws {
        let desk = try Desk(Self.signingIn)
        await desk.hold("GET /v1/whoami", answering: try Exchange("refusal-invalid-bearer-token"))
        let shell = try WelcomeViewTests.shell(desk, defaults: WelcomeViewTests.reached(), vault: OneSession(fde: "uday", lasts: AccountModelTests.month))
        await desk.arrived(during: shell.checking)
        try #require(shell.channels.pane.machine).onSignIn()
        #expect(shell.section == .work && shell.welcome.isHidden && shell.flow.underWay == nil)
        await desk.release()
        await shell.checking?.value
        let signingIn = try #require(shell.flow.underWay, "the check answered and nothing signed in")
        await signingIn.value
        #expect(shell.flow.standing != nil, "the sign-in did not sign in")
    }
}

/// What a thread's terminal stands in, for a test with no Files: it records what would go to them.
@MainActor
final class TerminalHolderSpy: ThreadTerminalHolder {
    static let shared = TerminalHolderSpy()
    private(set) var uploads: [DropRequest] = []
    private(set) var opened: [(path: String, cwd: String?)] = []

    func upload(_ request: DropRequest, to _: String) {
        uploads.append(request)
    }

    func open(_ path: TerminalPath, cwd: String?, in _: String, from _: TerminalPane) {
        opened.append((path.path, cwd))
    }
}
