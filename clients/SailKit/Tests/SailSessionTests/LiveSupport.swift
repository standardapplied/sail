import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailSession
import Synchronization
import Testing

/// What `scripts/live-check` hands the live suite in its environment: the server's address, the channel the walk starts from, and
/// the tokens of Ada (`A`), Bob (`B`) and Carol (`C`): each one's app (`TOKEN_A`), other device (`TOKEN_A_DIRECT`) and reader of
/// what the server holds for them (`TOKEN_A_VIEW`), each its own credential so that none spends another's request budget; of Dan,
/// scoped to no project (`TOKEN_D_VIEW`); and of Erin, the only admin (`TOKEN_ADMIN`).
enum Live {
    static let environment = ProcessInfo.processInfo.environment
    static let url = environment["SAIL_LIVE_URL"].flatMap(URL.init(string:))
    static let unset: Comment = "SAIL_LIVE_URL is unset: the live check runs only inside a throwaway VM, through scripts/live-check"

    static func value(_ name: String) throws -> String {
        try #require(environment["SAIL_LIVE_\(name)"], "scripts/live-check sets SAIL_LIVE_\(name)")
    }

    static func client(_ token: String) throws -> SailClient {
        SailClient(transport: LiveTransport(base: try #require(url)), token: try value("TOKEN_\(token)"))
    }

    /// `environment` as JSON with its `template` left out: what an answer and a read right after it must agree on, the template
    /// being one an answer may not have read yet (WIRE.md 4j).
    static func withoutTemplate(_ environment: ChannelEnvironment) throws -> Data {
        try without("template", environment)
    }

    /// An Environment as the server would send it, less one field: `may` is each reader's own, so two people's reads are set
    /// beside each other without it.
    static func without(_ field: String, _ environment: ChannelEnvironment) throws -> Data {
        var object = try #require(try JSONSerialization.jsonObject(with: try SailJSON.encode(environment)) as? [String: Any])
        object[field] = nil
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    /// The refusal `call` ends in, said in the run's output under `walk`; a call that is not refused ends the test.
    @MainActor
    static func refused(_ walk: String, _ what: String, _ call: @MainActor () async throws -> Void) async throws -> Refusal {
        do {
            try await call()
        } catch let SailError.refused(refusal) {
            print("SessionLiveTests: \(walk): \(what): \(refusal.code) '\(refusal.message)'")
            return refusal
        }
        throw LiveStuck(description: "\(what) was not refused")
    }

    /// The server's own budget of requests a credential may send a minute (`RateLimitGate`): a run that asks faster than a person
    /// does is answered 429 with no `Retry-After`, and the check's transport then waits a second and asks again.
    static let budgetWait = Duration.seconds(1)

    /// The cards a page of a board holds in the live check: few, so a run crosses the boundary of its pages often
    /// (`SAIL_LIVE_BOARD_PAGE`, 3 unless it says otherwise).
    static let boardPage = environment["SAIL_LIVE_BOARD_PAGE"].flatMap(Int.init) ?? 3

    /// A name no other run of the check has given a channel.
    static func name(_ prefix: String) -> String {
        "\(prefix)-\(UUID().uuidString.lowercased().prefix(12))"
    }
}

/// What a live test waited for and never saw happen before its time limit.
struct LiveStuck: Error, CustomStringConvertible {
    let description: String
}

/// ``URLSessionTransport``, with each request it sends written down and each stream it opens ended on demand, as a dropped
/// network ends it: the reader then meets a failure, and the request under it is cancelled. An answer 429 (the server's request
/// budget, which a random run outpaces as no person does) is waited out and asked again, and counted.
final class LiveTransport: Transport {
    private struct Open {
        let writer: AsyncThrowingStream<[UInt8], any Error>.Continuation
        let pump: Task<Void, Never>
    }

    private struct State {
        var sent: [String] = []
        var streams: [Int: Open] = [:]
        var made = 0
        var limited = 0
    }

    private let inner: URLSessionTransport
    private let state = Mutex(State())

    init(base: URL) {
        inner = URLSessionTransport(base: base)
    }

    /// Every request sent and stream opened, `METHOD path`, in order.
    var sent: [String] {
        state.withLock { $0.sent }
    }

    /// How many answers were 429, each waited out and asked again.
    var limited: Int {
        state.withLock { $0.limited }
    }

    func send(_ request: HTTPRequest) async throws(SailError) -> HTTPResponse {
        while true {
            state.withLock { $0.sent.append(request.route) }
            let answer = try await inner.send(request)
            guard answer.status == 429 else { return answer }
            state.withLock { $0.limited += 1 }
            do {
                try await Task.sleep(for: Live.budgetWait)
            } catch {
                return answer
            }
        }
    }

    func open(_ request: HTTPRequest) async throws(SailError) -> HTTPStream {
        state.withLock { $0.sent.append(request.route) }
        let stream = try await inner.open(request)
        let (body, writer) = AsyncThrowingStream.makeStream(of: [UInt8].self)
        let pump = Task {
            do {
                for try await chunk in stream.body { writer.yield(chunk) }
                writer.finish()
            } catch {
                writer.finish(throwing: error)
            }
        }
        let id = state.withLock { state in
            state.made += 1
            state.streams[state.made] = Open(writer: writer, pump: pump)
            return state.made
        }
        writer.onTermination = { [weak self] _ in
            pump.cancel()
            self?.forget(id)
        }
        return HTTPStream(status: stream.status, headers: stream.headers, body: body)
    }

    private func forget(_ id: Int) {
        _ = state.withLock { $0.streams.removeValue(forKey: id) }
    }

    /// Ends every stream open now as a dropped connection does; how many there were.
    @discardableResult
    func cut() -> Int {
        let open = state.withLock { state in
            defer { state.streams = [:] }
            return Array(state.streams.values)
        }
        for each in open {
            each.writer.finish(throwing: SailError.unreachable("the live check cut the connection"))
            each.pump.cancel()
        }
        return open.count
    }
}

/// One person's app: a ``SessionStore`` made as the app makes it, over the real client and transport, and a way to wait for what
/// it does by what it does.
@MainActor
final class LiveApp {
    let name: String
    let transport: LiveTransport
    let store: SessionStore
    private let changes = WaitQueue<Int>()
    /// How many bounded waits were made: each one's time running out is told by its own negative number.
    private var waits = 0

    init(_ name: String, token: String) throws {
        self.name = name
        transport = LiveTransport(base: try #require(Live.url))
        let client = SailClient(transport: transport, token: try Live.value("TOKEN_\(token)"))
        store = SessionStore(client: client, boardPage: Live.boardPage)
        store.onChange = { [changes] _ in changes.put(0) }
    }

    /// Waits until `condition` holds, the store having changed for it; the suite's time limit is the only bound.
    func until(_ what: @autoclosure () -> String, _ condition: () -> Bool) async throws {
        while !condition() {
            guard await changes.next() != nil else { throw LiveStuck(description: "\(name) never got to: \(what())") }
        }
    }

    /// As ``until(_:_:)``, for at most `bound`: whether `condition` came to hold in it. Each wait's time is told apart from any other's
    /// left in the queue, so one that ran out after its wait ended ends no later one.
    func until(_ what: @autoclosure () -> String, within bound: Duration, _ condition: () -> Bool) async throws -> Bool {
        waits += 1
        let changes = changes, up = -waits
        let timer = DispatchWorkItem { changes.put(up) }
        DispatchQueue.global().asyncAfter(deadline: .now() + bound / .seconds(1), execute: timer)
        defer { timer.cancel() }
        while !condition() {
            guard let change = await changes.next() else { throw LiveStuck(description: "\(name) never got to: \(what())") }
            if change == up { return condition() }
        }
        return true
    }

    /// Nothing the store asked of the server is on its way: it listens, no read is in flight, every post, new thread, answer and
    /// write of a task or an inbox item is answered.
    var settled: Bool {
        store.connection == .live && store.reading == 0 && store.pending.allSatisfy { $0.failed != nil } && store.answering.isEmpty
            && store.taskWrites.values.allSatisfy { $0.failed != nil } && store.inboxWrites.values.allSatisfy { $0.failed != nil }
    }

    var person: String {
        store.me?.person.id ?? ""
    }

    /// The GETs sent since `count` requests were.
    func gets(since count: Int) -> [String] {
        transport.sent.dropFirst(count).filter { $0.hasPrefix("GET ") && !$0.hasPrefix("GET /v1/stream") }
    }
}

/// A person's other device, or Carol's only one: plain HTTP through the kit's own endpoints, as another app would send it.
struct LiveDevice {
    let client: SailClient

    init(_ token: String) throws {
        client = try Live.client(token)
    }

    func me() async throws -> Me {
        try await client.read(.me).response
    }

    func createChannel(_ name: String) async throws -> Channel {
        try await client.read(try .createChannel(name, clientID: ClientID())).response
    }

    func add(_ person: String, to channel: String) async throws -> Member {
        try await client.read(try .addMember(person, channel: channel)).response
    }

    func startThread(in channel: String, text: String, title: String? = nil) async throws -> ChannelThread {
        try await client.read(try .startThread(channel: channel, clientID: ClientID(), title: title, text: text)).response
    }

    func post(_ text: String, in thread: String, clientID: ClientID = ClientID()) async throws -> PostAnswer {
        try await client.read(try .postMessage(text, thread: thread, clientID: clientID, when: .now)).response
    }

    /// A post in `thread` that mentions `people`, as another app sends one (WIRE.md section 4): the kit's own post names no one.
    func post(_ text: String, in thread: String, mentioning people: [String]) async throws -> PostAnswer {
        let body = try SailJSON.encode(Mentioning(clientID: ClientID(), text: text, mentions: people))
        return try await client.read(Endpoint<PostAnswer>(.post, Route.messages(thread: thread), body: body)).response
    }

    func read(thread: String, through seq: Int) async throws -> ChannelThread {
        try await client.read(try .readThread(thread, through: seq)).response
    }

    func read(channel: String, upTo cursor: Cursor) async throws -> Channel {
        try await client.read(try .readChannel(channel, upTo: cursor)).response
    }

    /// The server's cursor now, as a read of the person answers it.
    func cursor() async throws -> Cursor {
        try await client.read(.me).cursor
    }
}

/// The body of a post that mentions people, sent now.
private struct Mentioning: Encodable {
    let clientID: ClientID
    let text: String
    let mentions: [String]
    let when = "now"

    private enum CodingKeys: String, CodingKey {
        case text, mentions, when
        case clientID = "client_id"
    }
}

/// What every live test stands on: Ada's and Bob's apps, started; their other devices; Carol; and a fence, a channel of all three
/// whose one thread Carol posts in, so that once each app has heard that post it has heard everything before it.
@MainActor
final class LiveWorld {
    let a: LiveApp
    let b: LiveApp
    let aDevice: LiveDevice
    let bDevice: LiveDevice
    let carol: LiveDevice
    let ids: (a: String, b: String, c: String)
    let fence: (channel: String, thread: String)

    private init(a: LiveApp, b: LiveApp, ids: (a: String, b: String, c: String), fence: (channel: String, thread: String)) throws {
        self.a = a
        self.b = b
        aDevice = try LiveDevice("A_DIRECT")
        bDevice = try LiveDevice("B_DIRECT")
        carol = try LiveDevice("C")
        self.ids = ids
        self.fence = fence
    }

    static func make() async throws -> LiveWorld {
        let carol = try LiveDevice("C")
        let ids = (
            a: try await LiveDevice("A_VIEW").me().person.id, b: try await LiveDevice("B_VIEW").me().person.id, c: try await carol.me().person.id
        )
        let channel = try await carol.createChannel(Live.name("fence"))
        _ = try await carol.add(ids.a, to: channel.id)
        _ = try await carol.add(ids.b, to: channel.id)
        let thread = try await carol.startThread(in: channel.id, text: "fence")
        let world = try LiveWorld(a: try LiveApp("Ada", token: "A"), b: try LiveApp("Bob", token: "B"), ids: ids, fence: (channel.id, thread.id))
        for app in world.apps {
            app.store.start()
            try await app.until("live, holding the fence channel") {
                app.store.connection == .live && app.store.me?.channels.contains { $0.id == channel.id } == true
            }
        }
        return world
    }

    var apps: [LiveApp] {
        [a, b]
    }

    /// Carol posts in the fence, and each app's store is waited for until it has heard that post and asks nothing more: what it
    /// holds can then be set beside what the server holds.
    func quiet(_ apps: [LiveApp]? = nil) async throws {
        let at = Cursor(try await carol.post("fence", in: fence.thread).message.event)
        for app in apps ?? self.apps {
            try await app.until("hear the fence at \(at.value) with nothing on its way (\(app.store.connection))") {
                app.settled && (app.store.cursor ?? Cursor(0)) >= at
            }
        }
    }

    /// What `app`'s store holds beside what the server holds for its person, read now: every difference, in words.
    func differences(_ app: LiveApp) async throws -> [String] {
        let view = try await LiveView.read(for: app.store, with: try Live.client(app === a ? "A_VIEW" : "B_VIEW"))
        return LiveView.differences(app.store, view)
    }

    /// Waits until `condition` holds, the store of `app` having changed for it, for at most `bound`: past it, the step fails naming
    /// itself, with what the store holds of its board beside what the server answers for it, so one run says which step never came.
    func step(_ app: LiveApp, _ what: String, within bound: Duration = .seconds(60), _ condition: () -> Bool) async throws {
        let reached = try await app.until(what, within: bound, condition)
        guard reached else {
            let said = "SessionLiveTests: STUCK: \(app.name) never got to \(what) within \(bound).\n\(try await board(of: app))"
            print(said)
            throw LiveStuck(description: said)
        }
        print("SessionLiveTests: \(app.name): \(what)")
    }

    /// What `app`'s store holds of its board, its connection and its writes, beside every card the server answers for that board now.
    func board(of app: LiveApp) async throws -> String {
        let store = app.store
        guard let board = store.board, case let .channel(channel) = board.scope else { return "\(app.name) holds no channel's board (connection \(store.connection))" }
        let mine = board.cards.map(Self.card).joined(separator: "\n  ")
        let client = try Live.client(app === a ? "A_VIEW" : "B_VIEW")
        var theirs: [BoardCard] = []
        var next: String?
        repeat {
            let page = try await client.read(.board(channel: channel, before: next, limit: 100)).response
            theirs += page.cards
            next = page.next
        } while next != nil
        return """
        \(app.name)'s store: connection \(store.connection), reading \(store.reading), board read \(board.isRead), more \(board.more), \
        failed \(store.failed), writes \(store.taskWrites), pending \(store.pending.count)
          \(mine)
        the server's board:
          \(theirs.map(Self.card).joined(separator: "\n  "))
        """
    }

    private static func card(_ card: BoardCard) -> String {
        let task = card.thread.task
        return "\(card.thread.id) '\(card.thread.title)' \(task?.stage.rawValue ?? "none") since \(task?.stageAt.timeIntervalSince1970 ?? 0) "
            + "claimant \(task?.claimant ?? "none") needs \(task?.needs ?? "none") waits for \(task?.waitsFor ?? []) blocked by \(card.blockedBy)"
    }

    /// Quiet, then each app beside the server; a test fails on any difference, named with what it shows.
    func expectSameAsServer(_ what: String, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await quiet()
        for app in apps {
            let found = try await differences(app)
            #expect(found.isEmpty, "\(what): \(app.name)'s store differs from the server:\n\(LiveView.summary(found))", sourceLocation: sourceLocation)
        }
    }

    func stop() {
        for app in apps { app.store.stop() }
    }
}
