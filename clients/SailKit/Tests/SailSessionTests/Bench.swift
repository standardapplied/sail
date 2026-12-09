import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailSession
import Synchronization
import Testing

let channelID = "00000000-0000-7000-8000-000000000001"
let threadID = "00000000-0000-7000-8000-000000000002"
let turnThread = "00000000-0000-7000-8000-000000000009"
let elsewhere = "00000000-0000-7000-8000-000000000008"
let serverID = "00000000000000000000000000000001"

/// Something a test waits for: each `next()` returns what came next, in order, however long the store took to make it, and nil
/// once the test is cancelled (its time limit), so a test whose store never does what it waits for ends instead of hanging.
final class Queue<Value: Sendable>: Sendable {
    private struct State {
        var values: [Value] = []
        var waiting: [Int: CheckedContinuation<Value?, Never>] = [:]
        var made = 0
    }

    private let state = Mutex(State())

    func put(_ value: Value) {
        let waiter = state.withLock { state -> CheckedContinuation<Value?, Never>? in
            guard let first = state.waiting.keys.min() else {
                state.values.append(value)
                return nil
            }
            return state.waiting.removeValue(forKey: first)
        }
        waiter?.resume(returning: value)
    }

    func next() async -> Value? {
        let id = state.withLock { state in
            state.made += 1
            return state.made
        }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { waiter in
                let ready = state.withLock { state -> Value?? in
                    if Task.isCancelled { return .some(nil) }
                    guard !state.values.isEmpty else {
                        state.waiting[id] = waiter
                        return nil
                    }
                    return .some(state.values.removeFirst())
                }
                if let ready { waiter.resume(returning: ready) }
            }
        } onCancel: {
            state.withLock { $0.waiting.removeValue(forKey: id) }?.resume(returning: nil)
        }
    }

    var count: Int {
        state.withLock { $0.values.count }
    }
}

/// A request the store made, held until the test answers it.
struct Asked: Sendable {
    let request: HTTPRequest
    let reply: @Sendable (Result<HTTPResponse, SailError>) -> Void

    var line: String {
        "\(request.method.rawValue) \(request.path)"
    }

    func answer(_ response: HTTPResponse) {
        reply(.success(response))
    }
}

/// A stream the store opened, written to by the test.
struct Opened: Sendable {
    let request: HTTPRequest
    let writer: AsyncThrowingStream<[UInt8], any Error>.Continuation

    func write(_ frames: [UInt8]...) {
        for frame in frames { writer.yield(frame) }
    }
}

/// The server, played by the test: every request and stream the store asks for waits in a queue for the test to answer it. A
/// request whose task is cancelled ends at once, as a real connection's does, unless the desk is `deaf`, when its answer still comes.
final class Desk: Transport {
    let asked = Queue<Asked>()
    let opened = Queue<Opened>()
    let requests = Mutex<[String]>([])
    let deaf = Mutex(false)

    func send(_ request: HTTPRequest) async throws(SailError) -> HTTPResponse {
        requests.withLock { $0.append("\(request.method.rawValue) \(request.path)") }
        let answered = Mutex<CheckedContinuation<Result<HTTPResponse, SailError>, Never>?>(nil)
        let reply: @Sendable (Result<HTTPResponse, SailError>) -> Void = { result in answered.withLock { $0.take() }?.resume(returning: result) }
        let result = await withTaskCancellationHandler {
            await withCheckedContinuation { done in
                answered.withLock { $0 = done }
                asked.put(Asked(request: request, reply: reply))
            }
        } onCancel: {
            if !deaf.withLock({ $0 }) { reply(.failure(.unreachable("cancelled"))) }
        }
        return try result.get()
    }

    /// Whether the next stream asked for is answered 429, asking for three seconds.
    let busy = Mutex(false)

    func open(_ request: HTTPRequest) async throws(SailError) -> HTTPStream {
        requests.withLock { $0.append("OPEN \(request.path)") }
        let refused = busy.withLock { busy in
            defer { busy = false }
            return busy
        }
        if refused {
            return HTTPStream(status: 429, headers: ["retry-after": "3"], body: AsyncThrowingStream { $0.finish() })
        }
        let (body, writer) = AsyncThrowingStream<[UInt8], any Error>.makeStream()
        opened.put(Opened(request: request, writer: writer))
        return HTTPStream(status: 200, headers: ["content-type": "text/event-stream"], body: body)
    }
}

/// Time the test owns: a sleep returns when the test moves the clock past it, and ends at once when its task is cancelled.
final class Clock: Sendable {
    private struct Sleeper {
        let id: Int
        let until: Duration
        let done: CheckedContinuation<Void, any Error>
    }

    let sleeps = Queue<Duration>()
    private let state = Mutex((now: Duration.zero, made: 0, sleepers: [Sleeper]()))

    var now: Duration {
        state.withLock { $0.now }
    }

    func sleep(_ length: Duration) async throws {
        let id = state.withLock { state in
            state.made += 1
            return state.made
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { done in
                let cancelled = state.withLock { state in
                    guard !Task.isCancelled else { return true }
                    state.sleepers.append(Sleeper(id: id, until: state.now + length, done: done))
                    return false
                }
                if cancelled { return done.resume(throwing: CancellationError()) }
                sleeps.put(length)
            }
        } onCancel: {
            let gone = state.withLock { state in state.sleepers.firstIndex { $0.id == id }.map { state.sleepers.remove(at: $0) } }
            gone?.done.resume(throwing: CancellationError())
        }
    }

    func advance(by length: Duration) {
        let due = state.withLock { state in
            state.now += length
            let due = state.sleepers.filter { $0.until <= state.now }
            state.sleepers.removeAll { $0.until <= state.now }
            return due
        }
        for sleeper in due { sleeper.done.resume() }
    }
}

/// The store over a desk and a clock, and a way to wait for what it does by what it does: no test waits on real time.
@MainActor
final class Bench {
    let desk = Desk()
    let clock = Clock()
    let store: SessionStore
    /// What each change the store told of touched, in order.
    private(set) var said: [SessionStore.Changed] = []
    private let changes = Queue<Int>()

    init() {
        let clock = clock
        store = SessionStore(client: SailClient(transport: desk, token: "tok"), sleep: { try await clock.sleep($0) }, uptime: { clock.now })
        store.onChange = { [weak self, changes] changed in
            self?.said.append(changed)
            changes.put(0)
        }
    }

    /// The GETs asked so far, in order.
    var gets: [String] {
        desk.requests.withLock { $0.filter { $0.hasPrefix("GET ") } }
    }

    /// Waits until `condition` holds, the store having changed for it.
    func until(_ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async {
        while !condition() {
            guard await changes.next() != nil else {
                Issue.record("what the test waited for never happened", sourceLocation: sourceLocation)
                return
            }
        }
    }

    /// The next request, which must be `line`.
    func asked(_ line: String, sourceLocation: SourceLocation = #_sourceLocation) async throws -> Asked {
        let asked = try #require(await desk.asked.next(), "nothing more was asked", sourceLocation: sourceLocation)
        #expect(asked.line == line, sourceLocation: sourceLocation)
        return asked
    }

    /// Starts the store and answers its launch: the person, at `cursor`, then the stream opened after it.
    func launch(at cursor: Int = 0, unread: Bool = true) async throws -> Opened {
        store.start()
        try await asked("GET /v1/me").answer(try Wire.answer("me", seq: cursor) { me in
            me["channels"] = [["id": channelID, "name": "app", "agents_paused": false, "unread": unread]]
        })
        let opened = try #require(await desk.opened.next())
        opened.write(Wire.hello(), Wire.live(cursor: cursor))
        await until { store.connection == .live }
        return opened
    }

    /// Opens the thread and answers its reads, at `cursor`.
    func open(thread id: String = threadID, _ thread: String = "thread", _ page: String = "thread-messages", at cursor: Int = 0) async throws {
        store.open(thread: id)
        try await asked("GET /v1/threads/\(id)").answer(try Wire.answer(thread, seq: cursor))
        try await asked("GET /v1/threads/\(id)/messages?limit=50").answer(try Wire.answer(page, seq: cursor))
        await until { store.thread != nil }
    }

    func open(channel id: String = channelID, at cursor: Int = 0) async throws {
        store.open(channel: id)
        try await answerChannel(id, at: cursor)
        await until { store.threads[id] != nil }
    }

    /// Answers the reads of channel `id`'s threads and members, at `cursor`, its page as `change` leaves it.
    func answerChannel(_ id: String = channelID, at cursor: Int = 0, _ change: (inout [String: Any]) -> Void = { _ in }) async throws {
        try await asked("GET /v1/channels/\(id)/threads?limit=50").answer(try Wire.answer("channel-threads", seq: cursor, change))
        try await asked("GET /v1/channels/\(id)/members").answer(try Wire.answer("channel-members", seq: cursor))
    }
}

/// Frames and answers from the recorded examples of `wire/`.
enum Wire {
    static func sse(_ event: String, id: Int? = nil, _ data: [String: Any]) -> [UInt8] {
        let json = (try? JSONSerialization.data(withJSONObject: data, options: .sortedKeys)) ?? Data()
        return Array(("event: \(event)\n" + (id.map { "id: \($0)\n" } ?? "") + "data: " + String(decoding: json, as: UTF8.self) + "\n\n").utf8)
    }

    /// The recorded frame `stream-<name>`, its `id` and `data` as `change` leaves them.
    static func frame(_ name: String, id: Int? = nil, _ change: (inout [String: Any]) -> Void = { _ in }) throws -> [UInt8] {
        let file = try Goldens.object("wire/stream-\(name).json")
        var data = file["data"] as? [String: Any] ?? [:]
        change(&data)
        return sse(file["event"] as? String ?? "", id: id ?? file["id"] as? Int, data)
    }

    static func hello(server: String = serverID) -> [UInt8] {
        sse("hello", ["server_id": server, "cursor": 0, "heartbeat_seconds": 15, "schema_version": 1])
    }

    static func live(cursor: Int) -> [UInt8] {
        sse("live", ["cursor": cursor, "schema_version": 1])
    }

    /// The recorded answer `name`, true at `seq`, its body as `change` leaves it.
    static func answer(_ name: String, seq: Int, _ change: (inout [String: Any]) -> Void = { _ in }) throws -> HTTPResponse {
        let exchange = try Exchange(name, in: "wire")
        var body = try JSONSerialization.jsonObject(with: exchange.body) as? [String: Any] ?? [:]
        change(&body)
        return HTTPResponse(status: exchange.status, headers: ["seq": String(seq)], body: try JSONSerialization.data(withJSONObject: body))
    }
}
