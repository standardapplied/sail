import Foundation
import Observation
import SailAPI
import SailSession

/// How a web sign-in's page ended, as its presenter tells it: the provider sent the person back to a callback address; the person put
/// it away (nothing is said of that); or the system could not show it, in its words.
public enum WebSignInEnd: Equatable, Sendable {
    case callback(URL)
    case cancelled
    case failed(String)
}

/// What shows a provider's sign-in page and waits for the address it sends the person back to (the phone: a web authentication
/// session, which catches the callback's scheme itself; a test: a script). One page at a time; ``cancel()`` closes the one shown,
/// which then ends as cancelled. `sharesBrowser` says whether the page may use the browser's sign-ins, or is a private one.
@MainActor
public protocol WebSignInPresenter: AnyObject {
    func present(_ page: URL, callbackScheme: String, sharesBrowser: Bool) async -> WebSignInEnd
    func cancel()
}

/// What a sign-in asks of the server, through the store (``SessionStore/startOAuth(_:personal:)``,
/// ``SessionStore/completeOAuth(_:personal:key:)``): nil where nothing could be sent.
public struct ConnectorSignInDoor: Sendable {
    public let start: @MainActor @Sendable (OAuthStart, Bool) async -> Result<OAuthStarted, SailError>?
    public let complete: @MainActor @Sendable (OAuthCompletion, Bool, String) async -> Result<Connector, SailError>?

    public init(
        start: @escaping @MainActor @Sendable (OAuthStart, Bool) async -> Result<OAuthStarted, SailError>?,
        complete: @escaping @MainActor @Sendable (OAuthCompletion, Bool, String) async -> Result<Connector, SailError>?
    ) {
        self.start = start
        self.complete = complete
    }

    /// Through `store`.
    public static func store(_ store: SessionStore) -> Self {
        Self(
            start: { [weak store] (start: OAuthStart, personal: Bool) async -> Result<OAuthStarted, SailError>? in
                await store?.startOAuth(start, personal: personal)
            },
            complete: { [weak store] (completion: OAuthCompletion, personal: Bool, key: String) async -> Result<Connector, SailError>? in
                await store?.completeOAuth(completion, personal: personal, key: key)
            }
        )
    }
}

/// The callback a provider's page sends the person back to (WIRE.md AE5): `sail://oauth/callback?state=…&code=…`, or `&error=…` where
/// the provider refused. Any other address is none.
public struct OAuthCallback: Equatable, Sendable, CustomStringConvertible {
    public static let scheme = "sail"

    let state: String
    let code: String?
    let error: String?

    public init?(_ url: URL) {
        guard url.scheme?.lowercased() == Self.scheme, url.host?.lowercased() == "oauth", url.path == "/callback",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let state = items.first(where: { $0.name == "state" })?.value, !state.isEmpty
        else { return nil }
        self.state = state
        code = items.first { $0.name == "code" }?.value.flatMap { $0.isEmpty ? nil : $0 }
        error = items.first { $0.name == "error" }?.value.flatMap { $0.isEmpty ? nil : $0 }
    }

    public var description: String {
        "a sign-in's callback"
    }
}

/// A connector's native OAuth sign-in (WIRE.md 4y, AE5), the one model the phone and the Mac draw: started at the server with
/// `native_callback: true` (a new connector's, or connector `connector_id`'s again), its provider's page shown by a presenter that
/// waits for `sail://oauth/callback`, then ended at the server with exactly the state and the code the callback carried.
///
/// One runs at a time. The callback's state is checked against the one the server started: a callback for any other state is dropped
/// (it ends the page, and the sign-in, saying nothing). Within ``expiryMargin`` of its `expires_at` the state is not sent; the person is told to start
/// again. A provider's refusal is said in words, the server's refusals in its own words, where the button is; the person putting the
/// page away says nothing. The state, the code and the page's address are credentials: held only while the sign-in runs, never in
/// what this describes, and let go as it ends.
@MainActor
@Observable
public final class ConnectorSignIn {
    public enum Stage: Equatable, Sendable {
        case idle
        case starting
        case inBrowser
        case finishing
        case done(Connector)
        case refused(String)

        /// A sign-in is under way: another may not start.
        public var busy: Bool {
            switch self {
            case .starting, .inBrowser, .finishing: true
            case .idle, .done, .refused: false
            }
        }
    }

    public private(set) var stage = Stage.idle
    @ObservationIgnored private let door: ConnectorSignInDoor
    @ObservationIgnored private let presenter: any WebSignInPresenter
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private var started: Started?
    /// Counts the starts: an answer to one no longer the latest (put away, then started again) changes nothing.
    @ObservationIgnored private var attempt = 0

    /// How long before its `expires_at` a state is taken as ended: the device's clock and the server's are not the same, and an
    /// ended state is never sent (WIRE.md AE5 gives no server time with the start: no `Seq`, and the client reads no `Date`).
    public static let expiryMargin: TimeInterval = 30

    /// The one sign-in under way: its state and when it ends, whose it is, and the key its writes are held by. Never described.
    private struct Started {
        let state: String
        let expiresAt: Date
        let personal: Bool
        let key: String
    }

    public init(door: ConnectorSignInDoor, presenter: any WebSignInPresenter, now: @escaping @MainActor () -> Date = { Date() }) {
        self.door = door
        self.presenter = presenter
        self.now = now
    }

    /// Whether the provider's page shares the browser's sign-ins: only for the person's own connector. The company's and a channel's
    /// sign in on a private page, so an admin binds them to the account they type, never to whoever the browser is signed in as.
    public static func sharesBrowser(personal: Bool) -> Bool {
        personal
    }

    /// Starts `start` (the person's own where `personal`), unless one is under way; ends when its page and the server are done.
    public func begin(_ start: OAuthStart, personal: Bool) async {
        guard !stage.busy else { return }
        attempt += 1
        let mine = attempt
        stage = .starting
        let answer = await door.start(start, personal)
        guard attempt == mine, stage == .starting else { return }
        switch answer {
        case nil:
            stage = .idle
        case let .failure(error)?:
            stage = .refused(ConnectorWords.refusal(error))
        case let .success(begun)?:
            guard let page = URL(string: begun.authorizeURL), page.scheme?.lowercased() == "https" else {
                stage = .refused(ConnectorWords.signInPageUnusable)
                return
            }
            started = Started(state: begun.state, expiresAt: begun.expiresAt, personal: personal, key: start.connectorID ?? ConnectorWrites.new)
            stage = .inBrowser
            let end = await presenter.present(page, callbackScheme: OAuthCallback.scheme, sharesBrowser: Self.sharesBrowser(personal: personal))
            guard attempt == mine else { return }
            await ended(end)
        }
    }

    /// The person put the sign-in away (its sheet, its page gone): its page closes and it is forgotten; a code already on its way to
    /// the server still lands.
    public func cancel() {
        guard stage == .inBrowser || stage == .starting else { return }
        presenter.cancel()
        forget(.idle)
    }

    /// The page that holds the sign-in went from sight. The provider's page, shown over it by the system, takes it from sight too, so
    /// a sign-in in the browser is never put away here (that page has its own Cancel); one still starting is.
    public func pageWentAway() {
        guard stage == .starting else { return }
        cancel()
    }

    /// What was said of the last sign-in is let go.
    public func letGo() {
        guard !stage.busy else { return }
        stage = .idle
    }

    private func ended(_ end: WebSignInEnd) async {
        guard stage == .inBrowser, let started else { return }
        switch end {
        case .cancelled: forget(.idle)
        case let .failed(words): forget(.refused(words))
        case let .callback(url):
            guard let callback = OAuthCallback(url), callback.state == started.state else { return forget(.idle) }
            await finish(callback, started)
        }
    }

    private func finish(_ callback: OAuthCallback, _ started: Started) async {
        guard now() < started.expiresAt.addingTimeInterval(-Self.expiryMargin) else { return forget(.refused(ConnectorWords.signInExpired)) }
        if let refused = callback.error { return forget(.refused(ConnectorWords.providerRefused(refused))) }
        guard let code = callback.code else { return forget(.refused(ConnectorWords.signInNoCode)) }
        self.started = nil
        stage = .finishing
        let answer = await door.complete(OAuthCompletion(state: started.state, code: code), started.personal, started.key)
        switch answer {
        case let .success(connector)?: stage = .done(connector)
        case let .failure(error)?: stage = .refused(ConnectorWords.refusal(error))
        case nil: stage = .idle
        }
    }

    private func forget(_ next: Stage) {
        started = nil
        stage = next
    }
}
