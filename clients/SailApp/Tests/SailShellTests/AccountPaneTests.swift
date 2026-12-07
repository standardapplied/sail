import AppKit
import Foundation
import SailAPI
@testable import SailControls
import SailKitTestSupport
import SailLook
import SailWorkbench
@testable import SailShell
import Synchronization
import Testing

/// A vault holding one session as `fde`, for any control plane, ending `lasts` from when it is
/// read; a session kept is not held; it cannot be forgotten when `refusing` says why.
struct OneSession: TokenVault {
    let fde: String
    var lasts: TimeInterval = 3600
    var refusing: VaultFailure?

    func session(for _: ControlPlane) throws(VaultFailure) -> PasskeySession? {
        PasskeySession(sessionToken: "tok-\(fde)", fde: fde, expiresAt: Date(timeIntervalSinceNow: lasts))
    }

    func keep(_: PasskeySession, for _: ControlPlane) throws(VaultFailure) {}

    func forget(_: ControlPlane) throws(VaultFailure) {
        if let refusing { throw refusing }
    }
}

/// Shut until opened: whatever waits on it meanwhile goes on once it is, or once the task waiting
/// is cancelled, by a test's limit or by the code under test.
final class Gate: Sendable {
    private let state = Mutex<(waiting: CheckedContinuation<Void, Never>?, opened: Bool)>((nil, false))

    var isWaiting: Bool {
        state.withLock { $0.waiting != nil }
    }

    func wait() async {
        await withTaskCancellationHandler {
            await withCheckedContinuation { (wait: CheckedContinuation<Void, Never>) in
                let go = state.withLock { state -> Bool in
                    if state.opened { return true }
                    state.waiting = wait
                    return false
                }
                if go { wait.resume() }
            }
        } onCancel: {
            open()
        }
    }

    /// Returns once opened, or once `action` ended without opening it: a test waiting on what an
    /// action should do fails at once, rather than hangs, when the action ends without doing it.
    func wait(during action: Task<Void, Never>?) async {
        Task { [self] in
            await action?.value
            open()
        }
        await wait()
    }

    func open() {
        let waiting = state.withLock { state -> CheckedContinuation<Void, Never>? in
            state.opened = true
            defer { state.waiting = nil }
            return state.waiting
        }
        waiting?.resume()
    }
}

/// A passkey that makes and signs whatever it is asked, its sheet up until `sheet` opens when one
/// is given; `asked` opens as it is asked; `failing`, it ends so instead; `failingSignIn`, only its
/// sign-ins do.
struct Signs: PasskeyAuthenticator {
    var sheet: Gate?
    var asked: Gate?
    var failing: PasskeyFailure?
    var failingSignIn: PasskeyFailure?

    func register(_: PasskeyRegistrationRequest) async throws(PasskeyFailure) -> PasskeyRegistration {
        asked?.open()
        await sheet?.wait()
        if let failing { throw failing }
        return PasskeyRegistration(credentialId: Data([1, 2, 3]), clientDataJSON: Data("{\"type\":\"webauthn.create\"}".utf8), attestationObject: Data([0xA3]))
    }

    func assert(_: PasskeyAssertionRequest) async throws(PasskeyFailure) -> PasskeyAssertion {
        asked?.open()
        await sheet?.wait()
        if let failing = failing ?? failingSignIn { throw failing }
        return PasskeyAssertion(
            credentialId: Data([1, 2, 3]), clientDataJSON: Data("{\"type\":\"webauthn.get\"}".utf8), authenticatorData: Data([5]),
            signature: Data([7]), userHandle: Data("uday".utf8)
        )
    }
}

/// The recorded server, but the request whose route holds `holding`, after `skipped` such, is held
/// until released, then answered by the server, or by `answer` when given, even if stopped after;
/// stopped before, it fails as out of reach, as URLSession's does. Every route asked, in order. A
/// row's sessions listing, asked beside each list of workspaces, is never the one held or counted:
/// what a test holds is a person's action or a list, and a listing that matched took the place of
/// the request a test meant, silently: one test held nothing it meant to and failed, and another
/// passed while holding nothing at all. ``arrived(during:)`` returns once the held request came.
final class Held: Transport {
    private let server: RecordedServer
    private let holding: String
    private let skipped: Int
    private let answer: Exchange?
    private let gate = Gate(), arrival = Gate()
    private let state = Mutex<(routes: [String], seen: Int, released: Bool)>(([], 0, false))

    init(_ server: RecordedServer, holding: String, after skipped: Int = 0, then answer: Exchange? = nil) {
        self.server = server
        self.holding = holding
        self.skipped = skipped
        self.answer = answer
    }

    var routes: [String] {
        state.withLock { $0.routes }
    }

    func send(_ request: HTTPRequest) async throws(SailError) -> HTTPResponse {
        let held = state.withLock { state -> Bool in
            state.routes.append(request.route)
            guard request.route.contains(holding), !request.route.hasSuffix("/sessions") else { return false }
            state.seen += 1
            return state.seen == skipped + 1
        }
        guard held else { return try await server.send(request) }
        arrival.open()
        await gate.wait()
        guard state.withLock({ $0.released }) || !Task.isCancelled else { throw .unreachable("cancelled") }
        guard let answer else { return try await server.send(request) }
        return HTTPResponse(status: answer.status, headers: answer.headers, body: answer.body)
    }

    func open(_ request: HTTPRequest) async throws(SailError) -> HTTPStream {
        throw .unexpected(route: request.route, status: 502)
    }

    /// Returns once the held request came, or once `action`, which should send it, ended without.
    func arrived(during action: Task<Void, Never>?) async {
        await arrival.wait(during: action)
    }

    func release() {
        state.withLock { $0.released = true }
        gate.open()
    }
}

/// The exchanges a sign-in makes and the `whoami` after it.
func signInExchanges() throws -> [Exchange] {
    [try Exchange("passkey-login-start"), try Exchange("passkey-login-finish"), try Exchange("whoami")]
}

/// The flow of who is signed in (#462): a check (the app becoming active) holds no button, so a
/// person's action is never swallowed by it; an answer that comes during a person's action waits
/// for it to end, and is then shown unless who is signed in was set since the check began.
@MainActor @Suite(.timeLimit(.minutes(1))) struct AccountFlowTests {
    init() {
        ExitWatch.install()
    }

    static let plane = try! ControlPlane(address: "http://127.0.0.1:7979")

    /// A flow at the drive's control plane, or `at` another, reached on this Mac, holding a session
    /// as `fde`, a chat's reads going to `polls`.
    static func flow(
        remembering fde: String, _ transport: any Transport, polls: any Transport = RecordedServer([]), sheet: Gate? = nil, asked: Gate? = nil,
        defaults: UserDefaults = ReattachTests.defaults(), lasts: TimeInterval = 3600, now: @escaping @MainActor () -> Date = { Date() },
        at reached: ControlPlane = plane
    ) -> AccountFlow {
        SignInMemory(defaults).reached(reached)
        let account = Account(
            authenticator: Signs(sheet: sheet, asked: asked), vault: OneSession(fde: fde, lasts: lasts), on: .mac, connect: { _ in transport }, longPoll: { _ in polls }
        )
        return AccountFlow(account: account, memory: SignInMemory(defaults), now: now)
    }

    /// A person's sign-in, its refusal when it was refused.
    static func signIn(_ flow: AccountFlow) async -> AccountRefusal? {
        var refused: AccountRefusal?
        flow.signIn(at: plane) { refused = $0 }
        await flow.underWay?.value
        return refused
    }

    /// A chat's readers and every other call are one sign-in: two reads held on the long-poll
    /// transport and a call that find the session ended together are one hand-over, one check of
    /// who is signed in; each reader carries the session, and reaches only the long-poll transport.
    @Test func twoHeldReadsAndACallFindingTheSessionEndedAreOneHandOver() async throws {
        let unsigned = try Exchange("refusal-invalid-bearer-token")
        let projects = Exchange(method: "GET", path: "/v1/projects", status: unsigned.status, body: unsigned.body)
        let calls = Held(RecordedServer([try Exchange("whoami"), projects]), holding: "whoami", after: 1)
        let desk = try ChatDesk("chat-items")
        let flow = Self.flow(remembering: "uday", calls, polls: desk)
        await flow.refresh()
        let readers = [try #require(flow.reader()), try #require(flow.reader())], client = try #require(flow.client())
        let chat = "00000000-0000-7000-8000-000000000005"
        let reads = readers.map { reader in Task { try await reader.send(.chat(chat, after: 5)) } }
        await desk.holding(2)
        desk.signOut()
        for read in reads {
            await #expect(throws: SailError.signIn(.ended)) { try await read.awaited }
        }
        try #require(await RunnerTabTests.until { flow.ending != nil }, "the held read handed nothing over")
        let ending = flow.ending
        await calls.arrived(during: ending)
        await #expect(throws: SailError.signIn(.ended)) { try await client.send(.projects) }
        await withCheckedContinuation { (told: CheckedContinuation<Void, Never>) in DispatchQueue.main.async { told.resume() } }
        #expect(flow.ending == ending, "the call's end asked a check of its own")
        calls.release()
        await ending?.value
        #expect(calls.routes.filter { $0 == "GET /v1/whoami" }.count == 2, "\(calls.routes)")
        #expect(desk.requests.map(\.route) == Array(repeating: "GET /v1/sessions/\(chat)/chat?after=5", count: 2))
        #expect(desk.requests.allSatisfy { $0.headers["Authorization"] == "Bearer tok-uday" })
        #expect(!calls.routes.contains { $0.contains("/chat") })
    }

    @Test func aRefusedSignInDuringACheckLeavesTheCheckSignedIn() async throws {
        let transport = Held(RecordedServer([try Exchange("whoami")]), holding: "whoami")
        let flow = Self.flow(remembering: "uday", transport)
        let checking = Task { await flow.refresh() }
        await transport.arrived(during: checking)
        #expect(!flow.isActing, "the check holds the buttons")

        let refused = await Self.signIn(flow)

        #expect(refused?.reason == .unreachable && transport.routes.contains { $0.contains("login") }, "the press started no sign-in: \(transport.routes)")
        transport.release()
        await checking.value
        #expect(flow.standing?.fde == "uday", "the check's answer was dropped though the refusal set no one")
        #expect(!flow.busy)
    }

    /// A check that answers while a person's passkey sheet is up changes nothing under it; once the
    /// sign-in ends, the check's late answer, the older session, does not undo it.
    @Test func aCheckAnsweringDuringASignInNeitherFlipsNorUndoesIt() async throws {
        let transport = Held(RecordedServer([try Exchange("whoami")] + (try signInExchanges())), holding: "whoami")
        let sheet = Gate(), asked = Gate()
        let flow = Self.flow(remembering: "someone-before", transport, sheet: sheet, asked: asked)
        let checking = Task { await flow.refresh() }
        await transport.arrived(during: checking)
        flow.signIn(at: Self.plane) { _ in }
        await asked.wait(during: flow.underWay)

        transport.release()
        await checking.value

        #expect(flow.standing == nil && flow.isActing, "the flow changed under the passkey sheet")
        sheet.open()
        await flow.underWay?.value
        #expect(flow.standing?.fde == "uday", "the check's late answer undid the sign-in: \(flow.standing?.fde ?? "no one")")
    }

    /// Enrolling and the sign-in after it are one person's action: a check that answers while the
    /// enrollment's sheet is up waits, and the sign-in it ends in is not undone by it.
    @Test func aCheckDuringAnEnrollmentWaitsAndTheSignInAfterItStands() async throws {
        let exchanges = [try Exchange("whoami"), try Exchange("passkey-register-start"), try Exchange("passkey-register-finish")] + (try signInExchanges())
        let transport = Held(RecordedServer(exchanges), holding: "whoami")
        let sheet = Gate(), asked = Gate()
        let flow = Self.flow(remembering: "someone-before", transport, sheet: sheet, asked: asked)
        let checking = Task { await flow.refresh() }
        await transport.arrived(during: checking)
        var created: String?
        flow.enroll(ticket: AccountPaneTests.ticket, at: Self.plane, created: { created = $0 }, refused: { _ in })
        await asked.wait(during: flow.underWay)
        transport.release()
        await checking.value
        #expect(flow.standing == nil && flow.isActing && created == nil, "the flow changed under the passkey sheet")
        sheet.open()
        await flow.underWay?.value
        #expect(created == "uday" && flow.standing?.fde == "uday", "enrolling did not sign in, or the check undid it: \(flow.standing?.fde ?? "no one")")
    }

    /// Enrolling signs in at once: two ceremonies, the session kept, the person remembered.
    @Test func enrollingSignsIn() async throws {
        let server = RecordedServer([try Exchange("passkey-register-start"), try Exchange("passkey-register-finish")] + (try signInExchanges()))
        let defaults = ReattachTests.defaults()
        let flow = Self.flow(remembering: "uday", server, defaults: defaults)
        var signedInByAPerson = false
        flow.onStanding = { signedIn, byAPerson in signedInByAPerson = signedIn != nil && byAPerson }
        flow.enroll(ticket: AccountPaneTests.ticket, at: Self.plane, created: { _ in }, refused: { _ in })
        await flow.underWay?.value
        #expect(await server.requests.map(\.path) == ["/v1/auth/register/start", "/v1/auth/register/finish", "/v1/auth/login/start", "/v1/auth/login/finish", "/v1/whoami"])
        #expect(flow.standing?.fde == "uday" && signedInByAPerson)
        #expect(SignInMemory(defaults).signIn(at: Self.plane) == RememberedSignIn(handle: "uday", name: "Uday"))
    }

    /// Continue remembers the control plane only once it answered Sail's health.
    @Test func theAddressIsRememberedOnlyOnceItAnswered() async throws {
        let transport = Held(RecordedServer([try Exchange("health")]), holding: "health")
        let defaults = ReattachTests.defaults()
        let flow = AccountFlow(account: Account(authenticator: Signs(), vault: OneSession(fde: "uday"), on: .mac, reachWithin: .seconds(Patience.answer)) { _ in transport }, memory: SignInMemory(defaults))
        var reached: ControlPlane?
        flow.reach("sail.example.com") { reached = try? $0.get() }
        await transport.arrived(during: flow.underWay)
        #expect(SignInMemory(defaults).plane == nil, "the address was remembered before it answered")
        transport.release()
        await flow.underWay?.value
        #expect(reached?.description == "https://sail.example.com" && SignInMemory(defaults).plane == reached)
        let refused = AccountFlow(account: Account(authenticator: Signs(), vault: OneSession(fde: "uday"), on: .mac) { _ in RecordedServer([]) }, memory: SignInMemory(ReattachTests.defaults()))
        refused.reach("sail.example.com") { _ in }
        await refused.underWay?.value
        #expect(refused.memory.plane == nil, "an address that did not answer was remembered")
    }

    /// Continue's answer in hand as the address is edited (the edit handled while the answer comes
    /// back to the main actor, after the health call's own check of the stop) is neither remembered
    /// nor said: the action taking it is already stopped when it is taken.
    @Test func anAnswerTakenAfterTheStopIsNeitherRememberedNorSaid() async throws {
        let defaults = ReattachTests.defaults()
        let flow = AccountFlow(account: Account(authenticator: Signs(), vault: OneSession(fde: "uday"), on: .mac) { _ in RecordedServer([]) }, memory: SignInMemory(defaults))
        let late = Task { () -> Bool in
            var said = false
            flow.reached(Self.plane) { _ in said = true }
            return said
        }
        late.cancel()
        let said = await late.value
        #expect(SignInMemory(defaults).plane == nil && !said, "an answer taken after the stop was \(said ? "said" : "remembered")")
        var taken: ControlPlane?
        flow.reached(Self.plane) { taken = try? $0.get() }
        #expect(SignInMemory(defaults).plane == Self.plane && taken == Self.plane, "an answer taken with no stop was dropped")
    }

    /// A sign-in kept in a shape the vault cannot read is gone once read: the check says so, and a
    /// launch that finds it says so too, rather than reading it away unsaid.
    @Test func aSignInTheVaultCannotReadIsSaidByTheReadThatFindsIt() async throws {
        let defaults = ReattachTests.defaults()
        SignInMemory(defaults).reached(Self.plane)
        for launch in [false, true] {
            let flow = AccountFlow(account: Account(authenticator: Signs(), vault: UnreadableOnce(), on: .mac) { _ in RecordedServer([]) }, memory: SignInMemory(defaults))
            var told: AccountRefusal.Reason?
            flow.onChecked = { answer, _ in if case let .failure(refusal) = answer { told = refusal.reason } }
            if launch {
                #expect(!flow.holdsASession())
            } else {
                await flow.refresh()
            }
            #expect(told == .unreadableSignIn, "\(launch ? "the launch" : "the check") said \(String(describing: told))")
        }
    }

    /// A check that finds the session ended says so with the day it ended: the session's own end
    /// when that had passed, else the day the app was told; no one is signed in after it.
    @Test(arguments: [-86_400.0, 86_400.0])
    func anEndedSessionEndedOnItsEndOrToday(_ offset: Double) async throws {
        let now = Date(timeIntervalSince1970: 1_795_608_000)
        let vault = MemoryVaultOf(PasskeySession(sessionToken: "tok", fde: "uday", expiresAt: now.addingTimeInterval(offset)))
        let defaults = ReattachTests.defaults()
        SignInMemory(defaults).reached(Self.plane)
        let server = RecordedServer([try Exchange("refusal-invalid-bearer-token")])
        let flow = AccountFlow(account: Account(authenticator: Signs(), vault: vault, on: .mac) { _ in server }, memory: SignInMemory(defaults), now: { now })
        var told: (Result<SignedIn?, AccountRefusal>, Date?)?
        flow.onChecked = { told = ($0, $1) }
        await flow.refresh()
        #expect(flow.standing == nil && told?.1 == min(now, now.addingTimeInterval(offset)), "told \(String(describing: told))")
    }

    /// A flow at the drive's control plane over `vault`, its sign-in asked of a passkey that waits on `sheet`.
    static func flow(over vault: any TokenVault, _ transport: any Transport, sheet: Gate? = nil, asked: Gate? = nil) -> AccountFlow {
        let defaults = ReattachTests.defaults()
        SignInMemory(defaults).reached(plane)
        let account = Account(authenticator: Signs(sheet: sheet, asked: asked), vault: vault, on: .mac) { _ in transport }
        return AccountFlow(account: account, memory: SignInMemory(defaults))
    }

    static let session = PasskeySession(sessionToken: "tok-uday", fde: "uday", expiresAt: Date(timeIntervalSinceNow: 3600))

    /// A person can leave while a session is held to leave: signed in, or while a check asks about
    /// it; never with nothing held to forget, nor while an action of theirs is under way.
    @Test func aPersonCanLeaveSignedInOrWhileACheckAsksButNotWhileActingOrWithNoCheck() async throws {
        let idle = Self.flow(over: MemoryVaultOf(Self.session), RecordedServer([]))
        #expect(!idle.canSignOut, "signed out, with no check, the plane remembered")

        let transport = Held(RecordedServer([try Exchange("whoami")] + (try signInExchanges())), holding: "whoami")
        let sheet = Gate(), asked = Gate()
        let flow = Self.flow(over: MemoryVaultOf(Self.session), transport, sheet: sheet, asked: asked)
        let checking = Task { await flow.refresh() }
        await transport.arrived(during: checking)
        #expect(flow.standing == nil && flow.canSignOut, "no one is known and a check is under way")
        flow.signIn(at: Self.plane) { _ in }
        await asked.wait(during: flow.underWay)
        #expect(!flow.canSignOut, "a sign-in is under way while a check is")
        sheet.open()
        await flow.underWay?.value
        transport.release()
        await checking.value
        #expect(flow.standing?.fde == "uday" && flow.canSignOut, "signed in")
        flow.signInAgain { _ in }
        #expect(flow.isActing && !flow.canSignOut, "a sign-in again is under way while signed in")
        await flow.underWay?.value
        #expect(flow.canSignOut)
    }

    /// Signing out while a check still asks forgets the session at once and says no one is signed
    /// in once; whatever the check then answers, success, no answer or an ended session, is not
    /// taken: it would undo the sign-out or tell of a check the person left.
    @Test(arguments: ["whoami", "unanswered", "refusal-invalid-bearer-token"])
    func signingOutDuringACheckForgetsTheSessionAndDropsTheCheckAnswer(_ answer: String) async throws {
        let vault = MemoryVaultOf(Self.session)
        let ending = answer.hasPrefix("refusal") ? try Exchange(answer) : nil
        let transport = Held(RecordedServer(answer == "whoami" ? [try Exchange("whoami")] : []), holding: "whoami", then: ending)
        let flow = Self.flow(over: vault, transport)
        var told: [Bool] = [], checked = 0
        flow.onStanding = { signedIn, _ in told.append(signedIn != nil) }
        flow.onChecked = { _, _ in checked += 1 }
        let checking = Task { await flow.refresh() }
        await transport.arrived(during: checking)

        #expect(flow.signOut() == nil)
        #expect(try vault.session(for: Self.plane) == nil && flow.standing == nil && told == [false])
        #expect(!flow.canSignOut && flow.menuContent == .signedOut && flow.signOut() == nil && told == [false], "the check left is still awaited")

        transport.release()
        await checking.value
        #expect(flow.standing == nil && told == [false] && checked == 0 && flow.checks == 0, "the check's \(answer) answer was taken")
        await flow.refresh()
        #expect(transport.routes.filter { $0.hasSuffix("whoami") }.count == 1 && flow.standing == nil, "a later check found a session: \(transport.routes)")
    }

    /// A vault that will not forget leaves the person signed out of nothing: the refusal is told,
    /// the session still stands, and the check's answer is taken as it always is.
    @Test func signingOutDuringACheckThatTheVaultRefusesIsRefusedAndTheCheckStillAnswers() async throws {
        let transport = Held(RecordedServer([try Exchange("whoami")]), holding: "whoami")
        let vault = OneSession(fde: "uday", refusing: VaultFailure(status: "User interaction is not allowed. (-25308)"))
        let flow = Self.flow(over: vault, transport)
        var told = 0, checked = 0
        flow.onStanding = { _, _ in told += 1 }
        flow.onChecked = { _, _ in checked += 1 }
        let checking = Task { await flow.refresh() }
        await transport.arrived(during: checking)

        let refused = flow.signOut()
        #expect(refused?.reason == .keychain("remove", "User interaction is not allowed. (-25308)") && told == 0 && !flow.isActing, "\(String(describing: refused))")

        transport.release()
        await checking.value
        #expect(flow.standing?.fde == "uday" && told == 1 && checked == 1, "the check's answer was dropped though no one left")
    }

    @Test func signingOutWithNoOneSignedInAndNoCheckForgetsNothing() throws {
        let vault = MemoryVaultOf(Self.session)
        let flow = Self.flow(over: vault, RecordedServer([]))
        var told = 0
        flow.onStanding = { _, _ in told += 1 }
        #expect(flow.signOut() == nil)
        #expect(try vault.session(for: Self.plane) == Self.session && told == 0 && flow.actions == 0)
    }

    /// The server's end of the old session, told late, must not take the session of a sign-in made
    /// since from the vault: the person signed out and in again while the old check was out.
    @Test func anEndedAnswerForAnOldSessionLeavesTheSessionKeptSince() async throws {
        let vault = MemoryVaultOf(Self.session)
        let transport = Held(RecordedServer([]), holding: "whoami", then: try Exchange("refusal-invalid-bearer-token"))
        let flow = Self.flow(over: vault, transport)
        let checking = Task { await flow.refresh() }
        await transport.arrived(during: checking)
        #expect(flow.signOut() == nil)
        let newer = PasskeySession(sessionToken: "tok-newer", fde: "uday", expiresAt: Date(timeIntervalSinceNow: 3600))
        try vault.keep(newer, for: Self.plane)

        transport.release()
        await checking.value
        #expect(try vault.session(for: Self.plane) == newer, "the old session's end forgot the new one")
    }
}

/// A vault whose one item it cannot read: the first read removes it and says so, as the Keychain's
/// vault does an item of an older shape; later reads find none.
final class UnreadableOnce: TokenVault, Sendable {
    private let read = Mutex(false)

    func session(for _: ControlPlane) throws(VaultFailure) -> PasskeySession? {
        guard !read.withLock({ $0 }) else { return nil }
        read.withLock { $0 = true }
        throw VaultFailure(status: "the item is not a sign-in Sail kept", unreadable: true)
    }

    func keep(_: PasskeySession, for _: ControlPlane) throws(VaultFailure) {}

    func forget(_: ControlPlane) throws(VaultFailure) {}
}

/// A vault holding one session for any control plane, until it is forgotten; none at first unless given.
final class MemoryVaultOf: TokenVault, Sendable {
    private let held: Mutex<PasskeySession?>

    init(_ session: PasskeySession? = nil) {
        held = Mutex(session)
    }

    func session(for _: ControlPlane) throws(VaultFailure) -> PasskeySession? {
        held.withLock { $0 }
    }

    func keep(_ session: PasskeySession, for _: ControlPlane) throws(VaultFailure) {
        held.withLock { $0 = session }
    }

    func forget(_: ControlPlane) throws(VaultFailure) {
        held.withLock { $0 = nil }
    }
}


/// A control plane answering each route as the server recorded it, the answers changed as a test
/// goes; a route held answers once released, as it was asked to or else as the route is answered
/// then, or fails as out of reach once the task waiting on it is cancelled, as URLSession's does.
/// Each hold is a hold of its own.
actor Desk: Transport {
    private var answers: [String: HTTPResponse] = [:]
    private var holding: String?
    private var heldAnswer: HTTPResponse?
    private var gate = Gate(), arrival = Gate()
    private(set) var asked: [String] = []

    init(_ names: [String]) throws {
        for name in names {
            let exchange = try Exchange(name)
            answers["\(exchange.method) \(exchange.path)"] = HTTPResponse(status: exchange.status, headers: exchange.headers, body: exchange.body)
        }
    }

    /// From now on the route `name` recorded is answered as it was.
    func answer(_ name: String) throws {
        answer(try Exchange(name))
    }

    /// From now on `exchange`'s route is answered as it says.
    func answer(_ exchange: Exchange) {
        answers["\(exchange.method) \(exchange.path)"] = HTTPResponse(status: exchange.status, headers: exchange.headers, body: exchange.body)
    }

    /// From now on `route` is answered with a bare `status`, as a proxy answers.
    func answer(_ route: String, status: Int) {
        answers[route] = HTTPResponse(status: status, headers: [:], body: Data())
    }

    /// From now on `route` cannot be reached.
    func forget(_ route: String) {
        answers[route] = nil
    }

    /// The next request of `route` is held until ``release()``, then answered as `answering` was,
    /// when given.
    func hold(_ route: String, answering: Exchange? = nil) {
        holding = route
        heldAnswer = answering.map { HTTPResponse(status: $0.status, headers: $0.headers, body: $0.body) }
        gate = Gate()
        arrival = Gate()
    }

    func release() {
        gate.open()
    }

    /// Returns once the held request came, or once `action`, which should send it, ended without.
    func arrived(during action: Task<Void, Never>?) async {
        await arrival.wait(during: action)
    }

    func send(_ request: HTTPRequest) async throws(SailError) -> HTTPResponse {
        asked.append(request.route)
        if request.route == holding {
            holding = nil
            let gate = gate, held = heldAnswer
            arrival.open()
            await gate.wait()
            if Task.isCancelled { throw .unreachable("cancelled") }
            if let held { return held }
        }
        guard let answer = answers[request.route] else { throw .unreachable("The network connection was lost.") }
        return answer
    }

    func open(_ request: HTTPRequest) async throws(SailError) -> HTTPStream {
        throw .unreachable("no golden streams \(request.route)")
    }
}

/// The Account view, signed in: the header the user menu's own words, the four groups in order with
/// no primary button, each list the server's rows, the drawing mark until a group's first answer and
/// its last answer dimmed while its call fails, each removal asking first with Cancel the default
/// and its refusal said under its row, Can't reach a banner in place, Sign In Again under three
/// days left, and the user menu's Keys landing at its keys.
@MainActor @Suite(.timeLimit(.minutes(1))) struct AccountPaneTests {
    init() {
        ExitWatch.install()
    }

    static let ticket = "enr_0123456789abcdef0123456789abcdef"
    static let goldens = ["whoami", "passkeys", "agents", "logins-no-default", "preferences"]
    static let month: TimeInterval = 30 * 86_400

    /// The pane over a flow at the drive's control plane, or `at` another, holding a session as `fde`
    /// for `lasts`, drawn as the shell draws it at each change.
    static func pane(remembering fde: String, _ transport: any Transport, lasts: TimeInterval = 3600, at plane: ControlPlane = AccountFlowTests.plane) throws -> AccountPane {
        let flow = AccountFlowTests.flow(remembering: fde, transport, lasts: lasts, at: plane)
        let pane = AccountPane(
            flow: flow, look: .light, title: try TitleFont(directory: LookTests.fonts),
            labels: try LabelFont(directory: LookTests.fonts)
        )
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        pane.clock = AccountPage.Clock(calendar: calendar, locale: Locale(identifier: "en_GB"))
        flow.onChange = { [weak pane] in pane?.show() }
        return pane
    }

    /// The pane in a window `width` wide, laid out.
    static func shown(_ pane: AccountPane, width: Double = 900, height: Double = 900, look: Look = .light) -> NSWindow {
        pane.look = look
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = pane
        pane.layoutSubtreeIfNeeded()
        return window
    }

    /// Signed in as uday at `desk` for a month, the groups' first answers taken.
    static func signedIn(
        _ desk: any Transport, width: Double = 900, height: Double = 900, look: Look = .light, lasts: TimeInterval = month, at plane: ControlPlane = AccountFlowTests.plane
    ) async throws -> (AccountPane, NSWindow) {
        let pane = try pane(remembering: "uday", desk, lasts: lasts, at: plane)
        let window = shown(pane, width: width, height: height, look: look)
        await pane.flow.refresh()
        await pane.loading?.value
        pane.layoutSubtreeIfNeeded()
        return (pane, window)
    }

    /// Someone signed in, for a shell's tests that need the Account pane shown.
    static let someone = SignedIn(
        controlPlane: AccountFlowTests.plane, fde: "uday", until: Date(timeIntervalSinceNow: 3600),
        whoami: .success(Whoami(fde: "uday", name: "uday", displayName: "Uday", role: .known(.admin), capabilities: []))
    )

    /// A recorded `whoami` answering for `fde`, named `name`.
    static func whoami(_ fde: String, name: String) -> Exchange {
        let body = #"{"capabilities": ["read"], "display_name": "\#(name)", "email": "e@example.com", "fde": "\#(fde)", "name": "\#(fde)", "role": "member", "schema_version": 1}"#
        return Exchange(method: "GET", path: "/v1/whoami", status: 200, body: Data(body.utf8))
    }

    static func item(_ name: String, in list: SailList) throws -> SailList.Item {
        try #require(list.entries.lazy.compactMap { entry -> SailList.Item? in if case let .item(item) = entry, item.name == name { item } else { nil } }.first, "no row \(name)")
    }

    static func items(_ list: SailList) -> [SailList.Item] {
        list.entries.compactMap { entry in if case let .item(item) = entry, !item.inert { item } else { nil } }
    }

    static func names(_ list: SailList) -> [String] {
        items(list).map(\.name)
    }

    /// The header is the person's name (the disc's initial) and, under it, the email only: no
    /// handle, no role. The control plane's row says no "Connected" while it is.
    @Test func theHeaderIsTheNameAndTheEmail() async throws {
        let (pane, window) = try await Self.signedIn(try Desk(Self.goldens))
        defer { window.orderOut(nil) }
        let content = pane.flow.menuContent
        #expect(pane.heading.stringValue == content.name && content.name == "Uday" && pane.disc.name == content.name)
        #expect(pane.email.stringValue == "uday@example.com")
        #expect(!pane.text.contains("Connected"), "Connected said on a connected account: \(pane.text)")
        #expect(pane.disc.drawn == pane.look.headerAvatar && pane.disc.drawn.fill != nil, "the disc is not the page's filled one: \(pane.disc.drawn)")
        #expect(pane.text.hasPrefix("Uday\nuday@example.com\n127.0.0.1:7979\nSigned in · 29 days left\n"), "\(pane.text)")
        #expect(pane.planeRow.detail.tip?.hasPrefix("Until ") == true, "the end's day and time are not the line's tooltip: \(pane.planeRow.detail.tip ?? "none")")
    }

    /// Sign Out stands at the head's trailing edge, level with the name, where the other pages put
    /// their action; nothing is drawn under the groups.
    @Test func signOutStandsWhereAPagePutsItsAction() async throws {
        let (pane, window) = try await Self.signedIn(try Desk(Self.goldens))
        defer { window.orderOut(nil) }
        let column = AccountPane.column(width: Double(pane.scroll.contentSize.width)), button = pane.signOut.alignmentRect(forFrame: pane.signOut.frame)
        #expect(near(button.maxX, column.x + column.width) && near(button.midY, pane.disc.frame.midY), "Sign Out at \(button), the column ends at \(column.x + column.width), the disc's middle at \(pane.disc.frame.midY)")
        #expect(button.maxY < pane.planeFrame.frame.minY && pane.heading.frame.maxX <= button.minX, "Sign Out \(button) is not in the head over \(pane.planeFrame.frame)")
    }

    /// Each group is headed as every list is, inside its frame: the control plane's head is a list
    /// head over its row, the passkeys' and the keys' lists start with theirs and their count.
    @Test func everyGroupIsHeadedAsAListIs() async throws {
        let (pane, window) = try await Self.signedIn(try Desk(Self.goldens))
        defer { window.orderOut(nil) }
        let heads = [pane.passkeyList, pane.keyList].map { list -> String in
            guard case let .head(title, count, _, _, _)? = list.entries.first else { return "none" }
            return "\(title) \(count.map(String.init) ?? "-")"
        }
        #expect(heads == ["Passkeys 2", "Keys 4"], "the lists start with \(heads)")
        #expect(pane.planeHead.superview === pane.planeFrame && pane.planeHead.accessibilityLabel() == "Control plane", "the control plane is headed \(pane.planeHead.accessibilityLabel() ?? "nothing")")
        #expect(pane.planeHead.frame.maxY <= pane.planeRow.frame.minY, "the head \(pane.planeHead.frame) is not over the row \(pane.planeRow.frame)")
    }

    /// At the least window every row's detail is one line.
    @Test func everyRowsDetailIsOneLineAtTheLeastWindow() async throws {
        let desk = try Desk(Self.goldens)
        let (pane, window) = try await Self.signedIn(desk, width: ShellApp.leastFrame.width - Rail.width - 4)
        defer { window.orderOut(nil) }
        let font = NSFont.interface(.small), line = Double(NSLayoutManager().defaultLineHeight(for: font))
        let rows = try Self.rows(pane)
        try #require(rows.count == 8, "\(rows.count) rows: \(pane.text)")
        for row in rows {
            #expect(Double(row.detail.frame.height) < 1.5 * line, "\(row.title.stringValue): \"\(row.detail.stringValue)\" is \(row.detail.frame.height) pt high in \(row.detail.frame.width) pt")
        }
    }

    /// Outside its groups' frames and Sign Out the page says who is signed in and its groups' names,
    /// and no line about them.
    @Test func noLineExplainsThePage() async throws {
        let (pane, window) = try await Self.signedIn(try Desk(Self.goldens))
        defer { window.orderOut(nil) }
        let framed: [NSView] = [pane.planeFrame, pane.passkeyFrame, pane.keyFrame, pane.workFrame, pane.signOut]
        let loose = WorkspacesViewTests.found(NSTextField.self, in: pane).filter { label in
            !label.isHiddenOrHasHiddenAncestor && !framed.contains { label.isDescendant(of: $0) }
        }
        #expect(Set(loose.map(\.stringValue)) == ["Uday", "uday@example.com"], "the page says \(loose.map(\.stringValue))")
    }

    /// Sign Out, then four groups in order, How you work last as in 4l, and no primary button
    /// anywhere, a row chosen or not: Sign Out is secondary, with its icon.
    @Test(arguments: [Look.light, .dark])
    func fourGroupsInOrderAndNoPrimary(_ look: Look) async throws {
        let (pane, window) = try await Self.signedIn(try Desk(Self.goldens), look: look)
        defer { window.orderOut(nil) }
        let tops = [pane.signOut, pane.planeFrame, pane.passkeyFrame, pane.keyFrame, pane.workFrame].map { Double($0.frame.minY) }
        #expect(tops == tops.sorted() && Set(tops).count == 5, "the groups stand at \(tops)")
        for list in [pane.passkeyList, pane.keyList] {
            for entry in list.entries {
                guard case let .item(item) = entry, !item.inert else { continue }
                list.choose(item.id)
                pane.layoutSubtreeIfNeeded()
                let primary = WorkspacesViewTests.found(SailButton.self, in: pane).filter { $0.kind == .primary }.map(\.title)
                #expect(primary.isEmpty, "\(item.name) chosen, primary: \(primary)")
            }
        }
        #expect(pane.signOut.kind == .secondary && pane.signOut.title == "Sign Out" && pane.signOut.icon == .out)
    }

    /// The groups are the server's rows: a passkey each, This Mac's tagged; a harness each in the
    /// server's order, a further name a row of its own, Add Key shown on the harness with no key.
    @Test func theListsAreTheServersRows() async throws {
        let desk = try Desk(Self.goldens)
        let (pane, window) = try await Self.signedIn(desk)
        defer { window.orderOut(nil) }
        try #require(Self.names(pane.passkeyList) == ["Sail for Mac", "Sail for iPhone"] && Self.names(pane.keyList) == ["Claude Code", "Claude Code", "Codex CLI", "Antigravity CLI"], "\(pane.text)")
        #expect(pane.text.contains("Sail for Mac · This Mac · last used 11 November"), "\(pane.text)")
        #expect(pane.text.contains("Claude Code · No key\nClaude Code · API key “home” · not in use"), "\(pane.text)")
        let actions = Self.items(pane.keyList).map { $0.actions.map(\.title) }
        #expect(actions == [["Add Key"], ["Remove"], ["Replace", "Remove"], ["Add Key"]], "a key not in use offers more than Remove: \(actions)")
        let first = try #require(pane.keyList.rowView(atRow: 1, makeIfNecessary: true)?.view(atColumn: 0) as? NSView)
        let offered = WorkspacesViewTests.found(SailButton.self, in: first).filter { !$0.isHiddenOrHasHiddenAncestor }.map(\.title)
        #expect(offered == ["Add Key"], "the row with no key offers \(offered)")
        try await desk.answer("logins-with-a-default")
        pane.load()
        await pane.loading?.value
        #expect(Self.names(pane.keyList) == ["Claude Code", "Codex CLI", "Antigravity CLI"])
        #expect(try Self.item("Codex CLI", in: pane.keyList).actions.map(\.title) == ["Replace", "Remove"])
    }

    /// Until its first answer each list's frame holds its head and, under it, the drawing mark; a
    /// later call keeps the last answer on screen while it goes.
    @Test(arguments: ["GET /v1/passkeys", "GET /v1/logins"])
    func untilItsFirstAnswerAGroupDrawsTheMark(_ held: String) async throws {
        let desk = try Desk(Self.goldens)
        await desk.hold(held)
        let pane = try Self.pane(remembering: "uday", desk, lasts: Self.month)
        let window = Self.shown(pane)
        defer { window.orderOut(nil) }
        await pane.flow.refresh()
        await desk.arrived(during: pane.loading)
        pane.layoutSubtreeIfNeeded()
        let (mark, list, frame) = held.hasSuffix("passkeys") ? (pane.passkeyMark, pane.passkeyList, pane.passkeyFrame) : (pane.keyMark, pane.keyList, pane.keyFrame)
        #expect(!mark.isHidden && !list.isHidden && list.entries.count == 1 && Double(mark.frame.minY) > RowStyle.list.head, "no head over the mark while the first answer is awaited: \(list.entries.count) entries, the mark at \(mark.frame)")
        #expect(mark.presentation == .drawing(label: nil) && mark.markSide == 28 && mark.superview === frame)
        await desk.release()
        await pane.loading?.value
        #expect(pane.passkeyMark.isHidden && pane.keyMark.isHidden && Self.names(pane.passkeyList).count == 2)
        await desk.hold("GET /v1/passkeys")
        pane.load()
        await desk.arrived(during: pane.loading)
        pane.show()
        #expect(pane.passkeyMark.isHidden && Self.names(pane.passkeyList).count == 2, "a later call took the last answer off the screen")
        await desk.release()
        await pane.loading?.value
    }

    /// A failed call dims only the group it draws, its last answer kept and the failure said under it.
    @Test func aFailedPasskeysCallDimsOnlyThePasskeysGroup() async throws {
        let desk = try Desk(Self.goldens)
        let (pane, window) = try await Self.signedIn(desk)
        defer { window.orderOut(nil) }
        await desk.answer("GET /v1/passkeys", status: 502)
        pane.load()
        await pane.loading?.value
        #expect(pane.passkeyFrame.alphaValue == Look.dim && pane.keyFrame.alphaValue == 1 && pane.planeFrame.alphaValue == 1)
        #expect(Self.names(pane.passkeyList).count == 2 && pane.text.contains("The control plane at 127.0.0.1:7979 answered with an error (502)."), "\(pane.text)")
        try await desk.answer("passkeys")
        pane.load()
        await pane.loading?.value
        #expect(pane.passkeyFrame.alphaValue == 1 && pane.passkeySaid.isHidden)
    }

    /// The groups are asked at once and each is drawn as its own answer lands: the keys are drawn
    /// while the passkeys' call is still held, its mark still in its frame.
    @Test func eachGroupIsDrawnAsItsOwnAnswerLands() async throws {
        let transport = Held(RecordedServer(try Self.goldens.map { try Exchange($0) }), holding: "/v1/passkeys")
        let pane = try Self.pane(remembering: "uday", transport, lasts: Self.month)
        let window = Self.shown(pane)
        defer { window.orderOut(nil) }
        let keysDrawn = Gate()
        pane.onDrawn = { [weak pane] in if pane?.keys.waiting == false { keysDrawn.open() } }
        await pane.flow.refresh()
        await keysDrawn.wait()
        try #require(pane.keys.value != nil, "the keys failed: \(pane.keys.failure ?? [])")
        pane.layoutSubtreeIfNeeded()
        #expect(transport.routes.contains("GET /v1/passkeys") && pane.passkeys.waiting && !pane.passkeyMark.isHidden, "the passkeys answered before the keys were drawn")
        #expect(pane.keyMark.isHidden && Self.names(pane.keyList) == ["Claude Code", "Claude Code", "Codex CLI", "Antigravity CLI"])
        transport.release()
        await pane.loading?.value
        #expect(Self.names(pane.passkeyList).count == 2)
    }

    /// Only the latest load's answers are kept: an older load's answer, sent before a new load is
    /// asked and taken after it, is never drawn.
    @Test func anOlderLoadAnsweringLateChangesNothing() async throws {
        let exchanges = try ["whoami", "passkeys", "agents", "logins-with-a-default"].map { try Exchange($0) }
        let transport = Held(RecordedServer(exchanges), holding: "/v1/logins", after: 1, then: try Exchange("logins-no-default"))
        let (pane, window) = try await Self.signedIn(transport)
        defer { window.orderOut(nil) }
        var drawn: [[String]] = []
        pane.onDrawn = { [weak pane] in if let pane { drawn.append(Self.names(pane.keyList)) } }
        pane.load()
        let older = pane.loading
        await transport.arrived(during: older)
        transport.release()
        pane.load()
        await pane.loading?.value
        await older?.value
        #expect(!drawn.contains(["Claude Code", "Claude Code", "Codex CLI", "Antigravity CLI"]) && Self.names(pane.keyList) == ["Claude Code", "Codex CLI", "Antigravity CLI"], "the older load's late answer was drawn: \(drawn)")
    }

    /// Gone from view, the load under way is stopped and its answer dropped, and nothing asks again
    /// until it is shown; shown again, the groups are asked again.
    @Test func aLoadIsStoppedWhenTheViewGoesAway() async throws {
        let transport = Held(RecordedServer(try Self.goldens.map { try Exchange($0) }), holding: "/v1/passkeys")
        let pane = try Self.pane(remembering: "uday", transport, lasts: Self.month)
        let window = Self.shown(pane)
        defer { window.orderOut(nil) }
        await pane.flow.refresh()
        await transport.arrived(during: pane.loading)
        pane.isHidden = true
        let stopped = pane.loading
        pane.load()
        #expect(pane.loading == stopped, "a hidden view asked for its groups")
        transport.release()
        await pane.loading?.value
        #expect(pane.passkeys.waiting, "a load the hidden view stopped drew its answer")
        pane.isHidden = false
        pane.shown()
        await pane.loading?.value
        #expect(Self.names(pane.passkeyList).count == 2)
    }

    /// A group's call that finds the session ended says so in Sail's words, nothing of the server's,
    /// and has the flow ask its check once, which a hide meanwhile does not stop; no one is signed
    /// in, and the ended session is told where every check tells it.
    @Test func aGroupsCallFindingTheSessionEndedSignsOut() async throws {
        let desk = try Desk(Self.goldens)
        let (pane, window) = try await Self.signedIn(desk)
        defer { window.orderOut(nil) }
        let ended = try Exchange("refusal-invalid-bearer-token")
        await desk.answer(ended)
        await desk.answer(Exchange(method: "GET", path: "/v1/passkeys", status: ended.status, body: ended.body))
        await desk.hold("GET /v1/whoami")
        var told: Date?
        pane.flow.onChecked = { _, endedOn in told = endedOn }
        pane.load()
        await pane.loading?.value
        let ending = try #require(pane.flow.ending, "the check was not asked")
        await desk.arrived(during: ending)
        #expect(pane.passkeys.failure == ["Your sign-in ended."] && !pane.text.lowercased().contains("bearer") && pane.flow.standing != nil, "\(pane.text)")
        pane.isHidden = true
        await desk.release()
        await ending.value
        let checks = await desk.asked.filter { $0 == "GET /v1/whoami" }.count
        #expect(pane.flow.standing == nil && told != nil && checks == 2, "the check was stopped or asked again: \(checks) checks")
    }

    /// ⋯ ▸ Remove asks first in the library's sheet, Remove destructive and Cancel the default;
    /// cancelled, nothing is sent.
    @Test func removingAPasskeyAsksWithCancelTheDefault() async throws {
        let desk = try Desk(Self.goldens)
        let (pane, window) = try await Self.signedIn(desk)
        defer { window.orderOut(nil) }
        let remove = try #require(try Self.item("Sail for iPhone", in: pane.passkeyList).actions.first { $0.title == "Remove" })
        #expect(remove.destructive && !remove.onRow)
        remove.run()
        let sheet = try #require(pane.question)
        #expect(sheet.title.stringValue == "Remove the passkey “Sail for iPhone”?" && sheet.body.stringValue.hasPrefix("It stops signing you in"))
        #expect(sheet.cancel.isDefault && !sheet.confirm.isDefault && sheet.confirm.kind == .destructive && sheet.confirm.title == "Remove")
        #expect(window.attachedSheet === sheet.window)
        sheet.withdraw()
        await pane.acting?.value
        let asked = await desk.asked
        #expect(pane.question == nil && !asked.contains { $0.hasPrefix("DELETE") })
    }

    /// ⋯ ▸ Remove on the row titled `title`, confirmed, its answer and the groups asked after it
    /// taken; the row's id.
    static func removed(_ title: String, in pane: AccountPane) async throws -> String {
        let row = try item(title, in: pane.passkeyList)
        try #require(row.actions.first { $0.title == "Remove" }).run()
        let sheet = try #require(pane.question)
        _ = sheet.confirm.sendAction(sheet.confirm.action, to: sheet.confirm.target)
        await pane.acting?.value
        await pane.loading?.value
        return row.id
    }

    /// The server's refusal of a removal is said under its row in its words, the row kept, until
    /// the groups are asked again: after Sign In Again, This Mac's passkey may be another.
    @Test func aRefusedRemovalIsSaidUnderItsRow() async throws {
        let desk = try Desk(Self.goldens + ["refusal-conflict-passkey-current", "passkey-login-start", "passkey-login-finish"])
        let (pane, window) = try await Self.signedIn(desk)
        defer { window.orderOut(nil) }
        let mine = try Self.item("Sail for Mac", in: pane.passkeyList)
        _ = try await Self.removed("Sail for Mac", in: pane)
        let said = ["You are signed in with this passkey.", "Sign in with another passkey to remove this one."]
        #expect(pane.refusals[mine.id] == said && Self.names(pane.passkeyList) == ["Sail for Mac", "Sail for iPhone"])
        guard pane.passkeyList.entries.count == 4, case let .item(under) = pane.passkeyList.entries[2] else {
            Issue.record("nothing under the row: \(pane.passkeyList.entries.count)")
            return
        }
        #expect(under.inert && under.voice == said.joined(separator: " ") && pane.text.contains(said.joined(separator: "\n")))
        let asked = await desk.asked
        #expect(asked.contains("DELETE /v1/passkeys/\(mine.id)"))
        pane.signInAgainNow(nil)
        await pane.acting?.value
        await pane.loading?.value
        #expect(pane.refusals.isEmpty && pane.passkeyList.entries.count == 3, "the refusal outlived the groups asked again: \(pane.text)")
    }

    /// A refusal that comes while the view is hidden is said when it is shown again.
    @Test func aRefusalThatComesWhileHiddenIsSaidOnceShown() async throws {
        let desk = try Desk(Self.goldens + ["refusal-conflict-passkey-current"])
        let (pane, window) = try await Self.signedIn(desk)
        defer { window.orderOut(nil) }
        let mine = try Self.item("Sail for Mac", in: pane.passkeyList)
        await desk.hold("DELETE /v1/passkeys/\(mine.id)")
        try #require(mine.actions.first { $0.title == "Remove" }).run()
        let sheet = try #require(pane.question)
        _ = sheet.confirm.sendAction(sheet.confirm.action, to: sheet.confirm.target)
        await desk.arrived(during: pane.acting)
        pane.isHidden = true
        await desk.release()
        await pane.acting?.value
        pane.isHidden = false
        pane.shown()
        await pane.loading?.value
        #expect(pane.refusals[mine.id] == ["You are signed in with this passkey.", "Sign in with another passkey to remove this one."], "\(pane.refusals)")
    }

    /// A removal whose call finds the session ended says so under its row in Sail's words, nothing
    /// of the server's, and has the flow ask its check, which says so where every check does.
    @Test func aRemovalFindingTheSessionEndedHandsOverAtOnce() async throws {
        let desk = try Desk(Self.goldens)
        let (pane, window) = try await Self.signedIn(desk)
        defer { window.orderOut(nil) }
        let phone = try Self.item("Sail for iPhone", in: pane.passkeyList)
        let ended = try Exchange("refusal-invalid-bearer-token")
        await desk.answer(Exchange(method: "DELETE", path: "/v1/passkeys/\(phone.id)", status: ended.status, body: ended.body))
        await desk.answer(ended)
        await desk.hold("GET /v1/whoami")
        _ = try await Self.removed("Sail for iPhone", in: pane)
        let ending = try #require(pane.flow.ending, "the check was not asked")
        await desk.arrived(during: ending)
        #expect(pane.refusals[phone.id] == ["Your sign-in ended."] && !pane.text.lowercased().contains("bearer") && pane.flow.standing != nil, "\(pane.refusals)")
        await desk.release()
        await ending.value
        #expect(pane.flow.standing == nil, "the check did not end the sign-in")
    }

    /// A removal under way is said on its row, which takes no second Remove meanwhile, by ⋯ or by
    /// ⌘⌫; once it answers, the row is drawn from the groups asked again.
    @Test func oneRemovalAtATimeShownUnderWay() async throws {
        let desk = try Desk(Self.goldens + ["passkey-removed"])
        let (pane, window) = try await Self.signedIn(desk)
        defer { window.orderOut(nil) }
        let phone = try Self.item("Sail for iPhone", in: pane.passkeyList)
        await desk.hold("DELETE /v1/passkeys/\(phone.id)")
        try #require(phone.actions.first { $0.title == "Remove" }).run()
        let sheet = try #require(pane.question)
        _ = sheet.confirm.sendAction(sheet.confirm.action, to: sheet.confirm.target)
        await desk.arrived(during: pane.acting)
        let again = try #require(try Self.item("Sail for iPhone", in: pane.passkeyList).actions.first { $0.title == "Remove" })
        #expect(pane.removing == [phone.id] && pane.text.contains("Sail for iPhone · Removing") && !again.enabled(), "\(pane.text)")
        again.run()
        #expect(pane.question == nil, "a second Remove asked again while the first was under way")
        await desk.release()
        await pane.acting?.value
        await pane.loading?.value
        let asked = await desk.asked
        #expect(pane.removing.isEmpty && asked.filter { $0.hasPrefix("DELETE") }.count == 1, "asked \(asked)")
    }

    /// Removing a key asks in the route's words, and is sent to its harness and name.
    @Test func removingAKeyAsksInTheRoutesWords() async throws {
        let desk = try Desk(Self.goldens + ["login-removed"])
        try await desk.answer("logins-with-a-default")
        let (pane, window) = try await Self.signedIn(desk)
        defer { window.orderOut(nil) }
        try #require(try Self.item("Claude Code", in: pane.keyList).actions.first { $0.title == "Remove" }).run()
        let sheet = try #require(pane.question)
        #expect(sheet.title.stringValue == "Remove the Claude Code key?")
        #expect(sheet.body.stringValue == "Sessions already running keep it until they end. New Claude Code sessions sign in with your Claude account, and spec runs need a key again.")
        #expect(sheet.cancel.isDefault && !sheet.confirm.isDefault)
        _ = sheet.confirm.sendAction(sheet.confirm.action, to: sheet.confirm.target)
        await pane.acting?.value
        let asked = await desk.asked
        #expect(asked.contains("DELETE /v1/logins/claude-code/default") && pane.refusals.isEmpty)
    }

    /// Add Key and Replace open the Store a Key sheet built from the harness the server lists,
    /// Replace storing under the key it replaces.
    @Test func addKeyAndReplaceOpenTheStoreAKeySheet() async throws {
        let (pane, window) = try await Self.signedIn(try Desk(Self.goldens))
        defer { window.orderOut(nil) }
        try #require(try Self.item("Claude Code", in: pane.keyList).actions.first { $0.title == "Add Key" }).run()
        let added = try #require(pane.loginSheet)
        #expect(added.model.harness == "claude-code" && added.model.title == "Store a Claude Code key" && added.model.name == "work" && window.attachedSheet === added)
        added.withdraw()
        #expect(pane.loginSheet == nil)
        try #require(try Self.item("Codex CLI", in: pane.keyList).actions.first { $0.title == "Replace" }).run()
        let replaced = try #require(pane.loginSheet)
        #expect(replaced.model.harness == "codex" && replaced.model.name == "work")
        replaced.withdraw()
    }

    /// Can't reach is said once, in the control plane's group's banner with Try Again, and nothing else
    /// says it again; the other groups keep their answers undimmed. Try Again reads Trying while it
    /// asks again.
    @Test func cantReachIsABannerAndTheGroupsKeepTheirAnswers() async throws {
        let desk = try Desk(Self.goldens)
        let (pane, window) = try await Self.signedIn(desk)
        defer { window.orderOut(nil) }
        await desk.forget("GET /v1/whoami")
        await pane.flow.refresh()
        pane.layoutSubtreeIfNeeded()
        let banner = try #require(pane.banner)
        #expect(banner.tone == .error && banner.action?.title == "Try Again" && banner.superview === pane.planeFrame)
        await pane.flow.refresh()
        #expect(pane.banner === banner, "a check out of reach again made the banner, and its Try Again, again")
        #expect(pane.planeLines == ["Sail cannot reach 127.0.0.1:7979.", "Check that this Mac is on its network."] && banner.action?.busyWord == nil)
        #expect(pane.passkeyFrame.alphaValue == 1 && pane.keyFrame.alphaValue == 1 && Self.names(pane.passkeyList).count == 2)
        #expect(pane.text.contains("\n127.0.0.1:7979\n") && pane.text.contains("network.\nTry Again\n"), "\(pane.text)")
        #expect(pane.email.stringValue.isEmpty && pane.email.frame.height == 0 && near(pane.heading.frame.midY, pane.disc.frame.midY), "with no email the name stands at \(pane.heading.frame) beside the disc at \(pane.disc.frame)")
        try await desk.answer("whoami")
        await desk.hold("GET /v1/whoami")
        pane.tryAgain(nil)
        await desk.arrived(during: pane.acting)
        #expect(banner.action?.busyWord == "Trying" && pane.text.contains("network.\nTrying\n"), "\(pane.text)")
        await desk.release()
        await pane.acting?.value
        await pane.loading?.value
        #expect(pane.banner == nil && pane.text.contains("\n127.0.0.1:7979\n"), "\(pane.text)")
    }

    /// `root` and every view in it laid out right to left, as the drive lays them out.
    static func direct(_ root: NSView) {
        root.userInterfaceLayoutDirection = .rightToLeft
        root.subviews.forEach(direct)
    }

    /// Every row of the view: the control plane's, then each list row's, made and laid out.
    static func rows(_ pane: AccountPane) throws -> [AccountRowView] {
        pane.layoutSubtreeIfNeeded()
        let listed = try [pane.passkeyList, pane.keyList].flatMap { list in
            try list.entries.indices.compactMap { index -> AccountRowView? in
                let row = try #require(list.rowView(atRow: index, makeIfNecessary: true))
                row.layoutSubtreeIfNeeded()
                return WorkspacesViewTests.found(AccountRowView.self, in: row).first
            }
        }
        return [pane.planeRow] + listed + [pane.workRow]
    }

    /// Every group's tile, and the words after it, stand on one line at the frame's leading inset,
    /// left to right and right to left: the control plane's row, its banner and a refusal under a
    /// passkey's row start where the words of the list rows of the Passkeys and the Keys do.
    @Test(arguments: [false, true])
    func theGroupsTilesAndWordsStandInOneColumn(_ rightToLeft: Bool) async throws {
        let desk = try Desk(Self.goldens + ["refusal-conflict-passkey-current"])
        let (pane, window) = try await Self.signedIn(desk)
        defer { window.orderOut(nil) }
        _ = try await Self.removed("Sail for Mac", in: pane)
        await desk.forget("GET /v1/whoami")
        await pane.flow.refresh()
        if rightToLeft { Self.direct(pane) }
        pane.show()
        let rows = try Self.rows(pane)
        try #require(rows.count == 8, "\(pane.text)")
        let frame = pane.planeFrame.convert(pane.planeFrame.bounds, to: pane), inset = 1 + RowStyle.list.leading
        let edge = rightToLeft ? Double(frame.maxX) - inset : Double(frame.minX) + inset
        let tiles = rows.map { row in row.convert(row.tileBox, to: pane) }.map { Double(rightToLeft ? $0.maxX : $0.minX) }
        #expect(tiles.allSatisfy { abs($0 - edge) < 0.5 }, "the tiles stand at \(tiles), the frame's inset at \(edge)")
        let words = rightToLeft ? edge - AccountRowView.tile - AccountRowView.gap : edge + AccountRowView.tile + AccountRowView.gap
        let banner = try #require(pane.banner), box = banner.convert(banner.bounds, to: pane)
        let bannerStart = Double(rightToLeft ? box.maxX : box.minX)
        #expect(abs(bannerStart - words) < 0.5, "the banner starts at \(bannerStart), the rows' words at \(words)")
        let refusal = try #require(WorkspacesViewTests.found(NSTextField.self, in: pane.passkeyList).first { $0.stringValue.contains("You are signed in with this passkey.") })
        let field = refusal.convert(refusal.bounds, to: pane)
        let style = try #require(refusal.attributedStringValue.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
        let said = rightToLeft ? Double(field.maxX) - 2 + Double(style.tailIndent) : Double(field.minX) + 2 + Double(style.firstLineHeadIndent)
        #expect(abs(said - words) < 0.5 && (rightToLeft ? style.alignment == .right : style.headIndent == style.firstLineHeadIndent), "the refusal starts at \(said), the rows' words at \(words)")
    }

    /// Under three days left the end is drawn in the warning ink and Sign In Again shows; it runs
    /// the sign-in ceremony, the view stays and the groups are asked again; with more left, neither.
    @Test func underThreeDaysLeftSignInAgainShows() async throws {
        let desk = try Desk(Self.goldens + ["passkey-login-start", "passkey-login-finish"])
        let (soon, window) = try await Self.signedIn(desk, lasts: 2 * 86_400 + 600)
        defer { window.orderOut(nil) }
        #expect(soon.ending?.soon == true && soon.ending?.said == "Signed in · 2 days left" && !soon.signInAgain.isHidden)
        let ink = soon.planeRow.detail.attributedStringValue.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
        #expect(ink == NSColor(Tint(soon.look.warning)) && soon.signInAgain.kind == .secondary)
        let before = soon.flow.standing?.until, listed = await desk.asked.filter { $0 == "GET /v1/passkeys" }.count
        var landing: [Bool] = []
        soon.flow.onStanding = { _, byAPerson in landing.append(byAPerson) }
        soon.signInAgainNow(nil)
        await soon.acting?.value
        await soon.loading?.value
        let asked = await desk.asked
        #expect(soon.flow.standing?.until != before && soon.flow.standing != nil && asked.contains("POST /v1/auth/login/finish"))
        #expect(landing == [false], "Sign In Again was shown as a person's sign-in, which leaves for Workspaces: \(landing)")
        #expect(asked.filter { $0 == "GET /v1/passkeys" }.count == listed + 1, "the groups were not asked again after Sign In Again")
        let (later, other) = try await Self.signedIn(try Desk(Self.goldens))
        defer { other.orderOut(nil) }
        #expect(later.ending?.soon == false && later.signInAgain.isHidden)
    }

    /// Sign In Again refused (the control plane not answering its ceremony) still asks for the
    /// groups again, its refusal said: an ask that found the session ended meanwhile is handed over
    /// once no one acts.
    @Test func aRefusedSignInAgainAsksForTheGroupsAgain() async throws {
        let desk = try Desk(Self.goldens)
        let (pane, window) = try await Self.signedIn(desk, lasts: 2 * 86_400)
        defer { window.orderOut(nil) }
        let listed = await desk.asked.filter { $0 == "GET /v1/passkeys" }.count
        pane.signInAgainNow(nil)
        await pane.acting?.value
        await pane.loading?.value
        let asked = await desk.asked
        #expect(asked.filter { $0 == "GET /v1/passkeys" }.count == listed + 1 && !pane.planeLines.isEmpty, "asked \(asked), said \(pane.planeLines)")
    }

    /// A key stored from the Account view is the one New Session starts with, as one stored from
    /// the New Session panel is: the person's starts take it as the harness's way in.
    @Test func aKeyStoredHereIsTheOneNewSessionStartsWith() async throws {
        let desk = try Desk(Self.goldens)
        let shell = try ShellApp(
            fonts: LookTests.fonts, helper: nil, look: .light, passkeys: { _ in Signs() }, connect: { _ in desk }, vault: OneSession(fde: "uday", lasts: Self.month),
            defaults: ReattachTests.defaults()
        )
        defer { shell.window.orderOut(nil) }
        shell.flow.show(Self.someone)
        let client = try #require(shell.flow.client())
        var model = try LoginSheetTests.model()
        model.typed(holdsSomething: true)
        _ = model.store(LoginSheetTests.pasted, clipboard: StoreLogin.Clipboard(count: 1, text: nil))
        model.answered(try LoginSheetTests.answer("login-stored"), clipboard: 1)
        #expect(shell.workspaces.memory.ways.isEmpty)
        shell.account.stored(model, by: client)
        await shell.account.acting?.value
        #expect(shell.workspaces.memory.ways == ["claude-code": .key], "New Session does not start with the key stored here: \(shell.workspaces.memory)")
    }

    /// Sign Out signs out at once and asks nothing, as one action of the flow's; the menu item
    /// after it does nothing more.
    @Test func signOutSignsOutAtOnceAskingNothing() async throws {
        let (pane, window) = try await Self.signedIn(try Desk(Self.goldens))
        defer { window.orderOut(nil) }
        #expect(pane.flow.standing?.fde == "uday")
        let before = pane.flow.actions
        pane.signOutHere(nil)
        pane.signOutHere(nil)
        #expect(pane.flow.actions == before + 1, "one action, the second asking nothing")
        #expect(pane.flow.standing == nil && !pane.flow.isActing && pane.text.isEmpty)
    }

    /// Nothing the view shows is out of reach at every window size from the least frame up, with
    /// the longest handle and a long name, connected and out of reach, a refusal under a row.
    @Test func nothingInTheViewIsOutOfReach() async throws {
        var faults: [String] = []
        for size in UserMenuTests.sizes {
            let width = Double(size.width) - Rail.width - 4
            let (pane, window) = try await Self.signedIn(try Desk(Self.goldens + ["refusal-conflict-passkey-current"]), width: width)
            _ = try await Self.removed("Sail for Mac", in: pane)
            pane.layoutSubtreeIfNeeded()
            #expect(pane.refusals.count == 1, "\(width) pt: no refusal under a row")
            faults += WorkspacesReachTests.outOfReach(in: pane).map { "\(width) pt: \($0)" }
            window.orderOut(nil)
            let desk = try Desk(Self.goldens.filter { $0 != "whoami" })
            let long = try Self.pane(remembering: String(repeating: "k", count: 63), desk, lasts: Self.month)
            let longWindow = Self.shown(long, width: width)
            await long.flow.refresh()
            await long.loading?.value
            faults += WorkspacesReachTests.outOfReach(in: long).map { "\(width) pt, long and out of reach: \($0)" }
            longWindow.orderOut(nil)
        }
        #expect(faults.isEmpty, "\(faults.count) faults: \(faults.prefix(20).joined(separator: "\n"))")
    }

    /// The row of a harness with no key shows its one Add Key, hovered or not: the list draws none
    /// of its own actions over the row's, as it draws Replace on a hovered row with a key.
    @Test func aRowWithNoKeyShowsOneAddKeyWhenHovered() async throws {
        let (pane, window) = try await Self.signedIn(try Desk(Self.goldens))
        defer { window.orderOut(nil) }
        func shown(_ name: String) throws -> [String] {
            let item = try Self.item(name, in: pane.keyList)
            let index = try #require(pane.keyList.entries.firstIndex { entry in if case let .item(listed) = entry { listed.id == item.id } else { false } })
            let row = try #require(pane.keyList.rowView(atRow: index, makeIfNecessary: true) as? SailRowView)
            row.hovered = true
            row.layoutSubtreeIfNeeded()
            return WorkspacesViewTests.found(SailButton.self, in: row).filter { !$0.isHiddenOrHasHiddenAncestor && !$0.title.isEmpty }.map(\.title)
        }
        try #require(try shown("Codex CLI").contains("Replace"), "a hovered row with a key does not show Replace")
        let offered = try shown("Claude Code")
        #expect(offered == ["Add Key"], "hovered, the row with no key shows \(offered)")
    }

    /// A row's words are no text to select, so the pointer over them stays the arrow and a click
    /// on them leaves the keys with the list.
    @Test func aRowsWordsAreNoTextToSelect() async throws {
        let (pane, window) = try await Self.signedIn(try Desk(Self.goldens))
        defer { window.orderOut(nil) }
        let rows = try Self.rows(pane)
        try #require(rows.count == 8, "\(pane.text)")
        for row in rows {
            #expect(!row.title.isSelectable && !row.detail.isSelectable, "\(row.title.stringValue)'s words can be selected")
        }
    }

    /// What storing a key said goes once it may no longer be true: when a key is removed, when the
    /// groups are asked again after Sign In Again, and when the view is left, as a refusal does.
    @Test func whatStoringAKeySaidGoesWhenTheGroupsAreAskedAgain() async throws {
        let desk = try Desk(Self.goldens + ["login-removed", "passkey-login-start", "passkey-login-finish"])
        let (pane, window) = try await Self.signedIn(desk)
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("account-pane-tests-\(UUID().uuidString)"))
        defer {
            window.orderOut(nil)
            pasteboard.releaseGlobally()
        }
        pane.pasteboard = pasteboard
        let client = try #require(pane.flow.client())
        var model = try LoginSheetTests.model()
        model.typed(holdsSomething: true)
        _ = model.store(LoginSheetTests.pasted, clipboard: StoreLogin.Clipboard(count: 1, text: nil))
        model.answered(try LoginSheetTests.answer("login-stored"), clipboard: 1)
        let said = try #require(model.stored)
        func store() async throws {
            pane.stored(model, by: client)
            await pane.acting?.value
            await pane.loading?.value
            try #require(pane.text.contains(said), "storing said nothing: \(pane.text)")
        }
        try await desk.answer("logins-with-a-default")
        try await store()
        try #require(try Self.item("Claude Code", in: pane.keyList).actions.first { $0.title == "Remove" }).run()
        let sheet = try #require(pane.question)
        _ = sheet.confirm.sendAction(sheet.confirm.action, to: sheet.confirm.target)
        await pane.acting?.value
        await pane.loading?.value
        #expect(!pane.text.contains(said), "the key was removed, the view still says it was stored: \(pane.text)")
        try await store()
        pane.signInAgainNow(nil)
        await pane.acting?.value
        await pane.loading?.value
        #expect(!pane.text.contains(said), "after Sign In Again the view still says the key was stored: \(pane.text)")
        try await store()
        pane.isHidden = true
        pane.isHidden = false
        pane.shown()
        await pane.loading?.value
        #expect(!pane.text.contains(said), "left and shown again, the view still says the key was stored: \(pane.text)")
    }

    /// Where a row's words are cut short: its title wider than its frame, or its detail taller.
    static func cut(_ row: AccountRowView) -> [String] {
        [(row.title, false), (row.detail, true)].compactMap { pair -> String? in
            let (label, wraps) = pair
            guard !label.stringValue.isEmpty else { return nil }
            let font = label.attributedStringValue.attribute(.font, at: 0, effectiveRange: nil) as? NSFont ?? .interface(.small)
            let plain = NSAttributedString(string: label.stringValue, attributes: [.font: font]), room = Double(label.frame.width) - 4
            let needs = wraps ? Double(ceil(plain.boundingRect(with: NSSize(width: room, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin]).height)) : Double(ceil(plain.size().width))
            let has = wraps ? Double(label.frame.height) : room
            return needs > has + 0.5 ? "\"\(label.stringValue)\" needs \(needs) pt, has \(has)" : nil
        }
    }

    /// An IPv6 control plane is named in brackets, as the kit names it everywhere, so its colons
    /// are never read as its port's.
    @Test func anIPv6ControlPlaneIsNamedInBrackets() async throws {
        let (pane, window) = try await Self.signedIn(try Desk(Self.goldens), lasts: Self.month, at: try ControlPlane(address: "https://[fd00::1]:7443"))
        defer { window.orderOut(nil) }
        pane.show()
        #expect(pane.planeRow.title.stringValue == "[fd00::1]:7443")
    }

    /// sign-in line read whole for the longest host, signed in for long, ending soon or ended, left
    /// to right and right to left: a row's own controls stand under its words where beside them its
    /// title would be cut, its second line wraps, and the row grows to hold it. Each row's words
    /// stand on the far side of its tile, its own button drawn in its direction, and nothing
    /// overlaps, a row hovered or not.
    @Test(arguments: ["connected", "ends soon", "ended"], [false, true])
    func atTheLeastWindowEveryRowIsReadWhole(_ state: String, _ rightToLeft: Bool) async throws {
        let host = try ControlPlane(address: "https://sail.standardapplied.com")
        let width = Double(ShellApp.leastFrame.width) - Rail.width - 4, lasts = state == "ends soon" ? 2 * 86_400 + 600 : Self.month
        let (pane, window) = try await Self.signedIn(try Desk(Self.goldens), lasts: lasts, at: host)
        defer { window.orderOut(nil) }
        if state == "ended" {
            let later = Date().addingTimeInterval(2 * Self.month)
            pane.now = { later }
        }
        if rightToLeft { Self.direct(pane) }
        pane.show()
        window.setContentSize(NSSize(width: width, height: Double(ShellApp.leastFrame.height)))
        let rows = try Self.rows(pane)
        try #require(rows.count == 8 && pane.ending?.soon == (state != "connected") && !pane.signInAgain.isHidden == (state != "connected"), "\(pane.text)")
        #expect(pane.planeRow.title.stringValue == "sail.standardapplied.com" && pane.planeRow.detail.stringValue == pane.ending?.said)
        let cut = rows.flatMap(Self.cut)
        #expect(cut.isEmpty, "cut short: \(cut)")
        for (row, group) in zip(rows, [pane.planeFrame] + [ListFrame](repeating: pane.passkeyFrame, count: 2) + [ListFrame](repeating: pane.keyFrame, count: 4) + [pane.workFrame]) {
            let box = row.convert(row.bounds, to: group)
            #expect(group.bounds.contains(box), "\(row.title.stringValue) at \(box) runs out of its group's \(group.bounds)")
            let tile = row.tileBox, title = row.title.frame, detail = row.detail.frame
            let far = rightToLeft ? title.maxX <= tile.minX && detail.maxX <= tile.minX && abs(tile.maxX - row.bounds.width) < 0.5 : title.minX >= tile.maxX && detail.minX >= tile.maxX && tile.minX == 0
            #expect(far, "\(row.title.stringValue)'s words at \(title) and \(detail), its tile at \(tile) in \(row.bounds)")
            #expect(row.offered.map { $0.userInterfaceLayoutDirection == row.userInterfaceLayoutDirection } != false, "\(row.title.stringValue)'s own button is drawn in the other direction")
        }
        var faults = WorkspacesReachTests.outOfReach(in: pane)
        window.setContentSize(NSSize(width: width, height: 1600))
        pane.layoutSubtreeIfNeeded()
        for list in [pane.passkeyList, pane.keyList] {
            for index in list.entries.indices {
                guard case .item = list.entries[index] else { continue }
                let row = try #require(list.rowView(atRow: index, makeIfNecessary: true) as? SailRowView)
                row.hovered = true
                faults += WorkspacesReachTests.outOfReach(in: pane).map { "row \(index) hovered: \($0)" }
                row.hovered = false
            }
        }
        #expect(faults.isEmpty, "\(faults.count) faults: \(faults.prefix(10).joined(separator: "\n"))")
    }

    /// A question or the Store a Key sheet up takes the view's new look.
    @Test func aSheetUpTakesTheViewsNewLook() async throws {
        let (pane, window) = try await Self.signedIn(try Desk(Self.goldens))
        defer { window.orderOut(nil) }
        try #require(try Self.item("Sail for iPhone", in: pane.passkeyList).actions.first { $0.title == "Remove" }).run()
        let question = try #require(pane.question)
        pane.look = .dark
        #expect(question.look == .dark, "the question kept the light look")
        question.withdraw()
        await pane.acting?.value
        try #require(try Self.item("Claude Code", in: pane.keyList).actions.first { $0.title == "Add Key" }).run()
        let sheet = try #require(pane.loginSheet)
        pane.look = .light
        #expect(sheet.look == .light, "the Store a Key sheet kept the dark look")
        sheet.withdraw()
    }
}
