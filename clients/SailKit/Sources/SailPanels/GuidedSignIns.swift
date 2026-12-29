import Foundation
import Observation
import SailAPI
import SailChat

/// Where a sign-in's sheet stands: over the app (a thread's note), or over a sheet that offered it (the phone's People and agents),
/// which a sheet over the app could not stand on. Each host shows only the sheets asked from it.
public struct SignInHost: Hashable, Sendable {
    let name: String

    public init(_ name: String) {
        self.name = name
    }

    /// Over the app itself.
    public static let app = SignInHost("app")
}

/// Where a sign-in's sheet is up: the harness it signs in to, over which host.
public struct GuidedShown: Hashable, Sendable, Identifiable {
    public let harness: String
    public let host: SignInHost

    public var id: String {
        harness
    }
}

/// What a launch asks of a sign-in's sheet once its page is given: the page taken as opened, words in the field as the person's, sent
/// at once where it `submits`. Only the demo's launch asks it, for its frames; the app itself asks nothing.
public struct GuidedSignInLaunch: Equatable, Sendable {
    public let harness: String
    public let named: String
    public let opened: Bool
    public let typed: String?
    public let submits: Bool

    public init(harness: String, named: String, opened: Bool = false, typed: String? = nil, submits: Bool = false) {
        self.harness = harness
        self.named = named
        self.opened = opened
        self.typed = typed
        self.submits = submits
    }
}

/// The person's sign-ins that the server drives (WIRE.md 4zk), the one model the phone's sheet and the Mac's draw: one per harness, each
/// on a sheet over the place that asked, never a terminal. Starting one asks the server for its page (up to 20 s), then the sheet
/// offers it: a code pasted from it back to the server (`paste_code`), or a code shown to enter on it while the server waits for the
/// browser's approval (`device_code`, read again every ``pollEvery`` only while its sheet shows and the app is in front, and once as
/// the app comes back). Done, its sheet goes by itself, and the rows say the person is signed in as the server's `agent_auth.changed`
/// tells them; that word, heard while a sheet is up, closes it too. Going to the browser and back keeps it: it lives on the server,
/// and is read again as the app comes back. The sheet put away (Cancel, a swipe, the place under it gone) cancels it there and
/// forgets it; an answer that lands after that changes nothing shown, and a flow it started is cancelled too. Signing out forgets
/// every one.
///
/// What rows read (``holds(_:)``, ``shown``) is apart from what the sheet alone reads (``flows``: the code typed, a read on its way),
/// so typing a code or asking about the approval redraws no row. Its page, its codes and its id are credentials (``GuidedFlow``):
/// never logged, never restored, gone with it.
@MainActor @Observable
public final class GuidedSignIns {
    /// How often a code entered on the page, or one the server is still checking, is asked about while its sheet shows.
    public static let pollEvery = Duration.seconds(3)
    /// How many times a code the server said it was still checking is asked about before the sheet says it could not confirm it.
    public static let checksBeforeAsking = 10

    /// By harness, the sign-in held, while its sheet shows: what the sheet reads.
    public private(set) var flows: [String: GuidedFlow] = [:] {
        didSet {
            let harnesses = Set(flows.keys)
            if harnesses != held { held = harnesses }
        }
    }
    /// The harnesses a sign-in is held for: what a row reads, changed only as one is held or let go.
    public private(set) var held: Set<String> = []
    /// The sheet up, and over which host.
    public private(set) var shown: GuidedShown?
    /// Whether the app is in front: a flow is asked about only then.
    public private(set) var inFront = true
    /// How many sign-ins held here ended done: the person signed in. One left, ended or forgotten at a sign-out is not counted, so
    /// what follows it tells a sign-in made from a sheet put away.
    public private(set) var finished = 0

    @ObservationIgnored private let client: @MainActor () -> SailClient?
    @ObservationIgnored private let signedIn: @MainActor (String) -> Bool
    @ObservationIgnored private let now: @MainActor () -> Date
    /// Counts the people these sign-ins were held for: an answer to one asked before the last sign-out is dropped.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var attempts = 0
    @ObservationIgnored private var launches: [String: GuidedSignInLaunch] = [:]
    /// Every request on its way, by its number, which a test waits on.
    @ObservationIgnored private var running: [Int: Task<Void, Never>] = [:]
    @ObservationIgnored private var issued = 0

    /// `client` is the API as the person signed in now, nil when no one is; `signedIn` whether the agents' list held says the person is
    /// signed in to a harness now; `now` the clock a flow's end is judged by.
    public init(
        client: @escaping @MainActor () -> SailClient?, signedIn: @escaping @MainActor (String) -> Bool = { _ in false },
        now: @escaping @MainActor () -> Date = { Date() }
    ) {
        self.client = client
        self.signedIn = signedIn
        self.now = now
    }

    /// The sign-in of `harness` held, if any: the sheet's to read.
    public func flow(of harness: String) -> GuidedFlow? {
        flows[harness]
    }

    /// Whether a sign-in of `harness` is held: a row's to read.
    public func holds(_ harness: String) -> Bool {
        held.contains(harness)
    }

    // MARK: Starting

    /// Signs the person in to `harness` (called `named`), in thread `thread`'s sandbox where it names one, on a sheet over `host`:
    /// the one held shown again, else one started. Nothing while no one is signed in.
    public func start(_ harness: String, named: String, thread: String?, host: SignInHost) {
        if flows[harness] != nil {
            shown = GuidedShown(harness: harness, host: host)
            return
        }
        guard begin(GuidedFlow(harness: harness, named: named, thread: thread, attempt: next())) else { return }
        shown = GuidedShown(harness: harness, host: host)
    }

    /// As a launch asks: the sheet of `launch`'s harness over `host`, its field filled (and sent) once its code is asked for.
    public func launch(_ launch: GuidedSignInLaunch, host: SignInHost = .app) {
        launches[launch.harness] = launch
        start(launch.harness, named: launch.named, thread: nil, host: host)
    }

    /// A sign-in over: asked afresh, on the sheet that shows it; nothing changes where no request could go.
    public func startAgain(_ harness: String) {
        guard let flow = flows[harness], case .ended = flow.stage else { return }
        begin(GuidedFlow(harness: harness, named: flow.named, thread: flow.thread, attempt: next()))
    }

    private func next() -> Int {
        attempts += 1
        return attempts
    }

    /// Asks the server to start `flow`, held from then on; false, and nothing held, where no request could go.
    @discardableResult
    private func begin(_ flow: GuidedFlow) -> Bool {
        let (harness, attempt, thread) = (flow.harness, flow.attempt, flow.thread)
        let went = send { (client: SailClient) async -> @MainActor (GuidedSignIns) -> Void in
            let answer = await Self.answer { () async throws(SailError) -> GuidedSignIn in try await client.send(try .startAgentSignIn(harness, thread: thread)) }
            return { (signIns: GuidedSignIns) in signIns.started(answer, harness: harness, attempt: attempt, client: client) }
        }
        if went { flows[harness] = flow }
        return went
    }

    /// A start answered: the flow where it stands, or why it did not start. An answer to a start no longer held (the sheet put away,
    /// a sign-in afresh) shows nothing; a flow it opened is cancelled at the server, as the sheet put away would have.
    private func started(_ answer: Result<GuidedSignIn, SailError>, harness: String, attempt: Int, client: SailClient) {
        guard flows[harness]?.attempt == attempt else {
            if case let .success(late) = answer, Self.isOpen(late) { cancel(late.harness, id: late.id, client: client) }
            return
        }
        switch answer {
        case let .success(snapshot):
            flows[harness]?.id = snapshot.id
            apply(snapshot, to: harness)
            launched(harness)
        case let .failure(error):
            end(harness, Self.words(error))
        }
    }

    /// What a launch asked once the page is given: the page taken as opened, the field filled, and sent where it asks.
    private func launched(_ harness: String) {
        guard let launch = launches.removeValue(forKey: harness), flows[harness]?.url != nil else { return }
        if launch.opened { openedPage(of: harness) }
        if let typed = launch.typed { type(typed, in: harness) }
        if launch.submits { submit(harness) }
    }

    // MARK: The code

    /// The person typed or pasted into the code's field: what the server last refused of it is let go.
    public func type(_ code: String, in harness: String) {
        guard var flow = flows[harness], case var .pasting(paste) = flow.stage, !paste.busy else { return }
        flow.code = code
        if case .refused? = paste.said { paste.said = nil }
        flow.stage = .pasting(paste)
        flows[harness] = flow
    }

    /// The person opened the page: next, they paste its code, or approve there.
    public func openedPage(of harness: String) {
        flows[harness]?.opened = true
    }

    /// Whether the code may be sent now: the server named the flow, a code is typed, nothing is on its way or being checked, and its
    /// last sending was not left unconfirmed (Try again reads the flow first).
    public func sends(_ harness: String) -> Bool {
        guard let flow = flows[harness], flow.id != nil, case let .pasting(paste) = flow.stage else { return false }
        return !paste.busy && paste.said != .unconfirmed && !Self.trimmed(flow.code).isEmpty
    }

    /// Sends the code typed. Its answers (WIRE.md 4zk): done, and the sheet goes; refused in words that let it be typed again (`422`),
    /// said under the field with the field kept; a code of it already being verified (`409 sign_in_busy`), said checking and read as
    /// the sheet's clock ticks, nothing sent again and nothing said failed; a conflict (`409 conflict`: the harness refused it, the
    /// flow expired, or an older server's word that a code is being checked), the flow read before anything is said; gone (`404`);
    /// the harness slow to verify it (`504 sign_in_timed_out`), said unconfirmed in the server's words; and anything else (an older
    /// server's `503`, any other server error, the network), said unconfirmed in Sail's. Unconfirmed, the code is kept and never sent
    /// again before the flow is read.
    public func submit(_ harness: String) {
        guard sends(harness), var flow = flows[harness], case var .pasting(paste) = flow.stage, let id = flow.id else { return }
        let (code, attempt) = (Self.trimmed(flow.code), flow.attempt)
        guard send(code: code, id: id, harness: harness, attempt: attempt) else { return }
        paste.sending = true
        paste.said = nil
        flow.stage = .pasting(paste)
        flows[harness] = flow
    }

    /// After a sending left unconfirmed: the flow is read first, the code sent again only where the server still asks for it.
    public func tryAgain(_ harness: String) {
        guard let flow = flows[harness], case var .pasting(paste) = flow.stage, paste.said == .unconfirmed, !flow.reading else { return }
        let went = read(harness) { [weak self] in
            guard let self, case var .pasting(paste)? = self.flows[harness]?.stage else { return }
            paste.sending = false
            paste.said = nil
            self.flows[harness]?.stage = .pasting(paste)
            self.submit(harness)
        } otherwise: { [weak self] in
            guard let self, case var .pasting(paste)? = self.flows[harness]?.stage else { return }
            paste.sending = false
            self.flows[harness]?.stage = .pasting(paste)
        }
        guard went else { return }
        paste.sending = true
        flows[harness]?.stage = .pasting(paste)
    }

    @discardableResult
    private func send(code: String, id: String, harness: String, attempt: Int) -> Bool {
        send { (client: SailClient) async -> @MainActor (GuidedSignIns) -> Void in
            let answer = await Self.answer { () async throws(SailError) -> GuidedSignIn in
                try await client.send(try .submitAgentSignInCode(harness, id: id, code: code))
            }
            return { (signIns: GuidedSignIns) in signIns.sent(answer, harness: harness, attempt: attempt) }
        }
    }

    private func sent(_ answer: Result<GuidedSignIn, SailError>, harness: String, attempt: Int) {
        guard var flow = flows[harness], flow.attempt == attempt, case var .pasting(paste) = flow.stage else { return }
        paste.sending = false
        switch answer {
        case let .success(snapshot):
            flow.stage = .pasting(paste)
            flows[harness] = flow
            apply(snapshot, to: harness)
        case let .failure(error):
            var readsNow = false
            switch Self.code(of: error) {
            case .known(.invalidRequest)?:
                paste.said = .refused(Self.words(error))
            case .known(.signInBusy)?:
                paste.said = .checking
                flow.checks = 0
            case .known(.conflict)?:
                paste.said = .checking
                flow.checks = 0
                readsNow = true
            case .known(.notFound)?:
                return gone(harness)
            case .known(.signInTimedOut)?:
                paste.said = .unconfirmed
                paste.why = Self.words(error)
            default:
                paste.said = .unconfirmed
            }
            flow.stage = .pasting(paste)
            flows[harness] = flow
            if readsNow, !read(harness) { unconfirmed(harness) }
        }
    }

    // MARK: Reading it again

    /// Whether the flow shown is asked about now: a code entered on its page awaits the approval, or a code sent is still being
    /// checked; its sheet shows, and the app is in front; never while a read is on its way.
    public var polls: Bool {
        guard inFront, let shown, let flow = flows[shown.harness], !flow.reading else { return false }
        switch flow.stage {
        case .approving: return true
        case let .pasting(paste): return paste.said == .checking
        case .starting, .ended, .done: return false
        }
    }

    /// The sheet's clock ticked: the flow shown is asked about where it ``polls``.
    public func tick() {
        guard polls, let shown else { return }
        read(shown.harness)
    }

    /// The app came to the front, or left it. Back, the flow shown is read again at once: the person may have finished in the
    /// browser, or its time run out.
    public func front(_ inFront: Bool) {
        let back = inFront && !self.inFront
        self.inFront = inFront
        guard back, let shown, flows[shown.harness]?.open == true else { return }
        read(shown.harness)
    }

    /// When the flow shown ends by the server's clock, if it is open: its sheet reads it again then.
    public var endsAt: Date? {
        guard let shown, let flow = flows[shown.harness], flow.open else { return nil }
        return flow.expiresAt
    }

    /// The flow's time may have run out: read again where it has, and said expired where the server cannot be asked.
    public func expiryPassed() {
        guard let shown, let flow = flows[shown.harness], flow.open, let at = flow.expiresAt, now() >= at else { return }
        let went = read(shown.harness) { } otherwise: { [weak self] in self?.end(shown.harness, GuidedSignInWords.expired) }
        if !went { end(shown.harness, GuidedSignInWords.expired) }
    }

    /// Reads the flow of `harness` and places what the server says; `then` is told where it still asks for a code, `otherwise` where
    /// the server could not be asked. False, and nothing marked, where no request could go.
    @discardableResult
    private func read(
        _ harness: String, then: @escaping @MainActor @Sendable () -> Void = {}, otherwise: @escaping @MainActor @Sendable () -> Void = {}
    ) -> Bool {
        guard let flow = flows[harness], let id = flow.id, !flow.reading else { return false }
        let attempt = flow.attempt
        let went = send { (client: SailClient) async -> @MainActor (GuidedSignIns) -> Void in
            let answer = await Self.answer { () async throws(SailError) -> GuidedSignIn in try await client.send(.agentSignIn(harness, id: id)) }
            return { (signIns: GuidedSignIns) in signIns.read(answer, harness: harness, attempt: attempt, then: then, otherwise: otherwise) }
        }
        if went { flows[harness]?.reading = true }
        return went
    }

    /// A read answered: placed only on the flow it was asked of, while the server still names it and it is not over; a late one
    /// never revives a flow ended meanwhile.
    private func read(
        _ answer: Result<GuidedSignIn, SailError>, harness: String, attempt: Int, then: @MainActor () -> Void, otherwise: @MainActor () -> Void
    ) {
        guard let flow = flows[harness], flow.attempt == attempt else { return }
        flows[harness]?.reading = false
        if case .ended = flow.stage { return }
        guard flow.id != nil else { return }
        switch answer {
        case let .success(snapshot):
            apply(snapshot, to: harness)
            counted(harness)
            if case let .pasting(paste)? = flows[harness]?.stage, paste.said != .checking { then() }
        case let .failure(error):
            switch Self.code(of: error) {
            case .known(.notFound)?: gone(harness)
            case .known(.conflict)?: end(harness, Self.words(error))
            default: otherwise()
            }
        }
    }

    /// A read of a code still being checked counted: past ``checksBeforeAsking`` still asking for a code, the sheet says it could not
    /// confirm it, and Try again reads it once more before sending it again.
    private func counted(_ harness: String) {
        guard var flow = flows[harness], case var .pasting(paste) = flow.stage, paste.said == .checking else { return }
        flow.checks += 1
        if flow.checks >= Self.checksBeforeAsking { paste.said = .unconfirmed }
        flow.stage = .pasting(paste)
        flows[harness] = flow
    }

    /// A code's sending left unconfirmed: Try again reads the flow before it is sent again.
    private func unconfirmed(_ harness: String) {
        guard case var .pasting(paste)? = flows[harness]?.stage else { return }
        paste.said = .unconfirmed
        flows[harness]?.stage = .pasting(paste)
    }

    /// The server no longer holds the flow: done where the agents' list says the person is signed in now, else over.
    private func gone(_ harness: String) {
        if signedIn(harness) { finish(harness) } else { end(harness, GuidedSignInWords.gone) }
    }

    /// The agents' list read again says the person is signed in to `harness` (`agent_auth.changed`): its sheet, if up, has nothing
    /// left to do and goes.
    public func signedIn(to harness: String) {
        guard flows[harness] != nil else { return }
        finish(harness)
    }

    // MARK: Where it stands

    /// What the server says of the flow, placed: done, and its sheet goes; failed or expired, in its words; a page this app will not
    /// open (anything but `https`), over, and cancelled at the server; else its page and codes, what the person typed kept.
    private func apply(_ snapshot: GuidedSignIn, to harness: String) {
        guard var flow = flows[harness] else { return }
        switch snapshot.state {
        case .known(.completed):
            return finish(harness)
        case .known(.failed):
            return end(harness, snapshot.error ?? GuidedSignInWords.failed)
        case .known(.expired):
            return end(harness, snapshot.error ?? GuidedSignInWords.expired)
        case .known(.awaitingCode):
            guard let url = snapshot.url else { return }
            guard Self.opens(url) else { return refuse(harness) }
            var paste = GuidedFlow.Paste(url: url, codeHint: snapshot.codeHint, hint: snapshot.hint)
            if case let .pasting(held) = flow.stage { (paste.sending, paste.said, paste.why) = (held.sending, held.said, held.why) }
            flow.stage = .pasting(paste)
        case .known(.awaitingBrowser):
            guard let url = snapshot.url, let code = snapshot.userCode else { return }
            guard Self.opens(url) else { return refuse(harness) }
            flow.stage = .approving(GuidedFlow.Device(url: url, userCode: code, hint: snapshot.hint))
        case .known(.starting), .unknown:
            break
        }
        flow.expiresAt = snapshot.expiresAt ?? flow.expiresAt
        flows[harness] = flow
    }

    /// A page this app will not open: the flow cancelled at the server and said over, with a sign-in afresh.
    private func refuse(_ harness: String) {
        if let id = flows[harness]?.id, let client = client() { cancel(harness, id: id, client: client) }
        end(harness, GuidedSignInWords.unopenable)
    }

    /// Done: the flow forgotten, its sheet gone by itself.
    private func finish(_ harness: String) {
        if flows[harness] != nil { finished += 1 }
        flows[harness] = nil
        launches[harness] = nil
        if shown?.harness == harness { shown = nil }
    }

    /// Over, in `words`: what it held let go, a sign-in afresh offered.
    private func end(_ harness: String, _ words: String) {
        guard var flow = flows[harness] else { return }
        flow.stage = .ended(words)
        flow.code = ""
        flow.id = nil
        flow.expiresAt = nil
        flow.reading = false
        flows[harness] = flow
    }

    // MARK: Leaving

    /// The sheet of `harness` put away (Cancel, a swipe): the flow cancelled at the server where it is open there, and forgotten
    /// here, its codes with it. A start on its way, answered later, is cancelled then.
    public func leave(_ harness: String) {
        if shown?.harness == harness { shown = nil }
        launches[harness] = nil
        guard let flow = flows.removeValue(forKey: harness) else { return }
        if flow.open, let id = flow.id, let client = client() { cancel(harness, id: id, client: client) }
    }

    /// The sheet of `harness` over `host` went from the screen: where it went without being put away (the place under it torn
    /// down), the flow is left as if it were.
    public func disappeared(_ harness: String, from host: SignInHost) {
        guard shown == GuidedShown(harness: harness, host: host) else { return }
        leave(harness)
    }

    /// The person signed out, or another signed in: every flow forgotten, nothing cancelled (the session that held them is gone), and
    /// every answer still on its way dropped.
    public func endAll() {
        generation += 1
        flows = [:]
        launches = [:]
        shown = nil
    }

    private func cancel(_ harness: String, id: String, client: SailClient) {
        track(Task { _ = try? await client.send(.cancelAgentSignIn(harness, id: id)) })
    }

    // MARK: Requests

    /// Sends what `request` asks with the person's API, now; what it answers is placed only while the same person is signed in.
    /// False where no one is, and nothing was sent.
    @discardableResult
    private func send(_ request: @escaping @Sendable (SailClient) async -> @MainActor (GuidedSignIns) -> Void) -> Bool {
        guard let client = client() else { return false }
        let generation = generation
        track(Task { [weak self] in
            let place = await request(client)
            guard let self, generation == self.generation else { return }
            place(self)
        })
        return true
    }

    private func track(_ task: Task<Void, Never>) {
        issued += 1
        let number = issued
        running[number] = task
        Task { [weak self] in
            await task.value
            self?.running[number] = nil
        }
    }

    /// Every request on its way answered: what a test waits on.
    func settle() async {
        while let (number, task) = running.first {
            await task.value
            running[number] = nil
        }
    }

    // MARK: Reading the server's answers

    private nonisolated static func answer(_ ask: @Sendable () async throws(SailError) -> GuidedSignIn) async -> Result<GuidedSignIn, SailError> {
        do throws(SailError) {
            return .success(try await ask())
        } catch {
            return .failure(error)
        }
    }

    private static func isOpen(_ snapshot: GuidedSignIn) -> Bool {
        snapshot.state == .known(.awaitingCode) || snapshot.state == .known(.awaitingBrowser)
    }

    /// Whether this app opens `address`: an `https` page alone.
    private static func opens(_ address: String) -> Bool {
        URL(string: address)?.scheme?.lowercased() == "https"
    }

    /// The code of the server's refusal; nil for any other failure.
    private static func code(of error: SailError) -> Open<ErrorCode>? {
        if case let .refused(refusal) = error { refusal.code } else { nil }
    }

    /// Why it did not go, in the server's words, scrubbed of any code by the server; else the network's.
    private static func words(_ error: SailError) -> String {
        if code(of: error) == .known(.notFound) { return GuidedSignInWords.gone }
        return ChatWords.refusal(error) ?? error.description
    }

    private static func trimmed(_ code: String) -> String {
        code.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
