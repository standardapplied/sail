#if canImport(Compression)
import Compression
#endif
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
import Foundation
import SailAPI
import SailTerminal
import SailTerminalWire
import Synchronization

/// A runner's terminal door played by a test or the drive, on a loopback port, refusing what the
/// real door refuses, in its words: it welcomes a ticket it issued, once, and nothing else; a
/// connection does only what its ticket covers (an open ticket makes one session in its workspace
/// and attaches to it, an attach ticket attaches to its session), and the door hangs up on any
/// other frame; it ends a session only for the connection attached to it as its writer. A refused
/// attach is answered and the connection goes on. A test can have someone else hold a session's
/// write token, and hold a `Create`'s answer while the host makes it. Its live sessions are its
/// session list.
///
/// Made for a `person`, it says who holds a session's keyboard as the real host does: the attach's
/// own `WriterChanged` naming them when they took it, someone else's name when that person holds it,
/// and a `WriterChanged` to everyone attached when ``takeKeyboard(_:by:)`` or a `TakeWrite` moves it.
/// It lists what it holds and what it ended for that person, as the API does (``listing``).
///
/// Made `thisMac`, it plays this Mac's own host instead, as the real one admits its person: a
/// blank token is welcomed, a connection does anything, a Kill ends the session it names or is
/// refused as no session, ListSessions lists the live ones, and what is typed into a shell is kept
/// (``typed(into:)``). A test can have it refuse or hold its Kills.
public final class FakeRunnerDoor: Sendable {
    /// The most one read answers, as the host's `READ_CAP` and This Mac's files.
    public static let readCap: Int64 = 20 << 20

    public let port: UInt16
    private let listener: HeldListener
    private let thisMac: Bool
    private let person: String?
    private let state = Mutex(State())
    private let creates = Mutex(Creates())
    private let killing = Mutex(Killing())
    private let files = Mutex(Files())
    /// One frame written at a time on a connection, whichever thread writes it: a watch's tick never
    /// lands inside a listing.
    private let writing = Mutex<[Int32: NSLock]>([:])

    private struct State {
        var issued = 0
        var unused: [String: TicketRequest] = [:]
        var used: Set<String> = []
        var live: [String] = []
        /// Each live session's writer: the connection's number, or 0 for a client not this door's.
        var writers: [String: Int] = [:]
        /// Who the client not this door's is, while it holds a session's keyboard.
        var holders: [String: String] = [:]
        /// A key typed on a free keyboard takes it, as the opener's does; false models someone else.
        var typingTakes = true
        /// A connection parked (`Presence(false)`) lets go of the keyboard it holds, and one shown again takes a free one back,
        /// as the host does (WIRE.md 4n, parked presence); off, presence is only recorded.
        var parksKeyboards = false
        /// The bytes typed into each session, in order.
        var typed: [String: [UInt8]] = [:]
        var connections = 0
        var kills: [String] = []
        /// Every session it made, oldest first, and the reasons of those it ended on its own.
        var made: [String] = []
        var ended: [String: String] = [:]
        /// The connections attached to each session.
        var attached: [String: [Int32]] = [:]
        /// How many attaches to each session were accepted, and every size each was told, in order.
        var attaches: [String: Int] = [:]
        /// How many connections attached to each session the door saw go.
        var left: [String: Int] = [:]
        var resizes: [String: [TerminalSize]] = [:]
        /// Each session's pty size, once one was set or written: what an attach is told first, as the host tells it.
        var sizes: [String: TerminalSize] = [:]
        /// Whether each session's attachments said they are shown, in order: each attach's `shown`, then each `Presence`.
        var shown: [String: [Bool]] = [:]
        /// What each session's next attach replays, in its chunks and the seconds between them, and what its program draws once
        /// the keyboard's new holder gives the pty its size (``replayOnAttach(_:chunks:every:redraw:after:)``).
        var replays: [String: Replay] = [:]
        /// The sessions whose attaches are held unanswered until ``releaseAttaches(_:)`` names them.
        var attachesHeld: Set<String> = []
        /// The redraw each session's program draws at its writer's next size, and the seconds it takes to draw it.
        var redraws: [String: (bytes: [UInt8], after: Double)] = [:]
        /// What every ListSessions is refused with, as this Mac's host refuses one it cannot answer.
        var listingRefused: HostRefusal?
        /// Whether a ListSessions waits, unanswered, and those waiting.
        var holdingListings = false
        var heldListings: [DispatchSemaphore] = []
    }

    /// The `Create`s the door holds before it makes their sessions.
    private struct Creates {
        var holding = false
        var losing = false
        var received = 0
        var held: [DispatchSemaphore] = []
        /// What every `Create` is refused with, as the host refuses one before it starts anything.
        var refusal: HostRefusal?
        /// Each `Create` received, by its session.
        var made: [String: SessionCreate] = [:]
    }

    /// A files ticket's workspace, played: its folders by path, each with its entries and version, and
    /// what each files connection watches.
    private struct Files {
        var folders: [FileName: Folder] = [:]
        /// Each file's bytes and version.
        var contents: [FileName: (bytes: [UInt8], version: String)] = [:]
        /// Every frame a files connection sent, in order: what proves nothing was written unasked.
        var received: [Frame] = []
        /// Called before each read is answered, with its number from 1.
        var onRead: (@Sendable (Int) -> Void)?
        var reads = 0
        /// What is sent in place of each answer to a read or a stat that is not a refusal.
        var sentFor: (@Sendable (Frame) -> [Frame])?
        /// Each save under way: its file, base, and the bytes come so far.
        var saves: [Int32: (path: FileName, base: String, bytes: [UInt8])] = [:]
        /// The next save is refused so.
        var refuseSave: (kind: FileRefusal, message: String)?
        /// The next create, move or remove is refused so.
        var refuseChange: (kind: FileRefusal, message: String)?
        var refusals: [FileName: (kind: FileRefusal, message: String)] = [:]
        var versions = 0
        var watched: [Int32: [WatchedPath]] = [:]
        var holding = false
        var held: [DispatchSemaphore] = []
        var ticking = true
        var listed: [String] = []
        var connections: [Int32] = []
        var admitted = 0
        /// Each drop the door holds, by its transfer, and what every drop's frames were, in order.
        var drops: [String: Dropping] = [:]
        var dropped: [String] = []
        /// The next drop is refused so before it is staged.
        var refuseDrop: (kind: FileRefusal, message: String)?
        /// A drop's connection is cut, once, when the door holds this many of its bytes.
        var cutDrop: Int64?
        var pauseDrop: (bytes: Int64, then: @Sendable () -> Void)?
        /// Runs once the next drop is staged, before its ready is said.
        var readying: (@Sendable () -> Void)?
        /// The next drop staged is answered so in place of its ready.
        var answerDrop: Frame?
        /// Drops landed are not answered on their own connection; a resume of one is answered as
        /// it landed.
        var withholdLanding = false
        var landingAnswer: Frame?
        var landedUnsaid: [String: Frame] = [:]
    }

    /// A drop the door holds: what it declared, its whole entries, the file under way and its bytes,
    /// and the files and folders it holds, by path under its folder.
    struct Dropping {
        let begin: DropBegin
        var entries: Int64 = 0
        var open: DropEntry?
        var bytes: [UInt8] = []
        var repeating = false
        var files: [(path: String, bytes: [UInt8])] = []
    }

    struct Folder {
        var entries: [FileEntry]
        var version: String
        var truncated: Bool
    }

    /// What this Mac's host does with the Kills it receives.
    private struct Killing {
        var refusal: String?
        var holding = false
        var held: [DispatchSemaphore] = []
    }

    public init(thisMac: Bool = false, person: String? = nil) throws {
        self.thisMac = thisMac
        self.person = person
        do {
            listener = try HeldListener.loopback()
        } catch {
            throw DoorError("the door could not listen: \(error)")
        }
        port = listener.port
        Thread { [self] in serve() }.start()
    }

    /// Where the door listens, as a ticket names it.
    public var address: String {
        "127.0.0.1:\(port)"
    }

    /// A ticket for one connection doing `request`, as the API hands one out for the real door.
    public func issue(for request: TicketRequest) -> TerminalTicket {
        let ticket = state.withLock { state in
            state.issued += 1
            let ticket = "tkt_door_\(state.issued)"
            state.unused[ticket] = request
            return ticket
        }
        return TerminalTicket(ticket: ticket, address: address, expiresAt: Date().addingTimeInterval(30))
    }

    /// Session `session` prints `blocks` blocks of `lines` lines of `width` `x`s, one block each
    /// `period` seconds, then `marker` on a line of its own, to every connection attached to it: an
    /// agent's build flooding a workspace's terminal, paced by a timer as the panes4 pacer paces it.
    public func flood(_ session: String, lines: Int, width: Int, every period: Double, blocks: Int, then marker: String) {
        let block = Array((String(repeating: "x", count: width) + "\r\n").utf8).repeated(lines)
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "door.flood"))
        let sent = Mutex(0)
        timer.schedule(deadline: .now(), repeating: period)
        timer.setEventHandler { [self] in
            let count = sent.withLock { sent in
                defer { sent += 1 }
                return sent
            }
            let connections = state.withLock { $0.attached[session] ?? [] }
            let bytes = count < blocks ? block : Array("\(marker)\r\n".utf8)
            connections.forEach { answer(.output(lastInputSequence: 0, bytes: bytes), on: $0) }
            if count >= blocks { timer.cancel() }
        }
        timer.resume()
    }

    /// Session `session` prints `text` to every connection attached to it, once: a compiler's line
    /// in a workspace's terminal.
    public func print(_ session: String, _ text: String) {
        let connections = state.withLock { $0.attached[session] ?? [] }
        connections.forEach { answer(.output(lastInputSequence: 0, bytes: Array(text.utf8)), on: $0) }
    }

    /// Session `session`'s shell is in `path`, as a host that reads it tells every connection attached (SAILPT10 `Cwd`).
    public func cwd(_ session: String, _ path: String) {
        let connections = state.withLock { $0.attached[session] ?? [] }
        connections.forEach { answer(.cwd(path), on: $0) }
    }

    /// Session `session`'s foreground program is `(argv0, argv1)` (SAILPT10 `Program`).
    public func program(_ session: String, _ argv0: String, _ argv1: String = "") {
        let connections = state.withLock { $0.attached[session] ?? [] }
        connections.forEach { answer(.program(argv0: argv0, argv1: argv1), on: $0) }
    }

    // MARK: Files

    /// Folder `path` of a files ticket's workspace now holds `entries` (more than 50,000 when
    /// `truncated`), at a new version: each files connection watching it is told it changed.
    public func setFolder(_ path: String, _ entries: [FileEntry], truncated: Bool = false) {
        files.withLock { files in
            files.versions += 1
            files.folders[FileName(path)] = Folder(entries: entries, version: "v\(files.versions)", truncated: truncated)
            files.refusals[FileName(path)] = nil
            tellWatchers(of: FileName(path), in: files)
        }
    }

    /// File `path` now holds `bytes`, at a new version: each files connection watching it is told,
    /// and its folder's listing holds it, as the host's does.
    public func setFile(_ path: String, _ bytes: [UInt8]) {
        files.withLock { files in
            files.versions += 1
            files.contents[FileName(path)] = (bytes, "v\(files.versions)")
            tellWatchers(of: FileName(path), in: files)
            listed(FileName(path), size: bytes.count, in: &files)
        }
    }

    /// File `path` is gone: a read of it is refused as not found, its watchers are told, and its
    /// folder's listing loses it.
    public func removeFile(_ path: String) {
        files.withLock { files in
            files.contents[FileName(path)] = nil
            tellWatchers(of: FileName(path), in: files)
            listed(FileName(path), size: nil, in: &files)
        }
    }

    /// File `from` is now `to`: both folders' listings follow, and their watchers are told.
    public func moveFile(_ from: String, to: String) {
        files.withLock { files in
            guard let file = files.contents.removeValue(forKey: FileName(from)) else { return }
            files.versions += 1
            files.contents[FileName(to)] = (file.bytes, "v\(files.versions)")
            tellWatchers(of: FileName(from), in: files)
            tellWatchers(of: FileName(to), in: files)
            listed(FileName(from), size: nil, in: &files)
            listed(FileName(to), size: file.bytes.count, in: &files)
        }
    }

    /// Folder `path`'s entries as the door lists them now, nil for a folder it holds none of.
    public func folder(_ path: String) -> [FileEntry]? {
        files.withLock { $0.folders[FileName(path)]?.entries }
    }

    /// File `path`'s folder's listing kept in step with it, as the host's listing and watch are:
    /// its entry put, replaced (`size`) or taken away (nil), at a new version, and the folder's
    /// watchers told. A folder the door does not list is left unlisted.
    private func listed(_ path: FileName, size: Int?, folder: Bool = false, in files: inout Files) {
        guard let slash = path.bytes.lastIndex(of: 0x2F) else { return }
        let parent = FileName(Array(path.bytes[..<slash])), name = FileName(Array(path.bytes[path.bytes.index(after: slash)...])), isFolder = folder
        guard var folder = files.folders[parent] else { return }
        let had = folder.entries.first { $0.name == name }
        guard size != nil || had != nil else { return }
        folder.entries.removeAll { $0.name == name }
        if let size {
            folder.entries.append(FileEntry(name: name, kind: .known(isFolder ? .folder : .file), target: .known(.none), size: Int64(size), mtimeNanos: 0, mode: had?.mode ?? (isFolder ? 0o040755 : 0o100644)))
        }
        files.versions += 1
        folder.version = "v\(files.versions)"
        files.folders[parent] = folder
        tellWatchers(of: parent, in: files)
    }

    /// The next create, move or remove is refused as `kind`, in `message`, nothing changed.
    public func refuseNextChange(_ kind: FileRefusal, saying message: String) {
        files.withLock { $0.refuseChange = (kind, message) }
    }

    /// Create, move or remove `id` as the host does, refusing in the host's words: never over a name
    /// there (`exists`), never of a name not there or into a folder not there (`not_found`); a
    /// folder with all it holds; each folder's listing kept in step and its watchers told.
    private func change(_ frame: Frame, _ id: Int32, in files: inout Files) -> Frame {
        func split(_ path: FileName) -> (folder: FileName, name: FileName)? {
            guard let slash = path.bytes.lastIndex(of: 0x2F) else { return nil }
            return (FileName(Array(path.bytes[..<slash])), FileName(Array(path.bytes[path.bytes.index(after: slash)...])))
        }
        func entry(_ path: FileName) -> FileEntry? {
            split(path).flatMap { folder, name in files.folders[folder]?.entries.first { $0.name == name } }
        }
        func holds(_ path: FileName) -> Bool {
            files.contents[path] != nil || files.folders[path] != nil || entry(path) != nil
        }
        func refused(_ kind: FileRefusal, _ path: FileName) -> Frame {
            .filesRefused(id: id, kind: .known(kind), message: kind == .exists ? "\((split(path)?.name ?? path).shown) is already there." : "No file at \(path.shown) in dock.")
        }
        func folderGone(_ path: FileName) -> Frame? {
            guard let folder = split(path)?.folder, files.folders[folder] == nil else { return nil }
            return .filesRefused(id: id, kind: .known(.notFound), message: "The folder \(folder.shown) is gone from dock, so \(path.shown) was not made.")
        }
        func under(_ path: FileName, _ key: FileName) -> Bool {
            key == path || key.bytes.starts(with: path.bytes + [0x2F])
        }
        func isFolder(_ path: FileName) -> Bool {
            files.folders[path] != nil || entry(path)?.kind == .known(.folder)
        }
        if let refusal = files.refuseChange {
            files.refuseChange = nil
            return .filesRefused(id: id, kind: .known(refusal.kind), message: refusal.message)
        }
        files.versions += 1
        let version = "v\(files.versions)"
        switch frame {
        case let .filesCreate(_, path, folder):
            if let gone = folderGone(path) { return gone }
            guard !holds(path) else { return refused(.exists, path) }
            if folder { files.folders[path] = Folder(entries: [], version: version, truncated: false) } else { files.contents[path] = ([], version) }
            listed(path, size: 0, folder: folder, in: &files)
        case let .filesMove(_, from, to):
            guard holds(from) else { return refused(.notFound, from) }
            if let gone = folderGone(to) { return gone }
            guard !holds(to) else { return refused(.exists, to) }
            let folder = isFolder(from)
            for key in files.folders.keys where under(from, key) {
                files.folders[FileName(to.bytes + key.bytes.dropFirst(from.bytes.count))] = files.folders.removeValue(forKey: key)
            }
            for key in files.contents.keys where under(from, key) {
                files.contents[FileName(to.bytes + key.bytes.dropFirst(from.bytes.count))] = files.contents.removeValue(forKey: key)
            }
            listed(from, size: nil, in: &files)
            listed(to, size: 0, folder: folder, in: &files)
            tellWatchers(of: from, in: files)
        case let .filesRemove(_, path):
            guard holds(path) else { return refused(.notFound, path) }
            files.folders = files.folders.filter { !under(path, $0.key) }
            files.contents = files.contents.filter { !under(path, $0.key) }
            listed(path, size: nil, in: &files)
            tellWatchers(of: path, in: files)
        default:
            break
        }
        return .filesDone(id: id)
    }

    /// The next save is refused as `kind`, in `message`, nothing written.
    public func refuseNextSave(_ kind: FileRefusal, saying message: String) {
        files.withLock { $0.refuseSave = (kind, message) }
    }

    /// File `path`'s bytes as the door holds them now.
    public func file(_ path: String) -> [UInt8]? {
        files.withLock { $0.contents[FileName(path)]?.bytes }
    }

    static func hex(_ bytes: [UInt8]) -> String {
        var hash = SHA256()
        hash.update(bytes)
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Every frame the files connections sent, in order.
    public var filesReceived: [Frame] {
        files.withLock { $0.received }
    }

    /// Folder `path` is gone: a listing of it is refused as not found, and its watchers are told.
    public func removeFolder(_ path: String) {
        files.withLock { files in
            files.folders[FileName(path)] = nil
            tellWatchers(of: FileName(path), in: files)
        }
    }

    /// Under the files lock, as a socket leaves the list by.
    private func tellWatchers(of path: FileName, in files: Files) {
        files.watched.filter { $0.value.contains { $0.path == path } }.forEach { answer(.filesChanged(paths: [path]), on: $0.key) }
    }

    /// A listing of folder `path` is refused, in `message`.
    public func refuseFolder(_ path: String, _ kind: FileRefusal, saying message: String) {
        files.withLock { $0.refusals[FileName(path)] = (kind, message) }
    }

    /// From now on a listing waits, unanswered, until ``releaseListings()``.
    public func holdListings() {
        files.withLock { $0.holding = true }
    }

    public func releaseListings() {
        let held = files.withLock { files in
            files.holding = false
            defer { files.held = [] }
            return files.held
        }
        held.forEach { $0.signal() }
    }

    /// Whether each files connection's watch says it is live each second.
    public func tick(_ ticking: Bool) {
        files.withLock { $0.ticking = ticking }
    }

    /// Each files connection's watch says it is live now.
    public func tickFiles() {
        files.withLock { $0.connections.forEach { answer(.filesTick, on: $0) } }
    }

    /// The folders listed so far, in order.
    public var listed: [String] {
        files.withLock { $0.listed }
    }

    /// How many files connections were admitted in all.
    public var filesAdmitted: Int {
        files.withLock { $0.admitted }
    }

    /// How many files connections are open now.
    public var filesConnections: Int {
        files.withLock { $0.connections.count }
    }

    /// What each live files connection watches.
    public var watched: [[WatchedPath]] {
        files.withLock { Array($0.watched.values) }
    }

    /// Ends every files connection as the host ends one: its refusal with `code` (a stop's
    /// `workspace_stopped`, say), then the connection closes.
    public func endFiles(saying message: String, code: String) {
        files.withLock { files in
            files.connections.forEach { connection in
                answer(.refused(HostRefusal(message: message, remedy: [], code: code)), on: connection)
                shutdown(connection, Int32(SHUT_RDWR))
            }
        }
    }

    /// Drops every files connection with no word, as a network gone does. Under the lock a
    /// connection leaves the list by, so a socket closed and its number reused is never reached.
    public func dropFiles() {
        files.withLock { $0.connections.forEach { shutdown($0, Int32(SHUT_RDWR)) } }
    }

    /// `then` runs before each read is answered, told the read's number from 1: where a test cuts
    /// the connection, stops a download or changes the file at a known byte.
    public func beforeRead(_ then: (@Sendable (Int) -> Void)?) {
        files.withLock { $0.onRead = then }
    }

    /// Each frame of a read's bytes, and each entry a stat answers, is sent as `sent` makes of it:
    /// damaged, doubled, of another version, of another kind.
    public func sendAnswers(as sent: (@Sendable (Frame) -> [Frame])?) {
        files.withLock { $0.sentFor = sent }
    }

    /// The next drop is refused as `kind`, in `message`, before anything is staged.
    public func refuseNextDrop(_ kind: FileRefusal, saying message: String) {
        files.withLock { $0.refuseDrop = (kind, message) }
    }

    /// The next drop staged or resumed is answered with `frame` in place of its ready or its
    /// position: as a runner speaking out of turn would, or one that landed the drop while its
    /// client was away.
    public func answerNextDrop(with frame: Frame) {
        files.withLock { $0.answerDrop = frame }
    }

    /// Every drop landed from now on is not answered on its own connection, as a runner whose answer
    /// is lost on the way; a resume of it is answered as it landed.
    public func withholdLandings() {
        files.withLock { $0.withholdLanding = true }
    }

    /// Every drop ended from now on is answered `answer`, as a runner whose landing was cut is, in
    /// place of landed; nil, as it landed again.
    public func answerLandings(_ answer: Frame?) {
        files.withLock { $0.landingAnswer = answer }
    }

    /// The next drop's connection is cut, once, when the door holds `bytes` of its files' bytes.
    public func cutDrop(after bytes: Int64) {
        files.withLock { $0.cutDrop = bytes }
    }

    /// Once the door holds `bytes` of the next drop's files' bytes, `then` runs before it reads on,
    /// once: what the drop's client does meanwhile waits on the socket.
    public func pauseDrop(after bytes: Int64, then: @escaping @Sendable () -> Void) {
        files.withLock { $0.pauseDrop = (bytes, then) }
    }

    /// Once the next drop is staged, `then` runs before its ready is said, once: its client, which
    /// sends nothing before the ready, has walked what it drops and opened nothing to stream yet.
    public func beforeDropReady(_ then: @escaping @Sendable () -> Void) {
        files.withLock { $0.readying = then }
    }

    /// What every drop's frames were, in order: `begin`, `resume`, `entry <path>`, `bytes <count>`
    /// (inflated), `file-end`, `end`, `cancel`.
    public var dropped: [String] {
        files.withLock { $0.dropped }
    }

    /// Until the door's last drop frame is `last`: it reads the client's last word on a thread of
    /// its own, after the client is done. A test past its time limit stops waiting and fails.
    public func heard(_ last: String) async {
        while dropped.last != last, !Task.isCancelled {
            await Task.yield()
        }
    }

    /// Every drop the door holds is forgotten, as the runner forgets one not resumed in 2 minutes.
    public func expireDrops() {
        files.withLock { $0.drops = [:] }
    }

    /// How many drops the door holds, landed and cancelled ones not among them.
    public var dropsHeld: Int {
        files.withLock { $0.drops.count }
    }

    /// A drop served as the runner serves one: staged, each file checked by its SHA-256 at its end and
    /// its progress said, landed whole at its end under its folder, each top-level item kept beside
    /// a taken name as "name 2"; a lost connection leaves it to be resumed by its transfer.
    private func dropServed(_ connection: Int32, _ first: Frame) {
        var transfer: String
        switch first {
        case let .dropBegin(begin):
            let refusal = files.withLock { files -> (kind: FileRefusal, message: String)? in
                files.dropped.append("begin")
                defer { files.refuseDrop = nil }
                return files.refuseDrop
            }
            if let refusal { return answer(.filesRefused(id: 0, kind: .known(refusal.kind), message: refusal.message), on: connection) }
            let (staged, ready, readying) = files.withLock { files in
                let transfer = "drop-\(files.dropped.count)"
                files.drops[transfer] = Dropping(begin: begin)
                defer { files.answerDrop = nil; files.readying = nil }
                return (transfer, files.answerDrop ?? .dropReady(transfer: transfer, free: 1 << 40), files.readying)
            }
            readying?()
            transfer = staged
            answer(ready, on: connection)
        case let .dropResume(resumed):
            transfer = resumed
            let held = files.withLock { files -> Frame? in
                files.dropped.append("resume")
                defer { files.answerDrop = nil }
                if let answer = files.answerDrop { return answer }
                if let landed = files.landedUnsaid.removeValue(forKey: resumed) { return landed }
                guard var drop = files.drops[resumed] else { return nil }
                drop.repeating = drop.open != nil
                files.drops[resumed] = drop
                return .dropProgress(entry: drop.entries, received: Int64(drop.bytes.count))
            }
            guard let held else {
                return answer(.filesRefused(id: 0, kind: .known(.notResumable), message: "That drop cannot be resumed: it ended, or waited more than 2 minutes; drop again whatever is not in the workspace."), on: connection)
            }
            answer(held, on: connection)
        default:
            return
        }
        while let frame = frame(on: connection) {
            guard let reply = files.withLock({ files -> Frame?? in dropped(frame, transfer, &files) }) else {
                shutdown(connection, Int32(SHUT_RDWR))
                return
            }
            guard let reply else { continue }
            answer(reply, on: connection)
            if case .dropProgress = reply { continue }
            return
        }
    }

    /// What the door does with drop `transfer`'s next `frame`: nil to cut its connection, an answer
    /// to send (progress goes on; anything else ends it), or nothing. A drop landed is in its folder's
    /// listing, each top-level item under the name it took, and the folder's watchers are told.
    private func dropped(_ frame: Frame, _ transfer: String, _ files: inout Files) -> Frame?? {
        guard var drop = files.drops[transfer] else { return .some(nil) }
        defer { files.drops[transfer] = files.drops[transfer] == nil ? nil : drop }
        switch frame {
        case let .dropEntry(entry):
            files.dropped.append("entry \(entry.path.shown)")
            if drop.repeating {
                drop.repeating = false
                return entry == drop.open ? .some(nil) : .some(.filesRefused(id: 0, kind: .known(.failed), message: "another entry was sent again"))
            }
            if !entry.folder, entry.size > drop.begin.bytes - Int64(drop.files.reduce(0) { $0 + $1.bytes.count }) {
                files.drops[transfer] = nil
                return .some(.filesRefused(id: 0, kind: .known(.failed), message: "The drop's frames were out of order: a file is larger than the drop's bytes left."))
            }
            if entry.folder {
                drop.files.append((entry.path.shown + "/", []))
                drop.entries += 1
            } else {
                drop.open = entry
                drop.bytes = []
            }
        case let .dropBytes(deflated, bytes):
            guard let raw = deflated ? Self.inflated(bytes) : bytes else {
                return .some(.filesRefused(id: 0, kind: .known(.failed), message: "a deflated chunk was not deflate"))
            }
            files.dropped.append("bytes \(raw.count)")
            drop.bytes += raw
            let held = drop.files.reduce(0) { $0 + $1.bytes.count } + drop.bytes.count
            if let cut = files.cutDrop, held >= cut {
                files.cutDrop = nil
                return nil
            }
            if let pause = files.pauseDrop, held >= pause.bytes {
                files.pauseDrop = nil
                pause.then()
            }
        case let .dropFileEnd(sha256):
            files.dropped.append("file-end")
            var hash = SHA256()
            hash.update(drop.bytes)
            guard let open = drop.open, hash.finalize() == sha256, drop.bytes.count == open.size else {
                files.drops[transfer] = nil
                return .some(.filesRefused(id: 0, kind: .known(.failed), message: "The bytes of a dropped file did not match their SHA-256, so nothing was added."))
            }
            drop.files.append((open.path.shown, drop.bytes))
            drop.open = nil
            drop.bytes = []
            drop.entries += 1
            return .some(.dropProgress(entry: drop.entries, received: 0))
        case .dropEnd:
            files.dropped.append("end")
            files.drops[transfer] = nil
            guard drop.open == nil, drop.entries == drop.begin.items else {
                return .some(.filesRefused(id: 0, kind: .known(.failed), message: "The drop's frames were out of order: the drop ended before every entry it declared came."))
            }
            let folder = drop.begin.folder.shown.isEmpty ? "/drops/\(drop.begin.session)" : drop.begin.folder.shown
            let names = drop.begin.tops.map { top in
                files.contents[FileName(folder + "/" + top.shown)] == nil ? top : FileName(top.shown + " 2")
            }
            for (path, bytes) in drop.files where !path.hasSuffix("/") {
                let top = String(path.prefix { $0 != "/" })
                let name = names[drop.begin.tops.firstIndex { $0.shown == top } ?? 0].shown
                files.versions += 1
                files.contents[FileName(folder + "/" + name + path.dropFirst(top.count))] = (bytes, "v\(files.versions)")
            }
            for (top, name) in zip(drop.begin.tops, names) {
                let whole = drop.files.first { $0.path == top.shown }
                listed(FileName(folder + "/" + name.shown), size: whole?.bytes.count ?? 0, folder: whole == nil, in: &files)
            }
            let answer = files.landingAnswer ?? .dropLanded(names: names)
            guard !files.withholdLanding else {
                files.landedUnsaid[transfer] = answer
                return .some(nil)
            }
            return .some(answer)
        case .dropCancel:
            files.dropped.append("cancel")
            files.drops[transfer] = nil
            return nil
        default:
            return .some(.filesRefused(id: 0, kind: .known(.failed), message: "A drop's connection carries drop frames alone."))
        }
        return .some(nil)
    }

    /// `bytes` inflated as the runner inflates a deflated chunk; nil where this platform cannot.
    private static func inflated(_ bytes: [UInt8]) -> [UInt8]? {
        #if canImport(Compression)
        var out = [UInt8](repeating: 0, count: DropEntry.chunk)
        let size = out.withUnsafeMutableBufferPointer { compression_decode_buffer($0.baseAddress!, $0.count, bytes, bytes.count, nil, COMPRESSION_ZLIB) }
        return size > 0 ? Array(out[..<size]) : nil
        #else
        nil
        #endif
    }

    /// One files ticket's connection: its listings and its watch, a tick each second while it lives
    /// and carries no drop, as a drop's connection carries drop frames alone.
    /// It is a files connection (``dropFiles()`` reaches it) before its welcome, so a test that acts
    /// on the admission finds it.
    private func filesServed(_ connection: Int32, _ ticket: TicketRequest) {
        files.withLock { files in
            files.connections.append(connection)
            files.admitted += 1
        }
        answer(.welcome(hostBootID: "door-1"), on: connection)
        let dropping = Mutex(false)
        let ticks = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "files.ticks"))
        ticks.schedule(deadline: .now() + 1, repeating: 1)
        ticks.setEventHandler { [self] in
            if files.withLock({ $0.ticking }), !dropping.withLock({ $0 }) { answer(.filesTick, on: connection) }
        }
        let stopped = DispatchSemaphore(value: 0)
        ticks.setCancelHandler { stopped.signal() }
        ticks.resume()
        defer {
            ticks.cancel()
            stopped.wait()
            files.withLock { files in
                files.connections.removeAll { $0 == connection }
                files.watched[connection] = nil
            }
        }
        while let frame = frame(on: connection) {
            if let outside = Self.refusal(of: frame, under: ticket, opened: nil, writing: nil) {
                return answer(.refused(HostRefusal(message: outside, remedy: [])), on: connection)
            }
            files.withLock { $0.received.append(frame) }
            switch frame {
            case .dropBegin, .dropResume:
                dropping.withLock { $0 = true }
                return dropServed(connection, frame)
            case let .filesRead(id, path, offset, length):
                let (before, number, sent) = files.withLock { files in
                    files.reads += 1
                    return (files.onRead, files.reads, files.sentFor)
                }
                before?(number)
                guard let file = files.withLock({ $0.contents[path] }) else {
                    answer(.filesRefused(id: id, kind: .known(.notFound), message: "No file at \(path.shown)."), on: connection)
                    break
                }
                let end = min(file.bytes.count, Int(offset) + Int(min(length, Self.readCap)))
                var at = Int(offset), hash = SHA256()
                repeat {
                    let next = min(at + 256 * 1024, end), chunk = Array(file.bytes[min(at, end) ..< next]), last = next >= end
                    hash.update(chunk)
                    let digest = last ? hash.finalize().map { String(format: "%02x", $0) }.joined() : ""
                    let data = Frame.filesData(id: id, version: file.version, bytes: chunk, eof: next >= file.bytes.count, whole: last && offset == 0 && next >= file.bytes.count, digest: digest)
                    (sent?(data) ?? [data]).forEach { answer($0, on: connection) }
                    at = next
                } while at < end
            case let .filesStat(id, path):
                let (file, folder) = files.withLock { ($0.contents[path], $0.folders[path]) }
                let name = FileName(Array(path.bytes.split(separator: 0x2F).last ?? []))
                if let file {
                    let entry = FileEntry(name: name, kind: .known(.file), target: .known(.none), size: Int64(file.bytes.count), mtimeNanos: 0, mode: 0o100644)
                    let stat = Frame.filesEntry(id: id, entry: entry, version: file.version)
                    (files.withLock { $0.sentFor }?(stat) ?? [stat]).forEach { answer($0, on: connection) }
                } else if let folder {
                    let entry = FileEntry(name: name, kind: .known(.folder), target: .known(.none), size: 0, mtimeNanos: 0, mode: 0o040755)
                    answer(.filesEntry(id: id, entry: entry, version: folder.version), on: connection)
                } else {
                    answer(.filesRefused(id: id, kind: .known(.notFound), message: "No file at \(path.shown)."), on: connection)
                }
            case let .filesWrite(id, path, base, _, _):
                if let refusal = files.withLock({ files -> (kind: FileRefusal, message: String)? in
                    defer { files.refuseSave = nil }
                    return files.refuseSave
                }) {
                    answer(.filesRefused(id: id, kind: .known(refusal.kind), message: refusal.message), on: connection)
                } else {
                    files.withLock { $0.saves[id] = (path, base, []) }
                }
            case let .putChunk(id, _, bytes):
                guard let received = files.withLock({ files -> Int? in
                    guard files.saves[id] != nil else { return nil }
                    files.saves[id]?.bytes += bytes
                    return files.saves[id]?.bytes.count
                }) else { break }
                answer(.putAck(id: id, received: Int64(received)), on: connection)
            case let .putCancel(id):
                files.withLock { _ = $0.saves.removeValue(forKey: id) }
            case let .putEnd(id, _):
                guard let save = files.withLock({ $0.saves.removeValue(forKey: id) }) else { break }
                let outcome = files.withLock { files -> Frame in
                    let present = files.contents[save.path].map { Self.hex($0.bytes) } ?? "absent"
                    guard present == save.base else { return .filesConflict(id: id, digest: present) }
                    files.versions += 1
                    let version = "v\(files.versions)"
                    files.contents[save.path] = (save.bytes, version)
                    tellWatchers(of: save.path, in: files)
                    listed(save.path, size: save.bytes.count, in: &files)
                    return .filesWritten(id: id, digest: Self.hex(save.bytes), version: version)
                }
                answer(outcome, on: connection)
            case let .filesList(id, path):
                let wait = files.withLock { files -> DispatchSemaphore? in
                    files.listed.append(path.shown)
                    guard files.holding else { return nil }
                    let semaphore = DispatchSemaphore(value: 0)
                    files.held.append(semaphore)
                    return semaphore
                }
                wait?.wait()
                let (folder, refusal) = files.withLock { ($0.folders[path], $0.refusals[path]) }
                if let refusal {
                    answer(.filesRefused(id: id, kind: .known(refusal.kind), message: refusal.message), on: connection)
                } else if let folder {
                    let pages = stride(from: 0, to: max(folder.entries.count, 1), by: 5000).map { Array(folder.entries[$0 ..< min($0 + 5000, folder.entries.count)]) }
                    for (index, page) in pages.enumerated() {
                        let last = index == pages.count - 1
                        answer(.filesListing(FileListing(id: id, version: folder.version, entries: page, more: !last, truncated: last && folder.truncated)), on: connection)
                    }
                } else {
                    answer(.filesRefused(id: id, kind: .known(.notFound), message: "No folder at \(path)."), on: connection)
                }
            case let .filesCreate(id, _, _), let .filesMove(id, _, _), let .filesRemove(id, _):
                answer(files.withLock { change(frame, id, in: &$0) }, on: connection)
            case let .filesWatch(paths):
                let stale = files.withLock { files -> [FileName] in
                    files.watched[connection] = paths
                    return paths.filter { (files.contents[$0.path]?.version ?? files.folders[$0.path]?.version) != $0.version && !$0.version.isEmpty }.map(\.path)
                }
                if !stale.isEmpty { answer(.filesChanged(paths: stale), on: connection) }
            default:
                break
            }
        }
    }

    /// From now on a `Create` is made and its answer lost: the door hangs up before it answers, as a
    /// connection that drops while the runner starts a workspace.
    public func loseCreateAnswers() {
        creates.withLock { $0.losing = true }
    }

    /// From now on a `Create` waits, unanswered and its session not yet made, until ``releaseCreates()``:
    /// a workspace still starting.
    public func holdCreates() {
        creates.withLock { $0.holding = true }
    }

    /// The `Create`s held go on: each session is made, then answered, as the real host does.
    public func releaseCreates() {
        let held = creates.withLock { creates in
            creates.holding = false
            defer { creates.held = [] }
            return creates.held
        }
        held.forEach { $0.signal() }
    }

    /// From now on every `Create` is refused with `refusal`, its session not made, as the host
    /// refuses an agent start before it starts the workspace; nil makes them again.
    public func refuseCreates(with refusal: HostRefusal?) {
        creates.withLock { $0.refusal = refusal }
    }

    /// From now on every ListSessions is refused with `refusal`; nil lists them again.
    public func refuseListing(with refusal: HostRefusal?) {
        state.withLock { $0.listingRefused = refusal }
    }

    /// From now on a ListSessions waits, unanswered, until ``releaseSessionListings()``.
    public func holdSessionListings() {
        state.withLock { $0.holdingListings = true }
    }

    public func releaseSessionListings() {
        let held = state.withLock { state in
            state.holdingListings = false
            defer { state.heldListings = [] }
            return state.heldListings
        }
        held.forEach { $0.signal() }
    }

    /// The `Create` that asked for `session`, as it came.
    public func create(of session: String) -> SessionCreate? {
        creates.withLock { $0.made[session] }
    }

    /// How many `Create`s the door has received, held or not.
    public var createsReceived: Int {
        creates.withLock { $0.received }
    }

    /// The sessions it holds now, as the host lists them.
    public var sessions: [String] {
        state.withLock { $0.live }
    }

    /// The sessions it was asked to end, in order, whether or not it did.
    public var kills: [String] {
        state.withLock { $0.kills }
    }

    /// From now on this Mac's host refuses every Kill, in `words`, its session left running; nil
    /// ends them again.
    public func refuseKills(saying words: String?) {
        killing.withLock { $0.refusal = words }
    }

    /// From now on a Kill waits, unanswered and its session running, until ``releaseKills()``.
    public func holdKills() {
        killing.withLock { $0.holding = true }
    }

    /// The Kills held go on: each session is ended, then answered.
    public func releaseKills() {
        let held = killing.withLock { killing in
            killing.holding = false
            defer { killing.held = [] }
            return killing.held
        }
        held.forEach { $0.signal() }
    }

    /// `session`'s pty is `size` from now on, as another client writing at that size left it: every attach is told it first.
    public func size(_ session: String, _ size: TerminalSize) {
        state.withLock { $0.sizes[session] = size }
    }

    /// `session`'s pty size as the door holds it: the last set, or written by the connection holding its keyboard.
    public func ptySize(_ session: String) -> TerminalSize? {
        state.withLock { $0.sizes[session] }
    }

    /// Someone else holds `session`'s write token from now on: an attach asking for it observes.
    public func holdWrite(_ session: String) {
        state.withLock { state in
            state.writers[session] = 0
            state.holders[session] = "someone"
        }
    }

    /// Someone else lets go of `session`'s write token.
    public func release(_ session: String) {
        state.withLock { state in
            if state.writers[session] == 0 { state.writers[session] = nil }
        }
    }

    /// The harnesses' names as the server's sessions listing gives them.
    static let displays = ["claude-code": "Claude Code", "codex": "Codex CLI"]

    /// The sessions the API lists for its person, newest first: every one it holds, and every one it
    /// ended on its own, in that end's words.
    public var listing: RunnerSessions {
        state.withLock { state in
            let made = creates.withLock { $0.made }
            let sessions = state.made.enumerated().reversed().compactMap { index, name -> RunnerSession? in
                let live = state.live.contains(name)
                guard live || state.ended[name] != nil else { return nil }
                let agent = made[name].flatMap { $0.agent.isNone ? nil : RunnerAgent(harness: $0.agent.harness, display: Self.displays[$0.agent.harness] ?? $0.agent.harness, mode: $0.agent.mode, login: $0.agent.inside ? "inside" : "stored", signIn: $0.agent.signIn) }
                return RunnerSession(
                    name: name, live: live, attached: state.attached[name]?.count ?? 0, writer: "", opener: person ?? "",
                    command: [], agent: agent, createdAt: Date(timeIntervalSince1970: Double(index)), endedReason: state.ended[name]
                )
            }
            return RunnerSessions(sessions: sessions)
        }
    }

    /// What an attach replays, as the host replays the raw bytes of a session's ring (WIRE.md 4n): its chunks, sent `every` seconds
    /// apart between `ReplayBegin` and `ReplayEnd`.
    struct Replay {
        let chunks: [[UInt8]]
        let every: Double
    }

    /// `session`'s next attach replays `chunks`, `every` seconds apart, after its size and before who holds the keyboard, as the
    /// host's attach does (I26); once the keyboard's holder then gives the pty its size, its program draws `redraw`, as a
    /// full-screen program redraws on `SIGWINCH` (I27), `after` seconds later, as a program takes a moment to draw.
    public func replayOnAttach(_ session: String, chunks: [[UInt8]], every: Double, redraw: [UInt8], after: Double = 0) {
        state.withLock { state in
            state.replays[session] = Replay(chunks: chunks, every: every)
            state.redraws[session] = (redraw, after)
        }
    }

    /// `session`'s attaches go unanswered from now on, the connection made and its attach read, as a runner slow to answer leaves
    /// them, until ``releaseAttaches(_:)``: a client waits in its connecting for as long as a test likes, on no clock.
    public func holdAttaches(_ session: String) {
        state.withLock { _ = $0.attachesHeld.insert(session) }
    }

    /// `session`'s held attaches are answered now, and its later ones at once.
    public func releaseAttaches(_ session: String) {
        state.withLock { _ = $0.attachesHeld.remove(session) }
    }

    /// The runner holds `session` from now on, as one its person opened from another Mac.
    public func hold(_ session: String) {
        state.withLock { state in
            state.live.append(session)
            state.made.append(session)
        }
    }

    /// The runner ends `session` saying `reason`, as a workspace's stop ends it: no longer live,
    /// listed ended in those words.
    public func end(_ session: String, saying reason: String) {
        state.withLock { state in
            state.live.removeAll { $0 == session }
            state.writers[session] = nil
            state.ended[session] = reason
        }
    }

    /// Session `session`'s program exits, as the host tells it: every connection attached hears it
    /// ended in `reason`, and it is listed ended so.
    public func exit(_ session: String, saying reason: String) {
        let connections = state.withLock { state in
            state.live.removeAll { $0 == session }
            state.writers[session] = nil
            state.ended[session] = reason
            return state.attached[session] ?? []
        }
        connections.forEach { answer(.sessionEnded(reason: reason), on: $0) }
    }

    /// Whether a connection is attached to `session`, which then hears what it prints.
    public func attached(_ session: String) -> Bool {
        state.withLock { !($0.attached[session] ?? []).isEmpty }
    }

    /// How many attaches to `session` the door accepted in all.
    public func attaches(to session: String) -> Int {
        state.withLock { $0.attaches[session] ?? 0 }
    }

    /// How many connections attached to `session` the door saw go, in all: it learns of each on that
    /// connection's own thread, after whatever closed or cut it, and one gone never comes back.
    public func left(_ session: String) -> Int {
        state.withLock { $0.left[session] ?? 0 }
    }

    /// Whether `session`'s attachments said they are shown, in order: each attach's word, then each `Presence`.
    public func shown(_ session: String) -> [Bool] {
        state.withLock { $0.shown[session] ?? [] }
    }

    /// Every size the connections of `session` told the door, in order.
    public func resizes(of session: String) -> [TerminalSize] {
        state.withLock { $0.resizes[session] ?? [] }
    }

    /// Cuts every connection attached to `session`, as a network that went away does: the session
    /// lives on and can be attached again.
    public func cut(_ session: String) {
        state.withLock { state in (state.attached[session] ?? []).forEach { shutdown($0, Int32(SHUT_RDWR)) } }
    }

    /// The live sessions made to run a harness's own sign-in, oldest first.
    public var signIns: [String] {
        let made = creates.withLock { $0.made }
        return sessions.filter { made[$0]?.agent.signIn == true }
    }

    /// `fde` takes `session`'s keyboard, as its person's other Mac or an admin does: every connection
    /// attached to it hears so, and that it is not theirs.
    public func takeKeyboard(_ session: String, by fde: String) {
        state.withLock { state in
            state.writers[session] = 0
            state.holders[session] = fde
        }
        announce(session, writer: fde, holder: nil)
    }

    /// The bytes typed into session `session` so far, by whoever held its keyboard.
    public func typed(into session: String) -> [UInt8] {
        state.withLock { $0.typed[session] ?? [] }
    }

    /// Whether a connection parked lets go of the keyboard it holds, every connection hearing no one holds it, and one shown again
    /// takes a free one back, every connection hearing so, as the host does.
    public var parksKeyboards: Bool {
        get { state.withLock { $0.parksKeyboards } }
        set { state.withLock { $0.parksKeyboards = newValue } }
    }

    /// Whether a key typed on a free keyboard takes it, as the session's opener's does; false for
    /// someone else (an admin), whose keys stay refused until they take it.
    public var typingTakesAFreeKeyboard: Bool {
        get { state.withLock { $0.typingTakes } }
        set { state.withLock { $0.typingTakes = newValue } }
    }

    /// The client not this door's that holds `session`'s keyboard leaves it, as its person quitting
    /// Sail there does: every connection attached hears no one holds it.
    public func leaveKeyboard(_ session: String) {
        state.withLock { state in
            if state.writers[session] == 0 { state.writers[session] = nil }
        }
        announce(session, writer: "", holder: nil)
    }

    /// Every connection attached to `session` hears `writer` holds it, `holder` being the connection
    /// that does, nil for a client not this door's.
    private func announce(_ session: String, writer: String, holder: Int32?) {
        let connections = state.withLock { $0.attached[session] ?? [] }
        connections.forEach { answer(.writerChanged(fde: writer, yours: $0 == holder), on: $0) }
    }

    private static func session(of ticket: TicketRequest) -> String? {
        if case let .attach(session) = ticket { session } else { nil }
    }

    /// The runner ends `session` on its own (its workspace stopped, say): no longer listed.
    public func forget(_ session: String) {
        state.withLock { state in
            state.live.removeAll { $0 == session }
            state.writers[session] = nil
        }
    }

    public func stop() {
        listener.close()
    }

    /// The real door's words for a Kill of its own session from a connection that does not hold
    /// the session's write token.
    public static let notTheWriter = "This connection does not hold the terminal's keyboard, so it was not ended; someone else may hold it."

    private func serve() {
        while true {
            let connection: Int32
            switch listener.next() {
            case let .connection(accepted): connection = accepted
            case .nothing: continue
            case .failed, .closed: return
            }
            #if canImport(Darwin)
            var one: Int32 = 1
            setsockopt(connection, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            #endif
            let number = state.withLock { state in
                state.connections += 1
                return state.connections
            }
            Thread { [self] in converse(connection, number) }.start()
        }
    }

    private func converse(_ connection: Int32, _ number: Int) {
        defer {
            state.withLock { state in
                for (session, writer) in state.writers where writer == number {
                    state.writers[session] = nil
                }
                for session in state.attached.keys where state.attached[session]?.contains(connection) == true {
                    state.attached[session]?.removeAll { $0 == connection }
                    state.left[session, default: 0] += 1
                }
                Descriptors.close(connection, as: "FakeRunnerDoor.converse")
            }
        }
        guard receive(8, on: connection) == Handshake.magic else { return }
        transmit(Handshake.magic, on: connection)
        guard case let .hello(token) = frame(on: connection) else { return }
        if thisMac, token.isEmpty {
            answer(.welcome(hostBootID: "mac-1"), on: connection)
            return served(connection)
        }
        switch admit(token) {
        case let .success(ticket):
            if case .files = ticket { return filesServed(connection, ticket) }
            answer(.welcome(hostBootID: "door-1"), on: connection)
            attached(connection, number, ticket)
        case let .failure(refused):
            answer(.refused(HostRefusal(message: refused.description, remedy: [])), on: connection)
        }
    }

    /// What `token` admits, spent now; or why it is not welcomed.
    private func admit(_ token: String) -> Result<TicketRequest, DoorError> {
        state.withLock { state in
            if let ticket = state.unused.removeValue(forKey: token) {
                state.used.insert(token)
                return .success(ticket)
            }
            return .failure(DoorError(
                state.used.contains(token)
                    ? "This ticket was presented already, and a ticket admits one connection; ask the API for a new one."
                    : "This is not a ticket this host issued; ask the API for a new one."
            ))
        }
    }

    private func attached(_ connection: Int32, _ number: Int, _ ticket: TicketRequest) {
        var opened: String?
        while let frame = frame(on: connection) {
            let writing = (opened ?? Self.session(of: ticket)).flatMap { session in state.withLock { $0.writers[session] == number ? session : nil } }
            if let outside = Self.refusal(of: frame, under: ticket, opened: opened, writing: writing) {
                return answer(.refused(HostRefusal(message: outside, remedy: [])), on: connection)
            }
            switch frame {
            case let .create(create):
                let refusal = creates.withLock { creates in
                    creates.made[create.session] = create
                    return creates.refusal
                }
                if let refusal { return answer(.refused(refusal), on: connection) }
                made(create.session)
                if creates.withLock({ $0.losing }) { return }
                opened = create.session
                answer(.accepted, on: connection)
            case let .attach(session, write, _, takes, shown, resumeFrom, _):
                state.withLock { $0.shown[session, default: []].append(shown) }
                while state.withLock({ $0.attachesHeld.contains(session) }) {
                    Thread.sleep(forTimeInterval: 0.01)
                }
                if !attach(session, write: write, takes: takes, resumeFrom: resumeFrom, on: connection, number) {
                    answer(.refused(HostRefusal(message: "No live session '\(session)' to attach.", remedy: [])), on: connection)
                }
            case .takeWrite:
                guard let person, let session = opened ?? Self.session(of: ticket) else { continue }
                state.withLock { $0.writers[session] = number }
                announce(session, writer: person, holder: connection)
            case let .kill(session):
                let ended = state.withLock { state in
                    state.kills.append(session)
                    guard state.writers[session] == number else { return false }
                    state.live.removeAll { $0 == session }
                    state.writers[session] = nil
                    return true
                }
                guard ended else {
                    return answer(.refused(HostRefusal(message: Self.notTheWriter, remedy: [])), on: connection)
                }
                answer(.sessionEnded(reason: "ended"), on: connection)
                answer(.accepted, on: connection)
            case let .input(_, bytes):
                guard let session = opened ?? Self.session(of: ticket) else { continue }
                let took = state.withLock { state -> Bool? in
                    if state.writers[session] == number || state.writers[session] == nil && state.typingTakes { state.typed[session, default: []] += bytes }
                    if state.writers[session] == number { return false }
                    guard state.writers[session] == nil, state.typingTakes else { return nil }
                    state.writers[session] = number
                    return true
                }
                switch took {
                case nil: answer(.refused(HostRefusal(message: "You do not hold the write token.", remedy: [])), on: connection)
                case true?: if let person { announce(session, writer: person, holder: connection) }
                case false?: continue
                }
            case let .resize(size):
                guard let session = opened ?? Self.session(of: ticket) else { continue }
                let redraw = state.withLock { state -> (bytes: [UInt8], after: Double)? in
                    state.resizes[session, default: []].append(size)
                    guard state.writers[session] == number else { return nil }
                    state.sizes[session] = size
                    return state.redraws.removeValue(forKey: session)
                }
                if let redraw {
                    if redraw.after > 0 { Thread.sleep(forTimeInterval: redraw.after) }
                    answer(.output(lastInputSequence: 0, bytes: redraw.bytes), on: connection)
                }
            case let .presence(shown):
                guard let session = opened ?? Self.session(of: ticket) else { continue }
                let moved = state.withLock { state -> Bool? in
                    state.shown[session, default: []].append(shown)
                    guard state.parksKeyboards else { return nil }
                    if !shown, state.writers[session] == number {
                        state.writers[session] = nil
                        return false
                    }
                    if shown, state.writers[session] == nil {
                        state.writers[session] = number
                        return true
                    }
                    return nil
                }
                switch moved {
                case false?: announce(session, writer: "", holder: nil)
                case true?: if let person { announce(session, writer: person, holder: connection) }
                case nil: continue
                }
            default:
                continue
            }
        }
    }

    /// Connection `number`'s attach to `session`, answered as the real host answers it under its
    /// session's lock: who holds the keyboard decided, the attach accepted and told that holder,
    /// and only then the connection counted attached, all at once, so an exit or a move of the
    /// keyboard reaches it after them, never between; false when the session is not live. Its two
    /// answers are written under the door's lock, which a new connection's empty buffer never holds.
    /// Every attach is given a replay, as the host gives one (WIRE.md 4n), naming its ring's offset: the chunks set to replay
    /// (``replayOnAttach(_:chunks:every:redraw:after:)``) as a whole replay, else nothing since `resumeFrom`, a whole replay of
    /// nothing when it asks for the whole.
    private func attach(_ session: String, write: Bool, takes: Bool, resumeFrom: Int64, on connection: Int32, _ number: Int) -> Bool {
        state.withLock { state in
            guard state.live.contains(session) else { return false }
            let holder = state.writers[session]
            if write, holder == nil || takes && (holder != 0 || state.holders[session] == person) { state.writers[session] = number }
            answer(.accepted, on: connection)
            if let size = state.sizes[session] { answer(.resized(size), on: connection) }
            if let replay = state.replays.removeValue(forKey: session) {
                answer(.replayBegin(safe: true, resumed: false, offset: Int64(replay.chunks.joined().count)), on: connection)
                for chunk in replay.chunks {
                    Thread.sleep(forTimeInterval: replay.every)
                    answer(.output(lastInputSequence: 0, bytes: chunk), on: connection)
                }
            } else {
                answer(.replayBegin(safe: true, resumed: resumeFrom >= 0, offset: max(resumeFrom, 0)), on: connection)
            }
            answer(.replayEnd, on: connection)
            if let person {
                let writer = state.writers[session]
                answer(.writerChanged(fde: writer == 0 ? state.holders[session] ?? "someone" : person, yours: writer == number), on: connection)
            }
            state.attached[session, default: []].append(connection)
            state.attaches[session, default: 0] += 1
            return true
        }
    }

    /// This Mac's host serving its person, who may do anything; a shell made or attached to here hears
    /// what ``print(_:_:)`` prints, only after its answer: answered and counted under the door's lock,
    /// as ``attach(_:write:takes:resumeFrom:on:_:)`` does. It sends no replay, so a session here never learns what its host reads.
    private func served(_ connection: Int32) {
        var opened: String?
        while let frame = frame(on: connection) {
            switch frame {
            case let .create(create):
                made(create.session)
                opened = create.session
                state.withLock { state in
                    answer(.accepted, on: connection)
                    state.attached[create.session, default: []].append(connection)
                }
            case let .attach(session, _, _, _, _, _, _):
                opened = session
                state.withLock { state in
                    guard state.live.contains(session) else { return answer(.refused(HostRefusal(message: "No live session '\(session)' to attach.", remedy: [])), on: connection) }
                    answer(.accepted, on: connection)
                    state.attached[session, default: []].append(connection)
                }
            case let .input(_, bytes):
                guard let opened else { continue }
                state.withLock { $0.typed[opened, default: []] += bytes }
            case let .resize(size):
                guard let opened else { continue }
                state.withLock { $0.resizes[opened, default: []].append(size) }
            case let .kill(session):
                answer(killed(session), on: connection)
            case .listSessions:
                let held = state.withLock { state -> DispatchSemaphore? in
                    guard state.holdingListings else { return nil }
                    state.heldListings.append(DispatchSemaphore(value: 0))
                    return state.heldListings.last
                }
                held?.wait()
                if let refusal = state.withLock({ $0.listingRefused }) {
                    answer(.refused(refusal), on: connection)
                    continue
                }
                let live = state.withLock { $0.live }.map { SessionInfo(name: $0, instanceID: "i-\($0)", live: true, attached: 0, writerFDE: "", room: "", command: []) }
                answer(.sessions(SessionPage(sessions: live, next: "")), on: connection)
            default:
                continue
            }
        }
    }

    /// This Mac's host's answer to a Kill of `session`, once Kills are no longer held.
    private func killed(_ session: String) -> Frame {
        let (held, refusal) = killing.withLock { killing -> (DispatchSemaphore?, String?) in
            guard killing.holding else { return (nil, killing.refusal) }
            let held = DispatchSemaphore(value: 0)
            killing.held.append(held)
            return (held, killing.refusal)
        }
        held?.wait()
        let ended = state.withLock { state in
            state.kills.append(session)
            guard refusal == nil, state.live.contains(session) else { return false }
            state.live.removeAll { $0 == session }
            return true
        }
        if let refusal { return .refused(HostRefusal(message: refusal, remedy: [])) }
        return ended ? .accepted : .refused(HostRefusal(message: "No session '\(session)'.", remedy: []))
    }

    /// Makes `session`, once the `Create`s are no longer held: as the host does, before it answers.
    private func made(_ session: String) {
        let held = creates.withLock { creates -> DispatchSemaphore? in
            creates.received += 1
            guard creates.holding else { return nil }
            let held = DispatchSemaphore(value: 0)
            creates.held.append(held)
            return held
        }
        held?.wait()
        state.withLock { state in
            state.live.append(session)
            state.made.append(session)
        }
    }

    /// The real door's words for a frame its ticket does not cover, nil when it does.
    /// What each ticket admits, the host's own list, as its `TicketAdmitsGoldenTest` wrote it.
    static let admits: [String: Set<String>] = {
        do {
            return try Goldens.admits()
        } catch {
            fatalError("the admits golden, what the host's tickets admit, cannot be read: \(error)")
        }
    }()

    /// Why `frame` is refused under `ticket`, nil when admitted: only the frames the host's ticket
    /// of that action admits (the admits golden), and of those, a create only into the ticket's
    /// own project and workspace before anything is opened, an attach or a kill only of its own
    /// session, and a kill only by the connection holding its keyboard (`writing`), in the host's
    /// words.
    public static func refusal(of frame: Frame, under ticket: TicketRequest, opened: String?, writing: String?) -> String? {
        let (action, own, scope): (String, String?, String) = switch ticket {
        case let .open(project, workspace):
            ("open", opened, workspace.isEmpty ? "open a session in project '\(project)'" : "open a session in workspace '\(workspace)' of project '\(project)'")
        case let .attach(session): ("attach", session, "attach to session '\(session)'")
        case let .files(project, workspace): ("files", nil, "read and change the files of workspace '\(workspace)' of project '\(project)'")
        }
        let refused = "This connection's ticket is to \(scope), and it admits nothing else; ask the API for a ticket for that."
        guard admits[action]?.contains(messageName(of: frame)) == true else { return refused }
        if case let .kill(session) = frame, session == own, session != writing { return notTheWriter }
        let covered = switch frame {
        case let .create(create):
            if case let .open(project, workspace) = ticket { opened == nil && create.project == project && create.workspace == workspace } else { false }
        case let .attach(session, _, _, _, _, _, _): session == own
        case let .kill(session): session == own
        default: true
        }
        return covered ? nil : refused
    }

    private func frame(on connection: Int32) -> Frame? {
        guard let header = receive(4, on: connection) else { return nil }
        let length = header.reduce(0) { $0 << 8 | Int($1) }
        guard length > 0, length <= FrameCodec.maxPayload, let payload = receive(length, on: connection) else { return nil }
        return try? FrameCodec.decode(payload: payload)
    }

    private func receive(_ count: Int, on connection: Int32) -> [UInt8]? {
        var bytes = [UInt8](repeating: 0, count: count)
        var got = 0
        while got < count {
            let read = bytes.withUnsafeMutableBytes { recv(connection, $0.baseAddress! + got, count - got, 0) }
            guard read > 0 else { return nil }
            got += read
        }
        return bytes
    }

    private func answer(_ frame: Frame, on connection: Int32) {
        guard let bytes = try? FrameCodec.encode(frame) else { return }
        transmit(bytes, on: connection)
    }

    private func transmit(_ bytes: [UInt8], on connection: Int32) {
        #if canImport(Darwin)
        let flags: Int32 = 0
        #else
        let flags = Int32(MSG_NOSIGNAL)
        #endif
        let lock = writing.withLock { locks in
            if let lock = locks[connection] { return lock }
            let lock = NSLock()
            locks[connection] = lock
            return lock
        }
        lock.withLock {
            var sent = 0
            while sent < bytes.count {
                let wrote = bytes.withUnsafeBytes { send(connection, $0.baseAddress! + sent, $0.count - sent, flags) }
                guard wrote > 0 else { return }
                sent += wrote
            }
        }
    }
}

public struct DoorError: Error, CustomStringConvertible {
    public let description: String

    public init(_ description: String) {
        self.description = description
    }
}

extension Array {
    /// These elements `times` times over, in order.
    func repeated(_ times: Int) -> [Element] {
        (0 ..< Swift.max(times, 0)).flatMap { _ in self }
    }
}
