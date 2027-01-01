import Foundation
import SailAPI
import SailKitTestSupport
import SailPanels
import SailSurface
import SailTerminal
import SailVT
import Synchronization
@testable import SailPhoneTerminals

/// A session link played by a test: what it was told is kept, its phase is the test's, and what ending it comes to is the test's.
final class FakeSession: SessionLink, @unchecked Sendable {
    let screen: Screen
    let events: AsyncStream<SessionEvent>
    private let sink: AsyncStream<SessionEvent>.Continuation
    private let state = Mutex(State())

    struct State {
        var phase = SessionPhase.connecting
        var calls: [String] = []
        var ending = EndOutcome.ended
        var outputs = 0
    }

    init() throws {
        screen = try Screen(size: GridSize(columns: 80, rows: 24), scrollbackBytes: 1 << 16, palette: .dark)
        (events, sink) = AsyncStream.makeStream(of: SessionEvent.self)
    }

    var calls: [String] { state.withLock { $0.calls } }
    func phase(is phase: SessionPhase) {
        state.withLock { $0.phase = phase }
        sink.yield(.phase(phase))
    }
    func said(_ event: SessionEvent) { sink.yield(event) }
    func ends(as outcome: EndOutcome) { state.withLock { $0.ending = outcome } }
    private func log(_ call: String) { state.withLock { $0.calls.append(call) } }

    var phase: SessionPhase { state.withLock { $0.phase } }
    var outputs: Int { state.withLock { $0.outputs } }
    /// The screen took one more output.
    func took() { state.withLock { $0.outputs += 1 } }
    func start() { log("start") }
    func setShown(_ shown: Bool) { log("shown:\(shown)") }
    func reconnectNow() { log("reconnect") }
    func detach() { log("detach") }
    func endAtHost() async -> EndOutcome {
        log("end")
        return state.withLock { $0.ending }
    }

    func onScreenChange(_: (@Sendable (ContinuousClock.Instant) -> Void)?) {}
    func send(_: KeyInput) {}
    func paste(_: String, confirmed _: Bool) -> PasteOutcome { .send([]) }
    func send(_: MouseInput) {}
    func scroll(lines _: Int, x _: Double, y _: Double) {}
    func setFocused(_: Bool) {}
    func setPalette(_: Palette) throws(ScreenError) {}
    func resize(_: GridSize) throws(ScreenError) {}
    func setCellPixels(width _: Int, height _: Int) throws(ScreenError) {}
}

/// Links made by a test: every session attached or opened is a ``FakeSession`` kept here, in order, unless the test has it refused.
@MainActor
final class FakeLinks: TerminalLinks {
    var made: [String: [FakeSession]] = [:]
    var refuse: SailError?
    var attached: [String] = []
    var nextOpened = "app-new"
    var running: Set<String> = []
    var woken: Set<String> = []
    /// With `gated`, an attach, a new session and a sign-in wait until the test answers it, in the order they came: nil answers with a session, an error refuses.
    var gated = false
    private var waiting: [CheckedContinuation<SailError?, Never>] = []

    var waits: Int { waiting.count }

    func answer(_ index: Int, _ error: SailError?) {
        waiting[index].resume(returning: error)
    }

    func attach(thread _: String, session: String, reach _: Reach) async throws(SailError) -> any SessionLink {
        attached.append(session)
        if gated, let error = await withCheckedContinuation({ (wait: CheckedContinuation<SailError?, Never>) in waiting.append(wait) }) { throw error }
        if let refuse { throw refuse }
        let link = try Self.session()
        made[session, default: []].append(link)
        return link
    }

    func open(thread _: String, reach _: Reach) async throws(SailError) -> (session: String, link: any SessionLink) {
        if gated, let error = await withCheckedContinuation({ (wait: CheckedContinuation<SailError?, Never>) in waiting.append(wait) }) { throw error }
        if let refuse { throw refuse }
        let link = try Self.session()
        made[nextOpened, default: []].append(link)
        return (nextOpened, link)
    }

    /// The sign-ins asked, by harness and the thread named, in order.
    var signIns: [(harness: String, thread: String?)] = []
    var nextSignIn = "signin-00000001"

    func signIn(to harness: String, thread: String?, reach _: Reach) async throws(SailError) -> (session: String, link: any SessionLink) {
        signIns.append((harness, thread))
        if gated, let error = await withCheckedContinuation({ (wait: CheckedContinuation<SailError?, Never>) in waiting.append(wait) }) { throw error }
        if let refuse { throw refuse }
        let link = try Self.session()
        made[nextSignIn, default: []].append(link)
        return (nextSignIn, link)
    }

    /// The template terminals asked, by slug, and what each one's tickets ask of the person's press.
    var templates: [String] = []
    var pressed: (@MainActor @Sendable () -> Bool)?
    var nextTemplate = "tmpl-shell"

    func template(
        _ slug: String, me _: String, reach _: Reach, pressed: @escaping @MainActor @Sendable () -> Bool
    ) async throws(SailError) -> (session: String, link: any SessionLink) {
        templates.append(slug)
        self.pressed = pressed
        if gated, let error = await withCheckedContinuation({ (wait: CheckedContinuation<SailError?, Never>) in waiting.append(wait) }) { throw error }
        if let refuse { throw refuse }
        let link = try Self.session()
        made[nextTemplate, default: []].append(link)
        return (nextTemplate, link)
    }

    func computers(running: Set<String>) -> Set<String> {
        self.running = running
        return woken
    }

    private static func session() throws(SailError) -> FakeSession {
        do { return try FakeSession() } catch { throw .unsendable("\(error)") }
    }

    func link(_ session: String) -> FakeSession? { made[session]?.last }
}

/// The API as a test serves it: `GET /v1/terminals` with the sessions `names` of one thread, each asking nothing but `asking`.
struct Asks: Sendable {
    let kind: String
    var why: String?
    var body: String?

    var json: [String: Any] {
        var json: [String: Any] = ["kind": kind, "at": "2026-11-27T09:00:00.000Z"]
        json["why"] = why
        json["body"] = body
        return json
    }
}

actor Server: Transport {
    static let thread = "00000000-0000-7000-8000-000000000046"
    var names: [String]
    var asking: [String: Asks]
    var attached: [String: Int]
    private(set) var reads = 0

    init(names: [String], asking: [String: Asks] = [:], attached: [String: Int] = [:]) {
        self.names = names
        self.asking = asking
        self.attached = attached
    }

    func list(_ names: [String]) {
        self.names = names
    }

    func send(_ request: HTTPRequest) throws(SailError) -> HTTPResponse {
        guard request.method == .get, request.path == "/v1/terminals" else { throw .unreachable("no answer for \(request.route)") }
        reads += 1
        let sessions = names.map { name -> [String: Any] in
            var session: [String: Any] = [
                "name": name, "opener": "sam", "attached": attached[name] ?? 0, "command": ["bash", "-l"], "created_at": "2026-11-27T09:00:00.000Z",
            ]
            session["attention"] = asking[name]?.json
            return session
        }
        let computer: [String: Any] = [
            "thread_id": Self.thread, "channel_id": "c1", "title": "Fix the flaky upload test", "thread_state": "quiet",
            "computer": ["state": "running"], "sessions": sessions,
        ]
        let body = (try? JSONSerialization.data(withJSONObject: ["terminals": [computer], "schema_version": 1])) ?? Data()
        return HTTPResponse(status: 200, headers: ["seq": "1"], body: body)
    }

    func open(_ request: HTTPRequest) throws(SailError) -> HTTPStream {
        throw .unreachable("no stream \(request.route)")
    }
}

@MainActor
struct Bench {
    let hub: TerminalsHub
    let links: FakeLinks
    let wanting: Wanting

    @MainActor final class Wanting {
        var counts: [Int] = []
    }

    static let thread = Server.thread

    static func id(_ session: String) -> String {
        CloudTerminalsModel.id(thread: thread, session: session)
    }

    /// A hub over a server listing `names`, its list read.
    static func make(
        _ names: [String], asking: [String: Asks] = [:], attached: [String: Int] = [:], awayFor: Duration = .seconds(45), signedIn: Bool = true,
        holds: any BackgroundHolds = Holds()
    ) async -> (Bench, Server) {
        let server = Server(names: names, asking: asking, attached: attached)
        let links = FakeLinks(), wanting = Wanting()
        let client = SailClient(transport: server, token: "t")
        let hub = TerminalsHub(
            links: links, reach: { signedIn ? Reach(handle: "sam", client: client) : nil }, awayFor: awayFor, holds: holds, onWanting: { wanting.counts.append($0) }
        )
        await hub.list.refresh()?.value
        return (Bench(hub: hub, links: links, wanting: wanting), server)
    }

    /// Opens `session` and waits until its link is held.
    func open(_ session: String) async {
        hub.open(Self.id(session))
        _ = await Wait.until { hub.entries[Self.id(session)] == .held }
    }
}

@MainActor
enum Wait {
    static func until(_ seconds: Double = 5, _ condition: () -> Bool) async -> Bool {
        await Turns.until(seconds) { condition() }
    }
}

/// The system's background time as a test grants it: each hold begun and given back is kept, and the test runs its time out.
@MainActor
final class Holds: BackgroundHolds {
    var begun = 0
    var ended: [Int] = []
    private var expiring: [Int: @MainActor () -> Void] = [:]

    func begin(expiring: @escaping @MainActor () -> Void) -> Int? {
        begun += 1
        self.expiring[begun] = expiring
        return begun
    }

    func end(_ hold: Int) {
        ended.append(hold)
    }

    /// The time of hold `hold` runs out.
    func expire(_ hold: Int) {
        expiring[hold]?()
    }
}
