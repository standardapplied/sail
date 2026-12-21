import AppKit
import Foundation
import SailAPI
@testable import SailControls
import SailKitTestSupport
import SailLook
import SailPanels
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
        defaults: UserDefaults = Support.defaults(), lasts: TimeInterval = 3600, now: @escaping @MainActor () -> Date = { Date() },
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

    /// A store's readers and every other call are one sign-in: two reads held on the long-poll transport and a call that find the
    /// session ended together are one hand-over, one check of who is signed in; each reader carries the session, and reaches only
    /// the long-poll transport.
    @Test func twoHeldReadsAndACallFindingTheSessionEndedAreOneHandOver() async throws {
        let unsigned = try Exchange("refusal-invalid-bearer-token")
        let me = Exchange(method: "GET", path: "/v1/me", status: unsigned.status, body: unsigned.body)
        let calls = Held(RecordedServer([try Exchange("whoami"), me]), holding: "whoami", after: 1)
        let desk = StreamDesk()
        let flow = Self.flow(remembering: "uday", calls, polls: desk)
        await flow.refresh()
        let readers = [try #require(flow.reader()), try #require(flow.reader())], client = try #require(flow.client())
        let thread = "00000000-0000-7000-8000-000000000005"
        let reads = readers.map { reader in Task { try await reader.send(.messages(thread: thread, limit: 50)) } }
        let held = [try #require(await desk.asked.next()), try #require(await desk.asked.next())]
        for asked in held {
            asked.answer(try Wire.answer("refusal-invalid-bearer-token", in: "http", seq: 0))
        }
        for read in reads {
            await #expect(throws: SailError.signIn(.ended)) { try await read.awaited }
        }
        try #require(await Support.until { flow.ending != nil }, "the held read handed nothing over")
        let ending = flow.ending
        await calls.arrived(during: ending)
        await #expect(throws: SailError.signIn(.ended)) { try await client.send(.me) }
        await withCheckedContinuation { (told: CheckedContinuation<Void, Never>) in DispatchQueue.main.async { told.resume() } }
        #expect(flow.ending == ending, "the call's end asked a check of its own")
        calls.release()
        await ending?.value
        #expect(calls.routes.filter { $0 == "GET /v1/whoami" }.count == 2, "\(calls.routes)")
        #expect(held.map(\.line) == Array(repeating: "GET /v1/threads/\(thread)/messages?limit=50", count: 2))
        #expect(held.allSatisfy { $0.request.headers["Authorization"] == "Bearer tok-uday" })
        #expect(!calls.routes.contains { $0.contains("/messages") })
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
        flow.enroll(ticket: AccountModelTests.ticket, at: Self.plane, created: { created = $0 }, refused: { _ in })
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
        let defaults = Support.defaults()
        let flow = Self.flow(remembering: "uday", server, defaults: defaults)
        var signedInByAPerson = false
        flow.onStanding = { signedIn, byAPerson in signedInByAPerson = signedIn != nil && byAPerson }
        flow.enroll(ticket: AccountModelTests.ticket, at: Self.plane, created: { _ in }, refused: { _ in })
        await flow.underWay?.value
        #expect(await server.requests.map(\.path) == ["/v1/auth/register/start", "/v1/auth/register/finish", "/v1/auth/login/start", "/v1/auth/login/finish", "/v1/whoami"])
        #expect(flow.standing?.fde == "uday" && signedInByAPerson)
        #expect(SignInMemory(defaults).signIn(at: Self.plane) == RememberedSignIn(handle: "uday", name: "Uday"))
    }

    /// Continue remembers the control plane only once it answered Sail's health.
    @Test func theAddressIsRememberedOnlyOnceItAnswered() async throws {
        let transport = Held(RecordedServer([try Exchange("health")]), holding: "health")
        let defaults = Support.defaults()
        let flow = AccountFlow(account: Account(authenticator: Signs(), vault: OneSession(fde: "uday"), on: .mac, reachWithin: .seconds(Patience.answer)) { _ in transport }, memory: SignInMemory(defaults))
        var reached: ControlPlane?
        flow.reach("sail.example.com") { reached = try? $0.get() }
        await transport.arrived(during: flow.underWay)
        #expect(SignInMemory(defaults).plane == nil, "the address was remembered before it answered")
        transport.release()
        await flow.underWay?.value
        #expect(reached?.description == "https://sail.example.com" && SignInMemory(defaults).plane == reached)
        let refused = AccountFlow(account: Account(authenticator: Signs(), vault: OneSession(fde: "uday"), on: .mac) { _ in RecordedServer([]) }, memory: SignInMemory(Support.defaults()))
        refused.reach("sail.example.com") { _ in }
        await refused.underWay?.value
        #expect(refused.memory.plane == nil, "an address that did not answer was remembered")
    }

    /// Continue's answer in hand as the address is edited (the edit handled while the answer comes
    /// back to the main actor, after the health call's own check of the stop) is neither remembered
    /// nor said: the action taking it is already stopped when it is taken.
    @Test func anAnswerTakenAfterTheStopIsNeitherRememberedNorSaid() async throws {
        let defaults = Support.defaults()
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
        let defaults = Support.defaults()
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
        let defaults = Support.defaults()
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
        let defaults = Support.defaults()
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


/// What stands in for the Account's sheets in a test: each question asked, answered when the test says; each Store a Key sheet's
/// key, up until the test ends it.
@MainActor final class Asker {
    private(set) var asked: [AccountPage.Question] = []
    private(set) var stores: [StoreLogin] = []
    private var answer: (@MainActor (Bool) -> Void)?

    init(_ model: AccountModel) {
        model.asks = { [weak self] question, answer in
            self?.asked.append(question)
            self?.answer = answer
            return true
        }
        model.storesKey = { [weak self] store, _ in
            self?.stores.append(store)
            return true
        }
    }

    /// The question up answered: Remove, or Cancel.
    func answer(_ confirmed: Bool) {
        let answering = answer
        answer = nil
        answering?(confirmed)
    }
}

/// The Account page's model, signed in: who is signed in as the user menu says them, the three groups each the server's rows with
/// what each offers, a group waiting until its first answer and its last answer dimmed while its call fails, each removal asking
/// first and its refusal said under its row, Can't reach said once with Try again, Sign in again under three days left. No window.
@MainActor @Suite(.timeLimit(.minutes(1))) struct AccountModelTests {
    init() {
        ExitWatch.install()
    }

    static let ticket = "enr_0123456789abcdef0123456789abcdef"
    static let goldens = ["whoami", "passkeys", "agents", "logins-no-default", "preferences"]
    static let month: TimeInterval = 30 * 86_400

    /// The model over a flow at the drive's control plane, or `at` another, holding a session as `fde` for `lasts`, shown, told
    /// each change of the flow as the shell tells it.
    static func model(remembering fde: String, _ transport: any Transport, lasts: TimeInterval = 3600, at plane: ControlPlane = AccountFlowTests.plane) -> AccountModel {
        let flow = AccountFlowTests.flow(remembering: fde, transport, lasts: lasts, at: plane)
        let model = AccountModel(flow: flow)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        model.clock = AccountPage.Clock(calendar: calendar, locale: Locale(identifier: "en_GB"))
        flow.onChange = { [weak model] in model?.update() }
        model.shows(true)
        return model
    }

    /// Signed in as uday at `desk` for a month, the groups' first answers taken.
    static func signedIn(_ desk: any Transport, lasts: TimeInterval = month, at plane: ControlPlane = AccountFlowTests.plane) async -> AccountModel {
        let model = model(remembering: "uday", desk, lasts: lasts, at: plane)
        await model.flow.refresh()
        await model.loading?.value
        return model
    }

    /// Someone signed in, for a shell's tests that need the Account shown.
    static let someone = SignedIn(
        controlPlane: AccountFlowTests.plane, fde: "uday", until: Date(timeIntervalSinceNow: 3600),
        whoami: .success(Whoami(fde: "uday", name: "uday", displayName: "Uday", role: .known(.admin), capabilities: []))
    )

    /// A recorded `whoami` answering for `fde`, named `name`.
    static func whoami(_ fde: String, name: String) -> Exchange {
        let body = #"{"capabilities": ["read"], "display_name": "\#(name)", "email": "e@example.com", "fde": "\#(fde)", "name": "\#(fde)", "role": "member", "schema_version": 1}"#
        return Exchange(method: "GET", path: "/v1/whoami", status: 200, body: Data(body.utf8))
    }

    static func row(_ title: String, in rows: [AccountModel.Row]) throws -> AccountModel.Row {
        try #require(rows.first { $0.title == title }, "no row \(title)")
    }

    static func names(_ rows: [AccountModel.Row]) -> [String] {
        rows.map(\.title)
    }

    /// What a row offers, in its order: Add key or Replace, then Remove.
    static func offers(_ row: AccountModel.Row) -> [String] {
        [row.store].compactMap(\.self) + (row.removes ? [AccountWords.remove] : [])
    }

    /// The header is the person's name and, under it, the email only: no handle, no role. The control plane's row says no
    /// "Connected" while it is; the end's day and time are its line's tooltip.
    @Test func theHeaderIsTheNameAndTheEmail() async throws {
        let model = await Self.signedIn(try Desk(Self.goldens))
        #expect(model.content.name == "Uday" && model.content == model.flow.menuContent)
        #expect(model.email == "uday@example.com")
        #expect(!model.text.contains("Connected"), "Connected said on a connected account: \(model.text)")
        #expect(model.text.hasPrefix("Uday\nuday@example.com\n127.0.0.1:7979\nSigned in · 29 days left\n"), "\(model.text)")
        #expect(model.ending?.until?.hasPrefix("Until ") == true, "the end's day and time are not the line's tooltip: \(model.ending?.until ?? "none")")
    }

    /// The passkeys' and the keys' heads count their rows once answered, and nothing while waiting.
    @Test func everyGroupCountsItsRows() async throws {
        let desk = try Desk(Self.goldens)
        await desk.hold("GET /v1/passkeys")
        let model = Self.model(remembering: "uday", desk, lasts: Self.month)
        await model.flow.refresh()
        await desk.arrived(during: model.loading)
        #expect(model.passkeyCount == nil)
        await desk.release()
        await model.loading?.value
        #expect(model.passkeyCount == 2 && model.keyCount == 4, "the heads count \(String(describing: model.passkeyCount)) and \(String(describing: model.keyCount))")
    }

    /// The groups are the server's rows: a passkey each, This Mac's tagged, each offering Remove; a harness each in the server's
    /// order, a further name a row of its own, Add key on the harness with no key, Replace on the key in use and Remove on each key.
    @Test func theListsAreTheServersRows() async throws {
        let desk = try Desk(Self.goldens)
        let model = await Self.signedIn(desk)
        try #require(Self.names(model.passkeyList) == ["Sail for Mac", "Sail for iPhone"] && Self.names(model.keyList) == ["Claude Code", "Claude Code", "Codex CLI", "Antigravity CLI"], "\(model.text)")
        #expect(model.text.contains("Sail for Mac · This Mac · last used 11 November"), "\(model.text)")
        #expect(model.text.contains("Claude Code · No key\nClaude Code · API key “home” · not in use"), "\(model.text)")
        #expect(model.passkeyList.map(Self.offers) == [["Remove"], ["Remove"]])
        let offers = model.keyList.map(Self.offers)
        #expect(offers == [["Add key"], ["Remove"], ["Replace", "Remove"], ["Add key"]], "a key not in use offers more than Remove: \(offers)")
        try await desk.answer("logins-with-a-default")
        model.load()
        await model.loading?.value
        #expect(Self.names(model.keyList) == ["Claude Code", "Codex CLI", "Antigravity CLI"])
        #expect(Self.offers(try Self.row("Codex CLI", in: model.keyList)) == ["Replace", "Remove"])
    }

    /// Until its first answer a group waits; a later call keeps the last answer while it goes.
    @Test(arguments: ["GET /v1/passkeys", "GET /v1/logins"])
    func untilItsFirstAnswerAGroupWaits(_ held: String) async throws {
        let desk = try Desk(Self.goldens)
        await desk.hold(held)
        let model = Self.model(remembering: "uday", desk, lasts: Self.month)
        await model.flow.refresh()
        await desk.arrived(during: model.loading)
        let waiting = held.hasSuffix("passkeys") ? model.passkeys.waiting && model.passkeyList.isEmpty : model.keys.waiting && model.keyList.isEmpty
        #expect(waiting, "the group drew rows before its first answer")
        await desk.release()
        await model.loading?.value
        #expect(!model.passkeys.waiting && !model.keys.waiting && model.passkeyList.count == 2)
        await desk.hold("GET /v1/passkeys")
        model.load()
        await desk.arrived(during: model.loading)
        #expect(!model.passkeys.waiting && model.passkeyList.count == 2, "a later call took the last answer away")
        await desk.release()
        await model.loading?.value
    }

    /// A failed call dims only the group it draws, its last answer kept and the failure said under it.
    @Test func aFailedPasskeysCallDimsOnlyThePasskeysGroup() async throws {
        let desk = try Desk(Self.goldens)
        let model = await Self.signedIn(desk)
        await desk.answer("GET /v1/passkeys", status: 502)
        model.load()
        await model.loading?.value
        #expect(model.passkeys.dimmed && !model.keys.dimmed && model.planeLines.isEmpty)
        #expect(model.passkeyList.count == 2 && model.text.contains("The server at 127.0.0.1:7979 answered with an error (502)."), "\(model.text)")
        try await desk.answer("passkeys")
        model.load()
        await model.loading?.value
        #expect(!model.passkeys.dimmed && model.passkeys.failure == nil)
    }

    /// The groups are asked at once and each is taken as its own answer lands: the keys while the passkeys' call is still held.
    @Test func eachGroupIsTakenAsItsOwnAnswerLands() async throws {
        let transport = Held(RecordedServer(try Self.goldens.map { try Exchange($0) }), holding: "/v1/passkeys")
        let model = Self.model(remembering: "uday", transport, lasts: Self.month)
        let keysDrawn = Gate()
        model.onDrawn = { [weak model] in if model?.keys.waiting == false { keysDrawn.open() } }
        await model.flow.refresh()
        await keysDrawn.wait()
        try #require(model.keys.value != nil, "the keys failed: \(model.keys.failure ?? [])")
        #expect(transport.routes.contains("GET /v1/passkeys") && model.passkeys.waiting, "the passkeys answered before the keys were taken")
        #expect(Self.names(model.keyList) == ["Claude Code", "Claude Code", "Codex CLI", "Antigravity CLI"])
        transport.release()
        await model.loading?.value
        #expect(model.passkeyList.count == 2)
    }

    /// Only the latest load's answers are kept: an older load's answer, sent before a new load is asked and taken after it, is
    /// never taken.
    @Test func anOlderLoadAnsweringLateChangesNothing() async throws {
        let exchanges = try ["whoami", "passkeys", "agents", "logins-with-a-default"].map { try Exchange($0) }
        let transport = Held(RecordedServer(exchanges), holding: "/v1/logins", after: 1, then: try Exchange("logins-no-default"))
        let model = await Self.signedIn(transport)
        var drawn: [[String]] = []
        model.onDrawn = { [weak model] in if let model { drawn.append(Self.names(model.keyList)) } }
        model.load()
        let older = model.loading
        await transport.arrived(during: older)
        transport.release()
        model.load()
        await model.loading?.value
        await older?.value
        #expect(!drawn.contains(["Claude Code", "Claude Code", "Codex CLI", "Antigravity CLI"]) && Self.names(model.keyList) == ["Claude Code", "Codex CLI", "Antigravity CLI"], "the older load's late answer was taken: \(drawn)")
    }

    /// Gone from view, the load under way is stopped and its answer dropped, and nothing asks again until it is shown; shown
    /// again, the groups are asked again.
    @Test func aLoadIsStoppedWhenThePageGoesAway() async throws {
        let transport = Held(RecordedServer(try Self.goldens.map { try Exchange($0) }), holding: "/v1/passkeys")
        let model = Self.model(remembering: "uday", transport, lasts: Self.month)
        await model.flow.refresh()
        await transport.arrived(during: model.loading)
        model.shows(false)
        let stopped = model.loading
        model.load()
        #expect(model.loading == stopped, "a page gone from view asked for its groups")
        transport.release()
        await model.loading?.value
        #expect(model.passkeys.waiting, "a load the page stopped took its answer")
        model.shows(true)
        model.shown()
        await model.loading?.value
        #expect(model.passkeyList.count == 2)
    }

    /// A group's call that finds the session ended says so in Sail's words, nothing of the server's, and has the flow ask its
    /// check once, which the page going meanwhile does not stop; no one is signed in, and the ended session is told where every
    /// check tells it.
    @Test func aGroupsCallFindingTheSessionEndedSignsOut() async throws {
        let desk = try Desk(Self.goldens)
        let model = await Self.signedIn(desk)
        let ended = try Exchange("refusal-invalid-bearer-token")
        await desk.answer(ended)
        await desk.answer(Exchange(method: "GET", path: "/v1/passkeys", status: ended.status, body: ended.body))
        await desk.hold("GET /v1/whoami")
        var told: Date?
        model.flow.onChecked = { _, endedOn in told = endedOn }
        model.load()
        await model.loading?.value
        let ending = try #require(model.flow.ending, "the check was not asked")
        await desk.arrived(during: ending)
        #expect(model.passkeys.failure == ["Your sign-in ended."] && !model.text.lowercased().contains("bearer") && model.flow.standing != nil, "\(model.text)")
        model.shows(false)
        await desk.release()
        await ending.value
        let checks = await desk.asked.filter { $0 == "GET /v1/whoami" }.count
        #expect(model.flow.standing == nil && model.standing == nil && told != nil && checks == 2, "the check was stopped or asked again: \(checks) checks")
    }

    /// Remove asks first, in the passkey's words; cancelled, nothing is sent.
    @Test func removingAPasskeyAsksFirst() async throws {
        let desk = try Desk(Self.goldens)
        let model = await Self.signedIn(desk)
        let asker = Asker(model)
        let phone = try Self.row("Sail for iPhone", in: model.passkeyList)
        #expect(model.remove(phone.id))
        let question = try #require(asker.asked.last)
        #expect(question.title == "Remove the passkey “Sail for iPhone”?" && question.body.hasPrefix("It stops signing you in") && model.asked?.row == phone.id)
        asker.answer(false)
        await model.acting?.value
        let asked = await desk.asked
        #expect(model.asked == nil && !asked.contains { $0.hasPrefix("DELETE") })
    }

    /// Remove on the row titled `title` among `rows`, confirmed, its answer and the groups asked after it taken; the row's id.
    static func removed(_ title: String, in model: AccountModel, keys: Bool = false) async throws -> String {
        let asker = Asker(model)
        let row = try Self.row(title, in: keys ? model.keyList : model.passkeyList)
        try #require(model.remove(row.id), "Remove asked nothing")
        asker.answer(true)
        await model.acting?.value
        await model.loading?.value
        return row.id
    }

    /// The server's refusal of a removal is said under its row in its words, the row kept, until the groups are asked again:
    /// after Sign in again, This Mac's passkey may be another.
    @Test func aRefusedRemovalIsSaidUnderItsRow() async throws {
        let desk = try Desk(Self.goldens + ["refusal-conflict-passkey-current", "passkey-login-start", "passkey-login-finish"])
        let model = await Self.signedIn(desk)
        let mine = try await Self.removed("Sail for Mac", in: model)
        let said = ["You are signed in with this passkey.", "Sign in with another passkey to remove this one."]
        #expect(model.refusals[mine] == said && Self.names(model.passkeyList) == ["Sail for Mac", "Sail for iPhone"])
        #expect(try Self.row("Sail for Mac", in: model.passkeyList).refused == said && model.text.contains(said.joined(separator: "\n")))
        let asked = await desk.asked
        #expect(asked.contains("DELETE /v1/passkeys/\(mine)"))
        model.signInAgainNow()
        await model.acting?.value
        await model.loading?.value
        #expect(model.refusals.isEmpty && model.passkeyList.allSatisfy { $0.refused == nil }, "the refusal outlived the groups asked again: \(model.text)")
    }

    /// A refusal that comes while the page is gone is said when it is shown again.
    @Test func aRefusalThatComesWhileGoneIsSaidOnceShown() async throws {
        let desk = try Desk(Self.goldens + ["refusal-conflict-passkey-current"])
        let model = await Self.signedIn(desk)
        let asker = Asker(model)
        let mine = try Self.row("Sail for Mac", in: model.passkeyList)
        await desk.hold("DELETE /v1/passkeys/\(mine.id)")
        model.remove(mine.id)
        asker.answer(true)
        await desk.arrived(during: model.acting)
        model.shows(false)
        await desk.release()
        await model.acting?.value
        model.shows(true)
        model.shown()
        await model.loading?.value
        #expect(model.refusals[mine.id] == ["You are signed in with this passkey.", "Sign in with another passkey to remove this one."], "\(model.refusals)")
    }

    /// A removal whose call finds the session ended says so under its row in Sail's words, nothing of the server's, and has the
    /// flow ask its check, which says so where every check does.
    @Test func aRemovalFindingTheSessionEndedHandsOverAtOnce() async throws {
        let desk = try Desk(Self.goldens)
        let model = await Self.signedIn(desk)
        let phone = try Self.row("Sail for iPhone", in: model.passkeyList)
        let ended = try Exchange("refusal-invalid-bearer-token")
        await desk.answer(Exchange(method: "DELETE", path: "/v1/passkeys/\(phone.id)", status: ended.status, body: ended.body))
        await desk.answer(ended)
        await desk.hold("GET /v1/whoami")
        _ = try await Self.removed("Sail for iPhone", in: model)
        let ending = try #require(model.flow.ending, "the check was not asked")
        await desk.arrived(during: ending)
        #expect(model.refusals[phone.id] == ["Your sign-in ended."] && !model.text.lowercased().contains("bearer") && model.flow.standing != nil, "\(model.refusals)")
        await desk.release()
        await ending.value
        #expect(model.flow.standing == nil, "the check did not end the sign-in")
    }

    /// A removal under way is said on its row, which takes no second Remove meanwhile (its button off, ⌘⌫ asking nothing); once it
    /// answers, the row is drawn from the groups asked again.
    @Test func oneRemovalAtATimeShownUnderWay() async throws {
        let desk = try Desk(Self.goldens + ["passkey-removed"])
        let model = await Self.signedIn(desk)
        let asker = Asker(model)
        let phone = try Self.row("Sail for iPhone", in: model.passkeyList)
        await desk.hold("DELETE /v1/passkeys/\(phone.id)")
        model.remove(phone.id)
        asker.answer(true)
        await desk.arrived(during: model.acting)
        let again = try Self.row("Sail for iPhone", in: model.passkeyList)
        #expect(model.removing == [phone.id] && again.removing && model.text.contains("Sail for iPhone · Removing"), "\(model.text)")
        #expect(!model.remove(phone.id) && model.asked == nil && asker.asked.count == 1, "a second Remove asked again while the first was under way")
        await desk.release()
        await model.acting?.value
        await model.loading?.value
        let asked = await desk.asked
        #expect(model.removing.isEmpty && asked.filter { $0.hasPrefix("DELETE") }.count == 1, "asked \(asked)")
    }

    /// While a question is up, no other row asks, nor does Add key open its sheet.
    @Test func oneQuestionAtATime() async throws {
        let model = await Self.signedIn(try Desk(Self.goldens))
        let asker = Asker(model)
        let phone = try Self.row("Sail for iPhone", in: model.passkeyList), mac = try Self.row("Sail for Mac", in: model.passkeyList)
        #expect(model.remove(phone.id) && !model.remove(mac.id) && asker.asked.count == 1)
        model.store(try Self.row("Claude Code", in: model.keyList).id)
        #expect(model.storing == nil && asker.stores.isEmpty, "Add key opened its sheet over a question")
        asker.answer(false)
    }

    /// Removing a key asks in the route's words, and is sent to its harness and name.
    @Test func removingAKeyAsksInTheRoutesWords() async throws {
        let desk = try Desk(Self.goldens + ["login-removed"])
        try await desk.answer("logins-with-a-default")
        let model = await Self.signedIn(desk)
        let asker = Asker(model)
        model.remove(try Self.row("Claude Code", in: model.keyList).id)
        let question = try #require(asker.asked.last)
        #expect(question.title == "Remove the Claude Code key?")
        #expect(question.body == "Sessions already running keep it until they end. New Claude Code sessions sign in with your Claude account, and spec runs need a key again.")
        asker.answer(true)
        await model.acting?.value
        let asked = await desk.asked
        #expect(asked.contains("DELETE /v1/logins/claude-code/default") && model.refusals.isEmpty)
    }

    /// Add key and Replace open the Store a Key sheet built from the harness the server lists, Replace storing under the key it
    /// replaces; once it goes, another may open.
    @Test func addKeyAndReplaceOpenTheStoreAKeySheet() async throws {
        let model = await Self.signedIn(try Desk(Self.goldens))
        let asker = Asker(model)
        model.store(try Self.row("Claude Code", in: model.keyList).id)
        let added = try #require(asker.stores.last)
        #expect(added.harness == "claude-code" && added.title == "Store a Claude Code key" && added.name == "work" && model.storing == added)
        model.storeEnded()
        #expect(model.storing == nil)
        model.store(try Self.row("Codex CLI", in: model.keyList).id)
        let replaced = try #require(asker.stores.last)
        #expect(replaced.harness == "codex" && replaced.name == "work" && asker.stores.count == 2)
    }

    /// Can't reach is said once, in the control plane's group, with Try again, and nothing else says it again; the other groups
    /// keep their answers undimmed. Try again reads Trying while it asks again.
    @Test func cantReachIsSaidOnceAndTheGroupsKeepTheirAnswers() async throws {
        let desk = try Desk(Self.goldens)
        let model = await Self.signedIn(desk)
        await desk.forget("GET /v1/whoami")
        await model.flow.refresh()
        #expect(model.planeLines == ["Sail cannot reach 127.0.0.1:7979.", "Check that this Mac is on its network."] && model.tryAgain == "Try again" && !model.trying)
        #expect(!model.passkeys.dimmed && !model.keys.dimmed && model.passkeyList.count == 2)
        #expect(model.text.contains("\n127.0.0.1:7979\n") && model.text.contains("network.\nTry again\n"), "\(model.text)")
        #expect(model.email.isEmpty, "out of reach, an email is said: \(model.email)")
        try await desk.answer("whoami")
        await desk.hold("GET /v1/whoami")
        model.askAgain()
        await desk.arrived(during: model.acting)
        #expect(model.tryAgain == "Trying" && model.trying && model.busy && model.text.contains("network.\nTrying\n"), "\(model.text)")
        await desk.release()
        await model.acting?.value
        await model.loading?.value
        #expect(model.planeLines.isEmpty && model.tryAgain == nil && model.text.contains("\n127.0.0.1:7979\n"), "\(model.text)")
    }

    /// Under three days left the end warns and Sign in again is offered; it runs the sign-in ceremony, the page stays and the
    /// groups are asked again; with more left, neither.
    @Test func underThreeDaysLeftSignInAgainIsOffered() async throws {
        let desk = try Desk(Self.goldens + ["passkey-login-start", "passkey-login-finish"])
        let soon = await Self.signedIn(desk, lasts: 2 * 86_400 + 600)
        #expect(soon.ending?.soon == true && soon.ending?.said == "Signed in · 2 days left" && soon.offersSignInAgain)
        let before = soon.flow.standing?.until, listed = await desk.asked.filter { $0 == "GET /v1/passkeys" }.count
        var landing: [Bool] = []
        soon.flow.onStanding = { _, byAPerson in landing.append(byAPerson) }
        soon.signInAgainNow()
        await soon.acting?.value
        await soon.loading?.value
        let asked = await desk.asked
        #expect(soon.flow.standing?.until != before && soon.flow.standing != nil && asked.contains("POST /v1/auth/login/finish"))
        #expect(landing == [false], "Sign in again was shown as a person's sign-in, which lands the window again: \(landing)")
        #expect(asked.filter { $0 == "GET /v1/passkeys" }.count == listed + 1, "the groups were not asked again after Sign in again")
        let later = await Self.signedIn(try Desk(Self.goldens))
        #expect(later.ending?.soon == false && !later.offersSignInAgain)
    }

    /// Sign in again refused (the control plane not answering its ceremony) still asks for the groups again, its refusal said: an
    /// ask that found the session ended meanwhile is handed over once no one acts.
    @Test func aRefusedSignInAgainAsksForTheGroupsAgain() async throws {
        let desk = try Desk(Self.goldens)
        let model = await Self.signedIn(desk, lasts: 2 * 86_400)
        let listed = await desk.asked.filter { $0 == "GET /v1/passkeys" }.count
        model.signInAgainNow()
        await model.acting?.value
        await model.loading?.value
        let asked = await desk.asked
        #expect(asked.filter { $0 == "GET /v1/passkeys" }.count == listed + 1 && !model.planeLines.isEmpty, "asked \(asked), said \(model.planeLines)")
    }

    /// Sign out signs out at once and asks nothing, as one action of the flow's; a second does nothing more.
    @Test func signOutSignsOutAtOnceAskingNothing() async throws {
        let model = await Self.signedIn(try Desk(Self.goldens))
        #expect(model.flow.standing?.fde == "uday")
        let before = model.flow.actions
        model.signOut()
        model.signOut()
        #expect(model.flow.actions == before + 1, "one action, the second asking nothing")
        #expect(model.flow.standing == nil && !model.flow.isActing && model.text.isEmpty)
    }

    /// Sign out waits on what runs before it: told to go on, it signs out; never told, it does not.
    @Test func signOutWaitsOnWhatAsksFirst() async throws {
        let model = await Self.signedIn(try Desk(Self.goldens))
        var held: (@MainActor () -> Void)?
        model.beforeSignOut = { held = $0 }
        model.signOut()
        #expect(model.flow.standing != nil, "signed out before the ask was answered")
        let goOn = try #require(held)
        goOn()
        #expect(model.flow.standing == nil)
    }

    /// A refused sign-out is said, someone still signed in; a sign-out that went says nothing.
    @Test func aRefusedSignOutIsSaid() async throws {
        let flow = AccountFlowTests.flow(over: OneSession(fde: "uday", lasts: Self.month, refusing: VaultFailure(status: "User interaction is not allowed. (-25308)")), try Desk(Self.goldens))
        let model = AccountModel(flow: flow)
        flow.onChange = { [weak model] in model?.update() }
        model.shows(true)
        await flow.refresh()
        let lines = model.signOutRefusal()
        #expect(!lines.isEmpty && model.signOutLines == lines && model.standing != nil && model.text.hasSuffix(lines.joined(separator: "\n")), "\(model.text)")
    }

    /// What storing a key said goes once it may no longer be true: when a key is removed, when the groups are asked again after
    /// Sign in again, and when the page is left, as a refusal does; a store that left the key on the clipboard clears it.
    @Test func whatStoringAKeySaidGoesWhenTheGroupsAreAskedAgain() async throws {
        let desk = try Desk(Self.goldens + ["login-removed", "passkey-login-start", "passkey-login-finish"])
        let model = await Self.signedIn(desk)
        var cleared = 0
        model.clearClipboard = { cleared += 1 }
        let client = try #require(model.flow.client())
        var stored = try LoginSheetTests.model()
        stored.typed(holdsSomething: true)
        _ = stored.store(LoginSheetTests.pasted, clipboard: StoreLogin.Clipboard(count: 1, text: nil))
        stored.answered(try LoginSheetTests.answer("login-stored"), clipboard: 1)
        let said = try #require(stored.stored)
        func store() async throws {
            model.stored(stored, by: client)
            await model.acting?.value
            await model.loading?.value
            try #require(model.text.contains(said), "storing said nothing: \(model.text)")
        }
        try await desk.answer("logins-with-a-default")
        try await store()
        let clears = if case .stored(_, clearsClipboard: true) = stored.stage { true } else { false }
        #expect(cleared == (clears ? 1 : 0), "the clipboard was cleared \(cleared) times")
        _ = try await Self.removed("Claude Code", in: model, keys: true)
        #expect(!model.text.contains(said), "the key was removed, the page still says it was stored: \(model.text)")
        try await store()
        model.signInAgainNow()
        await model.acting?.value
        await model.loading?.value
        #expect(!model.text.contains(said), "after Sign in again the page still says the key was stored: \(model.text)")
        try await store()
        model.shows(false)
        model.shows(true)
        model.shown()
        await model.loading?.value
        #expect(!model.text.contains(said), "left and shown again, the page still says the key was stored: \(model.text)")
    }

    /// An IPv6 control plane is named in brackets, as the kit names it everywhere, so its colons are never read as its port's.
    @Test func anIPv6ControlPlaneIsNamedInBrackets() async throws {
        let model = await Self.signedIn(try Desk(Self.goldens), at: try ControlPlane(address: "https://[fd00::1]:7443"))
        #expect(model.place == "[fd00::1]:7443")
    }

    /// Another person signing in clears the groups, the refusals and what was said, and asks the groups again for them.
    @Test func anotherSignInClearsTheGroups() async throws {
        let desk = try Desk(Self.goldens + ["refusal-conflict-passkey-current"])
        let model = await Self.signedIn(desk)
        _ = try await Self.removed("Sail for Mac", in: model)
        try #require(!model.refusals.isEmpty)
        let listed = await desk.asked.filter { $0 == "GET /v1/passkeys" }.count
        model.flow.show(SignedIn(
            controlPlane: AccountFlowTests.plane, fde: "ana", until: Date(timeIntervalSinceNow: Self.month),
            whoami: .success(Whoami(fde: "ana", name: "ana", displayName: "Ana", role: .known(.member), capabilities: []))
        ))
        #expect(model.refusals.isEmpty && model.passkeys.waiting && model.content.name == "Ana")
        await model.loading?.value
        #expect(await desk.asked.filter { $0 == "GET /v1/passkeys" }.count == listed + 1)
    }

    /// A Remove asked of one person and confirmed after another signed in here sends nothing: the row it named was theirs.
    @Test func aRemoveConfirmedAfterAnotherSignedInSendsNothing() async throws {
        let desk = try Desk(Self.goldens)
        let model = await Self.signedIn(desk)
        let asker = Asker(model)
        #expect(model.remove(try Self.row("Sail for iPhone", in: model.passkeyList).id))
        model.flow.show(SignedIn(
            controlPlane: AccountFlowTests.plane, fde: "ana", until: Date(timeIntervalSinceNow: Self.month),
            whoami: .success(Whoami(fde: "ana", name: "ana", displayName: "Ana", role: .known(.member), capabilities: []))
        ))
        asker.answer(true)
        await model.acting?.value
        #expect(await !desk.asked.contains { $0.hasPrefix("DELETE") } && model.asked == nil && model.removing.isEmpty)
    }

    /// A theme chosen on the page is the app's, as the account's menu's is.
    @Test func aThemeChosenOnThePageIsTheApps() {
        let model = Self.model(remembering: "uday", RecordedServer([]))
        var chosen: [Appearance] = []
        model.onTheme = { chosen.append($0) }
        model.chooseTheme(.dark)
        #expect(chosen == [.dark])
    }
}
