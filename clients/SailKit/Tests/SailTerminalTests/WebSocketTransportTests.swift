#if canImport(Network)
import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailTerminal
import SailTerminalWire
import Synchronization
import Testing
@testable import sail_term_probe

/// The terminal protocol over a binary WebSocket, as a server behind public HTTPS tunnels it (WIRE.md 4zc): the same bytes, in binary
/// messages, through the system's own WebSocket client against a real loopback WebSocket host.
@Suite(.timeLimit(.minutes(1))) struct WebSocketTransportTests {
    private static func admitted(_ url: URL, token: String = "tkt") async throws -> (Connection, Admission) {
        let connection = try await offThread { () throws(TerminalError) in try Connection.connect(to: .webSocket(url: url), timeout: Patience.answer) }
        let boot = try await offThread { () throws(TerminalError) in try connection.admit(token: token) }
        return (connection, boot)
    }

    private static func next(_ connection: Connection) async throws -> Frame? {
        try await offThread { () throws(TerminalError) in try connection.next() }
    }

    @Test func theMagicAndTheHelloGoFirstAsBinaryMessages() async throws {
        let host = try await LoopbackWebSocketHost()
        async let client = Self.admitted(host.url, token: "secret-ticket")
        let peer = try await host.accept()
        #expect(try await peer.welcome(bootID: "boot-7") == "secret-ticket")
        let (connection, boot) = try await client
        #expect(boot == Admission(hostBootID: "boot-7", reads: []) && peer.onlyBinary)
        connection.close()
    }

    /// What the network carries of the upgrade, seen through a recording proxy: the request line, the headers, and none of them the ticket.
    @Test func theTicketIsNeverInTheUpgradeRequest() async throws {
        let host = try await LoopbackWebSocketHost()
        let proxy = try await LoopbackWebSocketHost.recording(forwardingTo: host.port)
        defer { proxy.stop() }
        async let client = Self.admitted(URL(string: "ws://127.0.0.1:\(proxy.port)/v1/terminal/ws")!, token: "secret-ticket")
        let peer = try await host.accept()
        #expect(try await peer.welcome() == "secret-ticket")
        let (connection, _) = try await client
        let head = proxy.head()
        #expect(head.hasPrefix("GET /v1/terminal/ws HTTP/1.1\r\n"), "the upgrade began \(head.prefix(60))")
        #expect(!head.contains("secret-ticket") && !head.lowercased().contains("authorization") && !head.lowercased().contains("cookie"))
        connection.close()
    }

    @Test func framesSplitAcrossManyMessagesAreReadInTheOrderTheyWereSent() async throws {
        let host = try await LoopbackWebSocketHost()
        async let client = Self.admitted(host.url)
        let peer = try await host.accept()
        _ = try await peer.welcome()
        let (connection, _) = try await client
        let frames = (0 ..< 400).map { output("line \($0) " + String(repeating: "x", count: $0 % 97), applied: Int64($0)) }
        var bytes = try frames.flatMap { try FrameCodec.encode($0) }
        var sizes = 1
        while !bytes.isEmpty {
            // Message sizes from one byte, through the middle of a frame header, to several frames and a bit.
            sizes = (sizes * 7 + 3) % 3001 + 1
            let take = min(sizes, bytes.count)
            try await peer.send(Array(bytes.prefix(take)))
            bytes.removeFirst(take)
        }
        for expected in frames { #expect(try await Self.next(connection) == expected) }
        connection.close()
    }

    /// One message larger than the connection's 64 KiB read buffer, which `receive` hands out in pieces.
    @Test func aMessageLargerThanTheReadBufferIsReadWholeAndInOrder() async throws {
        let host = try await LoopbackWebSocketHost()
        async let client = Self.admitted(host.url)
        let peer = try await host.accept()
        _ = try await peer.welcome()
        let (connection, _) = try await client
        let frames = (0 ..< 200).map { output(String(repeating: Character(UnicodeScalar(UInt8(97 + $0 % 26))), count: 1000), applied: Int64($0)) }
        let bytes = try frames.flatMap { try FrameCodec.encode($0) }
        #expect(bytes.count > 200 * 1000)
        try await peer.send(bytes)
        for expected in frames { #expect(try await Self.next(connection) == expected) }
        connection.close()
    }

    @Test func framesMergedInOneMessageAreAllRead() async throws {
        let host = try await LoopbackWebSocketHost()
        async let client = Self.admitted(host.url)
        let peer = try await host.accept()
        _ = try await peer.welcome()
        let (connection, _) = try await client
        let frames = [output("one", applied: 1), output("two", applied: 2), .accepted, output("three", applied: 3)]
        try await peer.send(try frames.flatMap { try FrameCodec.encode($0) })
        for expected in frames { #expect(try await Self.next(connection) == expected) }
        connection.close()
    }

    @Test func aTextMessageIsAProtocolError() async throws {
        let host = try await LoopbackWebSocketHost()
        async let client = Self.admitted(host.url)
        let peer = try await host.accept()
        _ = try await peer.welcome()
        let (connection, _) = try await client
        try await peer.send(Array("hello".utf8), text: true)
        do {
            _ = try await Self.next(connection)
            Issue.record("a text message was read as a frame")
        } catch let error as TerminalError {
            guard case .protocolViolation = error else { throw error }
        }
        connection.close()
    }

    @Test func anEmptyBinaryMessageIsNotTheEndOfTheStream() async throws {
        let host = try await LoopbackWebSocketHost()
        async let client = Self.admitted(host.url)
        let peer = try await host.accept()
        _ = try await peer.welcome()
        let (connection, _) = try await client
        try await peer.send([])
        try await peer.send(output("after"))
        #expect(try await Self.next(connection) == output("after"))
        connection.close()
    }

    @Test func aCloseFromTheServerEndsTheStreamAfterWhatWasSent() async throws {
        let host = try await LoopbackWebSocketHost()
        async let client = Self.admitted(host.url)
        let peer = try await host.accept()
        _ = try await peer.welcome()
        let (connection, _) = try await client
        try await peer.send(output("last"))
        try await peer.close(.goingAway)
        #expect(try await Self.next(connection) == output("last"))
        #expect(try await Self.next(connection) == nil)
        connection.close()
    }

    @Test func aDroppedConnectionEndsTheStreamAsADroppedSocketDoes() async throws {
        let host = try await LoopbackWebSocketHost()
        async let client = Self.admitted(host.url)
        let peer = try await host.accept()
        _ = try await peer.welcome()
        let (connection, _) = try await client
        peer.drop()
        do {
            #expect(try await Self.next(connection) == nil)
        } catch let error as TerminalError {
            guard case .unreachable = error else { throw error }
        }
        connection.close()
    }

    @Test func largeInputGoesOutInOrderAsBinaryMessages() async throws {
        let host = try await LoopbackWebSocketHost()
        async let client = Self.admitted(host.url)
        let peer = try await host.accept()
        _ = try await peer.welcome()
        let (connection, _) = try await client
        let bytes = (0 ..< 300_000).map { UInt8(truncatingIfNeeded: $0 &* 31) }
        let counter = Counter()
        let last = try await offThread { () throws(TerminalError) in try connection.sendInput(bytes, sequence: { counter.next() }) }
        var received: [UInt8] = []
        var sequences: [Int64] = []
        while sequences.last != last {
            guard case let .input(sequence, chunk) = try await peer.frame() else { throw HostError("expected input") }
            sequences.append(sequence)
            received += chunk
        }
        #expect(received == bytes && sequences == Array(1 ... last) && peer.onlyBinary)
        connection.close()
    }

    @Test func anUpgradeAnsweredWithTooManyRequestsIsRateLimitedWithItsRetryAfter() async throws {
        let (port, stop) = try await LoopbackWebSocketHost.answering(
            upgradeWith: "HTTP/1.1 429 Too Many Requests\r\nRetry-After: 7\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        )
        defer { stop() }
        let url = URL(string: "ws://127.0.0.1:\(port)/v1/terminal/ws")!
        do {
            _ = try await offThread { () throws(TerminalError) in try Connection.connect(to: .webSocket(url: url), timeout: Patience.answer) }
            Issue.record("the upgrade was refused and still connected")
        } catch {
            guard case let .ticketRefused(refusal) = error else { throw error }
            #expect(refusal.code == .known(.rateLimited) && refusal.retryAfter == 7)
        }
    }

    @Test func aHostThatAnswersNoUpgradeInTimeTimesOut() async throws {
        let port = try await LoopbackWebSocketHost.silent()
        let url = URL(string: "ws://127.0.0.1:\(port.port)/v1/terminal/ws")!
        defer { port.stop() }
        do {
            _ = try await offThread { () throws(TerminalError) in try Connection.connect(to: .webSocket(url: url), timeout: 1) }
            Issue.record("a silent host connected")
        } catch {
            guard case let .timedOut(what) = error else { throw error }
            #expect(what.contains("connection"))
        }
    }

    /// The reconnect logic is the session's, unchanged: a tunnel that dropped is asked a new ticket and a new upgrade, and the session
    /// attaches again.
    @Test func aSessionOverTheTunnelAttachesAndReconnectsOnAFreshTicket() async throws {
        let host = try await LoopbackWebSocketHost()
        let source = TunnelTickets(url: host.url)
        let create = SessionCreate(session: "work", command: [], workingDirectory: "/tmp", project: "", room: "", size: TerminalSize(columns: 80, rows: 24))
        let session = TerminalSession(open: create, door: .runner(source), screen: try screen(), timeout: Patience.answer, sleep: Naps().sleep)
        let watch = Watch(session)
        session.start()
        let first = try await host.accept()
        #expect(try await first.welcome() == "ticket-1")
        guard case .create = try await first.frame() else { throw HostError("expected a create") }
        try await first.send(.accepted)
        guard case .attach = try await first.frame() else { throw HostError("expected an attach") }
        try await first.send(.accepted, .resized(TerminalSize(columns: 80, rows: 24)), .replayBegin(safe: true), .replayEnd, .writerChanged(fde: "ada", yours: true))
        guard case .resize = try await first.frame() else { throw HostError("expected the writer's size") }
        try await watch.attached()
        first.drop()
        let second = try await host.accept()
        #expect(try await second.welcome() == "ticket-2")
        guard case .attach = try await second.frame() else { throw HostError("expected an attach after the reconnect") }
        #expect(source.requests == [.open(project: "", workspace: ""), .attach(session: "work")])
        session.close()
    }

    @Test func aTicketWithAWebSocketURLIsPresentedThereAndOneWithoutAtItsTCPAddress() async throws {
        let wss = TerminalTicket(ticket: "t", address: "10.0.0.5:7072", expiresAt: Date(), wsURL: "wss://sa.sail.standardapplied.com/v1/terminal/ws")
        let tcp = TerminalTicket(ticket: "t", address: "10.0.0.5:7072", expiresAt: Date())
        #expect(try HostAddress(ticket: wss) == .webSocket(url: URL(string: "wss://sa.sail.standardapplied.com/v1/terminal/ws")!))
        #expect(try HostAddress(ticket: tcp) == .tcp(host: "10.0.0.5", port: 7072))
        let entry = try await Door.runner(TunnelTickets(url: URL(string: "wss://sa.sail.standardapplied.com/v1/terminal/ws")!)).entry(for: .attach(session: "s"))
        #expect(entry.address == .webSocket(url: URL(string: "wss://sa.sail.standardapplied.com/v1/terminal/ws")!) && entry.token == "ticket-1")
    }

    @Test(arguments: ["", "https://sa.sail.standardapplied.com/v1/terminal/ws", "wss://", "wss://user:pw@host/v1/terminal/ws", "wss://host/ws?ticket=abc", "not a url", "ws://sa.sail.standardapplied.com/v1/terminal/ws", "ws://10.0.0.5/v1/terminal/ws", "ws://127.0.0.1.evil.example/ws"])
    func aWebSocketURLThatIsNotSecureAndNotOnThisMachineIsRefused(_ text: String) {
        let ticket = TerminalTicket(ticket: "t", address: "10.0.0.5:7072", expiresAt: Date(), wsURL: text)
        #expect(throws: TerminalError.self) { try HostAddress(ticket: ticket) }
    }

    @Test(arguments: ["ws://127.0.0.1:7072/v1/terminal/ws", "ws://localhost/v1/terminal/ws", "ws://[::1]:7072/v1/terminal/ws", "wss://sa.sail.standardapplied.com/v1/terminal/ws"])
    func plainWebSocketIsAcceptedOnThisMachineAndSecureAnywhere(_ text: String) throws {
        let ticket = TerminalTicket(ticket: "t", address: "10.0.0.5:7072", expiresAt: Date(), wsURL: text)
        #expect(try HostAddress(ticket: ticket) == .webSocket(url: URL(string: text)!))
    }

    @Test func anUpgradeAnsweredWithARedirectIsNotFollowed() async throws {
        let elsewhere = try await LoopbackWebSocketHost.silent()
        defer { elsewhere.stop() }
        let (port, stop) = try await LoopbackWebSocketHost.answering(
            upgradeWith: "HTTP/1.1 301 Moved Permanently\r\nLocation: http://127.0.0.1:\(elsewhere.port)/v1/terminal/ws\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        )
        defer { stop() }
        let url = URL(string: "ws://127.0.0.1:\(port)/v1/terminal/ws")!
        do {
            _ = try await offThread { () throws(TerminalError) in try Connection.connect(to: .webSocket(url: url), timeout: Patience.answer) }
            Issue.record("a redirected upgrade connected")
        } catch {
            guard case let .unreachable(why) = error else { throw error }
            #expect(why.contains("301"), "the failure said \(why)")
        }
        // A listener takes connections in the order they came, so once it has taken one made now, it has taken any made before.
        let (marker, ours) = try Self.connectLoopback(to: elsewhere.port)
        defer { close(marker) }
        #expect(await Turns.until { elsewhere.from().contains(ours) }, "the test's own connection to the other host was never taken")
        #expect(elsewhere.from() == [ours], "the redirect was followed to another host")
    }

    /// A TCP connection to `port` on this machine, and the port it left from.
    private static func connectLoopback(to port: UInt16) throws -> (descriptor: Int32, from: UInt16) {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = port.bigEndian
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let connected = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(descriptor, $0, size) == 0 && getsockname(descriptor, $0, &size) == 0 }
        }
        try #require(connected, "no connection to port \(port): \(errno)")
        return (descriptor, UInt16(bigEndian: address.sin_port))
    }

    // MARK: The stream itself

    private static func stream(
        _ host: LoopbackWebSocketHost, timeout: Int = Patience.answer, pingEvery: Duration = .seconds(3600),
        now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now }
    ) async throws -> WebSocketStream {
        let url = host.url
        return try await offThread { () throws(TerminalError) in try WebSocketStream.connect(to: url, timeout: timeout, pingEvery: pingEvery, now: now) }
    }

    private static func read(_ stream: WebSocketStream) async -> Result<Int, TerminalError> {
        await offThreadResult { () throws(TerminalError) in
            var buffer = [UInt8](repeating: 0, count: 64 * 1024)
            return try stream.receive(into: &buffer)
        }
    }

    @Test func aCloseFromAnotherThreadWakesABlockedRead() async throws {
        let host = try await LoopbackWebSocketHost()
        let stream = try await Self.stream(host)
        _ = try await host.accept()
        stream.setReadTimeout(seconds: nil)
        let blocked = Task { await Self.read(stream) }
        #expect(await Turns.until { stream.isReading }, "no read ever waited")
        stream.shutdown()
        #expect(await blocked.awaited == .success(0))
    }

    @Test func aReadThatNothingAnswersTimesOutAndAnEndOfOurOwnIsNotAnOrderlyClose() async throws {
        let host = try await LoopbackWebSocketHost()
        let stream = try await Self.stream(host, timeout: 1)
        _ = try await host.accept()
        #expect(await Self.read(stream) == .failure(.timedOut("a read")))
        #expect(await Self.read(stream) == .failure(.timedOut("a read")), "a read after the cut says why again")
    }

    @Test func aWriteThatThePeerTakesNoneOfTimesOutAndTheReaderHearsOfIt() async throws {
        let host = try await LoopbackWebSocketHost()
        let stream = try await Self.stream(host)
        _ = try await host.accept()
        try stream.setSendTimeout(seconds: 1)
        let sending = Task {
            await offThreadResult { () throws(TerminalError) in
                let chunk = [UInt8](repeating: 7, count: 1 << 20)
                for _ in 0 ..< 1024 { try stream.send(chunk) }
            }
        }
        guard case let .failure(failure) = await sending.awaited else {
            Issue.record("every write was taken")
            return
        }
        #expect(failure == .timedOut("a write"))
        #expect(await Self.read(stream) == .failure(.timedOut("a write")))
    }

    @Test func aPeerThatHasSentNothingForThreeIntervalsIsCut() async throws {
        let host = try await LoopbackWebSocketHost(answersPings: false)
        let stream = try await Self.stream(host, pingEvery: .milliseconds(150))
        _ = try await host.accept()
        stream.setReadTimeout(seconds: nil)
        guard case let .failure(.unreachable(why)) = await Self.read(stream) else {
            Issue.record("a silent peer was not cut")
            return
        }
        #expect(why.contains("silent"))
        #expect(stream.cutCause != nil)
    }

    /// The clock is the test's, and each tick the test's own: the stream's timer, an hour long, never fires here.
    @Test func trafficFromThePeerKeepsItAlive() async throws {
        let host = try await LoopbackWebSocketHost(answersPings: false)
        let clock = Mutex(ContinuousClock.now), interval = Duration.seconds(3600)
        let stream = try await Self.stream(host, pingEvery: interval, now: { clock.withLock { $0 } })
        let peer = try await host.accept()
        stream.setReadTimeout(seconds: nil)
        for _ in 0 ..< 12 {
            clock.withLock { $0 += interval * 2 }
            stream.tick()
            try await peer.send([1])
            #expect(await Self.read(stream) == .success(1))
        }
        clock.withLock { $0 += interval * 2 }
        stream.tick()
        #expect(stream.cutCause == nil, "twelve messages, never more than two intervals apart, and the stream was cut")
        stream.shutdown()
    }

    /// One message far larger than the sockets between them hold, so its write waits until the peer reads; the clock is the test's,
    /// moved many intervals past anything heard before the tick.
    @Test func aPeerThatIsSlowToReadWhileWeWriteIsNotTakenForDead() async throws {
        let host = try await LoopbackWebSocketHost(answersPings: false)
        let clock = Mutex(ContinuousClock.now), interval = Duration.seconds(3600)
        let stream = try await Self.stream(host, pingEvery: interval, now: { clock.withLock { $0 } })
        let peer = try await host.accept()
        stream.setReadTimeout(seconds: nil)
        try stream.setSendTimeout(seconds: nil)
        let writer = Task {
            await offThreadResult { () throws(TerminalError) in
                try stream.send([UInt8](repeating: 9, count: WebSocketStream.largestMessage))
            }
        }
        #expect(await Turns.until { stream.isWriting }, "no write ever waited")
        clock.withLock { $0 += interval * 10 }
        stream.tick()
        #expect(stream.isWriting && stream.cutCause == nil, "a write waiting on a peer that reads nothing was cut as silence")
        // The peer reads at last, and the waiting write completes.
        let reading = Task { while !Task.isCancelled { try await peer.skip() } }
        let written = await writer.awaited
        reading.cancel()
        guard case .success = written else {
            Issue.record("the waiting write failed")
            return
        }
        stream.shutdown()
    }

    @Test func settingNoReadTimeoutTwiceStartsOneTimer() async throws {
        let host = try await LoopbackWebSocketHost()
        let stream = try await Self.stream(host)
        _ = try await host.accept()
        #expect(!stream.isPinging)
        stream.setReadTimeout(seconds: nil)
        stream.setReadTimeout(seconds: nil)
        #expect(stream.isPinging)
        stream.shutdown()
        #expect(!stream.isPinging)
    }

    @Test func aStreamClosedBeforeItStreamsStartsNoTimer() async throws {
        let host = try await LoopbackWebSocketHost()
        let stream = try await Self.stream(host)
        _ = try await host.accept()
        stream.shutdown()
        stream.setReadTimeout(seconds: nil)
        stream.setReadTimeout(seconds: nil)
        #expect(!stream.isPinging)
        #expect(await Self.read(stream) == .success(0))
    }

    // MARK: Rate limits

    @Test(arguments: [(30, 30), (9999, TerminalSession.longestRetryAfter)])
    func aRateLimitedTicketIsWaitedOutForItsRetryAfterWhateverRings(_ asked: Int, _ waited: Int) async throws {
        let host = try await LoopbackWebSocketHost()
        let desk = TicketDesk(address: .webSocket(url: host.url))
        desk.refuse(Refusal(code: .known(.rateLimited), message: "slow down", retryAfter: asked))
        let naps = Naps()
        let create = SessionCreate(session: "work", command: [], workingDirectory: "/tmp", project: "", room: "", size: TerminalSize(columns: 80, rows: 24))
        let session = TerminalSession(open: create, door: .runner(desk), screen: try screen(), timeout: Patience.answer, sleep: naps.sleep)
        session.start()
        _ = try await untilCancelled("no second ask after the limit") { desk.requests.count >= 2 ? true : nil }
        let window = naps.durations.filter { $0 > .seconds(waited - 2) }
        // Each refusal sets its own window; the first retry waited out the first.
        #expect(!window.isEmpty && window.allSatisfy { $0 <= .seconds(waited) }, "the waits were \(naps.durations)")
        #expect(!naps.durations.contains { $0 > .seconds(waited) }, "a wait went past the cap: \(naps.durations)")
        session.close()
    }
}

/// What `work` answers, run on a thread of its own, as a result: for a test that is about the failure.
private func offThreadResult<T: Sendable>(_ work: @escaping @Sendable () throws(TerminalError) -> T) async -> Result<T, TerminalError> {
    await withCheckedContinuation { answer in
        Thread { answer.resume(returning: Result { () throws(TerminalError) in try work() }) }.start()
    }
}

private final class Counter: Sendable {
    private let count = Mutex<Int64>(0)

    func next() -> Int64 {
        count.withLock { $0 += 1; return $0 }
    }

    var value: Int64 { count.withLock { $0 } }
}

/// Tickets that name a WebSocket door, each one new.
private final class TunnelTickets: TicketSource {
    private let url: URL
    private let state = Mutex<(issued: Int, requests: [TicketRequest])>((0, []))

    init(url: URL) {
        self.url = url
    }

    var requests: [TicketRequest] {
        state.withLock { $0.requests }
    }

    func ticket(for request: TicketRequest) async throws(SailError) -> TerminalTicket {
        let number = state.withLock { state in
            state.requests.append(request)
            state.issued += 1
            return state.issued
        }
        return TerminalTicket(ticket: "ticket-\(number)", address: "127.0.0.1:1", expiresAt: Date().addingTimeInterval(30), wsURL: url.absoluteString)
    }
}
#endif
