import Foundation
import SailAPI
import Synchronization

/// Something a test waits for: each `next()` returns what came next, in order, however long the code under test took to make it, and
/// nil once the test is cancelled (its time limit), so a test whose code never does what it waits for ends instead of hanging.
public final class WaitQueue<Value: Sendable>: Sendable {
    private struct State {
        var values: [Value] = []
        var waiting: [Int: CheckedContinuation<Value?, Never>] = [:]
        var made = 0
    }

    private let state = Mutex(State())

    public init() {}

    public func put(_ value: Value) {
        let waiter = state.withLock { state -> CheckedContinuation<Value?, Never>? in
            guard let first = state.waiting.keys.min() else {
                state.values.append(value)
                return nil
            }
            return state.waiting.removeValue(forKey: first)
        }
        waiter?.resume(returning: value)
    }

    public func next() async -> Value? {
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

    public var count: Int {
        state.withLock { $0.values.count }
    }
}

/// The channels server, played by the test: every request and stream the client asks for waits in a queue for the test to answer
/// it. A request whose task is cancelled ends at once, as a real connection's does, unless the desk is `deaf`, when its answer still
/// comes.
public final class StreamDesk: Transport {
    /// A request asked, held until the test answers it.
    public struct Asked: Sendable {
        public let request: HTTPRequest
        public let reply: @Sendable (Result<HTTPResponse, SailError>) -> Void

        public var line: String {
            "\(request.method.rawValue) \(request.path)"
        }

        public func answer(_ response: HTTPResponse) {
            reply(.success(response))
        }
    }

    /// A stream opened, written to by the test.
    public struct Opened: Sendable {
        public let request: HTTPRequest
        public let writer: AsyncThrowingStream<[UInt8], any Error>.Continuation

        public func write(_ frames: [UInt8]...) {
            for frame in frames { writer.yield(frame) }
        }
    }

    public let asked = WaitQueue<Asked>()
    public let opened = WaitQueue<Opened>()
    public let requests = Mutex<[String]>([])
    public let deaf = Mutex(false)
    /// Whether the next stream asked for is answered 429, asking for three seconds.
    public let busy = Mutex(false)

    public init() {}

    public func send(_ request: HTTPRequest) async throws(SailError) -> HTTPResponse {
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

    public func open(_ request: HTTPRequest) async throws(SailError) -> HTTPStream {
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

    /// The GETs asked so far, in order.
    public var gets: [String] {
        requests.withLock { $0.filter { $0.hasPrefix("GET ") } }
    }
}

/// Time the test owns: a sleep returns when the test moves the clock past it, and ends at once when its task is cancelled.
public final class HeldClock: Sendable {
    private struct Sleeper {
        let id: Int
        let until: Duration
        let done: CheckedContinuation<Void, any Error>
    }

    public let sleeps = WaitQueue<Duration>()
    private let state = Mutex((now: Duration.zero, made: 0, sleepers: [Sleeper]()))

    public init() {}

    public var now: Duration {
        state.withLock { $0.now }
    }

    /// How many sleeps wait for the clock now.
    public var sleeping: Int {
        state.withLock { $0.sleepers.count }
    }

    public func sleep(_ length: Duration) async throws {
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

    public func advance(by length: Duration) {
        let due = state.withLock { state in
            state.now += length
            let due = state.sleepers.filter { $0.until <= state.now }
            state.sleepers.removeAll { $0.until <= state.now }
            return due
        }
        for sleeper in due { sleeper.done.resume() }
    }
}

/// Frames and answers from the recorded examples of `wire/`, and the ids they hold.
public enum Wire {
    /// The recorded channel, its thread, and the server.
    public static let channel = "00000000-0000-7000-8000-000000000001", thread = "00000000-0000-7000-8000-000000000002"
    public static let server = "00000000000000000000000000000001"

    public static func sse(_ event: String, id: Int? = nil, _ data: [String: Any]) -> [UInt8] {
        let json = (try? JSONSerialization.data(withJSONObject: data, options: .sortedKeys)) ?? Data()
        return Array(("event: \(event)\n" + (id.map { "id: \($0)\n" } ?? "") + "data: " + String(decoding: json, as: UTF8.self) + "\n\n").utf8)
    }

    /// The recorded frame `stream-<name>` of `folder`, its `id` and `data` as `change` leaves them.
    public static func frame(_ name: String, in folder: String = "wire", id: Int? = nil, _ change: (inout [String: Any]) -> Void = { _ in }) throws -> [UInt8] {
        let file = try Goldens.object("\(folder)/stream-\(name).json")
        var data = file["data"] as? [String: Any] ?? [:]
        change(&data)
        return sse(file["event"] as? String ?? "", id: id ?? file["id"] as? Int, data)
    }

    /// The first frame, naming the stream `stream` where the server does (WIRE.md section 4s).
    public static func hello(server: String = Wire.server, stream: String? = nil) -> [UInt8] {
        var data: [String: Any] = ["server_id": server, "cursor": 0, "heartbeat_seconds": 15, "schema_version": 1]
        data["stream_id"] = stream
        return sse("hello", data)
    }

    public static func live(cursor: Int) -> [UInt8] {
        sse("live", ["cursor": cursor, "schema_version": 1])
    }

    /// The recorded answer `name` of `folder`, true at `seq`, its body as `change` leaves it.
    public static func answer(_ name: String, in folder: String = "wire", seq: Int, _ change: (inout [String: Any]) -> Void = { _ in }) throws -> HTTPResponse {
        let exchange = try Exchange(name, in: folder)
        var body = try JSONSerialization.jsonObject(with: exchange.body) as? [String: Any] ?? [:]
        change(&body)
        return HTTPResponse(status: exchange.status, headers: ["seq": String(seq)], body: try JSONSerialization.data(withJSONObject: body))
    }
}
