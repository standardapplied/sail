#if canImport(Network)
import Foundation
import Network
import SailTerminalWire
import Synchronization

/// A terminal host behind a real RFC 6455 WebSocket, played by a test: a Network.framework listener on a loopback port that upgrades
/// each connection and hands it out as a ``Peer``, whose binary and text messages the test reads and sends one at a time. Nothing of
/// the client is stubbed: the bytes cross the system's own WebSocket implementation and a real socket.
final class LoopbackWebSocketHost: Sendable {
    let port: UInt16
    private let listener: NWListener
    private let peers: AsyncStream<Peer>

    var url: URL {
        URL(string: "ws://127.0.0.1:\(port)/v1/terminal/ws")!
    }

    /// `answersPings` false leaves a client's pings unanswered, as a peer that is gone does.
    init(answersPings: Bool = true) async throws {
        let socket = NWProtocolWebSocket.Options(.version13)
        socket.autoReplyPing = answersPings
        let parameters = NWParameters.tcp
        parameters.defaultProtocolStack.applicationProtocols.insert(socket, at: 0)
        parameters.requiredInterfaceType = .loopback
        let listener = try NWListener(using: parameters, on: .any)
        let (peers, arrivals) = AsyncStream.makeStream(of: Peer.self)
        listener.newConnectionHandler = { connection in
            connection.start(queue: .global())
            arrivals.yield(Peer(connection))
        }
        port = try await Self.listen(listener)
        self.listener = listener
        self.peers = peers
    }

    deinit {
        listener.cancel()
    }

    /// The next client that upgraded.
    func accept() async throws -> Peer {
        var arrivals = peers.makeAsyncIterator()
        guard let peer = await arrivals.next() else { throw HostError("the host stopped listening") }
        return peer
    }

    /// A plain TCP listener that answers the first thing a client sends with `response` and hangs up: the HTTP answer to an upgrade.
    static func answering(upgradeWith response: String) async throws -> (port: UInt16, stop: @Sendable () -> Void) {
        let listener = try NWListener(using: {
            let parameters = NWParameters.tcp
            parameters.requiredInterfaceType = .loopback
            return parameters
        }(), on: .any)
        listener.newConnectionHandler = { connection in
            connection.start(queue: .global())
            connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { _, _, _, _ in
                connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        let port = try await listen(listener)
        return (port, { listener.cancel() })
    }

    /// A loopback TCP listener that takes connections and never answers; `accepted` counts them, and `from` is the port each came
    /// from, in the order they were taken.
    static func silent() async throws -> (port: UInt16, accepted: @Sendable () -> Int, from: @Sendable () -> [UInt16], stop: @Sendable () -> Void) {
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        let listener = try NWListener(using: parameters, on: .any)
        let held = Mutex<[NWConnection]>([])
        listener.newConnectionHandler = { connection in
            connection.start(queue: .global())
            held.withLock { $0.append(connection) }
        }
        let port = try await listen(listener)
        let from: @Sendable () -> [UInt16] = {
            held.withLock { $0.compactMap { if case let .hostPort(_, port) = $0.endpoint { port.rawValue } else { nil } } }
        }
        return (port, { held.withLock { $0.count } }, from, { listener.cancel(); held.withLock { $0.forEach { $0.cancel() } } })
    }

    /// A loopback TCP proxy to the host at `upstream` that keeps the head of the HTTP request the client opened with: what the
    /// network sees of an upgrade, which no WebSocket server API shows.
    static func recording(forwardingTo upstream: UInt16) async throws -> (port: UInt16, head: @Sendable () -> String, stop: @Sendable () -> Void) {
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        let listener = try NWListener(using: parameters, on: .any)
        let seen = Seen()
        listener.newConnectionHandler = { client in
            let server = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: upstream)!, using: .tcp)
            client.start(queue: .global())
            server.start(queue: .global())
            pump(from: client, to: server, keeping: seen)
            pump(from: server, to: client, keeping: nil)
        }
        let port = try await listen(listener)
        let end = Data("\r\n\r\n".utf8)
        return (port, { seen.bytes.withLock { held in String(decoding: held.range(of: end).map { held[..<$0.lowerBound] } ?? held, as: UTF8.self) } }, { listener.cancel() })
    }

    /// The first bytes a client sent.
    final class Seen: Sendable {
        let bytes = Mutex(Data())
    }

    private static func pump(from: NWConnection, to: NWConnection, keeping seen: Seen?) {
        from.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { data, _, complete, error in
            if let data, !data.isEmpty {
                seen?.bytes.withLock { held in if held.range(of: Data("\r\n\r\n".utf8)) == nil, held.count < 16 * 1024 { held += data } }
                to.send(content: data, completion: .contentProcessed { _ in })
            }
            if error != nil || complete {
                to.cancel()
                from.cancel()
            } else {
                pump(from: from, to: to, keeping: seen)
            }
        }
    }

    private static func listen(_ listener: NWListener) async throws -> UInt16 {
        try await withCheckedThrowingContinuation { (ready: CheckedContinuation<UInt16, any Error>) in
            let told = Mutex(false)
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if told.withLock({ let first = !$0; $0 = true; return first }), let port = listener.port?.rawValue { ready.resume(returning: port) }
                case let .failed(error):
                    if told.withLock({ let first = !$0; $0 = true; return first }) { ready.resume(throwing: error) }
                default: break
                }
            }
            listener.start(queue: .global())
        }
    }

    /// One upgraded connection.
    final class Peer: Sendable {
        private struct Held {
            var bytes: [UInt8] = []
            var frames = FrameReader()
            var ready: [Frame] = []
        }

        private let connection: NWConnection
        private let held = Mutex(Held())
        /// Whether every message the client sent so far was binary.
        private let allBinary = Mutex(true)

        init(_ connection: NWConnection) {
            self.connection = connection
        }

        var onlyBinary: Bool {
            allBinary.withLock { $0 }
        }

        /// The client's eight-byte magic, the first bytes of the stream.
        func magic() async throws -> [UInt8] {
            while held.withLock({ $0.bytes.count }) < Handshake.magic.count { try await pull() }
            return held.withLock { held in
                defer { held.bytes.removeFirst(Handshake.magic.count) }
                return Array(held.bytes.prefix(Handshake.magic.count))
            }
        }

        /// The next frame the client sent.
        func frame() async throws -> Frame {
            while true {
                let next = try held.withLock { (held: inout Held) throws(TerminalWireError) -> Frame? in
                    if !held.bytes.isEmpty {
                        held.ready += try held.frames.read(held.bytes)
                        held.bytes = []
                    }
                    return held.ready.isEmpty ? nil : held.ready.removeFirst()
                }
                if let next { return next }
                try await pull()
            }
        }

        /// Answers the client's magic with the host's and its `Hello` with a `Welcome`: the token the client presented.
        @discardableResult
        func welcome(bootID: String = "boot-1") async throws -> String {
            let theirs = try await magic()
            guard theirs == Handshake.magic else { throw HostError("the client sent \(theirs) for the magic") }
            try await send(Handshake.magic)
            guard case let .hello(token) = try await frame() else { throw HostError("the client did not say hello") }
            try await send(.welcome(hostBootID: bootID))
            return token
        }

        func send(_ frames: Frame...) async throws {
            try await send(frames.flatMap { try FrameCodec.encode($0) })
        }

        /// One message of `bytes`: binary, or text.
        func send(_ bytes: [UInt8], text: Bool = false) async throws {
            let metadata = NWProtocolWebSocket.Metadata(opcode: text ? .text : .binary)
            try await send(Data(bytes), metadata)
        }

        /// A close frame with `code`.
        func close(_ code: NWProtocolWebSocket.CloseCode.Defined) async throws {
            let metadata = NWProtocolWebSocket.Metadata(opcode: .close)
            metadata.closeCode = .protocolCode(code)
            try await send(nil, metadata)
        }

        /// Reads one message the client sent and sets it aside, so a client that sent more can send on.
        func skip() async throws {
            try await pull()
            held.withLock { $0.bytes = [] }
        }

        /// Drops the connection with no close frame, as a network that went away does.
        func drop() {
            connection.cancel()
        }

        private func send(_ content: Data?, _ metadata: NWProtocolWebSocket.Metadata) async throws {
            let context = NWConnection.ContentContext(identifier: "message", metadata: [metadata])
            try await withCheckedThrowingContinuation { (sent: CheckedContinuation<Void, any Error>) in
                connection.send(content: content, contentContext: context, isComplete: true, completion: .contentProcessed { error in
                    if let error { sent.resume(throwing: error) } else { sent.resume() }
                })
            }
        }

        /// Reads the next message the client sent into the byte stream.
        private func pull() async throws {
            while true {
                let (data, opcode) = try await message()
                switch opcode {
                case .ping, .pong: continue
                case .close: throw HostError("the client closed the connection")
                case .text: allBinary.withLock { $0 = false }
                default: break
                }
                held.withLock { $0.bytes += data }
                return
            }
        }

        private func message() async throws -> (Data, NWProtocolWebSocket.Opcode) {
            try await withCheckedThrowingContinuation { (arrived: CheckedContinuation<(Data, NWProtocolWebSocket.Opcode), any Error>) in
                connection.receiveMessage { data, context, _, error in
                    if let error { return arrived.resume(throwing: error) }
                    let metadata = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata
                    arrived.resume(returning: (data ?? Data(), metadata?.opcode ?? .binary))
                }
            }
        }
    }
}
#endif
