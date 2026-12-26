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
    /// The person was asked, or needs not be, in this run; and whether a sign-out took the token back, to be asked for again.
    private var asked = false
    private var tokenTakenBack = false
    /// The waits the app has begun and not seen the end of (the permission, a reconcile), which a test awaits.
    private var running: [Task<Void, Never>] = []
    /// When the Inbox was last read to find what the server took back.
    private var reconciledAt: ContinuousClock.Instant?
    private let now: @MainActor () -> ContinuousClock.Instant

    init(
        center: any NoticeCenter, registration: DeviceRegistration, badge: IconBadge, shell: PhoneShellModel,
        now: @escaping @MainActor () -> ContinuousClock.Instant = { .now }
    ) {
        self.now = now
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
        guard !asked || tokenTakenBack else { return }
        asked = true
        tokenTakenBack = false
        run { await self.allowAndRegister() }
    }

    /// The person left: signed out themself (`client` removes this phone at the server, and the system is told to take no more pushes
    /// until it is asked again), or their session ended or another took their place. Their alerts leave the screen, and a tap made
    /// while no one was signed in lands no one on their thread.
    func personLeft(removing client: SailClient?) {
        registration.personLeft(removing: client)
        landing = nil
        if client != nil {
            center.unregisterForRemoteNotifications()
            tokenTakenBack = true
        }
        run {
            let ours = await self.center.delivered().filter { $0.payload != nil }.map(\.identifier)
            self.center.removeDelivered(ours)
        }
    }

    /// Whether the person has let Sail notify them, as the system says now: what Settings says, read again each time it shows.
    public func permission() async -> NoticePermission {
        await center.permission()
    }

    /// Whether this build takes pushes at all: one that does not (its profile has no Push capability, the simulator) has no
    /// notifications to offer.
    public var takesPushes: Bool {
        registration.takesPushes
    }

    /// The person asked, from Settings, to be notified where the system has not asked them yet: the system asks them now, and once
    /// they allow it the phone asks for its push token, as after a sign-in. What they chose.
    public func askToNotify() async -> NoticePermission {
        asked = true
        await allowAndRegister()
        return await center.permission()
    }

    /// Waits until what the notifications began has ended.
    func settled() async {
        for task in running { await task.value }
        await registration.settled()
    }

    private func run(_ work: @escaping @MainActor () async -> Void) {
        running.removeAll { $0.isCancelled }
        running.append(Task { await work() })
    }

    /// The system gave the app's push token.
    public func tokenArrived(_ token: Data) {
        registration.tokenArrived(token.map { String(format: "%02x", $0) }.joined())
    }

    /// The app came to the front: what the server took back while it was away is taken off the screen, and a registration that failed is
    /// asked again.
    func cameToFront() {
        registration.retry()
        run { await self.reconcile() }
        run { await self.askForATokenIfAllowedSince() }
    }

    /// A person who allowed notifications in Settings, after the app asked or was refused, gives the app no token until it asks.
    private func askForATokenIfAllowedSince() async {
        guard asked, registration.takesPushes, !registration.hasToken, await center.permission() == .allowed else { return }
        center.registerForRemoteNotifications()
    }

    /// A build that takes no pushes (its profile has no Push capability, or it runs in the simulator) asks the person for nothing: no
    /// permission, so no prompt, and no badge.
    private func allowAndRegister() async {
        guard registration.takesPushes else { return }
        switch await center.permission() {
        case .notDetermined: guard await center.requestPermission() else { return }
        case .allowed: break
        case .denied: return
        }
        badge.showAgain()
        center.registerForRemoteNotifications()
    }

    // MARK: What the server sends and the person does

    /// A silent push, in the background: `withdraw` takes the alerts it names off the screen and sets the badge it carries.
    public func received(_ payload: PushPayload) async {
        guard payload.kind == .withdraw else { return }
        center.removeDelivered(PushWithdrawal.identifiers(withdrawn: payload, among: await center.delivered()))
        if let count = payload.badge { badge.set(count) }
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
    /// Read only when some alert is there, at most once in ``reconcileEvery``, and judged only on a list that holds every open item:
    /// open items come before the rest, so a page with any item that is not open is whole for this, however many follow it.
    private func reconcile() async {
        let delivered = await center.delivered().filter { $0.payload?.inboxID != nil }
        guard !delivered.isEmpty, reconciledAt.map({ now() - $0 >= Self.reconcileEvery }) ?? true else { return }
        guard let client = await host?.signedInClient() else { return }
        reconciledAt = now()
        guard let page = try? await client.send(Endpoint<InboxPage>.inbox(.active, limit: Self.reconcileLimit)) else { return }
        let open = page.items.filter { $0.state == .known(.open) }
        guard page.next == nil || open.count < page.items.count else { return }
        center.removeDelivered(PushWithdrawal.identifiers(closed: Set(open.map(\.id)), among: delivered))
    }

    /// The page of the Inbox read to tell which items are open.
    static let reconcileLimit = 100
    static let reconcileEvery = Duration.seconds(30)
}
