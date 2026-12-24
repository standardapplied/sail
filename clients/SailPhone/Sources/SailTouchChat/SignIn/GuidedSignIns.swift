import Foundation
import Observation
import SailAPI
import SailChat

/// Where a sign-in's sheet is up: the harness it signs in to, over which host.
public struct GuidedShown: Hashable, Sendable, Identifiable {
    public let harness: String
    public let host: SignInHost

    public var id: String {
        harness
    }
}

/// What a launch asks of a sign-in's sheet once its page is given: the page taken as opened, words in the field as the person's, sent
/// at once where it `submits`. Only the one who composes the app asks it (the demo's frames); the app itself asks nothing.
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

/// The person's sign-ins that the server drives (WIRE.md 4zk): one per harness, each on a sheet over the place that asked, never a
/// terminal. Starting one asks the server for its page (up to 20 s), then the sheet offers it: a code pasted from it back to the
/// server (`paste_code`), or a code shown to enter on it while the server waits for the browser's approval (`device_code`, read
/// again every ``pollEvery`` only while its sheet shows and the app is in front, and once as the app comes back). Done, its sheet goes
/// by itself, and the rows say the person is signed in as the server's `agent_auth.changed` tells them. Going to the browser and back
/// keeps it: it lives on the server, and is read again as the app comes back. The sheet put away (Cancel, a swipe) cancels it there
/// and forgets it; an answer that lands after that changes nothing shown, and a flow it started is cancelled too. Signing out forgets
/// every one. Its page, its codes and its id are credentials (``GuidedFlow``): never logged, never restored, gone with it.
@MainActor @Observable
public final class GuidedSignIns {
    /// How often a code entered on the page is asked about while its sheet waits for the approval.
    public static let pollEvery = Duration.seconds(3)

    /// By harness, the sign-in held, while its sheet shows.
    public private(set) var flows: [String: GuidedFlow] = [:]
    /// The sheet up, and over which host.
    public private(set) var shown: GuidedShown?
    /// Whether the app is in front: a flow is asked about only then.
    public private(set) var inFront = true

    @ObservationIgnored private let client: @MainActor () -> SailClient?
    @ObservationIgnored private let now: @MainActor () -> Date
    /// Counts the people these sign-ins were held for: an answer to one asked before the last sign-out is dropped.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var attempts = 0
    @ObservationIgnored private var launches: [String: GuidedSignInLaunch] = [:]
    /// Every request on its way, by its number, which a test waits on.
    @ObservationIgnored private var running: [Int: Task<Void, Never>] = [:]
    @ObservationIgnored private var issued = 0

    /// `client` is the API as the person signed in now, nil when no one is; `now` the clock a flow's end is judged by.
    public init(client: @escaping @MainActor () -> SailClient?, now: @escaping @MainActor () -> Date = { Date() }) {
        self.client = client
        self.now = now
    }

    /// The sign-in of `harness` held, if any.
    public func flow(of harness: String) -> GuidedFlow? {
        flows[harness]
    }

    // MARK: Starting

    /// Signs the person in to `harness` (called `named`), in thread `thread`'s computer where it names one, on a sheet over `host`:
    /// the one held shown again, else one started. Nothing while no one is signed in.
    public func start(_ harness: String, named: String, thread: String?, host: SignInHost) {
        if flows[harness] != nil {
            shown = GuidedShown(harness: harness, host: host)
            return
        }
        guard client() != nil else { return }
        shown = GuidedShown(harness: harness, host: host)
        begin(GuidedFlow(harness: harness, named: named, thread: thread, attempt: next()))
    }

    /// As a launch asks: the sheet of `launch`'s harness over `host`, its field filled (and sent) once its code is asked for.
    public func launch(_ launch: GuidedSignInLaunch, host: SignInHost = .app) {
        launches[launch.harness] = launch
        start(launch.harness, named: launch.named, thread: nil, host: host)
    }

    /// A sign-in over: asked afresh, on the sheet that shows it.
    public func startAgain(_ harness: String) {
        guard let flow = flows[harness], case .ended = flow.stage else { return }
        begin(GuidedFlow(harness: harness, named: flow.named, thread: flow.thread, attempt: next()))
    }

    private func next() -> Int {
        attempts += 1
        return attempts
    }

    private func begin(_ flow: GuidedFlow) {
        flows[flow.harness] = flow
        let (harness, attempt, thread) = (flow.harness, flow.attempt, flow.thread)
        send { (client: SailClient) async -> @MainActor (GuidedSignIns) -> Void in
            let answer = await Self.answer { () async throws(SailError) -> GuidedSignIn in try await client.send(try .startAgentSignIn(harness, thread: thread)) }
            return { (signIns: GuidedSignIns) in signIns.started(answer, harness: harness, attempt: attempt, client: client) }
        }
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
            flows[harness]?.stage = .ended(Self.words(error))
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
        guard var flow = flows[harness], case var .pasting(paste) = flow.stage, !paste.sending else { return }
        flow.code = code
        if case .refused? = paste.said { paste.said = nil }
        flow.stage = .pasting(paste)
        flows[harness] = flow
    }

    /// The person opened the page: next, they paste its code, or approve there.
    public func openedPage(of harness: String) {
        flows[harness]?.opened = true
    }

    /// Whether the code may be sent now: one is typed, none is on its way, and its last sending was not left unconfirmed (Try again
    /// reads the flow first).
    public func sends(_ harness: String) -> Bool {
        guard let flow = flows[harness], case let .pasting(paste) = flow.stage else { return false }
        return !paste.sending && paste.said != .unconfirmed && !Self.trimmed(flow.code).isEmpty
    }

    /// Sends the code typed. Its answers: done, and the sheet goes; refused in words that let it be typed again (`422`, or any other
    /// refusal that took nothing), said under the field with the field kept; refused for good (`409`, `404`), the server's words with
    /// a sign-in afresh; no answer (`504`, the network), said unconfirmed, the code kept and never sent again by itself.
    public func submit(_ harness: String) {
        guard sends(harness), var flow = flows[harness], case var .pasting(paste) = flow.stage, let id = flow.id else { return }
        paste.sending = true
        paste.said = nil
        flow.stage = .pasting(paste)
        flows[harness] = flow
        send(code: Self.trimmed(flow.code), id: id, harness: harness, attempt: flow.attempt)
    }

    /// After a sending left unconfirmed: the flow is read first, the code sent again only where the server still asks for it.
    public func tryAgain(_ harness: String) {
        guard let flow = flows[harness], case var .pasting(paste) = flow.stage, paste.said == .unconfirmed, !flow.reading else { return }
        paste.sending = true
        flows[harness]?.stage = .pasting(paste)
        read(harness) { [weak self] in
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
    }

    private func send(code: String, id: String, harness: String, attempt: Int) {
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
            if Self.over(error) {
                end(harness, Self.words(error))
            } else if error.tookNothing {
                paste.said = .refused(Self.words(error))
                flow.stage = .pasting(paste)
                flows[harness] = flow
            } else {
                paste.said = .unconfirmed
                flow.stage = .pasting(paste)
                flows[harness] = flow
            }
        }
    }

    // MARK: Reading it again

    /// Whether the flow shown is asked about now: a code entered on its page awaits the approval, its sheet shows, and the app is in
    /// front; never while a read is on its way.
    public var polls: Bool {
        guard inFront, let shown, let flow = flows[shown.harness], case .approving = flow.stage else { return false }
        return !flow.reading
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
        read(shown.harness) { } otherwise: { [weak self] in self?.end(shown.harness, GuidedSignInWords.expired) }
    }

    /// Reads the flow of `harness` and places what the server says; `then` is told where it still asks for a code, `otherwise` where
    /// the server could not be asked.
    private func read(_ harness: String, then: @escaping @MainActor @Sendable () -> Void = {}, otherwise: @escaping @MainActor @Sendable () -> Void = {}) {
        guard let flow = flows[harness], let id = flow.id, !flow.reading else { return }
        flows[harness]?.reading = true
        let attempt = flow.attempt
        send { (client: SailClient) async -> @MainActor (GuidedSignIns) -> Void in
            let answer = await Self.answer { () async throws(SailError) -> GuidedSignIn in try await client.send(.agentSignIn(harness, id: id)) }
            return { (signIns: GuidedSignIns) in signIns.read(answer, harness: harness, attempt: attempt, then: then, otherwise: otherwise) }
        }
    }

    private func read(
        _ answer: Result<GuidedSignIn, SailError>, harness: String, attempt: Int, then: @MainActor () -> Void, otherwise: @MainActor () -> Void
    ) {
        guard flows[harness]?.attempt == attempt else { return }
        flows[harness]?.reading = false
        switch answer {
        case let .success(snapshot):
            apply(snapshot, to: harness)
            if case .pasting? = flows[harness]?.stage { then() }
        case let .failure(error):
            if Self.over(error) { end(harness, Self.words(error)) } else { otherwise() }
        }
    }

    // MARK: Where it stands

    /// What the server says of the flow, placed: done, and its sheet goes; failed or expired, in its words; else its page and codes,
    /// what the person typed kept.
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
            var paste = GuidedFlow.Paste(url: url, codeHint: snapshot.codeHint, hint: snapshot.hint)
            if case let .pasting(held) = flow.stage { (paste.sending, paste.said) = (held.sending, held.said) }
            flow.stage = .pasting(paste)
        case .known(.awaitingBrowser):
            guard let url = snapshot.url, let code = snapshot.userCode else { return }
            flow.stage = .approving(GuidedFlow.Device(url: url, userCode: code, hint: snapshot.hint))
        case .known(.starting), .unknown:
            break
        }
        flow.expiresAt = snapshot.expiresAt ?? flow.expiresAt
        flows[harness] = flow
    }

    /// Done: the flow forgotten, its sheet gone by itself.
    private func finish(_ harness: String) {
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
    private func send(_ request: @escaping @Sendable (SailClient) async -> @MainActor (GuidedSignIns) -> Void) {
        guard let client = client() else { return }
        let generation = generation
        track(Task { [weak self] in
            let place = await request(client)
            guard let self, generation == self.generation else { return }
            place(self)
        })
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

    /// Whether the server no longer holds the flow.
    private static func gone(_ error: SailError) -> Bool {
        if case let .refused(refusal) = error { refusal.code == .known(.notFound) } else { false }
    }

    /// Whether the server ended the flow for good: refused, expired, or no longer held.
    private static func over(_ error: SailError) -> Bool {
        guard case let .refused(refusal) = error else { return false }
        return refusal.code == .known(.conflict) || refusal.code == .known(.notFound)
    }

    /// Why it did not go, in the server's words, scrubbed of any code by the server; else the network's.
    private static func words(_ error: SailError) -> String {
        if gone(error) { return GuidedSignInWords.gone }
        return ChatWords.refusal(error) ?? error.description
    }

    private static func trimmed(_ code: String) -> String {
        code.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
