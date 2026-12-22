import Foundation
import SailAPI
import SailPhoneShell

/// What a person did with a notification of Sail's: opened it, or pressed one of its buttons (the decision's name).
public struct PushTap: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case open
        case button(String)
    }

    public let kind: Kind
    public let payload: PushPayload

    public init(_ kind: Kind, payload: PushPayload) {
        self.kind = kind
        self.payload = payload
    }
}

/// What the app asks of its host: the person it asks the server as, and what the person looks at.
@MainActor
protocol PushHost: AnyObject {
    /// Whether the app is in front, and the thread on top while it is.
    var viewedThread: String? { get }
    /// The API as the person signed in, once it is known who that is (a launch in the background waits for the check); nil for no one.
    func signedInClient() async -> SailClient?
}

/// The phone's notifications of the server's pushes, which the app's delegate hands each event of the system to: the permission, the
/// token, a silent push taking an alert back, a tap or a button on a notification, and a notification coming while the app is in
/// front. It keeps no state of the person's own: who is signed in comes from the app, what is shown from the shell.
@MainActor
public final class PhoneNotices {
    private let center: any NoticeCenter
    private let registration: DeviceRegistration
    private let badge: IconBadge
    private let shell: PhoneShellModel
    weak var host: (any PushHost)?
    /// A tap that came before the shell showed anyone (a launch by a notification), landed once it does.
    private var landing: PushPayload?
    private var asked = false

    init(center: any NoticeCenter, registration: DeviceRegistration, badge: IconBadge, shell: PhoneShellModel) {
        self.center = center
        self.registration = registration
        self.badge = badge
        self.shell = shell
        center.setCategories(PushCategory.all)
    }

    // MARK: The person and the token

    /// The person (the server and who they are) is signed in and read, asking as `client`: the phone takes their pushes. Their leave is
    /// asked for once per launch, after this sign-in and never at launch, where the person has not decided yet.
    func personReady(client: SailClient, scope: String) {
        registration.personArrived(client: client, scope: scope)
        guard !asked else { return }
        asked = true
        Task { await allowAndRegister() }
    }

    /// The person left: signed out themself (`client` removes this phone at the server), or their session ended or another took their place.
    func personLeft(removing client: SailClient?) {
        registration.personLeft(removing: client)
    }

    /// The system gave the app's push token.
    public func tokenArrived(_ token: Data) {
        registration.tokenArrived(token.map { String(format: "%02x", $0) }.joined())
    }

    /// The app came to the front: what the server took back while it was away is taken off the screen, and a registration that failed is
    /// asked again.
    func cameToFront() {
        registration.retry()
        Task { await reconcile() }
    }

    private func allowAndRegister() async {
        switch await center.permission() {
        case .notDetermined: guard await center.requestPermission() else { return }
        case .allowed: break
        case .denied: return
        }
        badge.showAgain()
        if registration.takesPushes { center.registerForRemoteNotifications() }
    }

    // MARK: What the server sends and the person does

    /// A silent push, in the background: `withdraw` takes the alerts it names off the screen and sets the badge it carries.
    public func received(_ payload: PushPayload) async {
        guard payload.kind == .withdraw else { return }
        center.removeDelivered(PushWithdrawal.identifiers(withdrawn: payload, among: await center.delivered()))
        if let count = payload.badge { badge.show(count) }
    }

    /// Whether a notification that comes while the app is in front shows: not for the thread the person is looking at.
    public func shows(_ payload: PushPayload) -> Bool {
        payload.threadID == nil || payload.threadID != host?.viewedThread
    }

    /// The person opened a notification, or pressed a button of it.
    public func tapped(_ tap: PushTap) async {
        switch tap.kind {
        case .open: open(tap.payload)
        case let .button(id): await press(id, on: tap.payload)
        }
    }

    /// The shell shows someone now: a tap that came before it is landed.
    func shellReady() {
        guard let landing else { return }
        self.landing = nil
        shell.select(landing.destination)
    }

    private func open(_ payload: PushPayload) {
        guard shell.me != nil else {
            landing = payload
            return
        }
        shell.select(payload.destination)
    }

    /// Answers the ask a button of its notification names, as the Inbox's own answer does (``Endpoint/answer(ask:thread:clientID:with:)``).
    /// A button the ask does not offer opens the thread instead; an answer that could not be sent says so, in a notification that opens
    /// the thread.
    private func press(_ id: String, on payload: PushPayload) async {
        guard let answer = PushCategory.answer(action: id, for: payload), let thread = payload.threadID, let message = payload.message else {
            return open(payload)
        }
        guard let client = await host?.signedInClient() else { return await notSent(thread) }
        do throws(SailError) {
            _ = try await client.send(try .answer(ask: message, thread: thread, clientID: ClientID(), with: answer))
        } catch {
            await notSent(thread)
        }
    }

    private func notSent(_ thread: String) async {
        await center.post(LocalNotice(title: "Could not send your answer", body: "Open the thread to answer it.", threadID: thread))
    }

    // MARK: What the server took back

    /// Delivered alerts of inbox items that are no longer open are taken off the screen: a silent push may never have woken the app.
    /// Read only when some alert is there, and judged only on a whole list.
    private func reconcile() async {
        let delivered = await center.delivered().filter { $0.payload?.inboxID != nil }
        guard !delivered.isEmpty, let client = await host?.signedInClient(),
              let page = try? await client.send(Endpoint<InboxPage>.inbox(.active, limit: Self.reconcileLimit)), page.next == nil else { return }
        let open = Set(page.items.filter { $0.state == .known(.open) }.map(\.id))
        center.removeDelivered(PushWithdrawal.identifiers(closed: open, among: delivered))
    }

    /// The page of the Inbox read to tell which items are open: a person with more is not reconciled.
    static let reconcileLimit = 100
}
