import AppKit
import Foundation
import SailAPI
import SailChat
import SailKitTestSupport
import SailLook
@testable import SailShell
import SailTerminal
import SailWorkbench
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

/// A wake ends no terminal for its sign-in: while the Keychain is still locked, who is signed in is
/// still being asked or the control plane cannot be reached, each runner tab tries again, saying it
/// is reconnecting. Only the server's word that the sign-in ended ends one so, and its Sign In
/// signs in again at once, after which every tab it ended attaches again by itself.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct WakeTests {
    init() {
        ExitWatch.install()
    }

    static let dock = Place.workspace(project: "harbor", name: "dock")
    static let tickets = "POST /v1/terminal/tickets"
    static let reconnecting = "Reconnecting to harbor · dock…"

    /// Runner tabs in harbor · dock attached to `sessions` in `shell`'s Sessions, each waiting for
    /// a ring between its attempts.
    static func tabs(_ sessions: [String], in shell: ShellApp) throws -> [TerminalPane] {
        let bench = shell.thisMac
        bench.terminalReconnectWait = RunnerTabTests.unending
        let panes = try sessions.map { session in
            let id = bench.model.newTab(session: session, place: dock)
            let pane = try #require(bench.model.panes[id])
            return try #require(bench.makeView(pane, start: .attach, points: 15))
        }
        bench.apply()
        return panes
    }

    /// Whether every one of `panes` is waiting for its next attempt after `failed` failed ones,
    /// saying so.
    static func reconnecting(_ panes: [TerminalPane], after failed: Int) -> Bool {
        panes.allSatisfy { $0.session?.state.phase == .reconnecting(attempt: failed + 1) && $0.status.says == reconnecting }
    }

    /// The terminals in workspaces on the runner `shell`'s Sessions holds.
    static func runnerPanes(_ shell: ShellApp) -> [TerminalPane] {
        shell.thisMac.panes.values.filter(\.place.onRunner)
    }

    static func phases(_ panes: [TerminalPane]) -> String {
        panes.map { "\($0.session?.state.phase as Any)" }.joined(separator: ", ")
    }

    /// Two tabs waiting to reconnect after the drop a sleep made: woken with the Keychain locked,
    /// then unlocked while the activation's check of who is signed in is out and the control
    /// plane cannot be reached, each tries again at each wake and stays reconnecting.
    @Test func aWakeWhileTheKeychainIsLockedOrTheCheckIsOutOrTheNetworkIsDownEndsNoTerminal() async throws {
        let desk = try Desk(SessionEndedViewTests.signingIn), vault = WakingVault()
        let shell = try WelcomeViewTests.shell(desk, defaults: WelcomeViewTests.reached(), vault: vault)
        await shell.checking?.value
        try #require(shell.flow.standing != nil, "the launch's check found no one")
        let panes = try Self.tabs(["uday-dock-1", "uday-dock-2"], in: shell)
        defer { shell.thisMac.detachAll() }
        try #require(await RunnerTabTests.until { Self.reconnecting(panes, after: 1) }, "\(Self.phases(panes))")

        vault.set(.locked)
        shell.reached()
        #expect(await RunnerTabTests.until { Self.reconnecting(panes, after: 2) }, "the locked Keychain: \(Self.phases(panes))")

        vault.set(.readable)
        await desk.hold("GET /v1/whoami")
        shell.applicationDidBecomeActive(Notification(name: NSApplication.didBecomeActiveNotification))
        await desk.arrived(during: shell.checking)
        shell.reached()
        #expect(await RunnerTabTests.until { Self.reconnecting(panes, after: 3) }, "the check out, the tickets out of reach: \(Self.phases(panes))")
        await desk.release()
        await shell.checking?.value
        #expect(Self.reconnecting(panes, after: 3) && shell.flow.standing != nil, "the check's answer: \(Self.phases(panes))")
    }

    /// Two tabs whose tickets the server refuses for an ended sign-in end so, saying it and offering
    /// Sign In; the check that end asks cannot reach the control plane, so the person stays signed
    /// in here. Sign In on one runs the passkey ceremony at once, and once it signs in both tabs
    /// try again on their own.
    @Test func signInOnATerminalItsSignInEndedSignsInAndEveryTabItEndedAttachesAgain() async throws {
        let desk = try Desk(SessionEndedViewTests.signingIn)
        let shell = try await SessionEndedViewTests.signedIn(desk)
        await desk.answer(try SessionEndedViewTests.ending(Self.tickets, "refusal-invalid-bearer-token"))
        await desk.forget("GET /v1/whoami")
        await desk.hold("GET /v1/whoami")
        let panes = try Self.tabs(["uday-dock-1", "uday-dock-2"], in: shell)
        defer { shell.thisMac.detachAll() }
        let ended = SessionEndedViewTests.ended.joined(separator: " ")
        #expect(await RunnerTabTests.until { panes.allSatisfy { $0.status.says == ended && $0.status.offers == ["Sign In"] } }, "\(Self.phases(panes))")
        try #require(await RunnerTabTests.until { shell.flow.ending != nil }, "the end asked no check")
        let ending = shell.flow.ending
        await desk.arrived(during: ending)
        await desk.release()
        await ending?.value
        try #require(shell.flow.standing != nil && panes.allSatisfy { $0.session?.state.phase == .ended(.signIn(.ended)) }, "\(Self.phases(panes))")

        await desk.forget(Self.tickets)
        try await desk.answer("whoami")
        #expect(panes[0].press("Sign In"))
        let signingIn = try #require(shell.flow.underWay, "Sign In started no sign-in; the window shows \(shell.rail.selected?.rawValue ?? "nothing")")
        #expect(shell.rail.selected == .account)
        await signingIn.value
        #expect(shell.flow.signIns == 1 && shell.flow.standing != nil, "the sign-in did not sign in")
        #expect(await RunnerTabTests.until { Self.reconnecting(panes, after: 1) }, "\(Self.phases(panes))")
        #expect(panes.allSatisfy { pane in shell.thisMac.panes[pane.id] === pane })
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
        machine.reconnectWait = RunnerTabTests.unending
        return ThreadTerminal(
            thread: thread, machine: machine, current: { false }, look: .light, mono: try LabelFont(directory: LookTests.fonts), titleFont: try TitleFont(directory: LookTests.fonts)
        )
    }

    /// A thread's terminal, while the Keychain is locked after a wake, is no sign-out either: a
    /// reconnect's ticket fails as a call not sent, which the session tries again, and a terminal
    /// opened then says it cannot open yet, offering Try Again.
    @Test func aThreadsTerminalWhileTheKeychainIsLockedIsNoSignOut() async throws {
        let desk = try Desk(SessionEndedViewTests.signingIn), vault = WakingVault()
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
        #expect(terminal.saidTitle == "Sail can’t open this thread’s terminal" && terminal.said?.actions.first?.title == ChatWords.tryAgain, "\(terminal.saidTitle ?? "nothing")")
    }

    /// A thread's terminal whose reconnect's ticket the server refuses for an ended sign-in ends so,
    /// offering Sign In, which signs in at once; signed in again, it attaches again.
    @Test func aThreadsTerminalItsSignInEndedAttachesAgainOnceSignedIn() async throws {
        let desk = try Desk(SessionEndedViewTests.signingIn), door = try FakeRunnerDoor(person: "uday")
        let shell = try await SessionEndedViewTests.signedIn(desk)
        let body: [String: Any] = [
            "ticket": "tkt_not_issued", "address": door.address, "expires_at": "2030-01-01T00:00:00.000Z", "session": "s1", "start": "attach",
            "place": ["project": "acme", "workspace": "try"], "schema_version": 1,
        ]
        await desk.answer(Exchange(method: "POST", path: "/v1/threads/\(Self.thread)/terminal:ticket", status: 201, body: try JSONSerialization.data(withJSONObject: body)))
        let terminal = try Self.threadTerminal(shell)
        try await Self.running(terminal.watch, on: desk)
        terminal.start()
        await terminal.asking?.value
        let pane = try #require(terminal.pane, "\(terminal.saidTitle ?? "nothing")")
        defer { terminal.end() }
        try #require(await RunnerTabTests.until { pane.session?.state.phase == .reconnecting(attempt: 2) }, "\(Self.phases([pane]))")

        await desk.answer(try SessionEndedViewTests.ending(Self.threadTickets, "refusal-invalid-bearer-token"))
        await desk.forget("GET /v1/whoami")
        await desk.hold("GET /v1/whoami")
        terminal.reached()
        let ended = SessionEndedViewTests.ended.joined(separator: " ")
        #expect(await RunnerTabTests.until { pane.status.says == ended && pane.status.offers == ["Sign In"] }, "\(Self.phases([pane]))")
        try #require(await RunnerTabTests.until { shell.flow.ending != nil }, "the end asked no check")
        let ending = shell.flow.ending
        await desk.arrived(during: ending)
        await desk.release()
        await ending?.value
        try #require(shell.flow.standing != nil)

        await desk.forget(Self.threadTickets)
        try await desk.answer("whoami")
        #expect(pane.press("Sign In"))
        let signingIn = try #require(shell.flow.underWay, "Sign In started no sign-in")
        await signingIn.value
        terminal.signedInAgain()
        #expect(await RunnerTabTests.until { terminal.pane === pane && pane.session?.state.phase == .reconnecting(attempt: 2) }, "\(Self.phases([pane]))")
    }

    /// A Keychain that refuses for a fault waiting does not mend ends the tab in its words and what
    /// to do, and one that holds no session any more ends it for want of a sign-in, offering Sign In.
    @Test(arguments: [WakingVault.Held.faulty, .gone])
    func aKeychainThatRefusesOrHoldsNothingEndsTheTerminalSayingSo(_ held: WakingVault.Held) async throws {
        let desk = try Desk(SessionEndedViewTests.signingIn), vault = WakingVault()
        let shell = try WelcomeViewTests.shell(desk, defaults: WelcomeViewTests.reached(), vault: vault)
        await shell.checking?.value
        let panes = try Self.tabs(["uday-dock-1"], in: shell)
        defer { shell.thisMac.detachAll() }
        try #require(await RunnerTabTests.until { Self.reconnecting(panes, after: 1) }, "\(Self.phases(panes))")
        vault.set(held)
        shell.reached()
        let said = held == .gone
            ? SignIn.signedOut.lines.joined(separator: " ")
            : "Sail could not read your sign-in in the Keychain: \(WakingVault.fault). Sign in again with your passkey."
        #expect(await RunnerTabTests.until { panes[0].status.says == said }, "\(Self.phases(panes)): \(panes[0].status.says ?? "nothing")")
        #expect(panes[0].status.offers == (held == .gone ? ["Sign In"] : []), "\(panes[0].status.offers)")
    }

    /// A chat's message sent while the Keychain is locked is kept unsent for the Keychain, never as
    /// a sign-in that ended; its reader is the person's too.
    @Test func aChatWhileTheKeychainIsLockedIsNoSignOut() async throws {
        let desk = try Desk(SessionEndedViewTests.signingIn), vault = WakingVault()
        let shell = try WelcomeViewTests.shell(desk, defaults: WelcomeViewTests.reached(), vault: vault)
        await shell.checking?.value
        vault.set(.locked)
        let conversation = ChatConversation(chat: "00000000-0000-7000-8000-000000000005", place: Self.dock, agent: ChatPaneTests.claude) { shell.thisMac.chatClient() }
        _ = await conversation.send("hi", following: ChatReaders())
        let locked = SailError.unsendable("Sail can read your sign-in from the Keychain once this Mac is unlocked.")
        #expect(conversation.model.unsent.map(\.reason) == [locked], "\(conversation.model.unsent.map(\.reason))")
        #expect(shell.thisMac.chatReader() != nil, "the locked Keychain left no reader")
    }

    /// No runner tab exists before the launch's check answers: restored while it is out, the tabs
    /// are held and ask no ticket; once it answers signed in they come back and ask their tickets.
    @Test func theLaunchsCheckHoldsTheRunnerTabsUntilItAnswers() async throws {
        let defaults = WelcomeViewTests.reached()
        let before = try WelcomeViewTests.shell(try Desk(SessionEndedViewTests.signingIn), defaults: defaults, vault: OneSession(fde: "uday", lasts: AccountPaneTests.month))
        await before.checking?.value
        before.thisMac.restoreOnce()
        try #require(await RunnerTabTests.until { before.thisMac.arranged })
        _ = try Self.tabs(["uday-dock-1"], in: before)
        before.thisMac.detachAll()

        let desk = try Desk(SessionEndedViewTests.signingIn)
        await desk.hold("GET /v1/whoami")
        let shell = try WelcomeViewTests.shell(desk, defaults: defaults, vault: OneSession(fde: "uday", lasts: AccountPaneTests.month))
        await desk.arrived(during: shell.checking)
        shell.thisMac.terminalReconnectWait = RunnerTabTests.unending
        defer { shell.thisMac.detachAll() }
        shell.thisMac.restoreOnce()
        try #require(await RunnerTabTests.until { shell.thisMac.arranged })
        let asked = await desk.asked
        #expect(shell.flow.standing == nil && Self.runnerPanes(shell).isEmpty && shell.thisMac.held.count == 1 && !asked.contains(Self.tickets), "\(asked)")
        await desk.release()
        await shell.checking?.value
        #expect(await RunnerTabTests.until { Self.runnerPanes(shell).count == 1 && Self.reconnecting(Self.runnerPanes(shell), after: 1) }, "the tabs never came back: \(Self.phases(Self.runnerPanes(shell)))")
    }

    /// Sign In pressed while the launch's check is out signs in once it answers that the sign-in
    /// ended, where it only showed the check's wait.
    @Test func signInWhileTheLaunchsCheckIsOutSignsInOnceItAnswers() async throws {
        let desk = try Desk(SessionEndedViewTests.signingIn)
        await desk.hold("GET /v1/whoami", answering: try Exchange("refusal-invalid-bearer-token"))
        let shell = try WelcomeViewTests.shell(desk, defaults: WelcomeViewTests.reached(), vault: OneSession(fde: "uday", lasts: AccountPaneTests.month))
        await desk.arrived(during: shell.checking)
        shell.thisMac.onSignIn()
        #expect(shell.rail.selected == .workspaces && shell.flow.underWay == nil)
        await desk.release()
        await shell.checking?.value
        let signingIn = try #require(shell.flow.underWay, "the check answered and nothing signed in")
        await signingIn.value
        #expect(shell.flow.standing != nil, "the sign-in did not sign in")
    }

    /// A wake and an unlock together are one try for each tab waiting: one ticket each, and the
    /// back-off kept after it fails.
    @Test func aWakeAndAnUnlockTogetherAreOneTry() async throws {
        let shell = try WorkbenchLookTests.shell(.light), bench = shell.thisMac
        let tickets = RecordingTickets(answering: .unreachable("the runner does not answer"))
        bench.signedIn = { ("uday", tickets) }
        bench.terminalReconnectWait = RunnerTabTests.unending
        for session in ["uday-dock-1", "uday-dock-2"] {
            let id = bench.model.newTab(session: session, place: Self.dock)
            bench.makeView(try #require(bench.model.panes[id]), start: .attach, points: 15)
        }
        bench.apply()
        defer { bench.detachAll() }
        let panes = Array(bench.panes.values)
        try #require(await RunnerTabTests.until { tickets.requests.count == 2 && Self.reconnecting(panes, after: 1) })
        shell.reached()
        shell.reached()
        #expect(await RunnerTabTests.until { tickets.requests.count == 4 && Self.reconnecting(panes, after: 2) }, "asked \(tickets.requests.count): \(Self.phases(panes))")
        #expect(await !RunnerTabTests.until(1) { tickets.requests.count > 4 }, "asked \(tickets.requests.count) tickets")
    }

    /// Someone else signing in on this Mac leaves the tabs another person's sign-in ended as they
    /// are: they are not theirs to attach.
    @Test func anotherPersonSigningInLeavesTheTabsEnded() async throws {
        let desk = try Desk(SessionEndedViewTests.signingIn)
        let shell = try await SessionEndedViewTests.signedIn(desk)
        await desk.answer(try SessionEndedViewTests.ending(Self.tickets, "refusal-invalid-bearer-token"))
        await desk.forget("GET /v1/whoami")
        await desk.hold("GET /v1/whoami")
        let panes = try Self.tabs(["uday-dock-1", "uday-dock-2"], in: shell)
        defer { shell.thisMac.detachAll() }
        #expect(await RunnerTabTests.until { panes.allSatisfy { $0.session?.state.phase == .ended(.signIn(.ended)) } }, "\(Self.phases(panes))")
        try #require(await RunnerTabTests.until { shell.flow.ending != nil }, "the end asked no check")
        let ending = shell.flow.ending
        await desk.arrived(during: ending)
        await desk.release()
        await ending?.value
        try #require(shell.flow.standing != nil)
        for name in ["passkey-login-finish", "whoami"] {
            let golden = try Exchange(name)
            await desk.answer(Exchange(method: golden.method, path: golden.path, status: golden.status, body: Data(String(decoding: golden.body, as: UTF8.self).replacingOccurrences(of: "uday", with: "bob").utf8)))
        }
        let before = await desk.asked.filter { $0 == Self.tickets }.count
        #expect(panes[0].press("Sign In"))
        await shell.flow.underWay?.value
        #expect(shell.workspaces.person.handle == "bob", "\(shell.workspaces.person.handle)")
        let after = await desk.asked.filter { $0 == Self.tickets }.count
        #expect(after == before && panes.allSatisfy { $0.session?.state.phase == .ended(.signIn(.ended)) }, "asked \(after - before): \(Self.phases(panes))")
    }
}
