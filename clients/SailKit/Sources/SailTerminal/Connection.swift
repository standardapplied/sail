import Foundation
import SailTerminalWire
import Synchronization

/// What the host said in the `Welcome` that admitted a connection.
package struct Admission: Equatable, Sendable {
    /// The boot id of the run of the host.
    package let hostBootID: String
    /// What the host's build reads, in its names (`Welcome.reads`, WIRE.md 4n); nothing from a host from before it said any.
    package let reads: Set<String>
}

/// One connection to a terminal host: connected, then admitted (the magic exchanged both ways, a
/// `Hello` sent with the connection's token, the host's `Welcome` read). One thread reads it; any
/// thread writes, a frame at a time, never interleaved; any thread may close it, which ends a
/// read or a handshake in progress.
package final class Connection: Sendable {
    /// The most input one `Input` frame carries; longer input is split, in order.
    static let inputChunk = 64 * 1024

    private let socket: any ByteStream
    private let writes = Mutex(())
    private let reading = Mutex(Reading())

    init(socket: any ByteStream) {
        self.socket = socket
    }

    /// A connection to `address`, made within `timeout` seconds; each later answer is waited for
    /// as long, until ``stream()``.
    package static func connect(to address: HostAddress, timeout: Int) throws(TerminalError) -> Connection {
        let socket = try ByteStreams.open(address, timeout: timeout)
        socket.setReadTimeout(seconds: timeout)
        return Connection(socket: socket)
    }

    /// Is admitted with `token`: what the host that welcomed it said, the boot id of its run and what it reads. Refused in
    /// the host's words, or as another protocol when the magic differs. A host may answer and leave
    /// before it reads what this side sends (another protocol's magic; a refusal of who connected,
    /// given before the `Hello`), so a write that found the connection closed is no answer: what
    /// the host wrote is read either way, and the write's failure is said only when the host said
    /// nothing.
    package func admit(token: String) throws(TerminalError) -> Admission {
        var unsent = Self.failure { () throws(TerminalError) in try socket.send(Handshake.magic) }
        let peer = try Self.heard(after: unsent) { () throws(TerminalError) in
            try reading.withLock { (reading: inout Reading) throws(TerminalError) in try reading.magic(from: socket) }
        }
        do throws(TerminalWireError) {
            try Handshake.check(peer: peer)
        } catch {
            throw Self.violation(error)
        }
        if unsent == nil { unsent = Self.failure { () throws(TerminalError) in try send(.hello(token: token)) } }
        let answer = try Self.heard(after: unsent) { () throws(TerminalError) in try next() }
        if case let .refused(refusal) = answer { throw .refused(refusal) }
        if let unsent { throw unsent }
        switch answer {
        case let .welcome(hostBootID, reads): return Admission(hostBootID: hostBootID, reads: Set(reads))
        case nil: throw .closed
        case let other?: throw .protocolViolation("it answered a hello with \(other.name)")
        }
    }

    /// What `write` failed with, nil when it was written.
    private static func failure(of write: () throws(TerminalError) -> Void) -> TerminalError? {
        do throws(TerminalError) {
            try write()
            return nil
        } catch {
            return error
        }
    }

    /// What `read` reads. When it fails after a write did, with `unsent`, the write's failure is
    /// the one said: it came first.
    private static func heard<Value>(after unsent: TerminalError?, _ read: () throws(TerminalError) -> Value) throws(TerminalError) -> Value {
        do throws(TerminalError) {
            return try read()
        } catch {
            throw unsent ?? error
        }
    }

    /// Sends `frame` and reads the host's answer to it: accepted, or refused in its words.
    func request(_ frame: Frame) throws(TerminalError) {
        try send(frame)
        switch try next() {
        case .accepted: return
        case let .refused(refusal): throw .refused(refusal)
        case nil: throw .closed
        case let other?: throw .protocolViolation("it answered \(frame.name) with \(other.name)")
        }
    }

    package func send(_ frame: Frame) throws(TerminalError) {
        let bytes = try Self.encoded(frame)
        try writes.withLock { (_: inout ()) throws(TerminalError) in try socket.send(bytes) }
    }

    /// Sends `bytes` as `Input` frames of at most ``inputChunk`` bytes, each numbered by
    /// `sequence` as it is sent, so the numbers rise in the order the host reads them. The number
    /// of the last frame.
    func sendInput(_ bytes: [UInt8], sequence: () -> Int64) throws(TerminalError) -> Int64 {
        try writes.withLock { (_: inout ()) throws(TerminalError) -> Int64 in
            var last: Int64 = 0
            for start in stride(from: 0, to: bytes.count, by: Self.inputChunk) {
                last = sequence()
                let chunk = Array(bytes[start ..< min(bytes.count, start + Self.inputChunk)])
                try socket.send(try Self.encoded(.input(sequence: last, bytes: chunk)))
            }
            return last
        }
    }

    /// The next frame the host sent, nil at the end of the stream.
    package func next() throws(TerminalError) -> Frame? {
        try reading.withLock { (reading: inout Reading) throws(TerminalError) in try reading.next(from: socket) }
    }

    /// From now on a read waits as long as the stream is quiet: keepalive finds a dead peer.
    package func stream() {
        socket.setReadTimeout(seconds: nil)
    }

    /// From now on a write waits as long as the host takes nothing: what it writes into is the
    /// pace, a disk as much as a link, and on macOS a dead peer is found by TCP's own retransmit
    /// bound, not by how long a write waited. Throws when the system will not set it.
    package func paced() throws(TerminalError) {
        try socket.setSendTimeout(seconds: nil)
    }

    /// The write timeout the connection's socket holds now, in seconds: 0 for none.
    package var sendTimeout: Int {
        socket.sendTimeout
    }

    /// Ends the connection; its reader sees the end of the stream.
    package func close() {
        socket.shutdown()
    }

    private static func encoded(_ frame: Frame) throws(TerminalError) -> [UInt8] {
        do throws(TerminalWireError) {
            return try FrameCodec.encode(frame)
        } catch {
            throw .protocolViolation("\(frame.name) does not fit a frame: \(error)")
        }
    }

    fileprivate static func violation(_ error: TerminalWireError) -> TerminalError {
        if case .otherProtocol = error { return .otherProtocol }
        return .protocolViolation("\(error)")
    }
}

/// The read side of a connection: bytes read but not yet framed, and frames framed but not yet
/// handed out.
private struct Reading: Sendable {
    private var frames = FrameReader()
    private var ready: [Frame] = []
    private var head = 0
    private var unread: [UInt8] = []
    private var buffer = [UInt8](repeating: 0, count: 64 * 1024)

    /// The peer's eight-byte magic; what follows it in the same read is kept for the frames.
    mutating func magic(from socket: any ByteStream) throws(TerminalError) -> [UInt8] {
        while unread.count < Handshake.magic.count {
            let count = try socket.receive(into: &buffer)
            guard count > 0 else { throw .closed }
            unread += buffer[..<count]
        }
        defer { unread.removeFirst(Handshake.magic.count) }
        return Array(unread.prefix(Handshake.magic.count))
    }

    mutating func next(from socket: any ByteStream) throws(TerminalError) -> Frame? {
        if !unread.isEmpty {
            try frame(unread)
            unread = []
        }
        while head == ready.count {
            ready.removeAll(keepingCapacity: true)
            head = 0
            let count = try socket.receive(into: &buffer)
            guard count > 0 else { return nil }
            try frame(buffer[..<count])
        }
        defer { head += 1 }
        return ready[head]
    }

    private mutating func frame(_ bytes: some Sequence<UInt8>) throws(TerminalError) {
        do throws(TerminalWireError) {
            ready += try frames.read(bytes)
        } catch {
            throw Connection.violation(error)
        }
    }
}

extension Frame {
    /// The frame's kind, as an error names it; never its contents.
    var name: String {
        switch self {
        case .hello: "Hello"
        case .welcome: "Welcome"
        case .create: "Create"
        case .attach: "Attach"
        case .presence: "Presence"
        case .input: "Input"
        case .resize: "Resize"
        case .takeWrite: "TakeWrite"
        case .detach: "Detach"
        case .listSessions: "ListSessions"
        case .kill: "Kill"
        case .yield: "Yield"
        case .issueTicket: "IssueTicket"
        case .ticket: "Ticket"
        case .ticketRefused: "TicketRefused"
        case .putChunk: "PutChunk"
        case .putEnd: "PutEnd"
        case .putCancel: "PutCancel"
        case .putAck: "PutAck"
        case .output: "Output"
        case .replayBegin: "ReplayBegin"
        case .replayEnd: "ReplayEnd"
        case .cwd: "Cwd"
        case .program: "Program"
        case .writerChanged: "WriterChanged"
        case .resized: "Resized"
        case .paused: "Paused"
        case .continued: "Continued"
        case .sessionEnded: "SessionEnded"
        case .sessionInfo: "SessionInfo"
        case .sessions: "Sessions"
        case .accepted: "Accepted"
        case .refused: "Refused"
        case .yieldWorkspace: "YieldWorkspace"
        case .filesList: "FilesList"
        case .filesStat: "FilesStat"
        case .filesRead: "FilesRead"
        case .filesCancel: "FilesCancel"
        case .filesWatch: "FilesWatch"
        case .filesListing: "FilesListing"
        case .filesEntry: "FilesEntry"
        case .filesData: "FilesData"
        case .filesChanged: "FilesChanged"
        case .filesTick: "FilesTick"
        case .filesRefused: "FilesRefused"
        case .filesWrite: "FilesWrite"
        case .filesCreate: "FilesCreate"
        case .filesMove: "FilesMove"
        case .filesRemove: "FilesRemove"
        case .filesWritten: "FilesWritten"
        case .filesConflict: "FilesConflict"
        case .filesDone: "FilesDone"
        case .filesChanges: "FilesChanges"
        case .filesChangeList: "FilesChangeList"
        case .filesDiff: "FilesDiff"
        case .filesDiffData: "FilesDiffData"
        case .dropBegin: "DropBegin"
        case .dropReady: "DropReady"
        case .dropEntry: "DropEntry"
        case .dropBytes: "DropBytes"
        case .dropFileEnd: "DropFileEnd"
        case .dropProgress: "DropProgress"
        case .dropEnd: "DropEnd"
        case .dropLanded: "DropLanded"
        case .dropCancel: "DropCancel"
        case .dropInPlace: "DropInPlace"
        case .dropResume: "DropResume"
        }
    }
}

/// What `work` answers, run on a thread of its own, as every blocking exchange with a host is.
func offThread<T: Sendable>(_ work: @escaping @Sendable () throws(TerminalError) -> T) async throws(TerminalError) -> T {
    let result: Result<T, TerminalError> = await withCheckedContinuation { answer in
        Thread { answer.resume(returning: Result { () throws(TerminalError) in try work() }) }.start()
    }
    return try result.get()
}
