#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif
import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailSession
import Synchronization
import Testing

/// The store as the app makes it, with its own waits and clock, over the real transport to a loopback server: every end of the
/// stream, and a stop, ends what it waits on and leaves the process running. Silence is not played: on the store's own clock it is
/// 45 seconds of wall time, and what it ends is the waits these ends already cancel (the silence watch's, then the reconnect's).
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SessionLoopbackTests {
    enum End: CaseIterable, Sendable {
        /// The server closes the stream's connection.
        case closed
        /// The connection is reset, as a dropped network ends it.
        case reset
        /// The person stops the store.
        case stopped
    }

    @Test(arguments: End.allCases)
    func theStoreAsTheAppMakesItOutlivesEveryEndOfTheStream(_ end: End) async throws {
        let server = try LoopbackSail()
        let store = SessionStore(client: SailClient(transport: URLSessionTransport(base: server.base), token: "tok"))
        let changes = WaitQueue<Int>()
        store.onChange = { _ in changes.put(0) }
        store.start()
        try await until(changes) { store.connection == .live }
        if end != .stopped {
            server.end(reset: end == .reset)
            try await until(changes) { store.connection == .reconnecting }
            store.reconnectNow()
            try await until(changes) { store.connection == .live && server.streams == 2 }
        }
        store.stop()
        try await until(changes) { store.running == 0 }
        #expect(store.connection == .stopped)
    }

    private func until(_ changes: WaitQueue<Int>, _ condition: () -> Bool) async throws {
        while !condition() {
            _ = try #require(await changes.next(), "what the test waited for never happened")
        }
    }
}

/// A loopback HTTP server that answers the person and opens the stream: `hello` and `live`, and then nothing until ``end(reset:)``
/// ends the open stream by a close, or by a reset as a dropped network ends it. Each connection is served on a thread of its own.
final class LoopbackSail: Sendable {
    let base: URL
    private let listener: HeldListener
    private let state = Streams()

    private final class Streams: Sendable {
        let held = Mutex((open: [Int32](), made: 0))

        func withLock<Result>(_ body: (inout (open: [Int32], made: Int)) -> Result) -> Result {
            held.withLock { body(&$0) }
        }
    }

    init() throws {
        let listener = try HeldListener.loopback()
        self.listener = listener
        base = try #require(URL(string: "http://127.0.0.1:\(listener.port)"))
        Thread { [state] in
            while true {
                switch listener.next() {
                case let .connection(client): Thread { Self.serve(client, state) }.start()
                case .nothing: continue
                case .failed, .closed: return
                }
            }
        }.start()
    }

    deinit {
        listener.close()
        for client in state.withLock({ $0.open }) { HeldListener.release(client, by: "LoopbackSail, an open stream") }
    }

    /// How many streams were opened.
    var streams: Int {
        state.withLock { $0.made }
    }

    func end(reset: Bool) {
        let open = state.withLock { state in
            defer { state.open = [] }
            return state.open
        }
        for client in open {
            if reset {
                var hard = linger(l_onoff: 1, l_linger: 0)
                setsockopt(client, SOL_SOCKET, SO_LINGER, &hard, socklen_t(MemoryLayout<linger>.size))
            }
            HeldListener.release(client, by: "LoopbackSail, an ended stream")
        }
    }

    private static func serve(_ client: Int32, _ state: Streams) {
        var received: [UInt8] = []
        var buffer = [UInt8](repeating: 0, count: 4096)
        while !String(decoding: received, as: UTF8.self).contains("\r\n\r\n") {
            let count = read(client, &buffer, buffer.count)
            guard count > 0 else { return HeldListener.release(client, by: "LoopbackSail, a request cut short") }
            received += buffer.prefix(count)
        }
        let line = String(decoding: received, as: UTF8.self).split(separator: "\r\n").first ?? ""
        guard line.hasPrefix("GET /v1/stream") else {
            let me = #"{"channels":[],"inbox_open":0,"person":{"id":"p1","name":"Bob"},"schema_version":1,"server":{"id":"s1"}}"#
            send(client, "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nSeq: 7\r\nContent-Length: \(me.utf8.count)\r\nConnection: close\r\n\r\n\(me)")
            return HeldListener.release(client, by: "LoopbackSail, an answered request")
        }
        send(client, "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nCache-Control: no-cache\r\n\r\n")
        send(client, String(decoding: Wire.hello(server: "s1") + Wire.live(cursor: 7), as: UTF8.self))
        state.withLock { state in
            state.open.append(client)
            state.made += 1
        }
    }

    private static func send(_ client: Int32, _ text: String) {
        _ = Array(text.utf8).withUnsafeBytes { write(client, $0.baseAddress, $0.count) }
    }
}
