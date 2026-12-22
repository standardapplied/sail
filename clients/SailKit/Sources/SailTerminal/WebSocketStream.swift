import Foundation
import SailAPI
import Synchronization

#if canImport(Darwin)

/// A terminal host's bytes carried in the binary messages of one WebSocket (RFC 6455), as a server behind public HTTPS offers them
/// at a ticket's `ws_url`. The messages are no frames: the connection's framing reads the bytes of one message after another as if
/// they came from a socket, so a frame split across messages or two merged in one read the same. A text message is a protocol
/// error. Reads pull one message at a time, so what a slow reader leaves unread is held by the system, not here, and the order is the
/// order received; a write returns once the system has taken it, so writes stay in order and a slow peer slows the writer.
final class WebSocketStream: ByteStream {
    /// The most one message may carry: well above a frame, which the host bounds.
    static let largestMessage = 16 * 1024 * 1024
    /// How often a quiet stream is pinged, and so how soon a peer that stopped answering is found: within two of these.
    static let pingEvery = 15

    private struct State {
        var unread = Data()
        var readTimeout: Int?
        var sendTimeout: Int? = Socket.sendTimeout
        var ended = false
        var shutDown = false
        var pinging = false
    }

    private let session: URLSession
    private let task: URLSessionWebSocketTask
    private let state = Mutex(State())
    private let pings = DispatchQueue(label: "sail.websocket.ping")
    private let pinger = Mutex<(any DispatchSourceTimer)?>(nil)

    private init(session: URLSession, task: URLSessionWebSocketTask, readTimeout: Int) {
        self.session = session
        self.task = task
        state.withLock { $0.readTimeout = readTimeout }
    }

    deinit {
        shutdown()
    }

    /// A WebSocket to `url`, upgraded within `timeout` seconds. The ticket is never in the URL: it goes in the first binary message,
    /// as it goes in the first bytes of a TCP door.
    static func connect(to url: URL, timeout: Int) throws(TerminalError) -> WebSocketStream {
        let delegate = Opening()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCache = nil
        configuration.waitsForConnectivity = false
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        var request = URLRequest(url: url)
        request.timeoutInterval = TimeInterval(timeout)
        let task = session.webSocketTask(with: request)
        task.maximumMessageSize = largestMessage
        let stream = WebSocketStream(session: session, task: task, readTimeout: timeout)
        task.resume()
        switch delegate.outcome(within: timeout) {
        case .open:
            return stream
        case nil:
            stream.shutdown()
            throw .timedOut("a connection to \(url.host ?? "the host")")
        case let .failed(error, response)?:
            stream.shutdown()
            throw Self.refusal(error, response: response, host: url.host ?? "the host")
        }
    }

    func send(_ bytes: [UInt8]) throws(TerminalError) {
        guard !bytes.isEmpty else { return }
        let sent = Slot<(any Error)?>()
        task.send(.data(Data(bytes))) { sent.fulfil($0) }
        guard let result = sent.wait(seconds: state.withLock { $0.sendTimeout }) else {
            shutdown()
            throw .timedOut("a write")
        }
        if let error = result { throw .unreachable("a write failed: \(error.localizedDescription)") }
    }

    func receive(into buffer: inout [UInt8]) throws(TerminalError) -> Int {
        while true {
            let taken = state.withLock { Self.take(&$0.unread, into: &buffer) }
            if taken > 0 { return taken }
            if state.withLock({ $0.ended }) { return 0 }
            let arrived = Slot<Result<URLSessionWebSocketTask.Message, any Error>>()
            task.receive { arrived.fulfil($0) }
            guard let result = arrived.wait(seconds: state.withLock { $0.readTimeout }) else {
                shutdown()
                throw .timedOut("a read")
            }
            switch result {
            case let .success(.data(message)):
                state.withLock { $0.unread = message }
            case .success(.string):
                shutdown()
                throw .protocolViolation("it sent a text message on the binary tunnel")
            case let .failure(error):
                // A close the peer sent, or one made here, is the end of the stream, as an orderly TCP close is; anything else broke it.
                let ended = state.withLock { state in
                    state.ended = true
                    return state.shutDown
                } || task.closeCode != .invalid
                if ended { return 0 }
                throw .unreachable("a read failed: \(error.localizedDescription)")
            case .success:
                throw .protocolViolation("it sent a message of a kind this client does not know")
            }
        }
    }

    func setReadTimeout(seconds: Int?) {
        state.withLock { $0.readTimeout = seconds }
        // A read that waits as long as the stream is quiet has no socket keepalive to find a dead peer: pings do.
        if seconds == nil { startPinging() }
    }

    func setSendTimeout(seconds: Int?) throws(TerminalError) {
        state.withLock { $0.sendTimeout = seconds }
    }

    var sendTimeout: Int {
        state.withLock { $0.sendTimeout ?? 0 }
    }

    func shutdown() {
        let first = state.withLock { state in
            defer { state.shutDown = true }
            return !state.shutDown
        }
        guard first else { return }
        pinger.withLock { $0?.cancel() }
        task.cancel(with: .goingAway, reason: nil)
        session.finishTasksAndInvalidate()
    }

    /// Moves what `unread` holds into `buffer`: how many bytes.
    private static func take(_ unread: inout Data, into buffer: inout [UInt8]) -> Int {
        let count = min(unread.count, buffer.count)
        guard count > 0 else { return 0 }
        unread.withUnsafeBytes { from in buffer.withUnsafeMutableBytes { $0.copyMemory(from: UnsafeRawBufferPointer(rebasing: from.prefix(count))) } }
        unread = unread.dropFirst(count)
        return count
    }

    /// A ping every ``pingEvery`` seconds; one still unanswered at the next, or refused, ends the stream.
    private func startPinging() {
        let timer = DispatchSource.makeTimerSource(queue: pings)
        timer.schedule(deadline: .now() + .seconds(Self.pingEvery), repeating: .seconds(Self.pingEvery))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            guard state.withLock({ state in
                defer { state.pinging = true }
                return !state.pinging
            }) else { return shutdown() }
            task.sendPing { [weak self] error in
                guard let self else { return }
                state.withLock { $0.pinging = false }
                if error != nil { shutdown() }
            }
        }
        let started = pinger.withLock { held -> Bool in
            guard held == nil else { return false }
            held = timer
            return true
        }
        if started { timer.resume() }
    }

    /// What an upgrade that failed is: the server's word when it gave one, else why the connection failed.
    private static func refusal(_ error: any Error, response: HTTPURLResponse?, host: String) -> TerminalError {
        if let response {
            if response.statusCode == 429 {
                let seconds = response.value(forHTTPHeaderField: "Retry-After").flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
                return .ticketRefused(Refusal(
                    code: .known(.rateLimited), message: "The server is limiting new terminal connections for now.",
                    retryAfter: seconds
                ))
            }
            return .unreachable("\(host) answered the upgrade with \(response.statusCode)")
        }
        if (error as? URLError)?.code == .timedOut { return .timedOut("a connection to \(host)") }
        return .unreachable("\(host): \(error.localizedDescription)")
    }
}

/// What the system said of an upgrade: open, or failed with the HTTP answer it got, if any.
private final class Opening: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {
    enum Outcome {
        case open
        case failed(any Error, HTTPURLResponse?)
    }

    private let told = DispatchSemaphore(value: 0)
    private let held = Mutex<Outcome?>(nil)

    func outcome(within seconds: Int) -> Outcome? {
        guard told.wait(timeout: .now() + .seconds(seconds)) == .success else { return nil }
        return held.withLock { $0 }
    }

    func urlSession(_: URLSession, webSocketTask _: URLSessionWebSocketTask, didOpenWithProtocol _: String?) {
        tell(.open)
    }

    func urlSession(_: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        tell(.failed(error ?? URLError(.cannotConnectToHost), task.response as? HTTPURLResponse))
    }

    private func tell(_ outcome: Outcome) {
        let first = held.withLock { held in
            guard held == nil else { return false }
            held = outcome
            return true
        }
        if first { told.signal() }
    }
}

/// One answer a blocked thread waits for, given by a callback.
private final class Slot<Value: Sendable>: Sendable {
    private let arrived = DispatchSemaphore(value: 0)
    private let held = Mutex<Value?>(nil)

    func fulfil(_ value: Value) {
        held.withLock { $0 = value }
        arrived.signal()
    }

    /// The answer, nil if it did not come within `seconds` (never, for nil).
    func wait(seconds: Int?) -> Value? {
        if let seconds {
            guard arrived.wait(timeout: .now() + .seconds(seconds)) == .success else { return nil }
        } else {
            arrived.wait()
        }
        return held.withLock { $0 }
    }
}

#else

/// No WebSocket door on this platform: the kit builds here for its tests, which use no tunnel.
enum WebSocketStream {
    static func connect(to _: URL, timeout _: Int) throws(TerminalError) -> any ByteStream {
        throw .unsupported("A WebSocket door is not available on this platform.")
    }
}

#endif
