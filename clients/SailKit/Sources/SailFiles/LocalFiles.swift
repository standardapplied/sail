#if LOCAL_HOST
import Foundation
import SailAPI
import SailTerminal
import SailTerminalWire
import Synchronization

/// A local workspace's files, read straight from this Mac's disk, in the frames a runner's host
/// answers: a folder listed when the tree asks for it and a file read when the pane opens it, each
/// off the main thread, so a large folder costs what it holds and no more; the folders shown and the
/// file open watched, their versions looked at four times a second, a change named and a tick said
/// each second. A file or a folder is made, saved, renamed, moved and deleted by the runner's rules,
/// in its words: never over a name there, a save never over a newer version than its base, by a
/// temporary beside the file and one rename, so no reader sees half a file; a delete is for good,
/// as the runner's. The tree learns of each by the watch, as of a change made in a terminal.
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
/// source's own queues, and written on ``writer``, never on the shared pool of Swift's tasks, so a
/// disk that hangs holds only its own source, and the writes.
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
    /// Where every local workspace's writes are made, one at a time in the order asked, as the
    /// runner's host serialises a workspace's: two of Sail's own never both win, though two
    /// workspaces may hold one file (Home, and a folder in it).
    static let writer = DispatchQueue(label: "sh.standardapplied.sail.files.local.write")
    /// How old a save's temporary is before a later save in its folder removes it, as the runner's
    /// (`FileScripts.Place.CONTAINERS`' patience): far past any save, so only one left by an app that ended
    /// mid-save goes.
    static let staleSeconds: Int64 = 120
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
        /// The saves whose bytes are arriving, by request.
        var saves: [Int32: Save] = [:]
    }

    /// A save asked: where, on what base, and the bytes come so far of its size.
    struct Save: Sendable {
        let path: FileName
        let base: String
        let size: Int64
        var bytes: [UInt8] = []
    }

    /// Why a path is not read: it leads out of the workspace's folder, or the disk refused.
    private enum Unread: Error {
        case outside
        case refused(LocalDisk.Failure)
    }

    /// A write's answer before it acts: its refusal.
    private struct Refusal: Error {
        let answer: Frame
    }

    /// What a request asked of a path, as its refusal says it.
    private enum Asked: String {
        case list, read, save, change

        var writes: Bool {
            self == .save || self == .change
        }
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

    /// Whether `path` is its folder or lies in it: what it reads, and nothing else.
    private func reaches(_ path: FileName) -> Bool {
        path == folder || path.isUnder(folder)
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

    /// Takes what the tree and the pane ask: a listing, a stat or a read answered from the disk, a
    /// write made on it, the watch set replaced, a request ended; what git says changed is refused.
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
                    state.watched = Dictionary(paths.filter { reaches($0.path) }.map { ($0.path, $0.version) }) { first, _ in first }
                }
            case let .filesCancel(id), let .putCancel(id):
                state.withLock { state in
                    state.underWay.remove(id)
                    state.saves[id] = nil
                }
            case let .filesWrite(id, path, base, seen, size):
                write(id, path, base: base, seen: seen, size: size)
            case let .putChunk(id, offset, bytes):
                chunk(id, at: offset, bytes)
            case let .putEnd(id, sha256):
                end(id, sha256)
            case let .filesCreate(id, path, folder):
                writing(id) { [self] in create(id, path, folder: folder) }
            case let .filesMove(id, from, to):
                writing(id) { [self] in move(id, from, to) }
            case let .filesRemove(id, path):
                writing(id) { [self] in remove(id, path) }
            case let .filesChanges(id), let .filesDiff(id, _):
                sink.yield(.frame(.filesRefused(id: id, kind: .known(.failed), message: LocalWords.noChanges)))
            default:
                break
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
            sink.yield(.frame(Self.underWay(id)))
            return
        }
        queue.async(execute: answer)
    }

    /// Write `id` taken, as ``asked(_:on:_:)`` takes a request, and made in its turn.
    private func writing(_ id: Int32, _ write: @escaping @Sendable () -> Frame) {
        guard state.withLock({ $0.underWay.insert(id).inserted }) else {
            sink.yield(.frame(Self.underWay(id)))
            return
        }
        inTurn(id, write)
    }

    /// Write `id` made on ``writer`` once the writes asked before it are, and answered; one
    /// cancelled before its turn is never made, as the runner's host drops one still waiting.
    private func inTurn(_ id: Int32, _ write: @escaping @Sendable () -> Frame) {
        Self.writer.async { [self] in
            guard state.withLock({ $0.underWay.contains(id) }) else { return }
            _ = say(write(), for: id, last: true)
        }
    }

    private static func underWay(_ id: Int32) -> Frame {
        .filesRefused(id: id, kind: .known(.failed), message: "Request \(id) is under way already, so this one was not started.")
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
        guard reaches(path) else { return .failure(.outside) }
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
            let shown = entries.filter { !LocalDisk.isTemporary($0.name) }.map { Self.entry($0.name, $0.node, $0.target) }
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
        let name = Self.lastName(path)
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
        if let refusal = notAFile(id, path, place.node.kind) { return refusal }
        switch place.reading({ sent(id, path, $0, as: place.node, from: offset, length: min(length, readCap)) }) {
        case let .failure(failure) where failure.loops || failure.notFound: return changed(id, path)
        case let .failure(failure): return refused(id, path, .refused(failure), .read)
        case let .success(last): return last
        }
    }

    /// Why `path`, which is of `kind`, is neither read nor saved over: nil for a file.
    private func notAFile(_ id: Int32, _ path: FileName, _ kind: LocalDisk.Node.Kind) -> Frame? {
        switch kind {
        case .file: nil
        case .folder: refused(id, .isFolder, "\(shown(path)) is a folder, so it is listed, not read.")
        case .link, .other: refused(id, .notAFile, "\(shown(path)) is not a file (a pipe, a socket or a device), so Sail does not read it.")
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
        return .filesData(id: id, version: before.version, bytes: held, eof: eof, whole: offset == 0 && eof, digest: Self.hex(hash.finalize()))
    }

    private func changed(_ id: Int32, _ path: FileName) -> Frame {
        .filesRefused(id: id, kind: .known(.changed), message: "\(shown(path)) changed while it was read; read it again.")
    }

    /// Request `id` on `path` refused for `unread`, in words a person reads, the runner's for the
    /// same refusal with the path as this Mac shows it: Open Settings is offered, by the
    /// refusal's kind, only where this Mac's privacy keeps Sail out of a folder listed or read; a
    /// write refused by a permission is `not_permitted`, as the runner's.
    private func refused(_ id: Int32, _ path: FileName, _ unread: Unread, _ asked: Asked) -> Frame {
        switch unread {
        case .outside: return refused(id, .outsideHome, "\(shown(path)) is outside \(name), so Sail does not go there.")
        case let .refused(failure) where failure.loops: return refused(id, .loop, "\(shown(path)) leads back to itself.")
        case let .refused(failure) where failure.notPermitted:
            return asked.writes ? mayNotChange(id, path) : refused(id, failure.privacy ? .notPermitted : .failed, LocalWords.mayNotRead(LocalWorkspaces.asked(about: path.shown, home: home)))
        case let .refused(failure) where failure.notFound: return refused(id, .notFound, "No \(asked == .list ? "folder" : "file") at \(shown(path)).")
        case let .refused(failure) where failure.code == EEXIST || failure.code == ENOTEMPTY: return exists(id, path)
        case .refused: return refused(id, .failed, "Sail could not \(asked.rawValue) \(shown(path))\(asked.writes ? "; nothing was changed" : "").")
        }
    }

    private func refused(_ id: Int32, _ kind: FileRefusal, _ words: String) -> Frame {
        .filesRefused(id: id, kind: .known(kind), message: words)
    }

    /// A write on `path` refused by this Mac's privacy or by the permissions of what is there.
    private func mayNotChange(_ id: Int32, _ path: FileName) -> Frame {
        refused(id, .notPermitted, LocalWords.mayNotChange(LocalWorkspaces.asked(about: path.shown, home: home)))
    }

    // MARK: Writes, by the runner's rules

    /// Save `id` of `size` bytes as `path` on `base`, its bytes to follow: refused at once, as the
    /// runner's host refuses it, when its size is less than nothing, its base is neither a whole
    /// read's digest nor absent, the version it read at holds a NUL, it is larger than a whole read
    /// may be, or it would make a name Sail does not make.
    private func write(_ id: Int32, _ path: FileName, base: String, seen: String, size: Int64) {
        let why: Frame? = if size < 0 {
            refused(id, .failed, "A save carries 0 bytes or more.")
        } else if base != OpenFile.absent, !Self.isDigest(base) {
            refused(id, .failed, "A save names the content it was based on: the SHA-256 of a whole read, in lowercase hex, or \(OpenFile.absent).")
        } else if seen.contains("\u{0}") {
            refused(id, .failed, "A save names the version it read its base at, which holds no NUL.")
        } else if size > readCap {
            refused(id, .tooLarge, "\(shown(path)) is over the \(OpenFile.amount(readCap)) Sail reads or saves whole, so it was not saved.")
        } else if base == OpenFile.absent, !Self.makes(path) {
            unsafe(id, path)
        } else {
            nil
        }
        if let why {
            sink.yield(.frame(why))
            return
        }
        let taken = state.withLock { state in
            guard state.underWay.insert(id).inserted else { return false }
            state.saves[id] = Save(path: path, base: base, size: size)
            return true
        }
        if !taken { sink.yield(.frame(Self.underWay(id))) }
    }

    /// The next bytes of save `id`, each acknowledged as the runner's host acknowledges them; bytes
    /// out of order or past its size end it unsaved. Bytes of a save not under way are dropped.
    private func chunk(_ id: Int32, at offset: Int64, _ bytes: [UInt8]) {
        let taken = state.withLock { state -> (path: FileName, received: Int64?)? in
            guard let (path, held, size) = state.saves[id].map({ ($0.path, Int64($0.bytes.count), $0.size) }) else { return nil }
            guard offset == held, held + Int64(bytes.count) <= size else {
                state.saves[id] = nil
                return (path, nil)
            }
            state.saves[id]?.bytes += bytes
            return (path, held + Int64(bytes.count))
        }
        guard let taken else { return }
        guard let received = taken.received else {
            _ = say(unsaved(id, taken.path, "its bytes did not arrive in order and within its size"), for: id, last: true)
            return
        }
        sink.yield(.frame(.putAck(id: id, received: received)))
    }

    /// Save `id`'s bytes are all sent, with their SHA-256: made on the disk, on ``writer``, once
    /// all its bytes are held.
    private func end(_ id: Int32, _ sha256: [UInt8]) {
        guard let save = state.withLock({ $0.saves.removeValue(forKey: id) }) else { return }
        guard Int64(save.bytes.count) == save.size else {
            _ = say(unsaved(id, save.path, "it ended before its size, or twice"), for: id, last: true)
            return
        }
        inTurn(id) { [self] in saved(id, save, sha256: sha256) }
    }

    /// `save`, whose bytes the client hashed as `sha256`, as request `id`: written only when they
    /// are the bytes sent, as a new name on no base, else over the file at its base.
    func saved(_ id: Int32, _ save: Save, sha256: [UInt8]) -> Frame {
        var hash = SHA256()
        hash.update(save.bytes)
        let digest = hash.finalize()
        guard digest == sha256 else { return refused(id, .failed, "\(shown(save.path)) was not saved: the bytes Sail received are not the bytes sent.") }
        return save.base == OpenFile.absent ? made(id, save, digest: Self.hex(digest)) : replaced(id, save, digest: Self.hex(digest), hashing: contentDigest)
    }

    /// A save on no base: its bytes made whole in a temporary beside the name, then moved to the
    /// name in one call that never takes a name there, a link that leads nowhere included.
    private func made(_ id: Int32, _ save: Save, digest: String) -> Frame {
        let spot: LocalDisk.Spot, temporary: LocalDisk.Spot
        switch self.spot(id, save.path, .save).flatMap({ found in self.temporary(id, save, beside: found, replacing: false).map { (found, $0) } }) {
        case let .failure(refusal): return refusal.answer
        case let .success(found): (spot, temporary) = found
        }
        if case let .failure(failure) = temporary.move(to: spot) {
            temporary.discard()
            return refused(id, save.path, .refused(failure), .save)
        }
        spot.synced()
        return written(id, digest, spot)
    }

    /// A save on a base: written over the file `path` leads to (a link inside the folder followed,
    /// and kept), keeping its mode (and on a Mac what else it carries), by its temporary renamed
    /// over it in one call, only while the whole file's digest, by `hashing`, is the base, it may
    /// still be written, and nothing changed it while it was hashed, as the runner's looks again
    /// just before its rename. A file gone, before or while it is hashed, is a conflict with
    /// nothing, and one made a link meanwhile a conflict; one that is no file, too large to have a
    /// whole read, that Sail may not write, or whose mode Sail cannot take, is refused.
    func replaced(_ id: Int32, _ save: Save, digest: String, hashing: (LocalDisk.Place) -> Result<String, LocalDisk.Failure>) -> Frame {
        if let refusal = outside(id, save.path, .save) { return refusal }
        let place: LocalDisk.Place
        switch walked(save.path) {
        case let .failure(.refused(failure)) where failure.notFound: return .filesConflict(id: id, digest: OpenFile.absent)
        case let .failure(unread): return refused(id, save.path, unread, .save)
        case let .success(found): place = found
        }
        if let refusal = notAFile(id, save.path, place.node.kind) { return refusal }
        let spot = place.spot
        guard spot.writable else { return mayNotChange(id, save.path) }
        guard place.node.size <= readCap else { return refused(id, .tooLarge, "\(shown(save.path)) is over the \(OpenFile.amount(readCap)) Sail reads or saves whole, so it was not saved.") }
        let temporary: LocalDisk.Spot
        switch self.temporary(id, save, beside: spot, replacing: true) {
        case let .failure(refusal): return refusal.answer
        case let .success(made): temporary = made
        }
        func unmade(_ answer: Frame) -> Frame {
            temporary.discard()
            return answer
        }
        let hashed = try? spot.node.get().version
        switch hashing(place) {
        case let .failure(failure): return unmade(refused(id, save.path, .refused(failure), .save))
        case let .success(found) where found != save.base: return unmade(.filesConflict(id: id, digest: found))
        case .success: break
        }
        if case let .failure(gone) = spot.node, gone.notFound { return unmade(.filesConflict(id: id, digest: OpenFile.absent)) }
        guard spot.writable else { return unmade(mayNotChange(id, save.path)) }
        let kept = temporary.keeping(spot)
        if case let .failure(failure) = kept, !failure.loops { return unmade(refused(id, save.path, .refused(failure), .save)) }
        guard case .success = kept, (try? spot.node.get().version) == hashed else { return unmade(.filesConflict(id: id, digest: (try? hashing(place).get()) ?? OpenFile.absent)) }
        if case let .failure(failure) = temporary.move(over: spot) { return unmade(refused(id, save.path, .refused(failure), .save)) }
        spot.synced()
        return written(id, digest, spot)
    }

    /// `save`'s bytes made whole in a temporary beside `spot`, its owner's alone while it is
    /// `replacing` a file, once the folder's stale temporaries are swept; or the refusal.
    private func temporary(_ id: Int32, _ save: Save, beside spot: LocalDisk.Spot, replacing: Bool) -> Result<LocalDisk.Spot, Refusal> {
        spot.sweep(olderThan: Self.staleSeconds)
        return spot.temporary(holding: save.bytes, replacing: replacing).mapError { Refusal(answer: unwritten(id, save.path, size: save.size, $0, free: spot.free)) }
    }

    /// The SHA-256 of the whole file at `place`, as a save compares it.
    func contentDigest(of place: LocalDisk.Place) -> Result<String, LocalDisk.Failure> {
        place.reading { file -> Result<String, LocalDisk.Failure> in
            var hash = SHA256(), offset: Int64 = 0
            while true {
                switch file.bytes(at: offset, count: Self.chunk) {
                case let .failure(failure): return .failure(failure)
                case let .success(bytes) where bytes.isEmpty: return .success(Self.hex(hash.finalize()))
                case let .success(bytes):
                    hash.update(bytes)
                    offset += Int64(bytes.count)
                }
            }
        }.flatMap { $0 }
    }

    /// Request `id`'s new file or folder at `path`, made in one call that never takes a name there.
    func create(_ id: Int32, _ path: FileName, folder: Bool) -> Frame {
        guard Self.makes(path) else { return unsafe(id, path) }
        switch spot(id, path, .change) {
        case let .failure(refusal): return refusal.answer
        case let .success(spot):
            if case let .failure(failure) = spot.make(folder: folder) { return refused(id, path, .refused(failure), .change) }
            spot.synced()
            return .filesDone(id: id)
        }
    }

    /// Request `id`'s move of `from` to `to`, a link as itself, in one call that never replaces a
    /// name there, never into itself and never to another disk; a name moved onto this same file
    /// in another case, on a disk that holds the two as one, is renamed.
    func move(_ id: Int32, _ from: FileName, _ to: FileName) -> Frame {
        guard Self.makes(to) else { return unsafe(id, to) }
        let source: LocalDisk.Spot, target: LocalDisk.Spot
        switch spot(id, from, .change) {
        case let .failure(refusal): return refusal.answer
        case let .success(found): source = found
        }
        switch spot(id, to, .change) {
        case let .failure(refusal): return refusal.answer
        case let .success(found): target = found
        }
        guard case let .success(moving) = source.node else { return refused(id, .notFound, "No file at \(shown(from)).") }
        var moved = source.move(to: target)
        if case let .failure(failure) = moved, failure.code == EEXIST, Self.isRecased(moving, source, target) { moved = source.move(over: target) }
        if case let .failure(failure) = moved { return unmoved(id, from, to, failure) }
        source.synced()
        target.synced()
        return .filesDone(id: id)
    }

    /// Move `id` of `from` to `to` refused by the disk for `failure`, as the runner's says it: into
    /// itself is a name Sail does not make, another disk is never moved to. A disk that cannot
    /// rename without replacing a name there is said, never made to by a look first, as a name
    /// taken between the look and the rename would be replaced.
    func unmoved(_ id: Int32, _ from: FileName, _ to: FileName, _ failure: LocalDisk.Failure) -> Frame {
        switch failure.code {
        case EXDEV: refused(id, .failed, "\(shown(from)) is on another disk than \(shown(to)) would be, so Sail does not move it; nothing was changed.")
        case EINVAL: unsafe(id, from)
        case ENOTSUP: refused(id, .failed, "This disk cannot rename without replacing, so Sail does not rename or move here.")
        case EEXIST, ENOTEMPTY: exists(id, to)
        default: refused(id, from, .refused(failure), .change)
        }
    }

    /// Whether `target`, where `source` (which is `node`) was to move, is that same file by a name
    /// in the same folder that differs only in case or form, which the folder does not list as
    /// spelled: a disk that holds the two as one, not two names of one file.
    private static func isRecased(_ node: LocalDisk.Node, _ source: LocalDisk.Spot, _ target: LocalDisk.Spot) -> Bool {
        guard case let .success(there) = target.node, there.isSame(as: node), source.isBeside(target), source.name != target.name, target.isUnlisted else { return false }
        return String(decoding: source.name, as: UTF8.self).caseInsensitiveCompare(String(decoding: target.name, as: UTF8.self)) == .orderedSame
    }

    /// Request `id`'s removal of `path`, for good: a link as itself, a folder with all it holds on
    /// its own disk; whatever is left is said.
    func remove(_ id: Int32, _ path: FileName) -> Frame {
        switch spot(id, path, .change) {
        case let .failure(refusal): return refusal.answer
        case let .success(spot):
            guard case .success = spot.node else { return refused(id, .notFound, "No file at \(shown(path)).") }
            spot.remove()
            guard case .failure = spot.node else { return refused(id, .partlyRemoved, "Some of \(path.leaf.shown) could not be deleted.") }
            spot.synced()
            return .filesDone(id: id)
        }
    }

    /// Where write `id` on `path` acts: its last name in its folder, walked to inside the
    /// workspace's folder and held open; or why not, as the runner's host refuses a path before
    /// any script and its scripts refuse the folder (`resolve_parent`).
    private func spot(_ id: Int32, _ path: FileName, _ asked: Asked) -> Result<LocalDisk.Spot, Refusal> {
        if let refusal = outside(id, path, asked) { return .failure(Refusal(answer: refusal)) }
        let name = Self.lastName(path)
        switch walked(path.holder ?? folder) {
        case let .failure(unread): return .failure(Refusal(answer: refused(id, path, unread, asked)))
        case let .success(place):
            guard let spot = place.spot(name) else { return .failure(Refusal(answer: refused(id, .notAFolder, "\(shown(path)) is not a folder, so it has nothing to list."))) }
            return .success(spot)
        }
    }

    /// Why a write may not act on `path` before the disk is looked at: the workspace's own folder
    /// is never changed, and a path not under it or not plainly spelled (an empty, `.` or `..`
    /// name, a NUL) is outside it, as the runner's host refuses one; nil for one it may.
    private func outside(_ id: Int32, _ path: FileName, _ asked: Asked) -> Frame? {
        if path == folder { return mayNotChange(id, path) }
        let names = path.bytes.dropFirst(folder.slashed.count).split(separator: 0x2F, omittingEmptySubsequences: false)
        guard path.isUnder(folder), !path.bytes.contains(0), names.allSatisfy({ !$0.isEmpty && !$0.elementsEqual([0x2E]) && !$0.elementsEqual([0x2E, 0x2E]) }) else {
            return refused(id, path, .outside, asked)
        }
        return nil
    }

    /// Whether the last name of `path` is one Sail makes, as the runner's host judges it
    /// (`FilesConnection.makes`): UTF-8 with no control character, and not a save's temporary.
    static func makes(_ path: FileName) -> Bool {
        let leaf = path.leaf.bytes
        guard let text = String(validating: leaf, as: UTF8.self) else { return false }
        return !text.unicodeScalars.contains { $0.value < 0x20 || (0x7F ... 0x9F).contains($0.value) } && !LocalDisk.isTemporary(leaf)
    }

    /// The last name of `path` as it is spelled, after its last `/`: all of it when it has none.
    private static func lastName(_ path: FileName) -> [UInt8] {
        Array(path.bytes.reversed().prefix { $0 != 0x2F }.reversed())
    }

    private static func isDigest(_ text: String) -> Bool {
        text.utf8.count == 64 && text.utf8.allSatisfy { (0x30 ... 0x39).contains($0) || (0x61 ... 0x66).contains($0) }
    }

    private static func hex(_ digest: [UInt8]) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    private func written(_ id: Int32, _ digest: String, _ spot: LocalDisk.Spot) -> Frame {
        .filesWritten(id: id, digest: digest, version: (try? spot.node.get().version) ?? OpenFile.absent)
    }

    private func unsaved(_ id: Int32, _ path: FileName, _ why: String) -> Frame {
        refused(id, .failed, "\(shown(path)) was not saved: \(why); nothing was changed.")
    }

    private func unsafe(_ id: Int32, _ path: FileName) -> Frame {
        refused(id, .unsafe, "Sail does not make \(shown(path)): a name it makes is UTF-8 with no control character, and a folder never moves into itself.")
    }

    private func exists(_ id: Int32, _ path: FileName) -> Frame {
        refused(id, .exists, "\(path.leaf.shown) is already there.")
    }

    /// Save `id` of `size` bytes as `path` refused for `failure` as its temporary was written, its
    /// folder's disk holding `free` bytes: a full disk says the bytes free only when they are fewer
    /// than the save needs, as the runner's.
    func unwritten(_ id: Int32, _ path: FileName, size: Int64, _ failure: LocalDisk.Failure, free: Int64) -> Frame {
        guard failure.code == ENOSPC || failure.code == EDQUOT else { return refused(id, path, .refused(failure), .save) }
        let full = free < size ? "\(name)'s disk has \(free) bytes free and the save needs \(size)" : "\(name)'s disk or its quota is full"
        return refused(id, .noSpace, "\(shown(path)) was not saved: \(full); nothing was changed.")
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

    /// `path` as a person reads it, under the home as `~`.
    private func shown(_ path: FileName) -> String {
        LocalWorkspaces.shown(path.shown, home: home)
    }
}
#endif
