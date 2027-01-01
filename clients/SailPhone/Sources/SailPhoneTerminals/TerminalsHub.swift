import Foundation
import Observation
import SailAPI
import SailChat
import SailPanels
import SailPhoneSession
import SailSession
import SailSurface
import SailTerminal
import SailTouchChat

/// The phone's Terminals, held for as long as someone is signed in: the Cloud list as the Mac lists it (``CloudTerminalsModel``), the
/// sessions the person opened kept attached and warm, and the count of those that want them, which the drawer shows wherever the
/// person is. It lives above the Terminals screen, so the count and the sessions outlast a visit.
///
/// **Warm sessions.** A session opened stays attached when the person goes back to the list or to another place, so returning to it is
/// at once. At most ``keptCap`` are held (the one shown and the three most recently shown before it: each holds a screen and 10 MB of
/// history, which a phone's memory cannot hold many of, where the Mac holds six); past that the least recent is detached, its session
/// living on at the host, and attached again as it is next opened. A session shown is never let go. The app leaving the front parks
/// them (the host then counts them not shown, and starts to tell what they ask) and, if it stays away for ``backgroundKeep``, lets
/// every one go, since iOS would end their connections anyway; a memory warning lets go every one not shown. Signing out ends them all.
@MainActor @Observable
public final class TerminalsHub {
    /// The most sessions held attached, the one shown among them.
    public static let keptCap = 4
    /// How long the app may stay in the background before its sessions are let go.
    public static let backgroundKeep = Duration.seconds(45)

    public let list = CloudTerminalsModel()
    /// By row id, where a session the person opened stands; none for one not opened (or let go).
    public internal(set) var entries: [String: TerminalOpening] = [:]
    /// The row whose terminal is shown, if any: the one session the hub holds shown, by what its page asked (``show(_:to:)``), not
    /// where the person is, which the shell's path says.
    public internal(set) var selected: String?
    /// The terminals the hub found over (closed, or gone from the host when asked to try again): their page goes back by itself.
    public internal(set) var over: Set<String> = []
    /// The thread a new session is being started in.
    public private(set) var creating: String?
    /// Why a new session could not be started, said until taken in.
    public var creationFailure: String?
    /// Which terminals the person is closing now.
    public internal(set) var closing: Set<String> = []
    /// By row id, where the connection of a session held stands, as its own events said last.
    var phases: [String: SessionPhase] = [:]
    /// By where it was asked (a harness, and a thread or People and agents), a sign-in on its way, refused or not answered
    /// (``AgentSignIns``).
    public internal(set) var signInAsks: [SignInPlace: SignInStanding] = [:]
    /// By harness, the one sign-in open now: what every place that offers that harness's sign-in returns to.
    public internal(set) var signIns: [String: SignInTerminal] = [:]
    /// By row id, a sign-in whose connection was lost, its page saying so and offering a sign-in afresh.
    public internal(set) var lostSignIns: [String: SignInTerminal] = [:]
    /// By row id, every sign-in held, open, lost or ended while its page still shows it: what its page is called.
    var signInRows: [String: SignInTerminal] = [:]
    /// Counts the people this hub held sessions for: an answer to a sign-in asked before the last sign-out is dropped.
    var signInGeneration = 0
    /// The time the system grants to finish while the app is away, held while a sign-in is open (``BackgroundHolds``).
    var held: Int?
    /// Shows terminal `id` where the person's terminals are: the shell's, set by whoever composes the app.
    @ObservationIgnored public var showsTerminal: @MainActor (String) -> Void = { _ in }

    /// By row id, the terminals into templates being edited, what is waiting on one asked for, and the presses no ticket has spent.
    @ObservationIgnored var templates: [String: TemplateTerminal] = [:]
    @ObservationIgnored var templateWaits: [String: TemplateWait] = [:]
    @ObservationIgnored var templatePresses: Set<String> = []
    /// The rows whose session on its way the person pressed for.
    @ObservationIgnored var pressedOpenings: Set<String> = []
    /// The New workspace page open now, if any.
    @ObservationIgnored let workspaces = NewWorkspaceOpenings()
    @ObservationIgnored let links: any TerminalLinks
    @ObservationIgnored let reach: @MainActor () -> Reach?
    @ObservationIgnored let holds: any BackgroundHolds
    @ObservationIgnored private let onWanting: @MainActor (Int) -> Void
    @ObservationIgnored private let awayFor: Duration
    @ObservationIgnored var viewers: [String: Set<UUID>] = [:]
    @ObservationIgnored private var bound: PhoneSession?
    @ObservationIgnored private var subscription: Subscription?
    /// By row id, the one attach under way: each open has its own token, and only the current one may write what it found, so a
    /// cancelled one that answers late cannot spoil the open that replaced it.
    @ObservationIgnored var openings: [String: (token: Int, task: Task<Void, Never>)] = [:]
    @ObservationIgnored var issued = 0
    @ObservationIgnored private var away: Task<Void, Never>?
    @ObservationIgnored private var watches: [any NSObjectProtocol] = []
    @ObservationIgnored lazy var kept = RecentlyKept<String, KeptTerminal>(
        cap: Self.keptCap, keeps: { [weak self] in self?.selected == $0.id || self?.signIn(of: $0.id) != nil }, letGo: { [weak self] id, terminal in self?.letGo(id, terminal) }
    )

    /// A hub opening sessions through `links`, as `reach` says who is signed in; `onWanting` is told how many terminals want the person
    /// each time that changes.
    public init(
        links: any TerminalLinks, reach: @escaping @MainActor () -> Reach?, awayFor: Duration = TerminalsHub.backgroundKeep,
        holds: any BackgroundHolds = ApplicationHolds(), onWanting: @escaping @MainActor (Int) -> Void = { _ in }
    ) {
        self.links = links
        self.holds = holds
        self.reach = reach
        self.awayFor = awayFor
        self.onWanting = onWanting
        list.reach = { [weak self] in self?.reach()?.client }
        list.onChange = { [weak self] in self?.listed() }
        list.heldHere = { [weak self] thread, session in self?.kept[CloudTerminalsModel.id(thread: thread, session: session)]?.link.phase == .attached }
    }

    // MARK: Whose

    /// The feed of the person signed in now, nil when no one is: the list is read for it and again as the store tells a sandbox or
    /// its terminal sessions changed; another feed (another person, a new sign-in) ends every session held.
    public func bind(_ session: PhoneSession?) {
        guard session !== bound else { return }
        subscription?.cancel()
        subscription = nil
        if let bound {
            endAll()
            workspaces.letGo(of: bound)
        }
        bound = session
        guard let session else {
            list.refresh()
            onWanting(0)
            return
        }
        list.channelName = { [weak session] id in session?.store.me?.channels.first { $0.id == id }?.name }
        subscription = session.subscribe(to: CloudTerminalsModel.kinds.union([.me, .agents])) { [weak self, weak session] changed in
            self?.list.told(changed)
            if changed.contains(.agents), let agents = session?.store.companyAgents?.list { self?.signedIn(agents) }
        }
        list.refresh()
    }

    /// Whether the list has been read: before it, a terminal asked for by its id is not judged ended.
    public var isListed: Bool {
        if case .listed = list.state { true } else { false }
    }

    /// Whether the person may start a workspace of their own: they may write, as their sign-in says.
    var createsWorkspaces: Bool {
        let standing = list.standing()
        return standing.writes && standing.unread == nil
    }

    /// Whether they may start a terminal: the same, where a sandbox runs to have it in.
    var startsTerminals: Bool {
        createsWorkspaces && !list.computers.isEmpty
    }

    /// Why what they may do could not be read, said where it is withheld for that.
    var standingUnread: String? {
        list.standing().unreadSaid
    }

    // MARK: Opening

    /// Row `id` chosen: its terminal shown, the session attached where this app does not hold it, and what it asked of the person
    /// taken as seen.
    public func open(_ id: String) {
        if selected != id, let before = selected { kept[before]?.link.setShown(false) }
        selected = id
        list.markSeen(id)
        if let held = kept[id] {
            kept.use(id, held)
            held.link.setShown(true)
            entries[id] = .held
            return
        }
        guard openings[id] == nil, signInRows[id] == nil, let signed = reach() else { return }
        if templates[id] != nil { return attachTemplate(id, pressed: false) }
        // Until the list is read there is no knowing a session is over: it is asked for again once the list is here.
        guard let row = list.row(id) else {
            if isListed { entries[id] = .failed(Self.ended) }
            return
        }
        entries[id] = .connecting
        issued += 1
        let token = issued
        openings[id] = (token, Task { [weak self, links] in
            let made: Result<any SessionLink, SailError>
            do throws(SailError) {
                made = .success(try await links.attach(thread: row.thread, session: row.session, reach: signed))
            } catch {
                made = .failure(error)
            }
            self?.attached(made, id: id, thread: row.thread, session: row.session, token: token)
        })
    }

    private func attached(_ made: Result<any SessionLink, SailError>, id: String, thread: String, session: String, token: Int) {
        let current = openings[id]?.token == token
        if current { openings[id] = nil }
        switch made {
        case let .success(link):
            guard current, entries[id] == .connecting else { return link.detach() }
            let link = observe(link, id: id)
            let terminal = KeptTerminal(id: id, thread: thread, session: session, link: link)
            kept.use(id, terminal)
            entries[id] = .held
            link.setShown(selected == id)
            link.start()
            list.heldChanged()
        case let .failure(error):
            guard current, entries[id] == .connecting else { return }
            entries[id] = .failed(Self.words(error))
            if case let .refused(refusal) = error, refusal.code == .known(.notFound) { list.refresh() }
        }
    }

    /// A new shell started in thread `thread`'s sandbox; `shown` is told its row's id once it is started and held, parked: the page
    /// that shows it asks for it shown, so a session started while the person is on another tab is not shown on a tab they cannot see.
    /// Why it could not be is told `refused`, by a page that says it itself, else said by the list (``creationFailure``).
    public func startSession(in thread: String, shown: (@MainActor (String) -> Void)? = nil, refused: (@MainActor (String) -> Void)? = nil) {
        guard creating == nil, let signed = reach() else { return }
        creating = thread
        Task { [weak self, links] in
            let made: Result<(session: String, link: any SessionLink), SailError>
            do throws(SailError) {
                made = .success(try await links.open(thread: thread, reach: signed))
            } catch {
                made = .failure(error)
            }
            self?.opened(made, thread: thread, shown: shown, refused: refused)
        }
    }

    private func opened(
        _ made: Result<(session: String, link: any SessionLink), SailError>, thread: String, shown: (@MainActor (String) -> Void)?, refused: (@MainActor (String) -> Void)?
    ) {
        let wanted = creating == thread
        creating = nil
        switch made {
        case let .success(made):
            guard wanted else { return made.link.detach() }
            let id = CloudTerminalsModel.id(thread: thread, session: made.session)
            kept.use(id, KeptTerminal(id: id, thread: thread, session: made.session, link: observe(made.link, id: id)))
            entries[id] = .held
            made.link.start()
            list.heldChanged()
            list.refresh()
            shown?(id)
        case let .failure(error):
            if let refused { refused(Self.words(error)) } else { creationFailure = Self.words(error) }
        }
    }

    /// `act` asked of thread `thread`'s sandbox, where the list offers it.
    func ask(_ act: CloudTerminalsModel.Act, of thread: String) {
        switch act {
        case .start: list.start(thread: thread)
        case .keep: list.keep(thread: thread)
        case .stopKeeping: list.stopKeeping(thread: thread)
        }
    }

    /// A page shows terminal `id`: it is opened, shown. A session is shown while any page shows it, so a page made to replace another
    /// (a width changed) is not undone by the old one going.
    public func show(_ id: String, to viewer: UUID) {
        viewers[id, default: []].insert(viewer)
        open(id)
    }

    /// The page `viewer` no longer shows terminal `id`: parked once no page does.
    public func hide(_ id: String, from viewer: UUID) {
        viewers[id]?.remove(viewer)
        if let rest = viewers[id], !rest.isEmpty { return }
        viewers[id] = nil
        if selected == id { leave() }
        leftSignIn(id)
    }

    /// A page that shows terminal `id` asks for its session again where the hub let it go (a memory warning, a long absence): only a page
    /// that shows it is heard, so a session let go behind a tab nobody is looking at stays let go until its page is on top again.
    public func resume(_ id: String) {
        guard viewers[id]?.isEmpty == false, entries[id] == nil else { return }
        open(id)
    }

    /// The terminal shown is left, as Back does on a phone: its session stays attached, parked.
    func leave() {
        guard let id = selected else { return }
        kept[id]?.link.setShown(false)
        selected = nil
    }

    /// Try again on terminal `id`: a connection that gave up tries at once; one that ended or failed to open is opened anew, which asks
    /// the server for a ticket again.
    public func retry(_ id: String) {
        if templates[id] != nil { templatePresses.insert(id) }
        if let held = kept[id], case .parked = held.link.phase {
            held.link.reconnectNow()
            return
        }
        if let held = kept.forget(id) { held.link.detach() }
        phases[id] = nil
        entries[id] = nil
        openings[id]?.task.cancel()
        openings[id] = nil
        if templates[id] != nil { return attachTemplate(id, pressed: true) }
        // A session the list no longer has is over: there is nothing to try again, so the person is taken back to the list.
        guard list.row(id) != nil else {
            if selected == id { selected = nil }
            over.insert(id)
            list.refresh()
            return
        }
        open(id)
    }

    // MARK: What the screen needs

    /// What the screen says of terminal `id`: its own steps (reaching it, why it could not be), else the connection's.
    public func phase(of id: String) -> TerminalLife {
        // A lost sign-in's page says so itself, with a sign-in afresh (``SignInLost``), in place of the connection's card.
        if lostSignIns[id] != nil { return .closed }
        return switch entries[id] {
        case .failed(let why)?: .failed(why)
        case .connecting?, nil: .connecting
        case .held?: kept[id].map { TerminalLife(phases[id] ?? $0.link.phase) } ?? .connecting
        }
    }

    /// The link of terminal `id` once held.
    public func link(of id: String) -> (any SessionLink)? {
        kept[id]?.link
    }

    /// Whether the screen of terminal `id` shows yet, once its session is held: the screen covers it until it does.
    public func firstShow(of id: String) -> FirstShowGate? {
        kept[id]?.firstShow
    }

    /// The sandbox terminal `id` runs on, as its row's group names it.
    public func computer(of id: String) -> String? {
        if templates[id] != nil { return NamedTemplateWords.theTemplate }
        return list.groups.first { $0.rows.contains { $0.id == id } }?.title
    }

    /// What a terminal's header says: a sign-in's name, its row's title, else a shell.
    public func title(of id: String) -> String {
        templateTitle(id) ?? signInRows[id].map { SignInWords.terminal($0.named) } ?? list.row(id)?.title ?? "Shell"
    }

    /// `link` read for its events as long as it is held: each is `heard`, so the phase is kept for the screen to read.
    func observe(_ link: any SessionLink, id: String) -> any SessionLink {
        phases[id] = link.phase
        return ObservedLink(link) { [weak self] event in self?.heard(event, from: id) }
    }

    /// The session of terminal `id` said something: the program in front and its folder go to its row; its end reads the
    /// list again.
    public func heard(_ event: SessionEvent, from id: String) {
        guard let held = kept[id] else { return }
        held.firstShow.heard(event)
        switch event {
        case let .phase(phase):
            phases[id] = phase
            if case .ended = phase { list.refresh() }
            heardSignIn(phase, id: id)
            list.heldChanged()
        case let .program(argv0, argv1): list.ran(argv0, argv1, thread: held.thread, session: held.session)
        case let .cwd(path): list.cwd(path, thread: held.thread, session: held.session)
        default: break
        }
    }

    // MARK: Closing

    /// Terminal `id` ended at its host, where it is: the one held ends on its own connection, one not held is attached to for it. Gone
    /// from the list once the host says it ended or had; else it stays, and why is said.
    public func close(_ id: String) async -> CloseResult {
        if signInRows[id] != nil { return await endSignIn(id) }
        guard let row = list.row(id) else { return .closed }
        closing.insert(id)
        defer { closing.remove(id) }
        let link: any SessionLink
        // A link made only to end the session is let go whatever the end came to.
        var temporary: (any SessionLink)?
        defer { temporary?.detach() }
        if let held = kept[id] {
            link = held.link
        } else {
            guard let signed = reach() else { return .unconfirmed(EndOutcome.mayStillRun(["This terminal"], ["Sign in again to close it."])) }
            do throws(SailError) {
                link = try await links.attach(thread: row.thread, session: row.session, reach: signed)
                temporary = link
            } catch {
                if case let .refused(refusal) = error, refusal.code == .known(.notFound) {
                    list.ended(id)
                    return .closed
                }
                return .unconfirmed(EndOutcome.mayStillRun(["This terminal"], [Self.words(error)]))
            }
        }
        let outcome = await link.endAtHost()
        guard outcome.closesTab else {
            guard case let .unconfirmed(why) = outcome else { return .closed }
            return .unconfirmed(EndOutcome.mayStillRun(["This terminal"], why))
        }
        if let held = kept.forget(id) { held.link.detach() }
        phases[id] = nil
        entries[id] = nil
        if selected == id { selected = nil }
        over.insert(id)
        list.ended(id)
        return .closed
    }

    // MARK: The app

    /// The app left the front: every session held is parked, and let go if the app stays away; but a sign-in open is kept, and held
    /// alive for as long as the system grants (``holdWhileAway()``), since signing in is what takes the person away (to a browser, for
    /// a code).
    public func appLeftTheFront() {
        for (_, held) in kept.all { held.link.setShown(false) }
        holdWhileAway()
        away?.cancel()
        away = Task { [weak self] in
            try? await Task.sleep(for: self?.awayFor ?? Self.backgroundKeep)
            guard !Task.isCancelled else { return }
            self?.releaseAll()
        }
    }

    /// The app is back in front: what it holds finds out whether its connection survived, the one shown is shown again, and the list
    /// is read, for what changed while it was away.
    public func appCameBack() {
        away?.cancel()
        away = nil
        letGoOfHold()
        for (_, held) in kept.all { held.link.reconnectNow() }
        if let id = selected { kept[id]?.link.setShown(true) }
        list.refresh()
    }

    /// The system warned that memory is short: every session held and not shown is let go.
    public func memoryIsShort() {
        kept.relieve()
    }

    /// Every session held let go, the one shown too (its screen opens it again); but not a sign-in open, which no ticket reaches again.
    private func releaseAll() {
        for (id, held) in kept.removeAll() {
            if signIn(of: id) != nil {
                kept.use(id, held)
                continue
            }
            held.link.detach()
            phases[id] = nil
            entries[id] = nil
        }
        for opening in openings.values { opening.task.cancel() }
        openings = [:]
        for (id, state) in entries where state == .connecting { entries[id] = nil }
        letGoTemplateWaits(saying: Self.letGoWhileAway)
        list.heldChanged()
    }

    func endAll() {
        // Signed out, there is nothing to say to whoever waited.
        letGoTemplateWaits(saying: nil)
        releaseAll()
        selected = nil
        creating = nil
        entries = [:]
        over = []
        viewers = [:]
        for (_, open) in signIns { kept.forget(open.id)?.link.detach() }
        signIns = [:]
        lostSignIns = [:]
        signInRows = [:]
        signInAsks = [:]
        signInGeneration += 1
        templates = [:]
        pressedOpenings = []
        letGoOfHold()
    }

    private func letGo(_ id: String, _ held: KeptTerminal) {
        held.link.detach()
        phases[id] = nil
        entries[id] = nil
        list.heldChanged()
    }

    /// The list was drawn: the count the drawer shows, and the sandboxes' state the connections wait on.
    private func listed() {
        onWanting(list.wanting)
        let running = Set(list.computers.map(\.id))
        for thread in links.computers(running: running) {
            for (_, held) in kept.all where held.thread == thread { held.link.reconnectNow() }
        }
    }

    /// Listens to the app's coming and going and to the system's memory warnings, from now on.
    public func listenToApplication() {
        guard watches.isEmpty else { return }
        let centre = NotificationCenter.default
        let pairs: [(Notification.Name, @MainActor (TerminalsHub) -> Void)] = [
            (Self.backgrounded, { $0.appLeftTheFront() }), (Self.foregrounded, { $0.appCameBack() }), (Self.memoryWarning, { $0.memoryIsShort() }),
        ]
        for (name, act) in pairs {
            watches.append(centre.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if let self { act(self) } }
            })
        }
    }

    /// What the server or the network said, in a sentence.
    static let ended = "This session ended."

    static func words(_ error: SailError) -> String {
        if case let .refused(refusal) = error, refusal.code == .known(.notFound) { return ended }
        return ChatWords.refusal(error) ?? error.description
    }

    isolated deinit {
        watches.forEach(NotificationCenter.default.removeObserver)
    }
}
