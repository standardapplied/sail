import Foundation
import SailAPI
import SailTerminalWire
import SailVT
import Synchronization

/// One terminal session on a host, kept attached through drops, its screen in a ``Screen``. The
/// same code serves every host; a ``Door`` says only where each connection goes and what token it
/// presents.
///
/// Each connection is served by a thread of its own: it connects, is admitted, opens or attaches,
/// and then reads the host's frames in order, feeding the screen as they come, so nothing is
/// queued between the socket and the screen.
///
/// Input is written on the caller's thread, which waits while the host is slow to read it, at
/// most ``Socket/sendTimeout`` seconds before the connection is given up: a large paste, or any
/// input against a stuck peer, blocks its caller, so an app sends from a thread that may wait, not
/// its main thread.
public final class TerminalSession: Sendable {
    /// The waits before each reconnect after a drop; one more failure in a row and a local door's
    /// session parks.
    public static let retryWaits = ReconnectWaits.standard.waits
    /// The most seconds a rate limit's `Retry-After` is waited for, whatever the server asks.
    static let longestRetryAfter = 120
    /// How long a runner's door waits in all before it parks: past ``retryWaits`` it goes on at their
    /// cap, so a network that is gone for well under a minute, as on a train or a moved laptop, is
    /// ridden out.
    public static let runnerPatience = ReconnectWaits.standard.patience
    /// How long a ticket never presented is asked again for the next attempt instead of a new one:
    /// well inside its life (``PtyMessage``'s 30 s), so it is still good when presented.
    public static let unpresentedReuse = Duration.seconds(20)
    /// How long a connection must stay attached to count as a success: one lost sooner is a failed
    /// attempt, so a host that attaches and then drops parks the session like one that never answers.
    public static let stableAttachment = Duration.seconds(5)
    /// How long a size must hold before it is sent to the host.
    public static let resizeHold = Duration.milliseconds(60)
    /// The name of the thread that reads the host's frames and feeds the screen, so a sampler finds it.
    public static let readerName = "sh.standardapplied.sail.terminal.reader"
    /// How many events wait for an app that is not reading them; the oldest go first.
    public static let eventBacklog = 256
    /// The largest grid a session takes, from the app or from its host.
    public static let largestGrid = GridSize(columns: 1000, rows: 500)
    /// The history a session's screen keeps for scrolling back, in bytes.
    public static let historyBytes = 10 << 20
    /// How many inputs not yet confirmed applied are kept to be accounted for after a drop.
    public static let unconfirmedLimit = 4096
    /// What the host answers input from a connection that does not hold the write token. The host's
    /// refusal frame carries words alone, no kind, so the words are what there is to match; a host
    /// that rewords it makes such a connection answer queries again, which the host refuses.
    static let notWriter = "You do not hold the write token."
    /// The largest input number a host may name applied: anything above leaves no room to number
    /// this client's input after it (2^32 inputs), and is a protocol violation.
    static let largestApplied = Int64.max - (1 << 32)

    public let screen: Screen
    /// What the session tells the app, the newest ``eventBacklog`` kept for a slow reader.
    public let events: AsyncStream<SessionEvent>

    private let door: Door
    private let core: Mutex<Core>
    private let sequence = Mutex<Int64>(0)
    private let latency = Mutex(LatencyRecorder())
    private let tap = Relay<[UInt8]>()
    private let alarm: Alarm
    private let sleep: @Sendable (Duration) async throws -> Void
    private let after: HoldTick.After
    private let timeout: Int
    private let stableAfter: Duration
    private let waits: ReconnectWaits
    private let eventSink: AsyncStream<SessionEvent>.Continuation
    private let screenListener = Relay<ContinuousClock.Instant>()
    private let reader = Mutex<QualityOfService?>(nil)
    private let now: @Sendable () -> ContinuousClock.Instant
    /// Held while a `Presence` is decided and sent, so the host hears the last word last.
    private let presenceOrder = Mutex(())

    private struct Core {
        var state: SessionState
        var intent: Intent
        /// The connection attached now, nil when none is.
        var connection: Connection?
        /// A connection being admitted, not attached yet; a detach or a close ends it.
        var inFlight: Connection?
        var supervisor: Task<Void, Never>?
        var resizeTimer: Task<Void, Never>?
        /// The size of the app's view of the screen.
        var viewSize: TerminalSize?
        /// The pty's size as this client knows it: the last size the host announced, or this client
        /// sent while writing. The host applies a writer's `Resize` and ignores a reader's, so the
        /// pty has exactly this size, unless the client is a reader that thinks it writes, and a
        /// reader's `Resize` changes nothing.
        var ptySize: TerminalSize?
        /// The view's size changed, or was given the pty, since the host last announced one: a writer's screen takes its view's.
        var sizedByView = false
        /// The host is owed the view's size though it may equal the pty's: this client became its writer before its view had a size,
        /// or its local screen was resized to another grid than the pty's since the host last heard a size (the program has been
        /// told nothing, so it has not redrawn over what that left). Cleared once a size is sent.
        var owed = false
        var holdTimer: (any Scheduled)?
        var focused = true
        var detaching = false
        var closed = false
        /// Which supervisor is the session's: one left behind by a detach stays out.
        var generation = 0
        /// This client holds the write token as far as it knows: it attached to write, or took the
        /// token since, and the host has not refused its input as a reader's. A reader sends none
        /// of the terminal's own answers.
        var writing = true
        /// The host said, on this connection, that this client writes: its size is the pty's. An attach's replay ends before the
        /// host says who writes, so until it does this client gives the pty no size and its screen keeps the host's.
        var writerConfirmed = false
        /// The next attach takes the keyboard from the person's other live client: the first, when
        /// the person asked for this session now. A reconnect or a restore never does.
        var takes = true
        var replaying = false
        /// Replays this session has finished.
        var replays = 0
        /// The numbers of inputs written but not yet named applied by an `Output`.
        var unconfirmed: [Int64] = []
        /// The highest input number a live `Output` named applied, which the writer may only note
        /// sent after the reader took it.
        var appliedThrough: Int64 = -1
        /// The inputs left unconfirmed by a lost connection are accounted for by the next replay.
        var accounting = false
        var numbered = false
        /// Whether the host holds, or may hold, this session.
        var atHost: AtHost = .none
        /// What ``atHost`` was before the `Create` now out: a refused `Create` leaves it so.
        var beforeCreate: AtHost = .none
        /// Who waits for that answer.
        var createWaiters: [CheckedContinuation<Void, Never>] = []
        /// The last ticket asked of a runner's door while it has not been presented.
        var unpresented: (request: TicketRequest, entry: (address: HostAddress, token: String), asked: ContinuousClock.Instant)?
        /// Whether a ticket the host refused was asked again since the host last welcomed this session.
        var reissued = false
        /// Whether the person sees this session now: parked, it is attached but holds off no idle stop and is open nowhere
        /// (SAILPT10 `Presence`); and what the host on the connection reads of it.
        var presence = HostPresence()
        /// The host's count of the session's output bytes this screen holds through, which an attach after a drop resumes from;
        /// -1 until a replay names it, which asks for the whole replay, and again while one is under way: a connection lost inside
        /// it holds only part of what the offset says.
        var resumeFrom: Int64 = -1
        /// The offset the replay under way named, the screen's once it ends; and whether it is a delta drawn on the screen as it stands.
        var replayOffset: Int64 = -1
        var replayResumed = false
    }

    private enum Outcome: Sendable {
        /// The attempt never attached.
        case failed(TerminalError)
        /// It attached, for as long as given, then the connection was lost.
        case dropped(TerminalError, attachedFor: Duration)
        case detached
        case finished(SessionEnd)
    }

    /// A session to open with `create` through `door`, drawn on `screen`, its reconnects waiting
    /// with `wait`.
    public convenience init(open create: SessionCreate, door: Door, screen: Screen, wait: @escaping @Sendable (Duration) async throws -> Void = Door.wallClock) {
        self.init(intent: .open(create), door: door, screen: screen, sleep: wait)
    }

    /// A session that attaches to `session` through `door`, asking for the write token when `write`:
    /// taking it from the person's other live client when `takes` (the person asked now), and never
    /// otherwise (a restore); its reconnects wait with `wait`.
    public convenience init(
        attach session: String, write: Bool, takes: Bool = true, door: Door, screen: Screen,
        wait: @escaping @Sendable (Duration) async throws -> Void = Door.wallClock
    ) {
        self.init(intent: .attach(session: session, write: write), door: door, screen: screen, sleep: wait)
        core.withLock { $0.takes = takes }
    }

    /// This client's name across its own reconnects, so the host gives the keyboard back to it from
    /// its own lost connection.
    let client = UUID().uuidString

    /// As the public ones, waiting with `sleep`, giving each connect and answer `timeout` seconds,
    /// counting a connection a success once attached for `stableAfter`, timing a render hold's
    /// end with `after`, a runner's door parking once its waits and attempts add up to
    /// `patience` (``runnerPatience`` by default), and reading the time from `now`: how long an
    /// attempt, an attachment, an unpresented ticket or an end took, and when a key and a screen
    /// change happened.
    package convenience init(
        open create: SessionCreate, door: Door, screen: Screen, timeout: Int,
        stableAfter: Duration = TerminalSession.stableAttachment, sleep: @escaping @Sendable (Duration) async throws -> Void,
        after: @escaping HoldTick.After = HoldTick.dispatch, patience: Duration = TerminalSession.runnerPatience,
        now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now }
    ) {
        self.init(
            intent: .open(create), door: door, screen: screen, timeout: timeout, stableAfter: stableAfter, sleep: sleep, after: after,
            patience: patience, now: now
        )
    }

    package convenience init(
        attach session: String, write: Bool, takes: Bool = true, door: Door, screen: Screen, timeout: Int,
        stableAfter: Duration = TerminalSession.stableAttachment, sleep: @escaping @Sendable (Duration) async throws -> Void
    ) {
        self.init(
            intent: .attach(session: session, write: write), door: door, screen: screen, timeout: timeout,
            stableAfter: stableAfter, sleep: sleep
        )
        core.withLock { $0.takes = takes }
    }

    private init(
        intent: Intent, door: Door, screen: Screen, timeout: Int = 10, stableAfter: Duration = TerminalSession.stableAttachment,
        sleep: @escaping @Sendable (Duration) async throws -> Void = Door.wallClock,
        after: @escaping HoldTick.After = HoldTick.dispatch,
        patience: Duration = TerminalSession.runnerPatience,
        now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now }
    ) {
        self.door = door
        let runner = if case .runner = door { true } else { false }
        waits = ReconnectWaits(waits: Self.retryWaits, patience: runner ? patience : .zero)
        self.screen = screen
        self.timeout = timeout
        self.stableAfter = stableAfter
        self.sleep = sleep
        self.after = after
        self.now = now
        alarm = Alarm(sleep: sleep)
        var initial = Core(state: SessionState(phase: .connecting, session: intent.session), intent: intent)
        if case .attach = intent { initial.atHost = .maybe }
        if case let .open(create) = intent {
            initial.viewSize = create.size
            initial.ptySize = create.size
        }
        core = Mutex(initial)
        (events, eventSink) = AsyncStream.makeStream(of: SessionEvent.self, bufferingPolicy: .bufferingNewest(Self.eventBacklog))
    }

    /// Tells `listener`, in place of any before it and on the thread that changed the screen, each
    /// time the screen changed, with when it took the output; nil stops new calls, while a call
    /// already begun may still finish. Nothing stands between the change and the call, so it must
    /// return at once: what draws hands the change on.
    /// The quality of service the reader thread of the latest connection runs at; nil before one.
    public var readerQuality: QualityOfService? {
        reader.withLock { $0 }
    }

    public func onScreenChange(_ listener: (@Sendable (ContinuousClock.Instant) -> Void)?) {
        screenListener.set(listener)
    }

    private func screenChanged(at time: ContinuousClock.Instant) {
        screenListener(time)
    }

    public var state: SessionState {
        core.withLock { $0.state }
    }

    /// The latency of the keys sent so far, the last ``LatencyRecorder/capacity`` of them.
    public var latencyReport: LatencyReport {
        latency.withLock { $0.report }
    }

    /// Opens or attaches, and keeps the session attached until it ends, is detached or closed.
    public func start() {
        core.withLock { core in
            guard core.supervisor == nil, !core.closed else { return }
            switch core.state.phase {
            case .ended: return
            case .connecting, .attached, .reconnecting, .parked, .detached:
                core.detaching = false
                core.generation += 1
                let generation = core.generation
                core.supervisor = Task { await self.supervise(generation) }
            }
        }
    }

    /// Attaches again after a ``detach()``.
    public func attach() {
        start()
    }

    /// Skips a reconnect's wait, or leaves the park and tries at once. While attached it asks the connection to prove itself with
    /// a frame that changes nothing at its host (``HostPresence/probe(ptySize:)``) but leaves data the peer must acknowledge, so a
    /// connection that died while the machine slept is found dead within ``Socket/deadAfter`` seconds. The protocol has no frame
    /// that does nothing at all: an empty `Input` would count as typing in a room-bound session. The app calls it on wake, on an
    /// unlock and on a network change.
    public func reconnectNow() {
        alarm.ring()
        presenceOrder.withLock { _ in
            let (connection, probe) = core.withLock { ($0.connection, $0.presence.probe(ptySize: $0.ptySize)) }
            if let connection, let probe { send(probe, on: connection) }
        }
    }

    /// Whether the person sees this session now, said with every attach, and told at once while attached to a host that reads
    /// `Presence` (``HostPresence``): parked, it keeps receiving output but holds off no idle stop and shows as open nowhere, and
    /// the host takes the keyboard from it.
    public func setShown(_ shown: Bool) {
        presenceOrder.withLock { _ in
            let told = core.withLock { core -> (Connection, Frame)? in
                guard let frame = core.presence.set(shown), let connection = core.connection else { return nil }
                return (connection, frame)
            }
            if let (connection, frame) = told { send(frame, on: connection) }
        }
    }

    /// Detaches, leaving the session running at its host.
    public func detach() {
        let (connection, inFlight, supervisor) = core.withLock { core -> (Connection?, Connection?, Task<Void, Never>?) in
            core.detaching = true
            defer { core.inFlight = nil }
            guard let connection = core.connection else {
                defer { core.supervisor = nil }
                return (nil, core.inFlight, core.supervisor)
            }
            return (connection, core.inFlight, nil)
        }
        inFlight?.close()
        if let connection {
            send(.detach, on: connection)
        } else {
            supervisor?.cancel()
            setPhase(.detached)
        }
    }

    /// Whether the host holds, or may hold, this session: what an end and a quit's count go by.
    public var atHost: AtHost {
        core.withLock { $0.atHost }
    }

    /// Ends this session at its host on a connection of its own, within `limit` in all. An open
    /// whose `Create` is still unanswered is waited for first, inside the same limit, so a session
    /// the host is still making is ended, never left behind unseen; a session never made is gone
    /// already. This client detaches either way. `sleep` waits the limit out.
    public func end(within limit: Duration = Door.endLimit, sleep: @escaping @Sendable (Duration) async throws -> Void = Door.wallClock) async -> EndOutcome {
        let began = now()
        let coming = core.withLock { core -> Bool in
            core.detaching = true
            return core.atHost == .coming
        }
        if coming { _ = await Door.within(limit, sleep: sleep) { await self.createAnswered() } }
        let held = self.atHost
        detach()
        guard held != .none else { return .gone }
        return await door.end(state.session, within: limit - (now() - began), of: limit, sleep: sleep)
    }

    /// Ends this client's part: the connection, or the one being admitted, closes and nothing
    /// reconnects.
    public func close() {
        let (connections, supervisor, timers) = core.withLock { core in
            core.closed = true
            defer {
                core.supervisor = nil
                core.connection = nil
                core.inFlight = nil
            }
            return ([core.connection, core.inFlight].compactMap(\.self), core.supervisor, (core.resizeTimer, core.holdTimer))
        }
        supervisor?.cancel()
        timers.0?.cancel()
        timers.1?.cancel()
        connections.forEach { $0.close() }
        finish(.closed)
    }

    /// Sends what `key` encodes to; dropped and counted when not attached. Blocks while the host is
    /// slow to read (see the type's notes).
    public func send(_ key: KeyInput) {
        let handedIn = now()
        sendInput(screen.encode(key), handedIn: handedIn)
    }

    /// Pastes `text` as ``Screen/paste(_:confirmed:)`` encodes it, sending it unless it needs the
    /// person's confirmation first. Blocks until the host has read all of it (see the type's notes).
    @discardableResult
    public func paste(_ text: String, confirmed: Bool = false) -> PasteOutcome {
        let handedIn = now()
        let outcome = screen.paste(text, confirmed: confirmed)
        if case let .send(bytes) = outcome {
            sendInput(bytes, handedIn: handedIn)
        }
        return outcome
    }

    public func send(_ mouse: MouseInput) {
        let handedIn = now()
        sendInput(screen.encode(mouse), handedIn: handedIn)
    }

    public func scroll(lines: Int, x: Double, y: Double) {
        let handedIn = now()
        sendInput(screen.scroll(lines: lines, x: x, y: y), handedIn: handedIn)
    }

    /// Takes `palette` while the session runs (``Screen/setPalette(_:)``) and draws it; a program
    /// that subscribed to scheme reports hears of a changed scheme from the writer only, so an
    /// observer's look never reaches it.
    public func setPalette(_ palette: Palette) throws(ScreenError) {
        let effects = try screen.setPalette(palette)
        screenChanged(at: now())
        sendInput(effects.reply, handedIn: nil)
    }

    /// Whether the app shows the session focused; the program hears it when it asked to.
    public func setFocused(_ focused: Bool) {
        let changed = core.withLock { core in
            defer { core.focused = focused }
            return core.focused != focused
        }
        if changed {
            sendInput(screen.focus(focused), handedIn: nil)
        }
    }

    /// The view's size: the screen takes it at once where this client writes (``settleScreen()``), and the host is told once the
    /// size has held for ``resizeHold``; a grid larger than ``largestGrid`` is refused.
    public func resize(_ size: GridSize) throws(ScreenError) {
        guard Self.fits(size) else { throw .invalid("a terminal of \(size) cells is larger than \(Self.largestGrid)") }
        let wanted = TerminalSize(columns: Int32(size.columns), rows: Int32(size.rows))
        core.withLock { ($0.viewSize, $0.sizedByView) = (wanted, true) }
        try settleScreen()
        let previous = core.withLock { core in
            defer {
                core.resizeTimer = Task {
                    do {
                        try await self.sleep(Self.resizeHold)
                    } catch {
                        return
                    }
                    self.sendViewSize()
                }
            }
            return core.resizeTimer
        }
        previous?.cancel()
    }

    /// The pixel size of one cell, which changes with the font; what that owes the program (an
    /// in-band size report, mode 2048) is sent at once.
    public func setCellPixels(width: Int, height: Int) throws(ScreenError) {
        sendInput(try screen.setCellPixels(width: width, height: height).reply, handedIn: nil)
    }

    /// How many replays the session has finished, each onto a screen cleared for it: a screen read
    /// once the count rose shows the whole replay. For the probe.
    package var replays: Int {
        core.withLock { $0.replays }
    }

    /// Drops the connection as a broken network would; the session reconnects. For the probe.
    package func dropConnection() {
        core.withLock { $0.connection }?.close()
    }

    /// Hands every byte of output to `tap` as it reaches the screen. For the probe's capture of a
    /// fixture, the one place terminal bytes leave the session.
    package func tapOutput(_ tap: @escaping @Sendable ([UInt8]) -> Void) {
        self.tap.set(tap)
    }

    /// Asks the host for the write token, which it grants to any attached client; once granted, the
    /// view's size goes to the host, so the pty takes the new writer's size.
    /// Answers whether it was asked: false while no connection is attached, so the asking is said.
    @discardableResult
    public func takeWrite() -> Bool {
        guard let connection = core.withLock({ $0.connection }) else { return false }
        send(.takeWrite, on: connection)
        return true
    }

    private func supervise(_ generation: Int) async {
        var failures = 0
        var waited = Duration.zero
        var first = true
        var retrying = false
        var reason = ""
        /// The earliest the host's limit lets another try: a rate-limited ticket, or upgrade, said how long to wait.
        var notBefore: ContinuousClock.Instant?
        while !Task.isCancelled {
            if !first {
                if waits.parks(after: failures, waited: waited) {
                    setPhase(.parked(reason: reason))
                    await alarm.wait(nil)
                    failures = 0
                    waited = .zero
                } else {
                    let wait = waits.wait(after: failures)
                    setPhase(.reconnecting(attempt: failures + 1))
                    await alarm.wait(wait)
                    waited += wait
                }
                guard !Task.isCancelled else { return }
                // A ring (a wake, the network back) ends a wait, never the limit's: its window is waited out whatever rang.
                if let notBefore, now() < notBefore {
                    try? await sleep(notBefore - now())
                    guard !Task.isCancelled else { return }
                }
            }
            notBefore = nil
            retrying = !first
            first = false
            // A ring before this attempt (a wake and an unlock together) is answered by it; only
            // one while it is under way has the next try at once.
            alarm.clear()
            let began = now()
            let outcome = await attempt(generation)
            guard core.withLock({ $0.generation == generation }) else { return }
            if retrying { waited += now() - began }
            switch outcome {
            case let .failed(error):
                failures += 1
                reason = error.description
                if case let .ticketRefused(refusal) = error, refusal.code == .known(.rateLimited), let seconds = refusal.retryAfter {
                    notBefore = now() + .seconds(min(max(seconds, 0), Self.longestRetryAfter))
                }
            case let .dropped(error, attachedFor):
                failures = attachedFor >= stableAfter || !retrying ? 0 : failures + 1
                if failures == 0 { waited = .zero }
                reason = error.description
            case .detached:
                core.withLock { $0.supervisor = nil }
                setPhase(.detached)
                return
            case let .finished(end):
                finish(end)
                return
            }
        }
    }

    private func attempt(_ generation: Int) async -> Outcome {
        let intent = core.withLock { $0.intent }
        if case let .open(create) = intent, !Self.fits(GridSize(columns: Int(create.size.columns), rows: Int(create.size.rows))) {
            return .finished(.refused(HostRefusal(
                message: "a terminal of \(create.size.columns)x\(create.size.rows) cells is larger than \(Self.largestGrid)", remedy: []
            )))
        }
        let entry: (address: HostAddress, token: String)
        do throws(TerminalError) {
            entry = try await ticket(for: intent.ticket)
        } catch let .ticketRefused(refusal) where !Self.passes(refusal) {
            return .finished(.ticketRefused(refusal))
        } catch let .signIn(needed) {
            return .finished(.signIn(needed))
        } catch {
            return .failed(error)
        }
        return await withCheckedContinuation { result in
            let reader = Thread {
                self.reader.withLock { $0 = Thread.current.qualityOfService }
                result.resume(returning: self.connect(to: entry.address, token: entry.token, generation: generation))
            }
            reader.name = Self.readerName
            reader.start()
        }
    }

    /// The entry for `request`: a ticket asked of the door, or the last one asked for it when that
    /// was never presented (its connect failed before the `Hello`) and is under
    /// ``unpresentedReuse`` old, so attempts against a door that cannot be reached do not spend the
    /// person's tickets, which the host bounds.
    private func ticket(for request: TicketRequest) async throws(TerminalError) -> (address: HostAddress, token: String) {
        let kept = core.withLock { core -> (address: HostAddress, token: String)? in
            guard let held = core.unpresented, held.request == request, now() - held.asked < Self.unpresentedReuse else { return nil }
            return held.entry
        }
        if let kept { return kept }
        let entry = try await door.entry(for: request)
        if case .runner = door {
            let asked = now()
            core.withLock { $0.unpresented = (request, entry, asked) }
        }
        return entry
    }

    /// One connection, from its connect to its end, on its own thread. Before each step that
    /// speaks for the session (the create, the attach) it is checked still the session's: a
    /// detach, a close or a newer attempt since makes it stand down, sending nothing. A runner's host
    /// that refuses the ticket in no kind of its own (the host gives one for a ticket it never
    /// issued, as after a restart, or one spent or expired) fails the attempt once, so the next
    /// asks a new ticket; a second such refusal before a welcome ends the session.
    private func connect(to address: HostAddress, token: String, generation: Int) -> Outcome {
        let connection: Connection
        do throws(TerminalError) {
            connection = try Connection.connect(to: address, timeout: timeout)
        } catch {
            return .failed(error)
        }
        if let standDown = current(generation, admitting: connection) {
            connection.close()
            return standDown
        }
        core.withLock { $0.unpresented = nil }
        defer { core.withLock { if $0.inFlight === connection { $0.inFlight = nil } } }
        let admission: Admission
        do throws(TerminalError) {
            admission = try connection.admit(token: token)
        } catch {
            connection.close()
            if case let .refused(refusal) = error, case .runner = door, refusal.code.isEmpty, takeReissue() { return .failed(error) }
            return Self.outcome(of: error, at: door)
        }
        core.withLock { $0.reissued = false }
        let restarted = core.withLock { core in
            guard let known = core.state.hostBootID else {
                core.state.hostBootID = admission.hostBootID
                return false
            }
            return known != admission.hostBootID
        }
        guard !restarted else {
            connection.close()
            return .finished(.hostRestarted)
        }
        let write: Bool
        var attachedShown = true
        do throws(TerminalError) {
            if case let .open(create) = core.withLock({ $0.intent }) {
                if let standDown = current(generation, creating: true) {
                    connection.close()
                    return standDown
                }
                do throws(TerminalError) {
                    try connection.request(.create(create))
                } catch {
                    var refused = false
                    if case .refused = error { refused = true }
                    answeredCreate(refused: refused)
                    throw error
                }
                core.withLock { $0.intent = .attach(session: create.session, write: true) }
                answeredCreate(refused: false)
            }
            guard case let .attach(session, wantsWrite) = core.withLock({ $0.intent }) else { return .failed(.closed) }
            write = wantsWrite
            if let standDown = current(generation) {
                connection.close()
                return standDown
            }
            let (takes, shown, resumeFrom) = core.withLock { ($0.takes, $0.presence.shown, $0.resumeFrom) }
            attachedShown = shown
            try connection.request(.attach(session: session, write: write, client: client, takes: takes, shown: shown, resumeFrom: resumeFrom, reads: SessionFolder.reads))
        } catch {
            connection.close()
            return Self.outcome(of: error, at: door)
        }
        connection.stream()
        let standDown: Outcome? = core.withLock { core in
            guard !core.closed else { return .finished(.closed) }
            guard !core.detaching, core.generation == generation else { return .detached }
            core.connection = connection
            core.inFlight = nil
            core.state.paused = false
            core.writing = write
            core.writerConfirmed = false
            core.takes = false
            core.accounting = !core.unconfirmed.isEmpty
            core.numbered = false
            core.presence.attached(saying: attachedShown, hostReads: admission.reads)
            return nil
        }
        if let standDown {
            connection.close()
            return standDown
        }
        alarm.clear()
        setPhase(.attached)
        let attached = now()
        var outcome = read(connection, since: attached)
        connection.close()
        core.withLock { core in
            if core.connection === connection {
                (core.connection, core.writerConfirmed) = (nil, false)
                core.presence.lost()
            }
            if case .dropped = outcome, core.detaching { outcome = .detached }
        }
        return outcome
    }

    /// Whether a ticket the host refused may be asked again: once, until the host next welcomes the session.
    private func takeReissue() -> Bool {
        core.withLock { core in
            defer { core.reissued = true }
            return !core.reissued
        }
    }

    /// Nil while the attempt of `generation` is still the session's, recording `connection` as the
    /// one being admitted, and, when `creating`, that its `Create` goes out now; else what it
    /// stands down as. Checked and recorded at once, so an end sees either no `Create` or one it
    /// waits for.
    private func current(_ generation: Int, admitting connection: Connection? = nil, creating: Bool = false) -> Outcome? {
        core.withLock { core in
            guard !core.closed else { return .finished(.closed) }
            guard !core.detaching, core.generation == generation else { return .detached }
            if let connection { core.inFlight = connection }
            if creating {
                core.beforeCreate = core.atHost
                core.atHost = .coming
            }
            return nil
        }
    }

    /// Returns once no `Create` is unanswered.
    private func createAnswered() async {
        await withCheckedContinuation { (answered: CheckedContinuation<Void, Never>) in
            let now = core.withLock { core -> Bool in
                guard core.atHost == .coming else { return true }
                core.createWaiters.append(answered)
                return false
            }
            if now { answered.resume() }
        }
    }

    /// The `Create` was answered, or its connection lost: whoever waits for it goes on. Refused, the
    /// host made nothing of it; made, or its answer lost, only the host can say whether it holds it.
    private func answeredCreate(refused: Bool) {
        let waiters = core.withLock { core in
            core.atHost = refused ? core.beforeCreate : .maybe
            defer { core.createWaiters = [] }
            return core.createWaiters
        }
        waiters.forEach { $0.resume() }
    }

    /// What an error before the attach means: the host's refusal, another protocol's magic and a
    /// broken protocol end the session; anything else is a failed attempt, to try again.
    private static func outcome(of error: TerminalError, at door: Door) -> Outcome {
        switch error {
        case let .refused(refusal): .finished(.refused(refusal))
        case .otherProtocol: .finished(.refused(HostRefusal(message: otherVersion(at: door), remedy: [], code: HostRefusal.otherVersion)))
        case let .protocolViolation(what): .finished(.protocolViolation(what))
        default: .failed(error)
        }
    }

    /// What a host whose magic is not this protocol's is said as: another version of Sail's, with
    /// no guess at which side is older.
    public static func otherVersion(at door: Door) -> String {
        guard case .runner = door else { return Said.sentence(TerminalError.otherProtocol.description) }
        return "This app and that runner are different versions of Sail, so they cannot talk. Bring both to the same version, then open it again."
    }

    /// Reads the attached stream until it ends. The read blocks in `recv()`, which the host's close
    /// ends: on macOS a unix-socket peer that only shuts down may not wake it, and our hosts close.
    private func read(_ connection: Connection, since attached: ContinuousClock.Instant) -> Outcome {
        do throws(TerminalError) {
            while let frame = try connection.next() {
                if let outcome = take(frame, from: connection) { return outcome }
            }
            return .dropped(.closed, attachedFor: now() - attached)
        } catch let .protocolViolation(what) {
            return .finished(.protocolViolation(what))
        } catch {
            return .dropped(error, attachedFor: now() - attached)
        }
    }

    /// Takes one frame of the attached stream, in order; an outcome when it ends the connection.
    private func take(_ frame: Frame, from connection: Connection) -> Outcome? {
        switch frame {
        case let .output(applied, bytes):
            guard (-1 ... Self.largestApplied).contains(applied) else {
                return .finished(.protocolViolation("it named input \(applied) applied, outside -1 through \(Self.largestApplied)"))
            }
            account(applied)
            tap(bytes)
            let effects = Signposts.outputToScreen { screen.feed(bytes) }
            core.withLock { core in
                if !core.replaying, core.resumeFrom >= 0 { core.resumeFrom += Int64(bytes.count) }
                core.state.outputs += 1
            }
            let updated = now()
            latency.withLock { $0.screenUpdated(at: updated) }
            sendInput(effects.reply, handedIn: nil)
            let writing = core.withLock { $0.writing }
            effects.events.filter { writing || !$0.writesTheClipboard }.forEach { emit(.screen($0)) }
            screenChanged(at: updated)
            armHoldTick()
        case let .replayBegin(safe, resumed, offset):
            screen.beginReplay(resumed: resumed)
            presenceOrder.withLock { _ in
                let owed = core.withLock { core in
                    core.replaying = true
                    (core.resumeFrom, core.replayOffset, core.replayResumed) = (-1, max(offset, -1), resumed)
                    return core.presence.replayBegan(offset: offset)
                }
                if let owed { send(owed, on: connection) }
            }
            emit(.replay(safe: safe))
        case let .cwd(path):
            guard !path.isEmpty else { break }
            core.withLock { $0.state.cwd = path }
            emit(.cwd(path))
        case let .program(argv0, argv1):
            core.withLock { $0.state.program = SessionProgram(argv0: argv0, argv1: argv1) }
            emit(.program(argv0: argv0, argv1: argv1))
        case .replayEnd:
            screen.endReplay(scrolling: !core.withLock { $0.replayResumed })
            let (focused, refit) = core.withLock { core in
                core.replaying = false
                core.resumeFrom = core.replayOffset
                core.replays += 1
                if core.accounting {
                    core.state.possiblyLostInputs += core.unconfirmed.count
                    core.unconfirmed = []
                    core.accounting = false
                }
                // On an attach the host says who writes after the replay ends; this refits only a resync's replay, while writing.
                let refit = core.writing && core.writerConfirmed ? core.viewSize.flatMap { $0 == core.ptySize ? nil : $0 } : nil
                if refit != nil { core.ptySize = refit }
                return (core.focused, refit)
            }
            if !focused {
                sendInput(screen.focus(false), handedIn: nil)
            }
            sendInput(screen.schemeReport(), handedIn: nil)
            if let refit { give(refit, on: connection) }
            screenChanged(at: now())
        case let .resized(size):
            if Self.sizeless(size) {
                let fit = core.withLock { core -> TerminalSize? in
                    guard core.writing, core.writerConfirmed, let view = core.viewSize else { return nil }
                    core.ptySize = view
                    return view
                }
                if let fit { give(fit, on: connection) }
                break
            }
            guard Self.fits(GridSize(columns: Int(size.columns), rows: Int(size.rows))) else {
                return .finished(.protocolViolation("it resized the session to \(size.columns)x\(size.rows), beyond \(Self.largestGrid)"))
            }
            core.withLock { ($0.ptySize, $0.sizedByView) = (size, false) }
            try? settleScreen()
            emit(.resized(size))
            screenChanged(at: now())
        case let .writerChanged(fde, yours):
            let (granted, fit) = core.withLock { core -> (Bool, TerminalSize?) in
                core.state.writer = fde
                let granted = yours && !core.writing
                // Becoming the writer on this connection (its attach, or taking the keyboard) gives the pty the view's size even
                // when it is the pty's own: the host then raises `SIGWINCH`, so a full-screen program redraws (WIRE.md 4n, I27).
                // Once per becoming: a resync's `WriterChanged` to a client that already writes gives a size only if it differs.
                let becoming = yours && !core.writerConfirmed
                (core.writing, core.writerConfirmed) = (yours, yours)
                guard yours else { return (false, nil) }
                if granted, case let .attach(session, _) = core.intent { core.intent = .attach(session: session, write: true) }
                if becoming, core.viewSize == nil { core.owed = true }
                guard let view = core.viewSize, becoming || view != core.ptySize else { return (granted, nil) }
                core.ptySize = view
                return (granted, view)
            }
            if let fit { give(fit, on: connection) } else { try? settleScreen() }
            if granted {
                sendInput(screen.schemeReport(), handedIn: nil)
            }
            emit(.writerChanged(fde, yours: yours))
        case .paused:
            core.withLock { $0.state.paused = true }
            emit(.paused)
        case .continued:
            core.withLock { $0.state.paused = false }
            emit(.continued)
        case let .sessionEnded(reason):
            return .finished(.ended(reason))
        case let .refused(refusal):
            if refusal.message == Self.notWriter {
                core.withLock { ($0.writing, $0.writerConfirmed) = (false, false) }
                try? settleScreen()
            }
            emit(.refused(refusal))
        case .accepted:
            if core.withLock({ $0.detaching }) { return .detached }
        default:
            return .finished(.protocolViolation("it sent \(frame.name) to an attached client"))
        }
        return nil
    }

    /// What an `Output` naming input `applied` as the host's last says of the input this client
    /// sent. In a replay it says what the host applied before this attach: inputs written into a
    /// lost connection and numbered above it never reached the program, and are counted dropped.
    /// Live, it confirms inputs and marks their echo. The first `Output` after an attach also
    /// moves this client's numbering above the session's, so its marks are its own.
    private func account(_ applied: Int64) {
        let replaying = core.withLock { core in
            if core.replaying, core.accounting {
                core.state.possiblyLostInputs += core.unconfirmed.filter { $0 > applied }.count
                core.unconfirmed = []
                core.accounting = false
            } else if !core.replaying {
                core.unconfirmed.removeAll { $0 <= applied }
                core.appliedThrough = max(core.appliedThrough, applied)
            }
            if !core.numbered {
                core.numbered = true
                sequence.withLock { $0 = max($0, applied) }
            }
            return core.replaying
        }
        if !replaying {
            latency.withLock { $0.echoed(through: applied, at: now()) }
        }
    }

    /// Sends input when attached. Input the person handed in (`handedIn` set) is dropped and
    /// counted otherwise, and tracked until the host names it applied; the terminal's own answers
    /// are dropped uncounted, and not sent at all while they are muted.
    private func sendInput(_ bytes: [UInt8], handedIn: ContinuousClock.Instant?) {
        guard !bytes.isEmpty else { return }
        let connection = core.withLock { core -> Connection? in
            guard case .attached = core.state.phase, !core.detaching, let connection = core.connection else {
                if handedIn != nil { core.state.droppedInputs += 1 }
                return nil
            }
            return handedIn == nil && !core.writing ? nil : connection
        }
        guard let connection else { return }
        do throws(TerminalError) {
            let last = try connection.sendInput(bytes) { sequence.withLock { $0 &+= 1; return $0 } }
            guard let handedIn else { return }
            let written = now()
            latency.withLock { $0.sent(last, handedIn: handedIn, written: written) }
            core.withLock { core in
                guard last > core.appliedThrough else { return }
                if core.unconfirmed.count == Self.unconfirmedLimit { core.unconfirmed.removeFirst() }
                core.unconfirmed.append(last)
            }
        } catch {
            connection.close()
        }
    }

    private func send(_ frame: Frame, on connection: Connection) {
        do throws(TerminalError) {
            try connection.send(frame)
        } catch {
            connection.close()
        }
    }

    /// This client, the writer as the host said, gives the pty its view's `size` (already its `ptySize`): its screen takes it at
    /// once, as the program draws at it from now on (the host tells a writer no size of its own), and the host is told. A screen
    /// left at a size the host announced before would take the program's redraw at the new size and wrap it.
    private func give(_ size: TerminalSize, on connection: Connection) {
        try? settleScreen()
        core.withLock { $0.owed = false }
        send(.resize(size), on: connection)
    }

    /// The screen is the pty's size as this client knows it; the view's size applies only while this client writes (WIRE.md 4n,
    /// I26: one pty size, the writer's; a writer's `Resize` is never echoed to it, so it sizes its own screen; others are told
    /// `Resized`). So: its
    /// view's while the host said it writes and the view changed or was given since the host last announced a size, else the
    /// size the host gave the pty (its view's before any); resized only where it is not already, what that owes the program
    /// answered. Asked after every change of the view's size, the pty's or who writes, from any thread: the size is read when it
    /// is given, one at a time, so the last ask leaves the screen at the last state's size.
    /// It is decided and done under `core`, from whichever thread asks (the view's on the main thread, the host's on the
    /// connection's), so the size the state asks for and the size the screen is given are one; the answer the resize owes the
    /// program is sent once `core` is let go. The screen's own lock is taken inside `core`, never the other way round.
    private func settleScreen() throws(ScreenError) {
        let reply = try core.withLock { (core: inout Core) throws(ScreenError) -> [UInt8] in
            let byView = core.writing && core.writerConfirmed && core.sizedByView
            guard let target = byView ? core.viewSize ?? core.ptySize : core.ptySize ?? core.viewSize else { return [] }
            let grid = GridSize(columns: Int(target.columns), rows: Int(target.rows))
            guard grid != screen.size else { return [] }
            if target != core.ptySize { core.owed = true }
            return try screen.resize(grid).reply
        }
        sendInput(reply, handedIn: nil)
    }

    /// The view's size, once it held, to the host, unless this client writes, the pty already has that size and the host is not owed
    /// it (`Core.owed`): the host raises `SIGWINCH` even for a size it has, so the program would redraw its whole screen for nothing
    /// (a layout pass that never changed the grid). A view that left the pty's size and came back within the hold did change the
    /// local screen, and the program is told so it redraws it. Becoming the writer sends the same size on purpose (I27). A reader's
    /// `Resize` the host ignores, and its `ptySize` is the host's, not what it sent, so it is not compared.
    private func sendViewSize() {
        let (connection, size) = core.withLock { core -> (Connection?, TerminalSize?) in
            let writes = core.writing && core.writerConfirmed
            guard !writes || core.viewSize != core.ptySize || core.owed else { return (nil, nil) }
            core.owed = false
            if core.connection != nil, writes { core.ptySize = core.viewSize }
            return (core.connection, core.viewSize)
        }
        guard let connection, let size else { return }
        send(.resize(size), on: connection)
    }

    /// When output left the program's render hold open, a screen tick at the hold's limit, on a
    /// timer of its own: the frame then goes on without the program, and a renderer that draws only
    /// on a tick draws it.
    private func armHoldTick() {
        guard let remaining = screen.holdRemaining else { return }
        let next = after(remaining) { [weak self] in
            guard let self else { return }
            screenChanged(at: now())
        }
        let previous = core.withLock { core in
            defer { core.holdTimer = next }
            return core.holdTimer
        }
        previous?.cancel()
    }

    private func setPhase(_ phase: SessionPhase) {
        let changed = core.withLock { core in
            guard !core.closed || phase == .ended(.closed), core.state.phase != phase else { return false }
            if case .ended = core.state.phase { return false }
            core.state.phase = phase
            return true
        }
        guard changed else { return }
        emit(.phase(phase))
    }

    private func finish(_ end: SessionEnd) {
        core.withLock { $0.supervisor = nil }
        setPhase(.ended(end))
        eventSink.finish()
    }

    private func emit(_ event: SessionEvent) {
        eventSink.yield(event)
    }

    /// A size of no columns or no rows, which a host from before I25 took from a client with no terminal (a CLI under `script`)
    /// and announces: ignored, the screen kept at its size and the session attached; a writer gives the pty its own size back,
    /// as that host takes it. Any other size beyond ``largestGrid`` still ends the session.
    static func sizeless(_ size: TerminalSize) -> Bool {
        size.columns == 0 || size.rows == 0
    }

    private static func fits(_ size: GridSize) -> Bool {
        (1 ... largestGrid.columns).contains(size.columns) && (1 ... largestGrid.rows).contains(size.rows)
    }

    /// Whether asking again may get a ticket the API refused: an outage or a limit, not an answer.
    private static func passes(_ refusal: Refusal) -> Bool {
        refusal.code == .known(.terminalUnavailable) || refusal.code == .known(.rateLimited)
    }
}
