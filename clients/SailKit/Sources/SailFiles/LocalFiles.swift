import Foundation
import SailAPI
import SailTerminal
import SailTerminalWire
import Synchronization

/// Where a files panel's tree is read from: a workspace's files connection on the runner
/// (``FilesSession``), or this Mac's disk (``LocalFiles``). Either says what happens and answers
/// what the tree asks in the same frames, so one tree and one panel serve both.
public protocol FilesSource: AnyObject, Sendable {
    var events: AsyncStream<FilesSession.Event> { get }
    func start()
    func send(_ frames: [Frame])
    func reconnectNow()
    func close()
}

extension FilesSession: FilesSource {}

/// A local workspace's files, read straight from this Mac's disk, in the frames a runner's host
/// answers: a folder listed when the tree asks for it and a file read when the pane opens it, each
/// off the main thread, so a large folder costs what it holds and no more; the folders shown and the
/// file open watched, their versions looked at four times a second, a change named and a tick said
/// each second. Nothing is written: making, renaming, moving and deleting a file are refused in one
/// sentence, for a later step.
///
/// Only the workspace's folder is read, listed or watched: each request opens the folder and walks
/// to its path through the folders held open (``LocalDisk/Place``), so a folder swapped for a link
/// meanwhile never leads it out; a path whose `..` or links lead out of the folder is refused, or
/// watched as nothing, before anything out there is looked at. A link in a listing is said by
/// where that same walk leads: out of the folder, or inside one macOS asks the person about, it is
/// a link of unknown kind, never followed; one that leads nowhere or back to itself is shown and
/// never followed. A folder that is gone, or
/// that Sail may not read, is refused in words a person reads, with Open Settings only where this
/// Mac's privacy is what keeps Sail out; while the workspace's own folder is refused, it is looked
/// at each beat, and the tree is admitted again once it can be read. The disk is looked at on the
/// source's own queues, never on the shared pool of Swift's tasks, so a disk that hangs holds only
/// its own source.
public final class LocalFiles: FilesSource {
    /// How many entries of one folder are listed, as the runner's host lists.
    static let limit = 50_000
    /// How often the folders watched are looked at.
    static let beat = Duration.milliseconds(250)
    /// How many beats make the tick that says the watch is live.
    static let beatsPerTick = 4
    /// The most bytes one data frame carries, as the runner's host's do.
    static let chunk = 256 * 1024

    public let folder: FileName
    public let events: AsyncStream<FilesSession.Event>

    private let name: String
    private let home: String
    private let limit: Int
    /// The most bytes one read sends, as the runner's host sends: the most a file pane shows.
    let readCap: Int64
    private let sleep: @Sendable (Duration) async throws -> Void
    private let sink: AsyncStream<FilesSession.Event>.Continuation
    /// Where listings and stats are answered, one at a time, and reads on their own, so a long read
    /// never holds a listing.
    let lister = DispatchQueue(label: "sh.standardapplied.sail.files.local")
    let reader = DispatchQueue(label: "sh.standardapplied.sail.files.local.read")
    private let state = Mutex(State())

    private struct State {
        var started = false
        var closed = false
        /// Each path watched, and the version last said of it.
        var watched: [FileName: String] = [:]
        /// The requests asked and not yet answered: a cancel takes one out, and nothing more of it is said.
        var underWay: Set<Int32> = []
        /// The workspace's own folder was refused: looked at each beat until it can be read.
        var folderRefused = false
        var watcher: Task<Void, Never>?
    }

    /// Why a path is not read: it leads out of the workspace's folder, or the disk refused.
    private enum Unread: Error {
        case outside
        case refused(LocalDisk.Failure)
    }

    /// What a request asked of a path, as its refusal says it.
    private enum Asked {
        case list, read
    }

    /// The files of `folder`, named `name` on screen ("~/workspace/sail"), `home` the person's
    /// home folder. The watch's beats may come up to a fifth of one late, so this Mac can gather
    /// its wakeups.
    public convenience init(folder: String, named name: String, home: String) {
        self.init(folder: folder, named: name, home: home, limit: Self.limit, readCap: OpenFile.limit) { try await Task.sleep(for: $0, tolerance: .milliseconds(50)) }
    }

    package init(folder: String, named name: String, home: String, limit: Int, readCap: Int64, sleep: @escaping @Sendable (Duration) async throws -> Void) {
        self.folder = FileName(folder)
        self.name = name
        self.home = home
        self.limit = limit
        self.readCap = readCap
        self.sleep = sleep
        (events, sink) = AsyncStream.makeStream(of: FilesSession.Event.self, bufferingPolicy: .unbounded)
    }

    /// Admitted at once, and watching from now on, holding itself until closed.
    public func start() {
        let first = state.withLock { state -> Bool in
            guard !state.started, !state.closed else { return false }
            state.started = true
            state.watcher = Task { await self.watch() }
            return true
        }
        guard first else { return }
        sink.yield(.phase(.connected))
        sink.yield(.admitted)
    }

    /// Takes what the tree and the pane ask: a listing, a stat or a read answered from the disk, the
    /// watch set replaced, a request ended; anything that changes a file is refused.
    public func send(_ frames: [Frame]) {
        for frame in frames {
            switch frame {
            case let .filesList(id, path):
                asked(id, on: lister) { [self] in _ = say(answer(id, listing: path), for: id, last: true) }
            case let .filesStat(id, path):
                asked(id, on: lister) { [self] in _ = say(stat(id, path), for: id, last: true) }
            case let .filesRead(id, path, offset, length):
                asked(id, on: reader) { [self] in read(id, path, from: offset, length: length) }
            case let .filesWatch(paths):
                state.withLock { state in
                    state.watched = Dictionary(paths.filter { $0.path == folder || $0.path.isUnder(folder) }.map { ($0.path, $0.version) }) { first, _ in first }
                }
            case let .filesCancel(id):
                state.withLock { _ = $0.underWay.remove(id) }
            default:
                if let id = Self.changing(frame) {
                    sink.yield(.frame(.filesRefused(id: id, kind: .known(.failed), message: LocalWords.onlyReads)))
                }
            }
        }
    }

    /// Admits the tree again, which lists what it shows afresh.
    public func reconnectNow() {
        guard state.withLock({ $0.started && !$0.closed }) else { return }
        sink.yield(.admitted)
    }

    /// Ends the watch and every answer still to come.
    public func close() {
        let watcher = state.withLock { state in
            state.closed = true
            defer { state.watcher = nil }
            return state.watcher
        }
        watcher?.cancel()
        sink.finish()
    }

    /// Request `id` taken and answered on `queue`; one under way already by that id is refused, as
    /// the runner's host refuses it.
    private func asked(_ id: Int32, on queue: DispatchQueue, _ answer: @escaping @Sendable () -> Void) {
        guard state.withLock({ $0.underWay.insert(id).inserted }) else {
            sink.yield(.frame(.filesRefused(id: id, kind: .known(.failed), message: "Request \(id) is under way already, so this one was not started.")))
            return
        }
        queue.async(execute: answer)
    }

    /// Says `frame` of request `id` while it is under way, its last ending it: false once cancelled.
    private func say(_ frame: Frame, for id: Int32, last: Bool) -> Bool {
        let underWay = state.withLock { state in last ? state.underWay.remove(id) != nil : state.underWay.contains(id) }
        if underWay { sink.yield(.frame(frame)) }
        return underWay
    }

    private func answer(_ id: Int32, listing path: FileName) -> Frame {
        let answer = listing(id, path)
        if path == folder, case .filesRefused = answer { state.withLock { $0.folderRefused = true } }
        return answer
    }

    /// The workspace's folder, by its real path, open to walk in.
    private func opened() -> Result<LocalDisk.Place, Unread> {
        LocalDisk.real(folder.bytes).flatMap(LocalDisk.Place.folder).mapError(Unread.refused)
    }

    /// Where `path` leads inside the workspace's folder, open as `root`, a link at its end followed
    /// while `following`.
    private func walked(_ path: FileName, in root: LocalDisk.Place, following: Bool = true) -> Result<LocalDisk.Place, Unread> {
        guard path == folder || path.isUnder(folder) else { return .failure(.outside) }
        return root.walked(Array(path.bytes.dropFirst(folder.bytes.count)), following: following)?.mapError(Unread.refused) ?? .failure(.outside)
    }

    private func walked(_ path: FileName, following: Bool = true) -> Result<LocalDisk.Place, Unread> {
        opened().flatMap { walked(path, in: $0, following: following) }
    }

    /// Folder `path` listed as request `id`, or why not.
    func listing(_ id: Int32, _ path: FileName) -> Frame {
        switch walked(path) {
        case let .failure(unread): refused(id, path, unread, .list)
        case let .success(place): listing(id, path, at: place)
        }
    }

    /// Folder `path`, walked to as `place`, listed as request `id`: a name there that is now a link,
    /// or gone, is the folder changed meanwhile, never followed, and listed again at the tick.
    func listing(_ id: Int32, _ path: FileName, at place: LocalDisk.Place) -> Frame {
        guard place.node.kind == .folder else { return .filesRefused(id: id, kind: .known(.notAFolder), message: "\(shown(path)) is not a folder.") }
        switch place.entries(limit: limit, closed: guarded) {
        case let .failure(failure) where failure.loops || failure.notFound:
            return .filesRefused(id: id, kind: .known(.changed), message: "\(shown(path)) changed while it was listed.")
        case let .failure(failure):
            return refused(id, path, .refused(failure), .list)
        case let .success((node, entries, truncated)):
            let shown = entries.map { Self.entry($0.name, $0.node, $0.target) }
            return .filesListing(FileListing(id: id, version: node.version, entries: FileTree.sorted(shown, onThisMac: true), more: false, truncated: truncated))
        }
    }

    /// The home's folders macOS asks the person about, by name, as the list guards them
    /// (``LocalWorkspaces/guardedFolders(home:)``): no listing looks inside one. Each is its own
    /// node in the home, a link's never followed, so finding them looks in the home alone.
    private var guarded: [LocalDisk.Node] {
        LocalWorkspaces.guardedFolders(home: home).compactMap { try? LocalDisk.node(Array($0.utf8), following: false).get() }
    }

    /// What `path` is, as request `id`: its own entry, a link with what it leads to, and the version
    /// of what it leads to, as the watch holds it.
    func stat(_ id: Int32, _ path: FileName) -> Frame {
        switch walked(path, following: false) {
        case let .failure(unread): refused(id, path, unread, .read)
        case let .success(own): stat(id, path, at: own)
        }
    }

    /// `path`, walked to as `own` without following a link at its end, as request `id`: a link is
    /// followed on from where the walk ended.
    func stat(_ id: Int32, _ path: FileName, at own: LocalDisk.Place) -> Frame {
        let name = Array(path.bytes.split(separator: 0x2F, omittingEmptySubsequences: false).last!)
        guard own.node.kind == .link else { return .filesEntry(id: id, entry: Self.entry(name, own.node, nil), version: own.node.version) }
        switch own.walked([]) {
        case nil: return refused(id, path, .outside, .read)
        case let .failure(failure)?: return refused(id, path, .refused(failure), .read)
        case let .success(target)?: return .filesEntry(id: id, entry: Self.entry(name, own.node, .to(target.node)), version: target.node.version)
        }
    }

    /// At most `length` bytes of file `path` from `offset`, as request `id`, in frames of at most
    /// ``chunk``, the last carrying the SHA-256 of every byte sent; a file that is not the one looked
    /// at once opened, or that changed while read, is refused as changed, and the pane reads again.
    private func read(_ id: Int32, _ path: FileName, from offset: Int64, length: Int64) {
        guard offset >= 0, length >= 0 else {
            _ = say(.filesRefused(id: id, kind: .known(.failed), message: "A read starts at 0 or later and takes 0 bytes or more."), for: id, last: true)
            return
        }
        let answer = switch walked(path) {
        case let .failure(unread): refused(id, path, unread, .read)
        case let .success(place): read(id, path, at: place, from: offset, length: length)
        }
        if let answer { _ = say(answer, for: id, last: true) }
    }

    /// File `path`, walked to as `place`, read as request `id`, its last frame answered: a name
    /// there that is now a link, or gone, is the file changed meanwhile, never followed.
    func read(_ id: Int32, _ path: FileName, at place: LocalDisk.Place, from offset: Int64, length: Int64) -> Frame? {
        switch place.node.kind {
        case .folder:
            return .filesRefused(id: id, kind: .known(.isFolder), message: "\(shown(path)) is a folder, so it is listed, not read.")
        case .file:
            switch place.reading({ sent(id, path, $0, as: place.node, from: offset, length: min(length, readCap)) }) {
            case let .failure(failure) where failure.loops || failure.notFound: return changed(id, path)
            case let .failure(failure): return refused(id, path, .refused(failure), .read)
            case let .success(last): return last
            }
        case .link, .other:
            return .filesRefused(id: id, kind: .known(.notAFile), message: "\(shown(path)) is not a file (a pipe, a socket or a device), so Sail does not read it.")
        }
    }

    /// The bytes of open `file`, looked at as `node`, sent but for the last frame, which is answered;
    /// nil once the read is cancelled.
    func sent(_ id: Int32, _ path: FileName, _ file: some LocalDisk.Readable, as node: LocalDisk.Node, from offset: Int64, length: Int64) -> Frame? {
        let changed = self.changed(id, path)
        let before = file.node
        guard before.isSame(as: node), before.kind == .file else { return changed }
        let expected = max(0, min(length, before.size - offset))
        var hash = SHA256(), total: Int64 = 0, held: [UInt8] = []
        repeat {
            if !held.isEmpty, !say(.filesData(id: id, version: before.version, bytes: held, eof: false, whole: false, digest: ""), for: id, last: false) { return nil }
            switch file.bytes(at: offset + total, count: Int(min(Int64(Self.chunk), expected - total))) {
            case let .failure(failure): return refused(id, path, .refused(failure), .read)
            case let .success(bytes): held = bytes
            }
            hash.update(held)
            total += Int64(held.count)
        } while !held.isEmpty && total < expected
        guard total == expected, file.node.version == before.version else { return changed }
        let eof = offset + expected >= before.size
        let digest = hash.finalize().map { String(format: "%02x", $0) }.joined()
        return .filesData(id: id, version: before.version, bytes: held, eof: eof, whole: offset == 0 && eof, digest: digest)
    }

    private func changed(_ id: Int32, _ path: FileName) -> Frame {
        .filesRefused(id: id, kind: .known(.changed), message: "\(shown(path)) changed while it was read; read it again.")
    }

    /// Request `id` on `path` refused for `unread`, in words a person reads: Open Settings is
    /// offered, by the refusal's kind, only where this Mac's privacy keeps Sail out.
    private func refused(_ id: Int32, _ path: FileName, _ unread: Unread, _ asked: Asked) -> Frame {
        func refused(_ kind: FileRefusal, _ words: String) -> Frame {
            .filesRefused(id: id, kind: .known(kind), message: words)
        }
        switch unread {
        case .outside: return refused(.outsideHome, "\(shown(path)) is outside \(name), so Sail does not go there.")
        case let .refused(failure) where failure.loops: return refused(.loop, "\(shown(path)) leads back to itself.")
        case let .refused(failure) where failure.notPermitted: return refused(failure.privacy ? .notPermitted : .failed, LocalWords.mayNotRead(LocalWorkspaces.asked(about: path.shown, home: home)))
        case let .refused(failure) where failure.notFound: return refused(.notFound, "No \(asked == .list ? "folder" : "file") at \(shown(path)).")
        case .refused: return refused(.failed, "Sail could not \(asked == .list ? "list" : "read") \(shown(path)).")
        }
    }

    /// One beat at a time until closed: the watch looked at on the lister, and each fourth beat a
    /// tick. A look that does not return holds this watch alone, never a thread of the shared pool.
    private func watch() async {
        var beats = 0
        while !Task.isCancelled {
            do { try await sleep(Self.beat) } catch { return }
            beats += 1
            await withCheckedContinuation { looked in
                lister.async { [self] in
                    look()
                    looked.resume()
                }
            }
            if beats % Self.beatsPerTick == 0 { sink.yield(.frame(.filesTick)) }
        }
    }

    /// The folder admitted again once it can be read, while it was refused; else every path watched
    /// whose version moved, named at once.
    private func look() {
        dispatchPrecondition(condition: .onQueue(lister))
        let (refused, watched) = state.withLock { ($0.folderRefused, $0.watched) }
        let root = opened()
        if refused {
            guard case let .success(root) = root, case .success = root.entries(limit: 0) else { return }
            state.withLock { $0.folderRefused = false }
            sink.yield(.admitted)
            return
        }
        let now = versions(of: Array(watched.keys), in: root)
        let moved = state.withLock { state in
            now.compactMap { path, version -> FileName? in
                guard let held = state.watched[path], held != version else { return nil }
                state.watched[path] = version
                return path
            }
        }
        guard !moved.isEmpty else { return }
        sink.yield(.frame(.filesChanged(paths: moved.sorted { $0.bytes.lexicographicallyPrecedes($1.bytes) })))
    }

    /// What each of `paths` leads to inside the workspace's folder, open as `root`, now, as a watch
    /// set holds it: empty while nothing is there, or while it leads out of the folder. The paths
    /// are walked in the order of their names, each from the deepest place already walked to on
    /// its way, so a folder is looked at and opened once a beat however many paths lie under it,
    /// and no more are held open than one path is deep.
    private func versions(of paths: [FileName], in root: Result<LocalDisk.Place, Unread>) -> [(FileName, String)] {
        guard case let .success(root) = root else { return paths.map { ($0, "") } }
        var walked: [(path: FileName, place: LocalDisk.Place)] = [(folder, root)]
        return paths.sorted { $0.bytes.lexicographicallyPrecedes($1.bytes) }.map { path in
            while walked.count > 1, !path.isUnder(walked[walked.count - 1].path) {
                walked.removeLast()
            }
            var (reached, at) = walked[walked.count - 1]
            for step in path.bytes.dropFirst(reached.bytes.count).split(separator: 0x2F) {
                guard case let .success(next)? = at.walked(Array(step)) else { return (path, "") }
                reached = reached.appending(FileName(Array(step)))
                walked.append((reached, next))
                at = next
            }
            return (path, at.node.version)
        }
    }

    private static func entry(_ name: [UInt8], _ own: LocalDisk.Node, _ target: LocalDisk.Leads?) -> FileEntry {
        let leads: FileKind = switch target {
        case nil: .none
        case let .to(node)?: kind(node.kind)
        case let .refused(failure)?: failure.loops ? .loop : failure.notFound ? .missing : .other
        case .outside?: .other
        }
        return FileEntry(name: FileName(name), kind: .known(kind(own.kind)), target: .known(leads), size: own.size, mtimeNanos: own.modifiedNanos, mode: own.mode)
    }

    private static func kind(_ kind: LocalDisk.Node.Kind) -> FileKind {
        switch kind {
        case .folder: .folder
        case .file: .file
        case .link: .link
        case .other: .other
        }
    }

    /// The id of a request that changes a file, or asks git what changed.
    private static func changing(_ frame: Frame) -> Int32? {
        switch frame {
        case let .filesWrite(id, _, _, _, _), let .filesCreate(id, _, _), let .filesMove(id, _, _), let .filesRemove(id, _), let .filesDiff(id, _), let .filesChanges(id):
            id
        default:
            nil
        }
    }

    /// `path` as a person reads it, under the home as `~`.
    private func shown(_ path: FileName) -> String {
        LocalWorkspaces.shown(path.shown, home: home)
    }
}
