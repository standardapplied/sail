import AppKit
import SailAPI
import SailControls
import SailFiles
import SailLook
import SailRenderer
import SailSurface
import SailTerminal
import SailTerminalView
import SailTerminalWire
import SailVT

/// One pane: one terminal view drawing one session, made and attached once, on this Mac's host (a terminal of the Terminals
/// place) or in a workspace on the runner (a thread's computer, a template's build); only where the session goes and what the
/// banner says differ.
/// The terminal takes the look's palette as the look changes, while it runs.
@MainActor
public final class TerminalPane: NSView {
    /// How the pane comes to its session: opening a new one, attaching as the person asked now
    /// (taking the keyboard from their other client), or resuming one without being asked (a
    /// restore, a sign-in coming back), which never takes it from their other live client.
    public enum Start: Equatable, Sendable {
        case open
        case attach
        case resume
    }

    /// How long an end goes unsaid: a host that answers within it closes the pane as at once, as
    /// Ghostty's close does; one slower says the pane is ending.
    public static let endingSaidAfter = Duration.seconds(Look.Timing.endingSaid)

    public let name: String
    public let terminal: TerminalView
    public let host: LocalHost
    public let place: Place
    public let opened = ContinuousClock.now
    public private(set) var session: TerminalSession?
    /// What it answers to, every hook at once, set by whatever shows it (``wire(_:)``): none is left at nothing by a route that
    /// forgot one.
    private(set) var wiring = PaneWiring.none
    /// What its session said, told its owner.
    var onEvent: @MainActor (TerminalPane, SessionEvent) -> Void {
        wiring.onEvent
    }
    /// Who hears what its program asks of the person (a bell, a notification, what it says of its work), and the name its terminal
    /// is listed under (``TerminalAlerts/follow(_:as:)``): set once by what makes it and kept whatever shows it or parks it after,
    /// unlike its wiring, so a terminal out of sight is heard as one in sight is. A pane no one hears (a template's) bounces the
    /// Dock icon once for a bell while the app is not in front.
    var attention: (terminal: String, alerts: TerminalAlerts)?
    /// Asked to sign in again, its Sign In pressed where its sign-in lapsed.
    var onSignIn: @MainActor () -> Void {
        wiring.onSignIn
    }
    /// Asked to close the pane, its session already over: Close on an ended or gone runner terminal.
    var onClose: @MainActor (TerminalPane) -> Void {
        wiring.onClose
    }
    /// Asked to open the ended session again, as Open Again says.
    var onOpenAgain: @MainActor (TerminalPane) -> Void {
        wiring.onOpenAgain
    }
    /// Files dropped or pasted here are to be uploaded into its session: its owner's drops take them.
    var onDrop: @MainActor (DropRequest) -> Void {
        wiring.onDrop
    }
    /// A drop or a paste of files that is not sent, in words: told where its wiring says, else said in its own card.
    func onRefused(_ words: String) {
        guard let told = wiring.onRefused else { return _ = tell(words) }
        told(words)
    }
    /// How many items its session's drops folder was sent, so the next ones are numbered on.
    var taken = 0
    let dropEdge = DropEdge()
    /// How many times the session attached: more than once, it lost its connection and got it back.
    public private(set) var attaches = 0
    /// Whether the session was ever attached: a pane refused before then holds none.
    public var attachedOnce: Bool {
        attaches > 0
    }
    /// The end under way, nil once it answered.
    private var ending: Task<EndOutcome, Never>?
    /// Waits out ``endingSaidAfter``; a test holds it.
    var nap: @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    /// Whether the last end of this session was not confirmed: it may still be running.
    public private(set) var unended = false

    var look: Look {
        didSet { paint() }
    }

    private var start: Start
    private let door: Door
    /// The runner's tickets, which also list a workspace's sessions; nil on this Mac.
    private let tickets: (any TicketSource)?
    /// The person the pane's runner session is reached as, empty when no one is named.
    let person: String
    /// How its session waits between reconnects; a test or a drive holds it.
    private let reconnectWait: @Sendable (Duration) async throws -> Void
    private(set) var keyboard = Keyboard(on: .mac)
    /// Whether what the keyboard does is said now (``KeyboardWords``).
    private var keyboardWords = KeyboardWords()
    /// The keyboard's words the banner shows now, nil while it shows none of them.
    private var keyboardShown: String?
    /// A key typed while the keyboard is elsewhere was refused, and said: once until it moves again.
    private var refusedSaid = false
    /// Says a refused key: the system's alert sound, as a Mac says a key that goes nowhere.
    package var beep: @MainActor () -> Void = { NSSound.beep() }
    private let banner: Card
    /// The sentence ``tell(_:)`` last showed.
    private var told: String?
    /// How many sentences were told: each hides only itself, never one told after it.
    private var tellings = 0
    /// How a told sentence waits out its ten seconds: a test's to hold.
    var toldWait: @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    private let latency = NSTextField(labelWithString: "")
    private var latencyTimer: Timer?
    /// The terminal's ground, over its screen until the screen first shows (``FirstShow``), its loader drawn in it: what a first
    /// attach draws meanwhile, its replay of bytes written at other sizes among it, is never seen.
    private let cover = TerminalCover()
    /// Its own ground over its last screen while its session reconnects (``Look/reconnectDim``), never hit.
    private let lostWash = GroundWash()
    /// Its own ground over it while it is a split without the focus (``Look/splitWash``), taking the first click to focus it.
    private let splitWash = GroundWash()
    private var firstShow = FirstShow()
    /// How many first attaches it began: a wait of an earlier one does nothing.
    private var firsts = 0
    /// The loader's waits under way, cancelled as the screen shows.
    private var loaderWaits: Task<Void, Never>?
    /// When the first attach began, and how long it took its screen to show: what the drive reads of a fast attach.
    private var concealed = ContinuousClock.now
    package private(set) var revealedAfter: Duration?
    /// A lost connection under way, said once ``Look/Timing/skeletonDelay`` passed; how many it began, so a wait of an earlier
    /// one does nothing.
    private var losing = false
    private var losses = 0
    private let fonts: TerminalFonts
    /// How the first show's waits wait: a test's clock.
    var showWait: @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    /// Output reached its screen, after the pane's own look at it: what else follows its output (this Mac's folder watch).
    var onOutput: @MainActor () -> Void = {}

    /// Whether it is one of a split's terminals without the focus: washed with its own ground (``Look/splitWash``), the wash fading
    /// in and out over ``Look/Timing/fade``, never a flare. A click on it only focuses it, its program getting none; a right-click
    /// focuses it and offers its menu; the wheel still scrolls it; a drop still lands in it.
    package var dimmed = false {
        didSet {
            guard dimmed != oldValue else { return }
            splitWash.show(dimmed, fading: !isHiddenOrHasHiddenAncestor)
        }
    }

    /// Whether its screen shows: false from a first attach until its screen first shows, its ground and loader in its place; true
    /// from the frame the cover begins to fade from.
    package var screenShown: Bool {
        !cover.covers
    }

    /// The loader's lines over the screen now: none before ``Look/Timing/skeletonDelay`` or once the screen shows.
    package var loaderSays: [String] {
        cover.covers && !cover.hushed ? cover.loader.lines : []
    }

    /// Whether the loader said anything in the last first attach; whether its cursor and dots move now; and whether they move
    /// as they should: while it says a line, unless motion is reduced or the pane is not seen in a window on screen.
    package var loader: (said: Bool, moving: Bool, movesAsItShould: Bool) {
        let should = !loaderSays.isEmpty && TypedDots.mayRun(in: cover, motion: .shared)
        return (cover.loader.said, cover.typing, cover.typing == should)
    }

    /// Whether its last screen is washed with its ground while it reconnects.
    package var lostWashed: Bool {
        lostWash.washing
    }

    /// What shows it now answers for it from now on, every hook at once: its session's events, Sign In, Close and Open Again on an
    /// ended session, files dropped or pasted, its context menu, and a ⌘-click on a path in it.
    func wire(_ wiring: PaneWiring) {
        self.wiring = wiring
        terminal.contextMenu = wiring.menu
        guard wiring.openPath != nil else {
            terminal.linkIn = { _, _ in nil }
            return
        }
        terminal.linkIn = { text, column in TerminalPath.find(in: text, at: column)?.range }
        terminal.onLink = { [weak self] text, column in
            guard let self, let found = TerminalPath.find(in: text, at: column) else { return }
            self.wiring.openPath?(found, self)
        }
    }

    init(
        _ pane: Pane, start: Start, host: LocalHost, runner: (any TicketSource)?, person: String, fonts: TerminalFonts, points: Double,
        mono: LabelFont? = nil, look: Look, reconnectWait: @escaping @Sendable (Duration) async throws -> Void = Door.wallClock
    ) throws(ShellError) {
        self.reconnectWait = reconnectWait
        name = pane.session
        place = pane.place
        self.start = start
        self.host = host
        self.person = person
        tickets = pane.place.onRunner ? runner : nil
        if pane.place.onRunner {
            guard let runner else { throw .host("Sign in to open a terminal in a workspace.") }
            door = .runner(runner)
        } else {
            door = .local(host.address)
        }
        self.look = look
        self.fonts = fonts
        do {
            terminal = try TerminalView(fonts: fonts, points: points)
        } catch {
            throw .resources("the terminal cannot start: \(error)")
        }
        banner = Card(look: look, mono: mono)
        super.init(frame: NSRect(x: 0, y: 0, width: 640, height: 400))
        compose()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    /// Opens or attaches the session at the grid the pane's frame holds; once.
    func begin() {
        guard session == nil else { return }
        let metrics = terminal.metrics
        let grid = metrics.grid(fitting: PixelSize(
            width: Int(Double(bounds.width) * metrics.scale), height: Int(Double(bounds.height) * metrics.scale)
        ))
        let screen: Screen
        do {
            screen = try Screen(size: grid, scrollbackBytes: TerminalSession.historyBytes, palette: look.palette)
        } catch {
            banner.show(Said.sentence("the terminal screen could not be made: \(error)"), tone: .error)
            return
        }
        let size = TerminalSize(columns: Int32(grid.columns), rows: Int32(grid.rows))
        let next = switch start {
        case .open:
            TerminalSession(open: place.sessionCreate(session: name, size: size), door: door, screen: screen, wait: reconnectWait)
        case .attach:
            TerminalSession(attach: name, write: true, door: door, screen: screen, wait: reconnectWait)
        case .resume:
            TerminalSession(attach: name, write: true, takes: false, door: door, screen: screen, wait: reconnectWait)
        }
        session = next
        if place.onRunner { next.setShown(!isHiddenOrHasHiddenAncestor) }
        if isHiddenOrHasHiddenAncestor { keyboardWords.hidden(yours: false) }
        conceal()
        terminal.onEvent = { [weak self] event in self?.handle(event) }
        terminal.recolour(look.palette)
        terminal.attach(next)
        next.start()
    }

    /// Ends the session at its host, then this client's part, on a connection of its own through
    /// the pane's door, the host's answer awaited (a runner's ends a session only for a connection
    /// that holds the write token, and says when it will not), within `limit` in all, a session the
    /// host is still making waited for first (``TerminalSession/end(within:)``); the task answers
    /// what the end came to, nil when nothing is left to end. An end under way is the one answered,
    /// never a second. An attached pane's end is no different: a Kill written to its connection and
    /// not answered could be lost, leaving the session running with no pane.
    @discardableResult
    func end(within limit: Duration = Door.endLimit) -> Task<EndOutcome, Never>? {
        if let ending { return ending }
        guard let session else { return nil }
        if case .ended = session.state.phase, !unended {
            detach()
            return nil
        }
        if unended { banner.hide() }
        let task = Task { [weak self] () -> EndOutcome in
            let outcome = await session.end(within: limit)
            self?.detach()
            self?.ending = nil
            if case .unconfirmed = outcome { self?.unended = true } else { self?.unended = false }
            return outcome
        }
        ending = task
        return task
    }

    /// Whether an end is under way.
    var isEnding: Bool {
        ending != nil
    }

    /// The pane stays while its session is ended, saying so once ``endingSaidAfter`` has passed
    /// with the end still under way.
    @discardableResult
    func showEnding() -> Task<Void, Never> {
        Task { [weak self] in
            await self?.nap(Self.endingSaidAfter)
            guard let self, isEnding else { return }
            banner.show(place.onRunner ? "Ending this terminal on the runner…" : "Ending this terminal…", working: true)
        }
    }

    /// The host did not confirm the end, said why: the pane stays, offering to end it again, or to
    /// close it anyway, which leaves the session to run on.
    func showUnended(_ why: [String], endAgain: @escaping @MainActor () -> Void, closeAnyway: @escaping @MainActor () -> Void) {
        banner.show(
            EndOutcome.mayStillRun(["This terminal"], why, onThisMac: !place.onRunner) + " \(TerminalsWords.closeAnyway) leaves it there.", tone: .warning,
            button: TerminalsWords.endAgain, handler: { MainActor.assumeIsolated { endAgain() } }, second: TerminalsWords.closeAnyway,
            secondHandler: { MainActor.assumeIsolated { closeAnyway() } }
        )
    }

    /// A new session in the same workspace, on a new ticket, the ended one's screen let go: Open
    /// Again on a runner terminal, and Open a New One on one that came back ended.
    func openAgain() {
        session?.close()
        session = nil
        start = .open
        begin()
    }

    /// Its session ended for want of a sign-in, and the person signed in again: it attaches again
    /// on a new ticket where the host may hold it, as a sign-in coming back does, and opens as
    /// first asked where the host never made it.
    func signedInAgain() {
        guard let session, case .ended(.signIn) = session.state.phase else { return }
        if session.atHost != .none { start = .resume }
        attachAgain()
    }

    /// Reconnect Now, Try Again, or the Mac woke or its network reaches somewhere again: a session
    /// waiting to try again tries now, one that stopped trying starts again, and one attached
    /// proves its connection, which shows nothing while it holds (``TerminalSession/reconnectNow()``).
    /// Asked off the main thread, as proving a connection writes to it.
    func reconnect() {
        guard let session else { return }
        DispatchQueue.global(qos: .userInitiated).async { session.reconnectNow() }
    }

    /// Out of sight, a runner's session is parked at its host (SAILPT10 `Presence`): it keeps its output coming but holds off no
    /// idle stop and is open on none of the person's other devices; back in sight, it is shown again.
    override public func viewDidHide() {
        super.viewDidHide()
        tellShown()
    }

    override public func viewDidUnhide() {
        super.viewDidUnhide()
        tellShown()
        attention?.alerts.lookSoon()
    }

    /// In a window: where the person is looking at it now, it wants them no longer.
    override public func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        attention?.alerts.lookSoon()
    }

    private func tellShown() {
        guard place.onRunner else { return }
        let shown = !isHiddenOrHasHiddenAncestor
        if shown { keyboardWords.shown(elsewhere: keyboard.elsewhere != nil) } else { keyboardWords.hidden(yours: keyboard.yours) }
        if session?.state.phase == .attached, banner.isHidden || banner.shown == keyboardShown { sayKeyboard() }
        if shown, keyboardWords.awaiting { settleKeyboard() }
        session?.setShown(shown)
    }

    /// Ends this client's part only; the session lives on at the host. Nothing it planned for while hidden runs after, and what its
    /// program asked of the person is forgotten: nothing hears it from here on.
    func detach() {
        if let attention { attention.alerts.forget(attention.terminal) }
        session?.close()
        latencyTimer?.invalidate()
        terminal.whileHidden.end()
    }

    /// Whether ending the session may end a program the person is running: false only while the
    /// attached cursor is on the shell's prompt, as the shell marked it (OSC 133), or the session is
    /// over. A session not attached cannot say, so it may.
    package var mayEndAProgram: Bool {
        guard let session else { return false }
        switch session.state.phase {
        case .ended: return false
        case .attached: return !session.screen.cursorAtPrompt
        default: return true
        }
    }

    @objc public func toggleLatency(_: Any?) {
        if latencyTimer == nil {
            latency.isHidden = false
            inkLatency()
            updateLatency()
            latencyTimer = Timer.scheduledTimer(withTimeInterval: Look.Timing.latency, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateLatency() }
            }
        } else {
            latencyTimer?.invalidate()
            latencyTimer = nil
            latency.isHidden = true
        }
    }

    /// What the banner says now (nil when hidden) and the buttons it offers: what a test or the
    /// drive reads.
    public var status: (says: String?, offers: [String]) {
        (banner.shown, banner.offers)
    }

    /// Presses the banner's button titled `title`, as a click does; false when none is so titled.
    public func press(_ title: String) -> Bool {
        banner.press(title)
    }

    /// The latency overlay's lines, every one shown.
    public static let latencyLines = 4

    /// What the latency overlay says now, nil when it is hidden.
    public var latencyShown: String? {
        latency.isHidden ? nil : latency.stringValue
    }

    /// Try again on a parked pane, and at once on one that this Mac's host of another version
    /// refused: the host made to serve, saying what that did (another copy's terminals closing),
    /// then the session reconnected, or opened again where it ended; what stops it is said, with
    /// Try again again.
    private func tryAgain() async {
        do {
            try await host.ensureServing { [weak self] sentence in await self?.say(sentence) }
        } catch {
            return banner.show(Said.sentence("\(error)"), command: error.command, tone: .error, button: Said.tryAgain) { [weak self] in
                Task { await self?.tryAgain() }
            }
        }
        if case .ended = session?.state.phase { onOpenAgain(self) } else { reconnect() }
    }

    private func say(_ sentence: String) {
        banner.show(sentence)
    }

    /// `sentence` in the terminal's own card for ten seconds, as a ⌘-click on a path that is not
    /// there says; false, nothing shown, while the card says something of the session's own.
    func tell(_ sentence: String) -> Bool {
        guard banner.isHidden || banner.shown == told else { return false }
        told = sentence
        tellings += 1
        let telling = tellings, wait = toldWait
        say(sentence)
        Task { [weak self] in
            await wait(.seconds(Look.Timing.told))
            guard let self, tellings == telling, banner.shown == sentence else { return }
            banner.hide()
        }
        return true
    }

    /// A first attach begun: the terminal's ground in the screen's place until the screen first shows (``FirstShow``), its loader
    /// saying where it connects only once ``Look/Timing/skeletonDelay`` passed, so a fast attach flashes nothing, and what it waits
    /// on once ``Look/Timing/slowSaid`` passed (``AttachLoader``).
    private func conceal() {
        firstShow = FirstShow()
        firsts += 1
        concealed = .now
        revealedAfter = nil
        losing = false
        losses += 1
        cover.drawing = drawing
        cover.cover(place.label(titled: nil))
        loaderWaits?.cancel()
        let first = firsts, wait = showWait
        loaderWaits = Task { [weak self] in
            while let seconds = self?.cover.loader.nextWait {
                await wait(.seconds(seconds))
                guard let self, first == firsts, !Task.isCancelled, cover.covers else { return }
                cover.waited()
            }
        }
    }

    /// What the cover draws with: the terminal's font at its size, its cell, and the look's palette.
    private var drawing: (fonts: TerminalFonts, points: Double, metrics: CellMetrics, palette: Palette) {
        (fonts, terminal.fontPoints, terminal.metrics, look.palette)
    }

    /// What the first show does with `step`: a frame of the screen as it is now asked for, the screen shown once it is drawn; or
    /// a wait, for a redraw or for the session to settle.
    private func firstShows(_ step: FirstShow.Step) {
        switch step {
        case .none: break
        case .show: terminal.needFrame()
        case let .wait(seconds, kind):
            let first = firsts, wait = showWait
            Task { [weak self] in
                await wait(.seconds(seconds))
                guard let self, first == firsts else { return }
                firstShows(firstShow.waited(kind, outputs: session?.state.outputs ?? 0))
            }
        }
    }

    /// A frame was drawn: the first after the show was decided lifts the cover over the screen, once: at once where its loader
    /// said nothing yet, else fading, the screen under it already at its size, so nothing moves.
    private func drawn() {
        guard firstShow.drawn() else { return }
        loaderWaits?.cancel()
        loaderWaits = nil
        revealedAfter = .now - concealed
        cover.lift()
    }

    private func heardOutput() {
        firstShows(firstShow.output(through: session?.state.outputs ?? 0))
        onOutput()
    }

    private func handle(_ event: SessionEvent) {
        firstShows(firstShow.heard(event, outputs: session?.state.outputs ?? 0))
        if case .phase(.ended) = event { terminal.inert = true } else if case .phase(.attached) = event { terminal.inert = false }
        if case .phase(.reconnecting) = event { lose() } else if case .phase = event { regain() }
        if case let .phase(phase) = event, phase != .connecting, phase != .attached { cover.hush() }
        switch event {
        case .phase(.attached):
            attaches += 1
            keyboardWords.attached()
            banner.hide()
        case let .writerChanged(writer, yours) where place.onRunner && !person.isEmpty:
            showKeyboard(writer, yours: yours)
        case .refused where keyboard.said != nil && !refusedSaid:
            refusedSaid = true
            beep()
        case let .phase(.parked(reason)) where place.onRunner:
            banner.show(Said.sentence(reason), tone: .warning, button: RunnerLine.reconnectNow) { [weak self] in MainActor.assumeIsolated { self?.reconnect() } }
        case let .phase(.parked(reason)):
            banner.show(host.endedBy ?? Said.sentence("this Mac's terminals do not answer: \(reason)"), tone: .warning, button: Said.tryAgain) { [weak self] in
                Task { await self?.tryAgain() }
            }
        case let .phase(.ended(end)) where place.onRunner:
            showEnded(end)
        case let .phase(.ended(.refused(refusal))) where refusal.code == HostRefusal.otherVersion:
            Task { await tryAgain() }
        case let .phase(.ended(end)) where end != .closed:
            banner.show(end.said.joined(separator: " "), tone: .warning)
        default:
            break
        }
        if let attention {
            attention.alerts.heard(event, from: self, as: attention.terminal)
        } else if case .screen(.bell) = event, !NSApp.isActive {
            NSApp.requestUserAttention(.informationalRequest)
        }
        onEvent(self, event)
    }

    /// A connection lost: once ``Look/Timing/skeletonDelay`` passed still reconnecting, its last screen washed with its ground and
    /// its card saying so with typed dots, offering Reconnect now on a runner; a drop shorter shows nothing. Every attempt after the
    /// first says nothing new.
    private func lose() {
        guard !losing else { return }
        losing = true
        losses += 1
        let loss = losses, wait = showWait
        Task { [weak self] in
            await wait(.seconds(Look.Timing.skeletonDelay))
            guard let self, losing, loss == losses else { return }
            sayLoss()
        }
    }

    private func sayLoss() {
        if screenShown {
            lostWash.show(true, fading: !isHiddenOrHasHiddenAncestor)
            terminal.inert = true
        }
        guard place.onRunner else { return banner.show(RunnerLine.reconnectingWords(to: "this Mac's terminals"), typing: true) }
        banner.show(RunnerLine.reconnectingWords(to: place.label(titled: nil)), typing: true, button: RunnerLine.reconnectNow) { [weak self] in
            MainActor.assumeIsolated { self?.reconnect() }
        }
    }

    /// The connection is back, or stopped trying, or ended: the wash lifts over ``Look/Timing/fade``, its cursor its own again.
    private func regain() {
        losing = false
        guard lostWash.washing else { return }
        lostWash.show(false, fading: !isHiddenOrHasHiddenAncestor)
        if case .ended = session?.state.phase { terminal.inert = true } else { terminal.inert = false }
    }

    /// How a runner terminal's session ended, in the server's words, offering what can help: Open Again
    /// only where a new ticket can succeed (it ended, the runner restarted, or it ended while Sail
    /// was away from the runner), Sign In where the sign-in lapsed, and nothing else.
    private func showEnded(_ end: SessionEnd) {
        let again: () -> Void = { [weak self] in MainActor.assumeIsolated { self.map { $0.onOpenAgain($0) } } }
        let signIn: () -> Void = { [weak self] in MainActor.assumeIsolated { self?.onSignIn() } }
        switch end {
        case .closed:
            return
        case .hostRestarted:
            banner.show(RunnerLine.restarted, tone: .warning, button: RunnerLine.openAgain, handler: again)
        case let .ended(reason):
            banner.show(Said.sentence(reason), tone: .warning, button: RunnerLine.openAgain, handler: again)
        case let .ticketRefused(refusal) where refusal.code == .known(.notFound) && (start != .open || attachedOnce):
            Task { await showReturn(refused: end) }
        case .signIn:
            banner.show(end.said.joined(separator: " "), tone: .warning, button: UserMenuContent.Item.signIn.rawValue, handler: signIn)
        default:
            banner.show(end.said.joined(separator: " "), tone: .warning)
        }
    }

    /// A runner session the runner would not attach, said from its workspace's listing
    /// (``RunnerReturn``): ended in the host's words, or no longer on the runner, offering Open a
    /// New One; its workspace not on this runner, offering Close alone; the terminal host not
    /// answering, offering Try Again. A listing that cannot be had otherwise, or lists it live,
    /// leaves the refusal's own words. Close is always there.
    private func showReturn(refused end: SessionEnd) async {
        guard case let .workspace(project, workspace) = place, let tickets else { return }
        let listing: Result<RunnerSessions, SailError>
        do {
            listing = .success(try await tickets.sessions(in: project, workspace: workspace))
        } catch {
            listing = .failure(error)
        }
        let close: () -> Void = { [weak self] in MainActor.assumeIsolated { self.map { $0.onClose($0) } } }
        guard let said = RunnerReturn.of(name, listing) else {
            return banner.show(end.said.joined(separator: " "), tone: .warning, button: TerminalsWords.close, handler: close)
        }
        switch said.offer {
        case .openANewOne:
            banner.show(said.said, tone: .warning, button: RunnerLine.openANewOne, handler: { [weak self] in MainActor.assumeIsolated { self.map { $0.onOpenAgain($0) } } }, second: TerminalsWords.close, secondHandler: close)
        case .tryAgain:
            banner.show(said.said, tone: .warning, button: Said.tryAgain, handler: { [weak self] in MainActor.assumeIsolated { self?.attachAgain() } }, second: TerminalsWords.close, secondHandler: close)
        case .close:
            banner.show(said.said, tone: .warning, button: TerminalsWords.close, handler: close)
        }
    }

    /// The same session attached again, on a new ticket: Try Again once the runner answers.
    func attachAgain() {
        session?.close()
        session = nil
        begin()
    }

    /// Who holds the keyboard now that the host said `writer` does, `yours` when this client: while
    /// it is elsewhere the pane says so and offers to take it back, Return staying with the terminal;
    /// once it is here again, the line goes.
    private func showKeyboard(_ writer: String, yours: Bool) {
        keyboard.writerChanged(to: writer, yours: yours, me: person)
        keyboardWords.writerChanged(free: keyboard.free, yours: keyboard.yours)
        refusedSaid = false
        sayKeyboard()
        if keyboard.needsOpener { Task { await learnOpener() } }
    }

    /// A keyboard awaited after the pane was shown again that the host never settles (a host that gives back only its owner's):
    /// said as it stands once ``Look/Timing/firstShown`` passed, unless the pane was hidden since: shown again it waits anew, and
    /// an earlier wait's end does not cut that one short.
    private func settleKeyboard() {
        let waited = keyboardWords.waits, wait = showWait
        Task { [weak self] in
            await wait(.seconds(Look.Timing.firstShown))
            guard let self, keyboardWords.settle(waited) else { return }
            sayKeyboard()
        }
    }

    /// What the keyboard does, said where the pane is seen and its host has settled it (``KeyboardWords``); else, or once it is
    /// here or free again, the words it said go.
    private func sayKeyboard() {
        if keyboardWords.says, let said = keyboard.said {
            keyboardShown = said
            banner.show(said, button: Keyboard.take, returns: false) { [weak self] in
                MainActor.assumeIsolated { self?.takeKeyboard() }
            }
        } else if let shown = keyboardShown {
            keyboardShown = nil
            if banner.shown == shown { banner.hide() }
        }
    }

    /// Who opened this session, from its workspace's listing, so a keyboard no one holds is said to
    /// anyone else, whose typing does not take it.
    private func learnOpener() async {
        guard case let .workspace(project, workspace) = place, let tickets else { return }
        let listing = try? await tickets.sessions(in: project, workspace: workspace)
        if let opener = listing?.sessions.first(where: { $0.name == name })?.opener {
            keyboard.opener = opener
        } else {
            keyboard.openerNotLearned()
        }
        sayKeyboard()
    }

    /// Take Keyboard: asked of the host, or, with no connection attached, said why it cannot be yet.
    private func takeKeyboard() {
        guard session?.takeWrite() != true else { return }
        banner.show(Keyboard.notConnected, tone: .warning)
    }

    private func compose() {
        wantsLayer = true
        terminal.frame = bounds
        terminal.autoresizingMask = [.width, .height]
        addSubview(terminal)
        splitWash.terminal = terminal
        for ground in [lostWash, splitWash, cover] {
            ground.frame = bounds
            ground.autoresizingMask = [.width, .height]
            addSubview(ground)
        }
        terminal.onOutput = { [weak self] in self?.heardOutput() }
        terminal.onDrawn = { [weak self] in self?.drawn() }
        dropEdge.frame = bounds
        dropEdge.autoresizingMask = [.width, .height]
        dropEdge.isHidden = true
        addSubview(dropEdge)
        takeFiles()
        banner.stand(in: self, .below, dropEdge, held: [
            banner.centerXAnchor.constraint(equalTo: centerXAnchor),
            banner.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Look.Space.x3l),
            banner.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: Look.Space.l),
        ])
        latency.font = .digits(.micro)
        latency.wantsLayer = true
        latency.drawsBackground = true
        paint()
        latency.isBezeled = false
        latency.maximumNumberOfLines = Self.latencyLines
        latency.isHidden = true
        latency.translatesAutoresizingMaskIntoConstraints = false
        addSubview(latency)
        NSLayoutConstraint.activate([
            latency.topAnchor.constraint(equalTo: topAnchor, constant: Look.Space.s),
            latency.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Look.Space.m),
        ])
    }

    private func paint() {
        layer?.backgroundColor = NSColor(look.palette.background).cgColor
        cover.drawing = drawing
        splitWash.paint(look.splitWash)
        lostWash.paint(Tint(look.palette.background, alpha: Look.reconnectDim))
        terminal.recolour(look.palette)
        banner.look = look
        dropEdge.ink = look.text
        if !latency.isHidden { inkLatency() }
    }

    /// The figures' colours, given while they show: a label told a colour owes AppKit its
    /// constraints again, and hidden it is told at every change of look for nothing.
    private func inkLatency() {
        latency.textColor = NSColor(look.textSecondary)
        latency.backgroundColor = NSColor(look.surface)
    }

    private func updateLatency() {
        let figures = terminal.latency
        let hertz = window?.screen?.maximumFramesPerSecond ?? 0
        func ms(_ value: Double) -> String {
            String(format: "%.1f", value)
        }
        latency.stringValue = """
        key → echo on glass  p50 \(ms(figures.keyToEcho.p50))  p95 \(ms(figures.keyToEcho.p95)) ms  (\(figures.keyToEcho.count) keys)
        no display time, at GPU completion: key → echo  p50 \(ms(figures.keyToEchoEstimated.p50))  p95 \(ms(figures.keyToEchoEstimated.p95)) ms  (\(figures.keyToEchoEstimated.count) keys)
        output → on glass  p50 \(ms(figures.outputToPresented.p50))  p95 \(ms(figures.outputToPresented.p95)) ms
        display \(hertz) Hz · \(terminal.drawableCount) drawables · shown by \(figures.reportedPresents > 0 ? "the display's time" : "GPU completion")
        """
    }
}

/// What a pane is given to show: its session's name and where it lives.
public struct Pane: Equatable, Sendable {
    public let session: String
    public let place: Place

    /// A terminal of session `session` in workspace `place`: a thread's one terminal, a template's build.
    public static func alone(session: String, in place: Place) -> Pane {
        precondition(place.onRunner, "a thread's or a template's terminal is in a workspace")
        return Pane(session: session, place: place)
    }

    /// A terminal of this Mac's, of session `session`, opened in `folder`: a terminal of the Terminals place.
    public static func local(session: String, in folder: String) -> Pane {
        Pane(session: session, place: .thisMac(folder: folder))
    }
}

/// Every hook a pane answers to, given all at once by what shows it (``TerminalPane/wire(_:)``), which has no default for any: a route
/// that makes or borrows a pane says what each does there, so none is left at nothing. One for this Mac's terminals in Terminals,
/// one for a thread's terminal, wherever it shows, one for a template's.
struct PaneWiring {
    /// What its session said: a title, a folder, an end, an attach.
    let onEvent: @MainActor (TerminalPane, SessionEvent) -> Void
    /// Sign In, pressed where its sign-in lapsed.
    let onSignIn: @MainActor () -> Void
    /// Close on an ended or gone session.
    let onClose: @MainActor (TerminalPane) -> Void
    /// Open Again on an ended session.
    let onOpenAgain: @MainActor (TerminalPane) -> Void
    /// Files dropped or pasted, to be uploaded into its session (a runner's; this Mac's terminals type paths and send none).
    let onDrop: @MainActor (DropRequest) -> Void
    /// A drop or a paste not sent, in words; nil: said in the pane's own card, as every route says it.
    let onRefused: (@MainActor (String) -> Void)?
    /// Its context menu.
    let menu: @MainActor () -> NSMenu?
    /// A ⌘-click on a path printed in it (``TerminalPath``): opened in the Files beside it, at its line; nil where it has no Files
    /// beside it, and no path is offered.
    let openPath: (@MainActor (TerminalPath, TerminalPane) -> Void)?

    /// What a pane answers to before anything shows it: nothing.
    static let none = PaneWiring(
        onEvent: { _, _ in }, onSignIn: {}, onClose: { _ in }, onOpenAgain: { _ in }, onDrop: { _ in }, onRefused: nil, menu: { nil }, openPath: nil
    )

    /// What a pane parked with the app answers to (``CloudPanes/giveBack(_:by:)``): nothing shows it, so nothing; `lost` told,
    /// after the event's turn, once it may hold its session no longer (it ended or was detached), for the app to look.
    static func parked(lost: @escaping @MainActor () -> Void) -> PaneWiring {
        PaneWiring(
            onEvent: { _, event in
                switch event {
                case .phase(.ended), .phase(.detached): Task { @MainActor in lost() }
                default: break
                }
            },
            onSignIn: {}, onClose: { _ in }, onOpenAgain: { _ in }, onDrop: { _ in }, onRefused: nil, menu: { nil }, openPath: nil
        )
    }
}

/// When a pane first shows its session's screen, once, after its first attach: never while the replay paints (raw bytes, maybe
/// written at other sizes, WIRE.md section 4n) nor before the screen took the session's size, which the host says before it says
/// who holds the keyboard (`WriterChanged`, sent after the replay on every attach, I26 and the hosts before it); and, where this
/// client took the keyboard (which has the host raise `SIGWINCH`, I27, so a full-screen program redraws at its size), not before
/// that redraw reached the screen, waiting for it at most ``Look/Timing/redraw``. A session that ends shows what it has; one that
/// never says who holds the keyboard shows once ``Look/Timing/firstShown`` passed after attaching with no output meanwhile. Shown
/// means drawn: once it is decided, the screen shows only with the next frame drawn, which reads the screen as it is then, never
/// with the frame drawn before (the replay's, as the screen model took the redraw a frame earlier than the view drew it). A pane
/// shown once shows from then on, whatever follows (a reconnect's replay, another place borrowing it).
struct FirstShow: Equatable {
    enum Stage: Equatable {
        case waiting, redrawing, drawing, shown
    }

    /// What it waits for: the session to settle after attaching (``Look/Timing/firstShown`` with no output), or a redraw.
    enum Wait: Equatable {
        case settled, redraw
    }

    /// What the pane does now: nothing, draw its screen and tell it ``drawn()``, or wait this many seconds and then tell it
    /// ``waited(_:outputs:)``.
    enum Step: Equatable {
        case none, show
        case wait(Double, Wait)
    }

    private(set) var stage = Stage.waiting
    /// How many outputs the screen had taken when the redraw was asked for, or the wait to settle began: only one after them counts.
    private var before = 0

    var shown: Bool {
        stage == .shown
    }

    /// The session said `event`, its screen having taken `outputs` outputs by now (``SessionState/outputs``): a replay's output
    /// whose drawing is told after the keyboard's change is never taken for the redraw.
    mutating func heard(_ event: SessionEvent, outputs: Int) -> Step {
        guard stage == .waiting else { return .none }
        switch event {
        case .phase(.attached):
            before = outputs
            return .wait(Look.Timing.firstShown, .settled)
        case .phase(.ended): return show()
        case let .writerChanged(_, yours) where yours:
            (stage, before) = (.redrawing, outputs)
            return .wait(Look.Timing.redraw, .redraw)
        case .writerChanged: return show()
        default: return .none
        }
    }

    /// Output reached the screen, its outputs `through` that many: the redraw waited for, where one is and this is after it.
    mutating func output(through outputs: Int) -> Step {
        stage == .redrawing && outputs > before ? show() : .none
    }

    /// A wait it asked for ended, the screen having taken `outputs` outputs by now: the redraw's shows the screen; the wait to
    /// settle shows it only where no output came during it (a replay still arriving waits on), and only while no redraw is awaited.
    mutating func waited(_ wait: Wait, outputs: Int) -> Step {
        switch (wait, stage) {
        case (_, .shown), (_, .drawing), (.settled, .redrawing): return .none
        case (.redraw, _): return show()
        case (.settled, .waiting):
            guard outputs == before else {
                before = outputs
                return .wait(Look.Timing.firstShown, .settled)
            }
            return show()
        }
    }

    /// A frame was drawn: true for the first one after the show was decided, which shows the screen.
    mutating func drawn() -> Bool {
        guard stage == .drawing else { return false }
        stage = .shown
        return true
    }

    private mutating func show() -> Step {
        stage = .drawing
        return .show
    }
}

/// Whether a runner pane says who holds its keyboard (``Keyboard/said``): never while it is out of sight, parked at its host, which
/// lets go of the keyboard a parked connection held (WIRE.md 4n, `Presence`); and, seen again, not while the keyboard it held as it
/// parked may still be on its way back. The host answers in order on the connection, a park of the keyboard's holder with its
/// release (a free keyboard) and an unpark onto a free keyboard with that keyboard given back, and the pane may be hidden and shown
/// again before it heard any of it. So it counts the releases still to be heard (``owed``). Hidden while it waits, the keyboard
/// on its way back is its own still, and that park owes a release as well. A free keyboard heard is a release, never said while it
/// waits. The keyboard given back ends the wait only once no release is owed: one given back sooner is an earlier unpark's, its
/// release and the next one given back still to come. So switching between kept Cloud terminals says nothing of a keyboard only
/// this app let go of for a moment, however fast the switches or slow the host; one someone else holds is the host's last word and
/// is said as it comes, and a keyboard the host never gives back is said once the pane's wait ends (``settle(_:)``).
struct KeyboardWords: Equatable {
    private(set) var parked = false
    private var heldWhenParked = false
    /// The releases the host has yet to say: one for each park of a keyboard the pane held, or awaited.
    private var owed = 0
    private(set) var awaiting = false
    /// The waits begun so far: the end of one settles only its own (``settle(_:)``).
    private(set) var waits = 0

    /// The pane went out of sight, holding the keyboard (`yours`) or not; one it still waits for is held as well, the host giving
    /// it back before it answers this park.
    mutating func hidden(yours: Bool) {
        guard !parked else { return }
        (parked, heldWhenParked, awaiting) = (true, yours || awaiting, false)
        if heldWhenParked { owed += 1 }
    }

    /// The pane is seen again, its keyboard with someone else (`elsewhere`) or not as last heard: it waits for the keyboard it
    /// held as it parked, unless the host gave it to another meanwhile.
    mutating func shown(elsewhere: Bool) {
        guard parked else { return }
        parked = false
        awaiting = heldWhenParked && !elsewhere
        if awaiting { waits += 1 }
    }

    /// A new connection attached: the host says who holds the keyboard anew, and no release owed on the last one is heard on it.
    mutating func attached() {
        owed = 0
    }

    /// The host said who holds the keyboard: no one (`free`), a release; this pane (`yours`), which ends a wait once no release
    /// is owed; or someone else, which ends it at once, no release coming after.
    mutating func writerChanged(free: Bool, yours: Bool) {
        if free {
            owed = max(owed - 1, 0)
        } else if !yours {
            (owed, awaiting) = (0, false)
        } else if owed == 0 {
            awaiting = false
        }
    }

    /// The wait numbered `wait` (``waits`` as it began) ended with the host saying nothing more: the keyboard is said as it
    /// stands; false, nothing settled, where that wait is over or the pane waits anew since.
    mutating func settle(_ wait: Int) -> Bool {
        guard awaiting, wait == waits else { return false }
        (owed, awaiting) = (0, false)
        return true
    }

    /// Whether the keyboard's words are said now.
    var says: Bool {
        !parked && !awaiting
    }
}
