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
    private static func admitted(_ url: URL, token: String = "tkt") async throws -> (Connection, String) {
        let connection = try await offThread { () throws(TerminalError) in try Connection.connect(to: .webSocket(url: url), timeout: Patience.answer) }
        let boot = try await offThread { () throws(TerminalError) in try connection.admit(token: token) }
        return (connection, boot)
    }

    private static func next(_ connection: Connection) async throws -> Frame? {
        try await offThread { () throws(TerminalError) in try connection.next() }
    }

    @Test func theMagicAndTheHelloGoFirstAsBinaryMessagesAndNeverInTheURL() async throws {
        let host = try await LoopbackWebSocketHost()
        async let client = Self.admitted(host.url, token: "secret-ticket")
        let peer = try await host.accept()
        #expect(try await peer.welcome(bootID: "boot-7") == "secret-ticket")
        let (connection, boot) = try await client
        #expect(boot == "boot-7" && peer.onlyBinary)
        #expect(!host.url.absoluteString.contains("secret-ticket"))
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
        await #expect(throws: TerminalError.self) { _ = try await Self.next(connection) }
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
            _ = try await offThread { () throws(TerminalError) in try Connection.connect(to: .webSocket(url: url), timeout: 10) }
            Issue.record("the upgrade was refused and still connected")
        } catch let .ticketRefused(refusal) {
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
        } catch let .timedOut(what) {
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

    @Test(arguments: ["", "https://sa.sail.standardapplied.com/v1/terminal/ws", "wss://", "wss://user:pw@host/v1/terminal/ws", "wss://host/ws?ticket=abc", "not a url"])
    func aWebSocketURLThatIsNoSecureOrPlainWebSocketAddressIsRefused(_ text: String) {
        let ticket = TerminalTicket(ticket: "t", address: "10.0.0.5:7072", expiresAt: Date(), wsURL: text)
        #expect(throws: TerminalError.self) { try HostAddress(ticket: ticket) }
    }
}

private final class Counter: Sendable {
    private let value = Mutex<Int64>(0)

    func next() -> Int64 {
        value.withLock { $0 += 1; return $0 }
    }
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
