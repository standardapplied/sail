import Foundation
import SailAPI
@testable import SailSync
import Synchronization

/// The server as a test plays it: it answers each request as the test says, holds an answer until
/// the test lets it go, and opens streams the test writes to. Nothing here waits for time.
@MainActor
final class FakeServer: Transport {
    enum Reply {
        case answer(HTTPResponse)
        case unreachable
        /// Held until the test lets it go; `late` is the answer it would then give, when it has one.
        case hold(late: HTTPResponse? = nil)
    }

    enum Opening {
        case stream
        case status(Int, headers: [String: String] = [:], body: Data = Data())
        case unreachable
    }

    struct Held {
        let id: Int
        let request: HTTPRequest
        let late: HTTPResponse?
        let done: CheckedContinuation<HTTPResponse?, Never>
    }

    struct Dropped: Error {}

    private struct Arrival {
        let id: Int
        let key: String
        let origin: Int
        let go: CheckedContinuation<Void, Never>
    }

    private struct Door {
        var held: [Held] = []
        var arrivals: [Arrival] = []
        var next = 0
    }

    var replies: (HTTPRequest) -> Reply = { _ in .unreachable }
    var openings: (HTTPRequest) -> Opening = { _ in .stream }
    private(set) var requests: [HTTPRequest] = []
    private(set) var opened: [HTTPRequest] = []
    private(set) var streams: [AsyncThrowingStream<[UInt8], any Error>.Continuation] = []
    private let door = Mutex(Door())
    private var readers: [StreamReader] = []

    /// The requests held until the test lets them go. A request whose task was cancelled is no longer among them the moment it is.
    var held: [Held] {
        door.withLock { $0.held }
    }

    /// Whether requests wait at the door until the test lets them in one at a time, in an order of its own, so that tasks
    /// of the engine racing to ask are asked of the server in the same order every time.
    var gated = false

    /// Whether a held request stays held when its task is cancelled, as a transport that does not mind cancellation does: its answer
    /// still comes, to a task that was told to end.
    var ignoresCancellation = false

    /// How many requests wait at the door.
    var waitingToBeAsked: Int {
        door.withLock { $0.arrivals.count }
    }

    /// What waits at the door, in the order it will be let in.
    var doorKeys: [String] {
        door.withLock { $0.arrivals.sorted { ($0.key, $0.origin, $0.id) < ($1.key, $1.origin, $1.id) }.map { String($0.key.prefix(60)) } }
    }

    /// How many tasks wait on this server for the test: held, or at the door.
    var blocked: Int {
        door.withLock { $0.held.count + $0.arrivals.count }
    }

    /// How many readers wait on a stream of this server for bytes the test has not written, and have not been told to end: a reader
    /// is blocked on the test exactly when everything written was handed to it and it asked for more.
    var blockedReaders: Int {
        readers.filter(\.isWaiting).count
    }

    /// Lets in the request that comes first by what it asks; false when none waits.
    @discardableResult
    func admitNext() -> Bool {
        let first = door.withLock { door -> Arrival? in
            guard let first = door.arrivals.min(by: { ($0.key, $0.origin, $0.id) < ($1.key, $1.origin, $1.id) }) else { return nil }
            door.arrivals.removeAll { $0.id == first.id }
            return first
        }
        first?.go.resume()
        return first != nil
    }

    private func arrive(_ request: HTTPRequest, kind: String) async {
        guard gated else { return }
        let id = door.withLock { door in
            door.next += 1
            return door.next
        }
        let key = "\(kind) \(request.method.rawValue) \(request.path) \(String(decoding: request.body ?? Data(), as: UTF8.self).replacing(/[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}/, with: ""))"
        let origin = ChainWatch.origin
        await withTaskCancellationHandler {
            await withCheckedContinuation { go in
                let cancelled = door.withLock { door in
                    guard !Task.isCancelled else { return true }
                    door.arrivals.append(Arrival(id: id, key: key, origin: origin, go: go))
                    return false
                }
                if cancelled { go.resume() }
            }
        } onCancel: {
            let gone = door.withLock { door in door.arrivals.firstIndex { $0.id == id }.map { door.arrivals.remove(at: $0) } }
            gone?.go.resume()
        }
    }

    func send(_ request: HTTPRequest) async throws(SailError) -> HTTPResponse {
        await arrive(request, kind: "send")
        if Task.isCancelled, gated { throw .unreachable("given up") }
        requests.append(request)
        switch replies(request) {
        case let .answer(response): return response
        case .unreachable: throw .unreachable("no answer")
        case let .hold(late):
            let id = door.withLock { door in
                door.next += 1
                return door.next
            }
            if ignoresCancellation {
                let answered = await withCheckedContinuation { done in
                    door.withLock { $0.held.append(Held(id: id, request: request, late: late, done: done)) }
                }
                guard let answered else { throw .unreachable("given up") }
                return answered
            }
            let response = await withTaskCancellationHandler {
                await withCheckedContinuation { done in
                    let cancelled = door.withLock { door in
                        guard !Task.isCancelled else { return true }
                        door.held.append(Held(id: id, request: request, late: late, done: done))
                        return false
                    }
                    if cancelled { done.resume(returning: nil) }
                }
            } onCancel: {
                let gone = door.withLock { door in door.held.firstIndex { $0.id == id }.map { door.held.remove(at: $0) } }
                gone?.done.resume(returning: nil)
            }
            guard let response else { throw .unreachable("given up") }
            return response
        }
    }

    func open(_ request: HTTPRequest) async throws(SailError) -> HTTPStream {
        await arrive(request, kind: "open")
        if Task.isCancelled, gated { throw .unreachable("given up") }
        opened.append(request)
        switch openings(request) {
        case .unreachable: throw .unreachable("no connection")
        case let .status(status, headers, body):
            return HTTPStream(status: status, headers: headers, body: AsyncThrowingStream { $0.yield(Array(body)); $0.finish() })
        case .stream:
            let (inner, writer) = AsyncThrowingStream<[UInt8], any Error>.makeStream()
            streams.append(writer)
            let reader = StreamReader(inner)
            readers.append(reader)
            return HTTPStream(status: 200, headers: ["content-type": "text/event-stream"], body: reader.body)
        }
    }

    func answer(_ id: Int, with response: HTTPResponse?) {
        let gone = door.withLock { door in door.held.firstIndex { $0.id == id }.map { door.held.remove(at: $0) } }
        gone?.done.resume(returning: response)
    }

    /// Lets go the request held `index`th with `response`; nothing when it is gone, since a task that was cancelled leaves at once.
    func release(_ response: HTTPResponse, at index: Int = 0) {
        let now = held
        guard now.indices.contains(index) else { return }
        answer(now[index].id, with: response)
    }

    var live: AsyncThrowingStream<[UInt8], any Error>.Continuation? {
        streams.last
    }

    /// Whether the connection took the bytes: not when it is closed or dropped.
    @discardableResult
    func write(_ bytes: [UInt8]) -> Bool {
        guard let result = streams.last?.yield(bytes), case .enqueued = result else { return false }
        readers.last?.wrote()
        return true
    }

    func close() {
        readers.last?.ended()
        streams.last?.finish()
    }

    func drop() {
        readers.last?.ended()
        streams.last?.finish(throwing: Dropped())
    }
}

/// The reading end of a stream the fake opened, which tells when its reader waits for bytes: what the test wrote is counted as
/// written, what the reader was handed as handed, and the reader waits when it asked for more and nothing is left.
final class StreamReader: Sendable {
    private struct State {
        var written = 0
        var handed = 0
        var asking = false
        var cancelled = false
        var finished = false
    }

    private final class Iterating: @unchecked Sendable {
        var iterator: AsyncThrowingStream<[UInt8], any Error>.Iterator

        init(_ iterator: AsyncThrowingStream<[UInt8], any Error>.Iterator) {
            self.iterator = iterator
        }

        func next() async throws -> [UInt8]? {
            try await iterator.next()
        }
    }

    private let state = Mutex(State())
    private let cursor: Iterating

    init(_ stream: AsyncThrowingStream<[UInt8], any Error>) {
        cursor = Iterating(stream.makeAsyncIterator())
    }

    var body: AsyncThrowingStream<[UInt8], any Error> {
        AsyncThrowingStream(unfolding: { [self] in try await next() })
    }

    func wrote() {
        state.withLock { $0.written += 1 }
    }

    func ended() {
        state.withLock { $0.finished = true }
    }

    var isWaiting: Bool {
        state.withLock { $0.asking && !$0.cancelled && !$0.finished && $0.handed == $0.written }
    }

    private func next() async throws -> [UInt8]? {
        state.withLock {
            $0.asking = true
            $0.cancelled = false
        }
        do {
            let chunk = try await withTaskCancellationHandler { try await cursor.next() } onCancel: {
                state.withLock { $0.cancelled = true }
            }
            state.withLock {
                $0.asking = false
                if chunk != nil { $0.handed += 1 }
            }
            return chunk
        } catch {
            state.withLock { $0.asking = false }
            throw error
        }
    }
}
