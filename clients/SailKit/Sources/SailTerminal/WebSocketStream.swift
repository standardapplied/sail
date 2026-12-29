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
    /// How often a quiet stream is pinged; a peer that has sent nothing at all for ``silentIntervals`` of them is taken for dead.
    static let pingEvery = Duration.seconds(15)
    static let silentIntervals = 3

    private struct State {
        var unread = Data()
        var readTimeout: Int?
        var sendTimeout: Int? = Socket.sendTimeout
        /// The stream is torn down, by the caller, the peer or a cut of our own.
        var shutDown = false
        /// Why a cut of our own ended it: what a read then says, as a dead TCP peer's does.
        var cause: TerminalError?
        var pinger: (any DispatchSourceTimer)?
        var pinging = false
        /// When anything last showed the peer alive: a message or pong from it, or a write it took after a wait.
        var lastHeard = ContinuousClock.now
        /// Writes now waiting for the system to take them: a peer that is slow to read cannot answer a ping behind them.
        var sending = 0
        /// Whether a read now waits for the system to bring a message.
        var reading = false
    }

    private let session: URLSession
    private let task: URLSessionWebSocketTask
    private let interval: Duration
    private let now: @Sendable () -> ContinuousClock.Instant
    private let state = Mutex(State())
    private let pings = DispatchQueue(label: "sh.standardapplied.sail.websocket.ping")

    private init(session: URLSession, task: URLSessionWebSocketTask, readTimeout: Int, interval: Duration, now: @escaping @Sendable () -> ContinuousClock.Instant) {
        self.session = session
        self.task = task
        self.interval = interval
        self.now = now
        state.withLock {
            $0.readTimeout = readTimeout
            $0.lastHeard = now()
        }
    }

    deinit {
        shutdown()
    }

    /// A WebSocket to `url`, upgraded within `timeout` seconds. The ticket is never in the URL: it goes in the first binary message,
    /// as it goes in the first bytes of a TCP door. `pingEvery` is how often a stream that reads without a timeout is pinged; `now`
    /// is the clock its peer's silence is measured on.
    static func connect(
        to url: URL, timeout: Int, pingEvery: Duration = pingEvery, now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now }
    ) throws(TerminalError) -> WebSocketStream {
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
        let stream = WebSocketStream(session: session, task: task, readTimeout: timeout, interval: pingEvery, now: now)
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
        state.withLock { $0.sending += 1 }
        defer { state.withLock { $0.sending -= 1 } }
        let sent = Slot<(any Error)?>()
        task.send(.data(Data(bytes))) { sent.fulfil($0) }
        guard let result = sent.wait(seconds: state.withLock { $0.sendTimeout }) else {
            let error = TerminalError.timedOut("a write")
            cut(error)
            throw error
        }
        if let error = result {
            let failure = state.withLock { $0.cause } ?? .unreachable("a write failed: \(error.localizedDescription)")
            throw failure
        }
        state.withLock { $0.lastHeard = now() }
    }

    func receive(into buffer: inout [UInt8]) throws(TerminalError) -> Int {
        while true {
            let (taken, ended, cause) = state.withLock { state in
                (Self.take(&state.unread, into: &buffer), state.shutDown, state.cause)
            }
            if taken > 0 { return taken }
            if let cause { throw cause }
            if ended { return 0 }
            let arrived = Slot<Result<URLSessionWebSocketTask.Message, any Error>>()
            task.receive { arrived.fulfil($0) }
            let timeout = state.withLock { state in
                state.reading = true
                return state.readTimeout
            }
            defer { state.withLock { $0.reading = false } }
            guard let result = arrived.wait(seconds: timeout) else {
                let error = TerminalError.timedOut("a read")
                cut(error)
                throw error
            }
            switch result {
            case let .success(.data(message)):
                state.withLock { state in
                    state.unread = message
                    state.lastHeard = now()
                }
            case .success(.string):
                let error = TerminalError.protocolViolation("it sent a text message on the binary tunnel")
                cut(error)
                throw error
            case let .failure(error):
                // Our own cut says why; a close the peer sent, or the caller's own, is the end of the stream, as an orderly TCP
                // close is; anything else broke it.
                let (cause, ended) = state.withLock { ($0.cause, $0.shutDown) }
                if let cause { throw cause }
                if ended || task.closeCode != .invalid { return 0 }
                throw .unreachable("a read failed: \(error.localizedDescription)")
            @unknown default:
                let error = TerminalError.protocolViolation("it sent a message of a kind this client does not know")
                cut(error)
                throw error
            }
        }
    }

    /// What ended the stream of its own accord (silence, a timeout, a protocol error): nil while nothing has.
    var cutCause: TerminalError? {
        state.withLock { $0.cause }
    }

    /// Whether a read waits for a message now.
    var isReading: Bool {
        state.withLock { $0.reading }
    }

    /// Whether a write waits for the system to take it now.
    var isWriting: Bool {
        state.withLock { $0.sending > 0 }
    }

    /// Whether its keepalive timer is running.
    var isPinging: Bool {
        state.withLock { $0.pinger != nil }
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

    /// The caller's close: a blocked read returns the end of the stream.
    func shutdown() {
        tearDown(because: nil)
    }

    /// Ends the stream for a reason of our own, which a read says as a dead peer's failure.
    private func cut(_ cause: TerminalError) {
        tearDown(because: cause)
    }

    private func tearDown(because cause: TerminalError?) {
        let (first, timer) = state.withLock { state -> (Bool, (any DispatchSourceTimer)?) in
            guard !state.shutDown else { return (false, nil) }
            state.shutDown = true
            state.cause = cause
            defer { state.pinger = nil }
            return (true, state.pinger)
        }
        guard first else { return }
        timer?.cancel()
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

    /// One timer, started once and never on a stream that is down: a ping each interval, and an end for a peer that has sent nothing
    /// for ``silentIntervals`` of them with no write of ours waiting (a pong queues behind what a slow peer has yet to read).
    private func startPinging() {
        state.withLock { state in
            guard !state.shutDown, state.pinger == nil else { return }
            let timer = DispatchSource.makeTimerSource(queue: pings)
            timer.schedule(deadline: .now() + interval.timeInterval, repeating: interval.timeInterval)
            timer.setEventHandler { [weak self] in self?.tick() }
            state.pinger = timer
            timer.resume()
        }
    }

    private enum Tick {
        case stop, silent, wait, ping
    }

    func tick() {
        let now = now()
        let decision = state.withLock { state -> Tick in
            if state.shutDown { return .stop }
            if state.sending == 0, now - state.lastHeard >= interval * Self.silentIntervals { return .silent }
            if state.pinging { return .wait }
            state.pinging = true
            return .ping
        }
        switch decision {
        case .stop, .wait: break
        case .silent: cut(.unreachable("the terminal host has been silent for \(interval * Self.silentIntervals)"))
        case .ping:
            task.sendPing { [weak self] error in
                guard let self else { return }
                if error != nil { return cut(.unreachable("the terminal host did not take a ping")) }
                state.withLock { state in
                    state.pinging = false
                    state.lastHeard = self.now()
                }
            }
        }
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

private extension Duration {
    var timeInterval: TimeInterval {
        Double(components.seconds) + Double(components.attoseconds) / 1e18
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

    /// A ticket is presented to the host the server named and to no other: a redirect ends the upgrade.
    func urlSession(
        _: URLSession, task _: URLSessionTask, willPerformHTTPRedirection _: HTTPURLResponse, newRequest _: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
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
