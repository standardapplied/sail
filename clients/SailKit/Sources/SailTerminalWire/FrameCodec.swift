import SailAPI

/// The `SAILPT10` framing, byte for byte as the host's `PtyWire` writes it: a big-endian `Int32`
/// length, then the payload, a type byte and its fields. Integers are big-endian; strings and byte
/// blobs are an `Int32` length and the bytes; a list is an `Int32` count and its entries.
///
/// The wire changes by two rules, so two releases apart still talk (WIRE.md, SAILPT10):
/// 1. A frame's fields are only ever appended. Bytes past the last field this build knows are left
///    unread, and a field an older peer never wrote is absent and reads as its default (``decode(payload:)``).
/// 2. A frame of a type this build does not know, which a newer peer may send, is skipped whole: its
///    length framed it, so exactly its payload is passed over and the next frame read
///    (``known(payload:)``, ``FrameReader``). A frame of a known type that does not decode is still an
///    error that ends the connection.
public enum FrameCodec {
    /// The largest payload either side accepts; anything larger is a protocol violation.
    public static let maxPayload = 1 << 20

    /// `frame` as it travels: its length, then its payload.
    public static func encode(_ frame: Frame) throws(TerminalWireError) -> [UInt8] {
        var payload = [frame.type]
        for field in frame.fields {
            field.append(to: &payload)
        }
        guard payload.count <= maxPayload else { throw .lengthOutOfRange(payload.count) }
        return bigEndian(Int32(payload.count)) + payload
    }

    /// The frame `payload` holds, as ``decode(payload:)`` reads it; nil for a type this build does not know, to be skipped.
    public static func known(payload: some Collection<UInt8>) throws(TerminalWireError) -> Frame? {
        do {
            return try decode(payload: payload)
        } catch {
            if case .unknownType = error { return nil }
            throw error
        }
    }

    /// The frame `payload` holds, the length that framed it already read, by the first rule: bytes
    /// past the last field this build knows are left unread, and a field an older peer never wrote
    /// reads as its default, the one the host reads it as. A type this build does not know is
    /// ``TerminalWireError/unknownType(_:)``.
    public static func decode(payload: some Collection<UInt8>) throws(TerminalWireError) -> Frame {
        var cursor = Cursor(Array(payload))
        return try cursor.frame()
    }
}

/// `value` as it travels, most significant byte first.
func bigEndian(_ value: some FixedWidthInteger) -> [UInt8] {
    withUnsafeBytes(of: value.bigEndian, Array.init)
}

/// The integer `bytes` hold, most significant first.
func integer<Integer: FixedWidthInteger>(bigEndian bytes: some Collection<UInt8>) -> Integer {
    bytes.reduce(Integer.zero) { $0 << 8 | Integer($1) }
}

/// One field of a payload as the host's `PtyWire` writes it.
private enum Field {
    case bool(Bool)
    case int32(Int32)
    case int64(Int64)
    case blob([UInt8])
    case string(String)
    case strings([String])
    /// A length or count; one past what an `Int32` holds is written as its largest, and the frame
    /// that carries it is refused as too long rather than trapping here.
    case count(Int)

    func append(to payload: inout [UInt8]) {
        switch self {
        case let .bool(value): payload.append(value ? 1 : 0)
        case let .int32(value): payload += bigEndian(value)
        case let .int64(value): payload += bigEndian(value)
        case let .count(count): payload += bigEndian(Int32(clamping: count))
        case let .blob(blob):
            Field.count(blob.count).append(to: &payload)
            payload += blob
        case let .string(text): Field.blob(Array(text.utf8)).append(to: &payload)
        case let .strings(list):
            Field.count(list.count).append(to: &payload)
            for text in list {
                Field.string(text).append(to: &payload)
            }
        }
    }
}

private extension Frame {
    /// The byte that names this frame's type on the wire.
    var type: UInt8 {
        switch self {
        case .create: 1
        case .attach: 2
        case .input: 3
        case .resize: 4
        case .takeWrite: 5
        case .detach: 6
        case .listSessions: 7
        case .kill: 8
        case .hello: 9
        case .yield: 10
        case .issueTicket: 11
        case .putChunk: 13
        case .putEnd: 14
        case .putCancel: 15
        case .output: 20
        case .replayBegin: 21
        case .replayEnd: 22
        case .cwd: 38
        case .program: 39
        case .writerChanged: 23
        case .resized: 24
        case .paused: 25
        case .continued: 26
        case .sessionEnded: 27
        case .sessionInfo: 28
        case .sessions: 29
        case .accepted: 30
        case .refused: 31
        case .welcome: 32
        case .ticket: 33
        case .ticketRefused: 34
        case .putAck: 35
        case .yieldWorkspace: 16
        case .presence: 17
        case .filesList: 40
        case .filesStat: 41
        case .filesRead: 42
        case .filesCancel: 43
        case .filesWatch: 44
        case .filesListing: 50
        case .filesEntry: 51
        case .filesData: 52
        case .filesChanged: 53
        case .filesTick: 54
        case .filesRefused: 55
        case .filesWrite: 45
        case .filesCreate: 46
        case .filesMove: 47
        case .filesRemove: 48
        case .filesWritten: 56
        case .filesConflict: 57
        case .filesDone: 58
        case .filesChanges: 49
        case .filesChangeList: 59
        case .filesDiff: 60
        case .filesDiffData: 61
        case .dropBegin: 62
        case .dropReady: 63
        case .dropEntry: 64
        case .dropBytes: 65
        case .dropFileEnd: 66
        case .dropProgress: 67
        case .dropEnd: 68
        case .dropLanded: 69
        case .dropCancel: 70
        case .dropInPlace: 72
        case .dropResume: 71
        }
    }

    /// This frame's fields in the order the host writes them.
    var fields: [Field] {
        switch self {
        case let .hello(token): [.string(token)]
        case let .welcome(hostBootID, reads): [.string(hostBootID)] + (reads.isEmpty ? [] : [.strings(reads)])
        case let .create(create):
            [
                .string(create.session), .strings(create.command), .string(create.workingDirectory),
                .string(create.project), .string(create.room),
            ] + create.size.fields + [.string(create.workspace)] + create.agent.fields
        case let .attach(session, write, client, takes, shown, resumeFrom, reads):
            [.string(session), .bool(write), .string(client), .bool(takes), .bool(shown), .int64(resumeFrom), .strings(reads)]
        case let .presence(shown): [.bool(shown)]
        case let .input(sequence, bytes): [.int64(sequence), .blob(bytes)]
        case let .resize(size), let .resized(size): size.fields
        case let .listSessions(after, limit): [.string(after), .int32(limit), .string("")]
        case let .kill(session): [.string(session)]
        case let .yield(session, reason, record): [.string(session), .string(reason), .string(record)]
        case let .issueTicket(action, target, credential, workspace):
            [.string(action.rawValue), .string(target), .string(credential), .string(workspace)]
        case let .ticket(ticket): [.string(ticket)]
        case let .ticketRefused(kind, reason, remedy):
            [.string(kind.rawValue), .string(reason), .count(remedy.count)] + remedy.flatMap(\.fields)
        case let .putChunk(id, offset, bytes): [.int32(id), .int64(offset), .blob(bytes)]
        case let .putEnd(id, sha256): [.int32(id), .blob(sha256)]
        case let .putCancel(id): [.int32(id)]
        case let .putAck(id, received): [.int32(id), .int64(received)]
        case let .output(lastInputSequence, bytes): [.int64(lastInputSequence), .blob(bytes)]
        case let .replayBegin(safe, resumed, offset): [.bool(safe), .bool(resumed), .int64(offset)]
        case let .cwd(path): [.string(path)]
        case let .program(argv0, argv1): [.string(argv0), .string(argv1)]
        case let .writerChanged(fde, yours): [.string(fde), .bool(yours)]
        case let .sessionEnded(reason): [.string(reason)]
        case let .sessionInfo(info): info.fields + info.place + info.program.fields
        case let .sessions(page): page.fields
        case let .refused(refusal):
            [.string(refusal.message), .count(refusal.remedy.count)] + refusal.remedy.flatMap(\.fields) + [.string(refusal.code)]
        case let .yieldWorkspace(project, workspace, reason, record):
            [.string(project), .string(workspace), .string(reason), .string(record)]
        case let .filesList(id, path), let .filesStat(id, path): [.int32(id), .blob(path.bytes)]
        case let .filesRead(id, path, offset, length): [.int32(id), .blob(path.bytes), .int64(offset), .int64(length)]
        case let .filesCancel(id): [.int32(id)]
        case let .filesWatch(paths): [.count(paths.count)] + paths.flatMap { [.blob($0.path.bytes), .string($0.version)] }
        case let .filesListing(listing):
            [.int32(listing.id), .string(listing.version), .count(listing.entries.count)]
                + listing.entries.flatMap(\.fields) + [.bool(listing.more), .bool(listing.truncated)]
        case let .filesEntry(id, entry, version): [.int32(id)] + entry.fields + [.string(version)]
        case let .filesData(id, version, bytes, eof, whole, digest):
            [.int32(id), .string(version), .blob(bytes), .bool(eof), .bool(whole), .string(digest)]
        case let .filesChanged(paths): [.count(paths.count)] + paths.map { .blob($0.bytes) }
        case let .filesRefused(id, kind, message): [.int32(id), .string(kind.rawValue), .string(message)]
        case let .filesWrite(id, path, base, seen, size):
            [.int32(id), .blob(path.bytes), .string(base), .string(seen), .int64(size)]
        case let .filesCreate(id, path, folder): [.int32(id), .blob(path.bytes), .bool(folder)]
        case let .filesMove(id, from, to): [.int32(id), .blob(from.bytes), .blob(to.bytes)]
        case let .filesRemove(id, path): [.int32(id), .blob(path.bytes)]
        case let .filesWritten(id, digest, version): [.int32(id), .string(digest), .string(version)]
        case let .filesConflict(id, digest): [.int32(id), .string(digest)]
        case let .filesDone(id): [.int32(id)]
        case let .filesChanges(id): [.int32(id)]
        case let .filesChangeList(list):
            [
                .int32(list.id), .int64(list.tookMillis), .blob(list.root.bytes), .blob(list.branch.bytes),
                .string(list.failure), .count(list.entries.count),
            ]
                + list.entries.flatMap { [.blob($0.path.bytes), .string($0.state.rawValue), .blob($0.from.bytes)] }
                + [.count(list.ignored.count)] + list.ignored.map { .blob($0.bytes) }
                + [.bool(list.truncated), .bool(list.more)]
        case let .filesDiff(id, path): [.int32(id), .blob(path.bytes)]
        case let .filesDiffData(id, bytes, eof): [.int32(id), .blob(bytes), .bool(eof)]
        case let .dropBegin(begin):
            [.blob(begin.folder.bytes), .string(begin.session), .int64(begin.items), .int64(begin.bytes), .count(begin.tops.count)]
                + begin.tops.map { .blob($0.bytes) }
        case let .dropReady(transfer, free): [.string(transfer), .int64(free)]
        case let .dropEntry(entry):
            [.blob(entry.path.bytes), .bool(entry.folder), .bool(entry.executable), .int64(entry.mtimeSeconds), .int64(entry.size)]
        case let .dropBytes(deflated, bytes): [.bool(deflated), .blob(bytes)]
        case let .dropFileEnd(sha256): [.blob(sha256)]
        case let .dropProgress(entry, received): [.int64(entry), .int64(received)]
        case let .dropLanded(names): [.count(names.count)] + names.map { .blob($0.bytes) }
        case let .dropResume(transfer): [.string(transfer)]
        case let .dropInPlace(kind, landed, names, message):
            [.string(kind.rawValue), .int64(landed), .count(names.count)] + names.map { .blob($0.bytes) } + [.string(message)]
        case .takeWrite, .detach, .replayEnd, .paused, .continued, .accepted, .filesTick, .dropEnd, .dropCancel: []
        }
    }
}

private extension TerminalSize {
    var fields: [Field] {
        [.int32(columns), .int32(rows)]
    }
}

private extension SessionInfo {
    var fields: [Field] {
        [
            .string(name), .string(instanceID), .bool(live), .int32(attached), .string(writerFDE), .string(room),
            .strings(command),
        ]
    }

    /// Where it runs, who opened it and when, and why it ended, written after every other field of
    /// the frame, a page's after its cursor.
    var place: [Field] {
        [.string(project), .string(workspace), .string(opener), .int64(createdAtMillis), .string(endedReason)]
            + agent.fields
    }
}

private extension FileEntry {
    var fields: [Field] {
        [.blob(name.bytes), .string(kind.rawValue), .string(target.rawValue), .int64(size), .int64(mtimeNanos), .int32(mode)]
    }
}

private extension SessionAgent {
    var fields: [Field] {
        [.string(harness), .string(mode), .bool(inside), .bool(signIn)]
    }
}

private extension SessionProgram {
    var fields: [Field] {
        [.string(argv0), .string(argv1)]
    }
}

private extension SessionPage {
    var fields: [Field] {
        let count = Field.count(sessions.count)
        var out: [Field] = [count]
        out += sessions.flatMap(\.fields)
        out.append(.string(next))
        out.append(count)
        out += sessions.flatMap(\.place)
        out.append(count)
        out += sessions.flatMap(\.program.fields)
        return out
    }
}

private extension RemedyPart {
    var fields: [Field] {
        switch self {
        case let .words(text): [.bool(false), .string(text)]
        case let .command(run, verb, args): [.bool(true), .string(run.hostName), .string(verb), .strings(args)]
        }
    }
}

private extension Open<Runner> {
    /// The runner the host's frames name `hostName`: a frame spells a runner as the host's enum
    /// does, in capitals, where the API's JSON spells it in lower case. A name this client does
    /// not know is kept as it came.
    init(hostName: String) {
        self = Runner.allCases.first { $0.rawValue.uppercased() == hostName }.map(Self.known) ?? .unknown(hostName)
    }

    var hostName: String {
        switch self {
        case let .known(runner): runner.rawValue.uppercased()
        case let .unknown(name): name
        }
    }
}

/// Reads one payload's fields in order, refusing any length or count before it sizes anything.
private struct Cursor {
    private let bytes: [UInt8]
    private var index = 0

    init(_ bytes: [UInt8]) {
        self.bytes = bytes
    }

    private var remaining: Int {
        bytes.count - index
    }

    mutating func frame() throws(TerminalWireError) -> Frame {
        switch try byte() {
        case 9: .hello(token: try string())
        case 32: .welcome(hostBootID: try string(), reads: try appendedStrings([]))
        case 1: .create(try create())
        case 2:
            .attach(
                session: try string(), write: try bool(), client: try string(), takes: try bool(),
                shown: try appendedBool(true), resumeFrom: try appendedInt64(Frame.noResume),
                reads: try appendedStrings([])
            )
        case 17: .presence(shown: try bool())
        case 3: .input(sequence: try int64(), bytes: try blob())
        case 4: .resize(try size())
        case 5: .takeWrite
        case 6: .detach
        case 7: try listing()
        case 8: .kill(session: try string())
        case 10: .yield(session: try string(), reason: try string(), record: try string())
        case 11:
            .issueTicket(
                action: Open(rawValue: try string()), target: try string(), credential: try string(),
                workspace: try string()
            )
        case 13: .putChunk(id: try int32(), offset: try int64(), bytes: try blob())
        case 14: .putEnd(id: try int32(), sha256: try blob())
        case 15: .putCancel(id: try int32())
        case 35: .putAck(id: try int32(), received: try int64())
        case 33: .ticket(try string())
        case 34:
            .ticketRefused(
                kind: Open(rawValue: try string()), reason: try string(),
                remedy: try list { (cursor: inout Cursor) throws(TerminalWireError) in try cursor.part() }
            )
        case 20: .output(lastInputSequence: try int64(), bytes: try blob())
        case 21: .replayBegin(safe: try bool(), resumed: try appendedBool(false), offset: try appendedInt64(Frame.noResume))
        case 22: .replayEnd
        case 38: .cwd(try string())
        case 39: .program(argv0: try string(), argv1: try string())
        case 23: .writerChanged(fde: try string(), yours: try bool())
        case 24: .resized(try size())
        case 25: .paused
        case 26: .continued
        case 27: .sessionEnded(reason: try string())
        case 28: .sessionInfo(try withProgram(try placed(try session())))
        case 29: .sessions(try page())
        case 30: .accepted
        case 31: .refused(try refusal())
        case 16: .yieldWorkspace(project: try string(), workspace: try string(), reason: try string(), record: try string())
        case 40: .filesList(id: try int32(), path: FileName(try blob()))
        case 41: .filesStat(id: try int32(), path: FileName(try blob()))
        case 42: .filesRead(id: try int32(), path: FileName(try blob()), offset: try int64(), length: try int64())
        case 43: .filesCancel(id: try int32())
        case 44:
            .filesWatch(try list { (cursor: inout Cursor) throws(TerminalWireError) in
                WatchedPath(path: FileName(try cursor.blob()), version: try cursor.string())
            })
        case 50:
            .filesListing(FileListing(
                id: try int32(), version: try string(),
                entries: try list { (cursor: inout Cursor) throws(TerminalWireError) in try cursor.entry() },
                more: try bool(), truncated: try bool()
            ))
        case 51: .filesEntry(id: try int32(), entry: try entry(), version: try string())
        case 52:
            .filesData(
                id: try int32(), version: try string(), bytes: try blob(), eof: try bool(), whole: try bool(),
                digest: try string()
            )
        case 53:
            .filesChanged(paths: try list { (cursor: inout Cursor) throws(TerminalWireError) in FileName(try cursor.blob()) })
        case 54: .filesTick
        case 55: .filesRefused(id: try int32(), kind: Open(rawValue: try string()), message: try string())
        case 45:
            .filesWrite(
                id: try int32(), path: FileName(try blob()), base: try string(), seen: try string(), size: try int64()
            )
        case 46: .filesCreate(id: try int32(), path: FileName(try blob()), folder: try bool())
        case 47: .filesMove(id: try int32(), from: FileName(try blob()), to: FileName(try blob()))
        case 48: .filesRemove(id: try int32(), path: FileName(try blob()))
        case 56: .filesWritten(id: try int32(), digest: try string(), version: try string())
        case 57: .filesConflict(id: try int32(), digest: try string())
        case 58: .filesDone(id: try int32())
        case 49: .filesChanges(id: try int32())
        case 59: .filesChangeList(try changeList())
        case 60: .filesDiff(id: try int32(), path: FileName(try blob()))
        case 61: .filesDiffData(id: try int32(), bytes: try blob(), eof: try bool())
        case 62: .dropBegin(try dropBegin())
        case 63: .dropReady(transfer: try string(), free: try int64())
        case 64:
            .dropEntry(DropEntry(
                path: FileName(try blob()), folder: try bool(), executable: try bool(), mtimeSeconds: try int64(),
                size: try int64()
            ))
        case 65: .dropBytes(deflated: try bool(), bytes: try blob())
        case 66: .dropFileEnd(sha256: try blob())
        case 67: .dropProgress(entry: try int64(), received: try int64())
        case 68: .dropEnd
        case 69: .dropLanded(names: try list { (cursor: inout Cursor) throws(TerminalWireError) in FileName(try cursor.blob()) })
        case 70: .dropCancel
        case 71: .dropResume(transfer: try string())
        case 72: try dropInPlace()
        case let other: throw .unknownType(other)
        }
    }

    private mutating func create() throws(TerminalWireError) -> SessionCreate {
        SessionCreate(
            session: try string(), command: try strings(), workingDirectory: try string(), project: try string(),
            room: try string(), size: try size(), workspace: try string(), agent: try agent()
        )
    }

    private mutating func entry() throws(TerminalWireError) -> FileEntry {
        FileEntry(
            name: FileName(try blob()), kind: Open(rawValue: try string()), target: Open(rawValue: try string()),
            size: try int64(), mtimeNanos: try int64(), mode: try int32()
        )
    }

    private mutating func changeList() throws(TerminalWireError) -> FileChangeList {
        FileChangeList(
            id: try int32(), tookMillis: try int64(), root: FileName(try blob()), branch: FileName(try blob()),
            failure: try string(), entries: try list { (cursor: inout Cursor) throws(TerminalWireError) in
                FileChange(path: FileName(try cursor.blob()), state: Open(rawValue: try cursor.string()), from: FileName(try cursor.blob()))
            },
            ignored: try list { (cursor: inout Cursor) throws(TerminalWireError) in FileName(try cursor.blob()) },
            truncated: try bool(), more: try bool()
        )
    }

    private mutating func dropBegin() throws(TerminalWireError) -> DropBegin {
        DropBegin(
            folder: FileName(try blob()), session: try string(), items: try int64(), bytes: try int64(),
            tops: try list { (cursor: inout Cursor) throws(TerminalWireError) in
                FileName(try cursor.blob())
            }
        )
    }

    /// A drop in place, only ever partly, unsure or unflushed, never one saying more names than it has in
    /// place, or more than a frame carries.
    private mutating func dropInPlace() throws(TerminalWireError) -> Frame {
        let said = try string()
        guard let kind = FileRefusal(rawValue: said), [.partly, .unsure, .unflushed].contains(kind) else {
            throw .malformed("a drop in place of kind \(said)")
        }
        let landed = try int64()
        let names = try list { (cursor: inout Cursor) throws(TerminalWireError) in FileName(try cursor.blob()) }
        guard names.count <= Frame.dropNames, landed >= names.count else {
            throw .malformed("a drop in place names \(names.count) of \(landed)")
        }
        return .dropInPlace(kind: kind, landed: landed, names: names, message: try string())
    }

    private mutating func agent() throws(TerminalWireError) -> SessionAgent {
        SessionAgent(harness: try string(), mode: try string(), inside: try bool(), signIn: try bool())
    }


    /// A listing as this client asks one, for itself: the credential the box's own process carries
    /// for an API caller is read and set aside, as this client never carries one.
    private mutating func listing() throws(TerminalWireError) -> Frame {
        let frame = Frame.listSessions(after: try string(), limit: try int32())
        _ = try string()
        return frame
    }

    private mutating func session() throws(TerminalWireError) -> SessionInfo {
        SessionInfo(
            name: try string(), instanceID: try string(), live: try bool(), attached: try int32(),
            writerFDE: try string(), room: try string(), command: try strings()
        )
    }

    /// `info` with the place its frame ends with.
    private mutating func placed(_ info: SessionInfo) throws(TerminalWireError) -> SessionInfo {
        var placed = info
        placed.project = try string()
        placed.workspace = try string()
        placed.opener = try string()
        placed.createdAtMillis = try int64()
        placed.endedReason = try string()
        placed.agent = try agent()
        return placed
    }

    /// `info` with the foreground program its frame ends with, or `.none` for a peer from before `Program`.
    private mutating func withProgram(_ info: SessionInfo) throws(TerminalWireError) -> SessionInfo {
        guard remaining > 0 else { return info }
        var updated = info
        updated.program = SessionProgram(argv0: try string(), argv1: try string())
        return updated
    }

    /// A page of sessions, each given the place and optional foreground program the page ends with.
    private mutating func page() throws(TerminalWireError) -> SessionPage {
        var sessions = try list { (cursor: inout Cursor) throws(TerminalWireError) in try cursor.session() }
        let next = try string()
        let places = try int32()
        guard places == sessions.count else {
            throw .malformed("a page places \(places) sessions but holds \(sessions.count)")
        }
        for index in sessions.indices {
            sessions[index] = try placed(sessions[index])
        }
        if remaining > 0 {
            let programs = try int32()
            guard programs == sessions.count else {
                throw .malformed("a page names \(programs) programs but holds \(sessions.count)")
            }
            for index in sessions.indices {
                sessions[index].program = SessionProgram(argv0: try string(), argv1: try string())
            }
        }
        return SessionPage(sessions: sessions, next: next)
    }

    private mutating func refusal() throws(TerminalWireError) -> HostRefusal {
        HostRefusal(
            message: try string(), remedy: try list { (cursor: inout Cursor) throws(TerminalWireError) in try cursor.part() },
            code: try string()
        )
    }

    private mutating func part() throws(TerminalWireError) -> RemedyPart {
        switch try byte() {
        case 0: .words(try string())
        case 1: .command(run: Open(hostName: try string()), verb: try string(), args: try strings())
        case let kind: throw .malformed("a remedy part of kind \(kind)")
        }
    }

    private mutating func size() throws(TerminalWireError) -> TerminalSize {
        TerminalSize(columns: try int32(), rows: try int32())
    }

    private mutating func strings() throws(TerminalWireError) -> [String] {
        try list { (cursor: inout Cursor) throws(TerminalWireError) in try cursor.string() }
    }

    /// A count, then that many entries; nothing is reserved for the count, so one larger than the
    /// frame holds fails at the first entry it cannot read.
    private mutating func list<Entry>(
        _ entry: (inout Cursor) throws(TerminalWireError) -> Entry
    ) throws(TerminalWireError) -> [Entry] {
        let count = try int32()
        guard count >= 0 else { throw .malformed("a list claims \(count) entries") }
        var entries: [Entry] = []
        for _ in 0 ..< count {
            entries.append(try entry(&self))
        }
        return entries
    }

    private mutating func string() throws(TerminalWireError) -> String {
        guard let text = String(validating: try blob(), as: UTF8.self) else {
            throw .malformed("a string is not UTF-8")
        }
        return text
    }

    private mutating func blob() throws(TerminalWireError) -> [UInt8] {
        let length = try int32()
        guard length >= 0 else { throw .malformed("a field claims \(length) bytes") }
        return Array(try take(Int(length)))
    }

    /// A field appended after an older peer's last: `absent` where the frame ends before it.
    private mutating func appendedBool(_ absent: Bool) throws(TerminalWireError) -> Bool {
        remaining == 0 ? absent : try bool()
    }

    private mutating func appendedInt64(_ absent: Int64) throws(TerminalWireError) -> Int64 {
        remaining == 0 ? absent : try int64()
    }

    private mutating func appendedStrings(_ absent: [String]) throws(TerminalWireError) -> [String] {
        remaining == 0 ? absent : try strings()
    }

    private mutating func bool() throws(TerminalWireError) -> Bool {
        try byte() == 1
    }

    private mutating func byte() throws(TerminalWireError) -> UInt8 {
        try take(1)[index - 1]
    }

    private mutating func int32() throws(TerminalWireError) -> Int32 {
        integer(bigEndian: try take(4))
    }

    private mutating func int64() throws(TerminalWireError) -> Int64 {
        integer(bigEndian: try take(8))
    }

    private mutating func take(_ count: Int) throws(TerminalWireError) -> ArraySlice<UInt8> {
        guard count <= remaining else { throw .truncated }
        defer { index += count }
        return bytes[index ..< index + count]
    }
}
