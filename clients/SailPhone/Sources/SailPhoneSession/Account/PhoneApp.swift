import Foundation
import Observation
import SailAccount
import SailAPI
import SailPhoneShell
import SailSession
import UIKit

/// The app's root model: who is signed in, and what is theirs while they stay. It builds on the Mac's wiring (`ShellApp+Account`) the
/// same account, flow and welcome, and when someone is signed in, a ``PhoneSession`` over a started `SessionStore` as them; when no
/// one is, or the sign-in ends, it lets the session go. It drives the shell's ``PhoneShellModel`` from the session: signed in once
/// the person is read, with the drawer's channels as the sidebar orders them, and signed out with it.
///
/// A launch holds a session or it does not: holding one, ``phase`` is `launching` until the server says who it is; holding none, the
/// welcome shows at once.
@MainActor @Observable
public final class PhoneApp: PushHost {
    public enum Phase: Equatable, Sendable {
        /// A session is held and the server has not yet said whether it still stands.
        case launching
        /// No one is signed in: the welcome.
        case welcome
        /// Someone is: their session is read and kept, and the shell shows once the person is read.
        case signedIn
    }

    public let shell: PhoneShellModel
    public private(set) var phase = Phase.launching
    /// The signed-in person's feed, nil while no one is.
    public private(set) var session: PhoneSession?
    /// How many sign-ins a person made here ended signed in: one the app found held at launch, or took up again, is none, so a
    /// screen feels only a sign-in just made.
    public private(set) var signIns = 0
    /// Goes up each time the account flow changes (a check, a person's action under way or ended), for a screen that draws it.
    public private(set) var flowRevision = 0

    @ObservationIgnored public let flow: AccountFlow
    @ObservationIgnored public let welcome: WelcomeModel
    @ObservationIgnored public let device: Device
    /// The phone's notifications of the server's pushes: the app's delegate hands each event of the system to it.
    @ObservationIgnored public let notices: PhoneNotices
    @ObservationIgnored private let badge: IconBadge
    /// The API the session held was made with, which the notifications ask the server by.
    @ObservationIgnored private var sessionClient: SailClient?
    @ObservationIgnored private let launch: PhoneLaunch
    @ObservationIgnored private let makeSession: @MainActor (SailClient) -> PhoneSession
    @ObservationIgnored private var holder: Holder?
    @ObservationIgnored private var meListener: Subscription?
    /// The count of what needs the person moves with the inbox's events as well as the person's reads.
    @ObservationIgnored private var countListener: Subscription?
    @ObservationIgnored private var launched = false
    @ObservationIgnored private var landed = false
    @ObservationIgnored private var signingOut = false
    @ObservationIgnored private var continued = false
    @ObservationIgnored private var settingsLaunchTaken = false
    /// Whether the app's scene is in front: only then is the thread on top looked at.
    @ObservationIgnored private var inFront = false
    @ObservationIgnored private var launching: Task<Void, Never>?
    /// The last check found a session held that the Keychain would not give up (it is locked from a wake until the device is unlocked):
    /// no one is signed out, so the welcome does not show, and the check is made again once it can be.
    @ObservationIgnored private var keychainLocked = false
    @ObservationIgnored private var unlockWatch: (any NSObjectProtocol)?

    /// Who a session is held for: a person, at a server, by one sign-in; another of any of them is another session.
    private struct Holder: Equatable {
        let plane: ControlPlane
        let fde: String
        let signIn: Int
    }

    public init(
        environment: PhoneEnvironment, launch: PhoneLaunch = PhoneLaunch(),
        makeSession: @escaping @MainActor (SailClient) -> PhoneSession = { PhoneSession(client: $0) }
    ) {
        let account = Account(
            authenticator: environment.authenticator, vault: environment.vault, on: environment.device, reachWithin: environment.reachWithin,
            connect: environment.connect, longPoll: environment.longPoll
        )
        let flow = AccountFlow(account: account, memory: SignInMemory(environment.defaults))
        self.flow = flow
        let shell = PhoneShellModel(defaults: environment.defaults)
        self.shell = shell
        self.device = environment.device
        badge = IconBadge(center: environment.notices)
        notices = PhoneNotices(
            center: environment.notices,
            registration: DeviceRegistration(
                id: PushDeviceID.kept(in: environment.defaults), app: Bundle.main.bundleIdentifier ?? "sh.standardapplied.sail",
                environment: environment.pushEnvironment
            ),
            badge: badge, shell: shell
        )
        self.launch = launch
        self.makeSession = makeSession
        welcome = WelcomeModel(flow: WelcomeFlow(flow: flow, on: environment.device))
        if let address = launch.address { welcome.address = address }
        flow.onStanding = { [weak self] signedIn, byAPerson in self?.standing(signedIn, byAPerson: byAPerson) }
        flow.onChecked = { [weak self] answer, endedOn in self?.checked(answer, endedOn: endedOn) }
        flow.onChange = { [weak self] in self?.flowRevision &+= 1 }
        notices.host = self
        unlockWatch = NotificationCenter.default.addObserver(forName: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.becameActive() }
        }
        watchViewedThread()
    }

    /// The thread on top changes with every page, tab and sheet: told from here, so the scene's root is not drawn again for it.
    private func watchViewedThread() {
        withObservationTracking {
            _ = shell.visibleThread
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.reportViewedThread()
                self?.watchViewedThread()
            }
        }
    }

    /// Where the launch's drawing mark holds in its cycle, nil while it draws: a frame of it.
    public var markHeld: Double? {
        launch.markHeld
    }

    /// The app opened: a session held is asked about, else the welcome shows. Once.
    /// A second call, from anywhere, waits for the first to end: who is signed in is known when it returns.
    public func launchApp() async {
        if launching == nil {
            launching = Task { @MainActor in
                launched = true
                keychainLocked = false
                if flow.holdsASession() {
                    await flow.refresh()
                }
                if flow.standing == nil, !keychainLocked { showWelcome() }
                // A launch that found the Keychain locked is made again by the next call, not remembered.
                if keychainLocked { launching = nil }
            }
        }
        await launching?.value
    }

    /// The app came to the front: who is signed in is asked again, and the notifications take what the server withdrew off the screen.
    public func becameActive() {
        guard launched, phase != .welcome else { return }
        Task { await flow.refresh() }
        badge.set(session?.store.appBadge ?? 0)
        notices.cameToFront()
    }

    /// The scene came to the front or left it (the background, the app switcher closed over it): the server is told which thread is looked at.
    public func scene(inFront: Bool) {
        self.inFront = inFront
        reportViewedThread()
    }

    /// The thread on top, or none while the scene is not in front, told to the server so it sends no push for it
    /// (``SessionStore/focus(thread:)``). Told on every change of what is on top, of the scene, and of the session; the store tells
    /// only a change, and never delays a page.
    public func reportViewedThread() {
        session?.store.focus(thread: inFront ? shell.visibleThread : nil)
    }

    // MARK: What the notifications ask

    /// The thread on top while the scene is in front: a notification for it is not shown.
    var viewedThread: String? {
        inFront ? shell.visibleThread : nil
    }

    /// The API as the person signed in, once the launch's check has said who that is.
    func signedInClient() async -> SailClient? {
        if holder != nil, let sessionClient { return sessionClient }
        await launchApp()
        return sessionClient ?? (try? flow.signedInClient())
    }

    /// Signs out at once, asking nothing (the screen asks first). The lines to show where the session could not be forgotten, none
    /// when it was.
    public func signOut() -> [String] {
        // The flow tells a person's sign-out from a session that ended only by this call being its caller: it is the one place a
        // person signs out, so what the shell kept for them is forgotten while it runs, and not when a session ends or is replaced.
        signingOut = true
        defer { signingOut = false }
        return flow.signOut()?.lines(on: device) ?? []
    }

    /// Change server: signed out as ``signOut()`` signs out, then the welcome asks for the address again with this one in its field,
    /// as the Mac's Change Server does. A session that was not forgotten leaves no welcome: its lines are returned, none when it was.
    public func changeServer() -> [String] {
        let lines = signOut()
        if lines.isEmpty, phase == .welcome { welcome.change() }
        return lines
    }

    /// What the launch asked of Settings, taken once: the first Settings shown opens as it asks, and no later one.
    public func takeSettingsLaunch() -> SettingsLaunch? {
        defer { settingsLaunchTaken = true }
        return settingsLaunchTaken ? nil : launch.settings
    }

    // MARK: What the flow says

    private func standing(_ signedIn: SignedIn?, byAPerson: Bool) {
        holdSessions(of: signedIn)
        if signedIn != nil {
            if byAPerson { signIns += 1 }
            phase = .signedIn
        } else {
            showWelcome()
            welcome.reset()
        }
    }

    private func checked(_ answer: Result<SignedIn?, AccountRefusal>, endedOn: Date?) {
        if case let .failure(refusal) = answer, refusal.reason == .keychainLocked {
            keychainLocked = true
            return
        }
        keychainLocked = false
        welcome.checked(answer, endedOn: endedOn)
        if flow.standing == nil { showWelcome() }
    }

    private func showWelcome() {
        guard phase != .welcome else { return }
        phase = .welcome
        if let state = launch.welcome, !continued {
            continued = true
            welcome.show(state)
        }
        if launch.pressContinue, !continued {
            continued = true
            welcome.continueTapped()
        }
    }

    /// The feed of `signedIn` held: theirs kept while they stay signed in; stopped, nothing asked after, when they sign out; another
    /// person's, another server's, or the same person's new sign-in, started in its place.
    private func holdSessions(of signedIn: SignedIn?) {
        let holder = signedIn.map { Holder(plane: $0.controlPlane, fde: $0.fde, signIn: flow.signIns) }
        guard holder != self.holder else { return }
        meListener?.cancel()
        meListener = nil
        countListener?.cancel()
        countListener = nil
        session?.drafts.removeAll()
        session?.stop()
        session = nil
        self.holder = nil
        landed = false
        shell.signOut(forgetting: signingOut)
        showBadge()
        if let leaving = sessionClient { notices.personLeft(removing: signingOut ? leaving : nil) }
        sessionClient = nil
        guard let holder else { return }
        let client = held()
        sessionClient = client
        let session = makeSession(client)
        self.session = session
        self.holder = holder
        meListener = session.subscribe(to: .me) { [weak self] _ in self?.syncShell() }
        countListener = session.subscribe(to: [.me, .inbox]) { [weak self] _ in self?.showBadge() }
        session.start()
        reportViewedThread()
        syncShell()
    }

    /// The icon says the server's count of what needs the person (``SessionStore/appBadge``), nothing once no one is signed in: told
    /// only as it changes, in order.
    private func showBadge() {
        badge.show(session?.store.appBadge ?? 0)
    }

    /// The API as the person signed in. A session the vault cannot give up signs no one out: every call fails in the vault's words
    /// (the Keychain is locked from a wake until the device is unlocked), and the store reconnects until it can.
    private func held() -> SailClient {
        do throws(AccountRefusal) {
            if let client = try flow.signedInClient() { return client }
            return SailClient(transport: Unsent(failure: .unsendable("No one is signed in.")), token: "")
        } catch {
            return SailClient(transport: Unsent(refusal: error, device: device), token: "")
        }
    }

    /// The shell shows what the session holds of the person: told at each change of the person, so a channel read or a count changed
    /// is in the drawer at once. The tab last shown is restored and the place and drawer the launch asked for are taken once, at the first.
    private func syncShell() {
        if let scope = session?.scope, let sessionClient { notices.personReady(client: sessionClient, scope: scope) }
        guard let me = session?.drawer else { return }
        if me != shell.me { shell.signedIn(me) }
        shell.keep(scope: session?.scope)
        if !landed { for place in launch.recents.reversed() { shell.remember(place) } }
        shell.setServerAddress(flow.standing?.controlPlane.named)
        guard !landed else { return }
        landed = true
        switch launch.place {
        case let .destination(destination)?: shell.select(destination)
        case let .subthread(parent, child)?:
            shell.select(.thread(parent))
            shell.push(.subthread(child))
        case let .over(under, page)?:
            shell.select(under)
            shell.push(page)
        case let .channel(name)?: if let channel = me.channels.first(where: { $0.name == name }) { shell.select(.channel(channel.id)) }
        case let .newThread(name)?:
            let channel = name.flatMap { name in me.channels.first { $0.name == name }?.id }
            shell.select(.newThread(channel: channel))
        case let .agent(id)?:
            shell.select(.agents)
            shell.push(.agent(id))
        case let .pages(under, pages)?:
            shell.select(under)
            for page in pages { shell.push(page) }
        case nil: break
        }
        if launch.drawer { shell.openDrawer() }
        if let words = launch.toast { shell.toasts.show(words, action: launch.toastAction, perform: launch.toastAction.map { _ in {} }) }
        notices.shellReady()
        reportViewedThread()
    }
}

/// The API of a person signed in whose session the vault cannot give up: each call fails for `refusal`, as not sent while the
/// Keychain is locked, else refused in its words.
struct Unsent: Transport {
    let failure: SailError

    init(failure: SailError) {
        self.failure = failure
    }

    init(refusal: AccountRefusal, device: Device) {
        let sentence = refusal.sentence(on: device)
        failure = refusal.reason == .keychainLocked
            ? .unsendable(sentence)
            : .refused(Refusal(code: .unknown("keychain"), message: sentence, action: refusal.remedy(on: device)))
    }

    func send(_: HTTPRequest) async throws(SailError) -> HTTPResponse {
        throw failure
    }

    func open(_: HTTPRequest) async throws(SailError) -> HTTPStream {
        throw failure
    }
}
