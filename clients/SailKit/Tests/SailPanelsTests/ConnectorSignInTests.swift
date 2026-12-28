import Foundation
import SailAPI
import SailKitTestSupport
import SailPanels
import SailSession
import Testing

/// A presenter that shows nothing: it hands back the end the test gives it, once the page was asked for.
@MainActor
private final class ScriptedPresenter: WebSignInPresenter {
    var pages: [URL] = []
    var schemes: [String] = []
    var shared: [Bool] = []
    var cancels = 0
    private var waiting: CheckedContinuation<WebSignInEnd, Never>?

    func present(_ page: URL, callbackScheme: String, sharesBrowser: Bool) async -> WebSignInEnd {
        pages.append(page)
        schemes.append(callbackScheme)
        shared.append(sharesBrowser)
        return await withCheckedContinuation { waiting = $0 }
    }

    func cancel() {
        cancels += 1
        end(.cancelled)
    }

    var showing: Bool {
        waiting != nil
    }

    func end(_ end: WebSignInEnd) {
        waiting?.resume(returning: end)
        waiting = nil
    }
}

/// The server as a sign-in reaches it through the store: what was asked, and the answers the test gives.
@MainActor
private final class Door {
    var starts: [(OAuthStart, Bool)] = []
    var completions: [(OAuthCompletion, Bool, String)] = []
    var startAnswer: Result<OAuthStarted, SailError>? = .success(OAuthStarted(authorizeURL: "https://accounts.example.com/auth?state=st-1", state: "st-1", expiresAt: Door.later))
    var completeAnswer: Result<Connector, SailError>?

    static let now = Date(timeIntervalSince1970: 1_000_000)
    static let later = now.addingTimeInterval(600)

    var door: ConnectorSignInDoor {
        ConnectorSignInDoor(
            start: { [self] (start: OAuthStart, personal: Bool) async -> Result<OAuthStarted, SailError>? in
                starts.append((start, personal))
                return startAnswer
            },
            complete: { [self] (completion: OAuthCompletion, personal: Bool, key: String) async -> Result<Connector, SailError>? in
                completions.append((completion, personal, key))
                return completeAnswer
            }
        )
    }
}

/// How many starts were asked.
@MainActor
private final class Counted {
    var calls = 0
}

private func callback(_ query: String) -> URL {
    URL(string: "sail://oauth/callback?" + query) ?? URL(fileURLWithPath: "/")
}

private func connector() throws -> Connector {
    try ConfigurePanelModelTests.read(try .completeOAuth(OAuthCompletion(state: "s", code: "c"), personal: false), "connector-oauth-complete")
}

/// A connector's native sign-in, its page shown by a scripted presenter: started at the server, its callback's state checked against
/// the one started, ended with exactly that state and the callback's code; one at a time; past its end not sent; a provider's refusal
/// in words, the server's in its own; the person putting it away saying nothing.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct ConnectorSignInTests {
    private func begun(_ door: Door, _ presenter: ScriptedPresenter, now: @escaping @MainActor () -> Date = { Door.now }) async -> (ConnectorSignIn, Task<Void, Never>) {
        let signIn = ConnectorSignIn(door: door.door, presenter: presenter, now: now)
        let running = Task { await signIn.begin(.again("c1", provider: .googleWorkspace), personal: false) }
        while !presenter.showing { await Task.yield() }
        return (signIn, running)
    }

    @Test func theCallbacksStateAndCodeAreSentExactlyAndTheConnectorIsDone() async throws {
        let door = Door(), presenter = ScriptedPresenter()
        door.completeAnswer = .success(try connector())
        let (signIn, running) = await begun(door, presenter)
        #expect(signIn.stage == .inBrowser && signIn.stage.busy)
        #expect(presenter.pages == [URL(string: "https://accounts.example.com/auth?state=st-1")] && presenter.schemes == ["sail"])
        #expect(door.starts.map(\.0) == [.again("c1", provider: .googleWorkspace)])
        presenter.end(.callback(callback("state=st-1&code=code-1")))
        await running.value
        #expect(door.completions.map(\.0) == [OAuthCompletion(state: "st-1", code: "code-1")])
        #expect(door.completions.map(\.2) == ["c1"], "its writes are held by the connector it signs in to again")
        let made = try connector()
        #expect(signIn.stage == .done(made))
        signIn.letGo()
        #expect(signIn.stage == .idle)
    }

    @Test func oneRunsAtATime() async {
        let door = Door(), presenter = ScriptedPresenter()
        let (signIn, running) = await begun(door, presenter)
        await signIn.begin(.new(.googleWorkspace), personal: true)
        #expect(door.starts.count == 1 && presenter.pages.count == 1)
        signIn.letGo()
        #expect(signIn.stage == .inBrowser, "what runs is not let go")
        presenter.end(.cancelled)
        await running.value
    }

    /// A callback for a state the app did not start is dropped: never sent, nothing said.
    @Test func aCallbackForAnotherStateIsDropped() async {
        let door = Door(), presenter = ScriptedPresenter()
        let (signIn, running) = await begun(door, presenter)
        presenter.end(.callback(callback("state=someone-else&code=x")))
        await running.value
        #expect(door.completions.isEmpty && signIn.stage == .idle)
    }

    /// The provider's page covering the page that holds the sign-in takes it from sight: that never puts the sign-in away. Only one
    /// still starting is put away as its page goes.
    @Test func thePageGoingFromSightNeverClosesTheProvidersPage() async throws {
        let door = Door(), presenter = ScriptedPresenter()
        door.completeAnswer = .success(try connector())
        let (signIn, running) = await begun(door, presenter)
        signIn.pageWentAway()
        #expect(signIn.stage == .inBrowser && presenter.cancels == 0)
        presenter.end(.callback(callback("state=st-1&code=code-2")))
        await running.value
        #expect(door.completions.map(\.0.code) == ["code-2"])
    }

    @Test func aPageGoneWhileStartingPutsTheSignInAway() async {
        let gate = AsyncStream<Void>.makeStream()
        let slow = ConnectorSignInDoor(
            start: { (_: OAuthStart, _: Bool) async -> Result<OAuthStarted, SailError>? in
                for await _ in gate.stream { break }
                return .success(OAuthStarted(authorizeURL: "https://a.example/x", state: "st-1", expiresAt: Door.later))
            },
            complete: Door().door.complete
        )
        let presenter = ScriptedPresenter()
        let signIn = ConnectorSignIn(door: slow, presenter: presenter, now: { Door.now })
        let running = Task { await signIn.begin(.new(.googleWorkspace), personal: false) }
        while signIn.stage != .starting { await Task.yield() }
        signIn.pageWentAway()
        gate.continuation.yield()
        await running.value
        #expect(signIn.stage == .idle && presenter.pages.isEmpty)
    }

    /// The company's and a channel's sign in on a private page; the person's own may use the browser's sign-ins.
    @Test func onlyThePersonsOwnSharesTheBrowser() async {
        let door = Door(), presenter = ScriptedPresenter()
        let signIn = ConnectorSignIn(door: door.door, presenter: presenter, now: { Door.now })
        for personal in [false, true] {
            let running = Task { await signIn.begin(.new(.googleWorkspace), personal: personal) }
            while !presenter.showing { await Task.yield() }
            presenter.end(.cancelled)
            await running.value
        }
        #expect(presenter.shared == [false, true])
        #expect(!ConnectorSignIn.sharesBrowser(personal: false) && ConnectorSignIn.sharesBrowser(personal: true))
    }

    /// A start put away and then started again: the first one's late answer changes nothing; the second's opens the page.
    @Test func aLateAnswerToAStartPutAwayCannotWin() async {
        let first = AsyncStream<Void>.makeStream()
        let counted = Counted()
        let door = ConnectorSignInDoor(
            start: { (_: OAuthStart, _: Bool) async -> Result<OAuthStarted, SailError>? in
                counted.calls += 1
                if counted.calls == 1 {
                    for await _ in first.stream { break }
                    return .failure(.refused(Refusal(code: .known(.notFound), message: "Late.")))
                }
                return .success(OAuthStarted(authorizeURL: "https://a.example/x?state=st-2", state: "st-2", expiresAt: Door.later))
            },
            complete: Door().door.complete
        )
        let presenter = ScriptedPresenter()
        let signIn = ConnectorSignIn(door: door, presenter: presenter, now: { Door.now })
        let stale = Task { await signIn.begin(.new(.googleWorkspace), personal: false) }
        while signIn.stage != .starting { await Task.yield() }
        signIn.cancel()
        let fresh = Task { await signIn.begin(.new(.googleWorkspace), personal: false) }
        while !presenter.showing { await Task.yield() }
        first.continuation.yield()
        await stale.value
        #expect(signIn.stage == .inBrowser, "the late refusal of the start put away says nothing")
        presenter.end(.cancelled)
        await fresh.value
    }

    /// Within the margin of its end the state is not sent: the server's clock may be ahead of the device's.
    @Test func pastItsEndTheStateIsNotSent() async {
        let door = Door(), presenter = ScriptedPresenter()
        var clock = Door.now
        let (signIn, running) = await begun(door, presenter) { clock }
        clock = Door.later.addingTimeInterval(-ConnectorSignIn.expiryMargin)
        presenter.end(.callback(callback("state=st-1&code=late")))
        await running.value
        #expect(door.completions.isEmpty && signIn.stage == .refused(ConnectorWords.signInExpired))
    }

    @Test func aProviderRefusalIsSaidInWordsAndNothingIsSent() async {
        let door = Door(), presenter = ScriptedPresenter()
        let (signIn, running) = await begun(door, presenter)
        presenter.end(.callback(callback("state=st-1&error=access_denied")))
        await running.value
        #expect(door.completions.isEmpty && signIn.stage == .refused("You did not allow access, so nothing was connected."))
        #expect(ConnectorWords.providerRefused("weird_code") == "The provider refused the sign-in (weird_code).")
        #expect(ConnectorWords.providerRefused("temporarily_unavailable") == ConnectorWords.providerRefused("server_error"))
        #expect(ConnectorWords.providerRefused("invalid_client").contains("client ID") && ConnectorWords.providerRefused("invalid_scope").contains("access"))
    }

    @Test func aCallbackWithNoCodeIsSaid() async {
        let door = Door(), presenter = ScriptedPresenter()
        let (signIn, running) = await begun(door, presenter)
        presenter.end(.callback(callback("state=st-1")))
        await running.value
        #expect(door.completions.isEmpty && signIn.stage == .refused(ConnectorWords.signInNoCode))
    }

    /// The person putting the page away says nothing; the system failing to show it says its words.
    @Test func putAwaySaysNothingAndAFailedPageSaysWhy() async {
        let door = Door(), presenter = ScriptedPresenter()
        let (signIn, running) = await begun(door, presenter)
        signIn.cancel()
        await running.value
        #expect(signIn.stage == .idle && presenter.cancels == 1 && door.completions.isEmpty)
        let (again, second) = await begun(door, presenter)
        presenter.end(.failed("The page could not be shown."))
        await second.value
        #expect(again.stage == .refused("The page could not be shown."))
        again.cancel()
        #expect(again.stage == .refused("The page could not be shown."), "nothing under way, nothing to put away")
    }

    @Test func theServersRefusalsAreItsOwnWords() async throws {
        let door = Door(), presenter = ScriptedPresenter()
        door.startAnswer = .failure(.refused(Refusal(code: .known(.notFound), message: "OAuth app is not configured for this provider.")))
        let signIn = ConnectorSignIn(door: door.door, presenter: presenter, now: { Door.now })
        await signIn.begin(.new(.googleWorkspace), personal: false)
        #expect(signIn.stage == .refused("OAuth app is not configured for this provider.") && presenter.pages.isEmpty)
        door.startAnswer = .success(OAuthStarted(authorizeURL: "https://accounts.example.com/auth?state=st-1", state: "st-1", expiresAt: Door.later))
        door.completeAnswer = .failure(.refused(Refusal(code: .known(.invalidRequest), message: "OAuth token exchange failed for google_workspace (HTTP 400, invalid_grant).")))
        let running = Task { await signIn.begin(.new(.googleWorkspace), personal: true) }
        while !presenter.showing { await Task.yield() }
        presenter.end(.callback(callback("state=st-1&code=revoked")))
        await running.value
        #expect(signIn.stage == .refused("OAuth token exchange failed for google_workspace (HTTP 400, invalid_grant)."))
        #expect(door.completions.map(\.1) == [true] && door.completions.map(\.2) == [ConnectorWrites.new], "the person's own, held as a new one")
    }

    @Test func aPageThatIsNotHTTPSIsNeverOpenedAndNothingSentLeavesItIdle() async {
        let door = Door(), presenter = ScriptedPresenter()
        door.startAnswer = .success(OAuthStarted(authorizeURL: "javascript:alert(1)", state: "st-1", expiresAt: Door.later))
        let signIn = ConnectorSignIn(door: door.door, presenter: presenter, now: { Door.now })
        await signIn.begin(.new(.googleWorkspace), personal: false)
        #expect(signIn.stage == .refused(ConnectorWords.signInPageUnusable) && presenter.pages.isEmpty)
        door.startAnswer = nil
        await signIn.begin(.new(.googleWorkspace), personal: false)
        #expect(signIn.stage == .idle)
        door.startAnswer = .success(OAuthStarted(authorizeURL: "https://a.example/x", state: "st-1", expiresAt: Door.later))
        door.completeAnswer = nil
        let running = Task { await signIn.begin(.new(.googleWorkspace), personal: false) }
        while !presenter.showing { await Task.yield() }
        presenter.end(.callback(callback("state=st-1&code=c")))
        await running.value
        #expect(signIn.stage == .idle, "a completion that could not be sent leaves it idle")
    }

    @Test func aCallbackIsOnlyTheAppsOwnAddressAndSaysNoSecret() {
        #expect(OAuthCallback(callback("state=s&code=c")) != nil)
        #expect(OAuthCallback(callback("code=c")) == nil && OAuthCallback(callback("state=&code=c")) == nil)
        #expect(OAuthCallback(URL(string: "https://oauth/callback?state=s") ?? callback("")) == nil)
        #expect(OAuthCallback(URL(string: "sail://oauth/elsewhere?state=s") ?? callback("")) == nil)
        let said = String(describing: OAuthCallback(callback("state=secret-state&code=secret-code")))
        #expect(!said.contains("secret"))
    }

    /// The person putting it away while the start is on its way: the start's answer opens no page.
    @Test func putAwayWhileStartingOpensNoPage() async {
        let door = Door(), presenter = ScriptedPresenter()
        let gate = AsyncStream<Void>.makeStream()
        let slow = ConnectorSignInDoor(
            start: { (_: OAuthStart, _: Bool) async -> Result<OAuthStarted, SailError>? in
                for await _ in gate.stream { break }
                return .success(OAuthStarted(authorizeURL: "https://a.example/x", state: "st-1", expiresAt: Door.later))
            },
            complete: door.door.complete
        )
        let signIn = ConnectorSignIn(door: slow, presenter: presenter, now: { Door.now })
        let running = Task { await signIn.begin(.new(.googleWorkspace), personal: false) }
        while signIn.stage != .starting { await Task.yield() }
        signIn.cancel()
        gate.continuation.yield()
        await running.value
        #expect(signIn.stage == .idle && presenter.pages.isEmpty)
    }

    /// The person putting it away while the start is on its way: a refusal that lands after says nothing.
    @Test func putAwayWhileStartingSaysNoRefusal() async {
        let gate = AsyncStream<Void>.makeStream()
        let slow = ConnectorSignInDoor(
            start: { (_: OAuthStart, _: Bool) async -> Result<OAuthStarted, SailError>? in
                for await _ in gate.stream { break }
                return .failure(.refused(Refusal(code: .known(.notFound), message: "OAuth app is not configured for this provider.")))
            },
            complete: Door().door.complete
        )
        let signIn = ConnectorSignIn(door: slow, presenter: ScriptedPresenter(), now: { Door.now })
        let running = Task { await signIn.begin(.new(.googleWorkspace), personal: false) }
        while signIn.stage != .starting { await Task.yield() }
        signIn.cancel()
        gate.continuation.yield()
        await running.value
        #expect(signIn.stage == .idle)
    }
}
