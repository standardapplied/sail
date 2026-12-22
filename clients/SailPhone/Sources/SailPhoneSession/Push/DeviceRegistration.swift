import Foundation
import SailAPI

/// Which person this phone takes pushes for, kept true at the server (WIRE.md section 4zd): `PUT` this install's id with its APNs token
/// for the person signed in, and `DELETE` it when the person signs out. It knows three things, each arriving in any order and any
/// number of times (the token, from the system; the person, from the account; the person leaving), and does the same whichever
/// came first: it tells the server of the person and token it holds, once, again whenever either changes, never by itself after a
/// failure (the next token, person, or the app coming to the front tries again), and one request at a time, in the order the
/// person's acts came, so a registration still on its way never lands after the sign-out that follows it. A sign-out's removal is
/// owed until the server has taken it: asked again when the app comes to the front, with the credential the session had, which is
/// all there is to ask with once the vault has forgotten it (it lasts as long as this run does: a removal still owed when the app is
/// closed is lost, and the server drops the token when APNs refuses it, or at the next person's registration of it). The token is a
/// credential: never logged, never in an error, never in test output.
@MainActor
final class DeviceRegistration {
    private struct Registered: Equatable {
        let scope: String
        let token: String
    }

    private let id: String
    private let app: String
    private let environment: PushEnvironment?
    private var token: String?
    private var person: (client: SailClient, scope: String)?
    /// What the server holds for this install, as far as this run knows.
    private var registered: Registered?
    /// What failed to register since anything changed: not asked again until something does.
    private var failed: Registered?
    /// A sign-out's client, which removes the install at the server, kept until the server has done it.
    private var removal: SailClient?
    /// The removal failed since anything changed: not asked again until the app comes to the front.
    private var removalFailed = false
    private var working: Task<Void, Never>?

    /// `environment` is where the build's tokens are made, none where the build cannot take pushes.
    init(id: String, app: String, environment: PushEnvironment?) {
        self.id = id
        self.app = app
        self.environment = environment
    }

    /// Whether the build can make a token at all.
    var takesPushes: Bool {
        environment != nil
    }

    /// The system gave the token, as lowercase hex.
    func tokenArrived(_ token: String) {
        self.token = token
        failed = nil
        work()
    }

    /// `scope` (the server and the person) is signed in and read, asking as `client`.
    func personArrived(client: SailClient, scope: String) {
        if person?.scope != scope { failed = nil }
        person = (client, scope)
        work()
    }

    /// The person left: their session ended, or another took their place. With `client`, the person signed out themself and the server
    /// is told this phone takes no more of their pushes, whatever it held (the removal is idempotent).
    func personLeft(removing client: SailClient? = nil) {
        person = nil
        if let client {
            removal = client
            removalFailed = false
        }
        work()
    }

    /// The app came to the front: a registration that failed is asked again.
    func retry() {
        failed = nil
        removalFailed = false
        work()
    }

    /// Whether the system has given a token this run.
    var hasToken: Bool {
        token != nil
    }

    /// Waits until nothing is on its way: what a test awaits before saying that nothing was asked.
    func settled() async {
        await working?.value
    }

    private enum Job {
        case remove(SailClient)
        case register(SailClient, Registered, PushEnvironment)
    }

    private func next() -> Job? {
        if let client = removal, !removalFailed { return .remove(client) }
        guard let environment, let token, let person else { return nil }
        let wanted = Registered(scope: person.scope, token: token)
        guard registered != wanted, failed != wanted else { return nil }
        return .register(person.client, wanted, environment)
    }

    private func work() {
        guard working == nil else { return }
        working = Task { @MainActor [self] in
            while let job = next() {
                switch job {
                case let .remove(client):
                    do throws(SailError) {
                        _ = try await client.send(.removeDevice(id))
                        removal = nil
                        registered = nil
                    } catch {
                        removalFailed = true
                    }
                case let .register(client, wanted, environment):
                    do throws(SailError) {
                        _ = try await client.send(try .registerDevice(id, token: wanted.token, environment: environment, app: app))
                        registered = wanted
                    } catch {
                        failed = wanted
                    }
                }
            }
            working = nil
        }
    }
}
