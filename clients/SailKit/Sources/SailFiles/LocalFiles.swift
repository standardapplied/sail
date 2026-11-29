import Foundation
import SailAPI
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

/// A local workspace's files, read straight from this Mac's disk and never written, in the frames a
/// runner's host answers: a folder listed when the tree asks for it, alone and off the main thread,
/// so a large folder costs what it holds and no more; the folders shown watched, their versions
/// looked at four times a second, a change named and a tick said each second.
///
/// Only the workspace's folder is read: a path outside it, or one whose links lead out of it, is
/// refused, as a link that leads nowhere or back to itself is shown and never followed. A folder
/// that is gone, or that this Mac's privacy keeps Sail out of, is refused in words a person
/// reads; while the workspace's own folder is, it is looked at each beat, and the tree is admitted
/// again once it can be read.
public final class LocalFiles: FilesSource {
    /// How many entries of one folder are listed, as the runner's host lists.
    public static let limit = 50_000
    /// How often the folders watched are looked at.
    public static let beat = Duration.milliseconds(250)
    /// How many beats make the tick that says the watch is live.
    public static let beatsPerTick = 4
    /// The folders macOS asks the person about before an app reads them, as a refusal names them.
    public static let guarded = ["Desktop", "Documents", "Downloads"]

    public let folder: FileName
    public let events: AsyncStream<FilesSession.Event>

    private let name: String
    private let home: String
    private let limit: Int
    private let sleep: @Sendable (Duration) async throws -> Void
    private let sink: AsyncStream<FilesSession.Event>.Continuation
    private let lister = DispatchQueue(label: "sh.standardapplied.sail.files.local")
    private let state = Mutex(State())

    private struct State {
        var started = false
        var closed = false
        /// Each path watched, and the version last said of it.
        var watched: [FileName: String] = [:]
        var cancelled: Set<Int32> = []
        /// The workspace's own folder was refused: looked at each beat until it can be read.
        var folderRefused = false
        var watcher: Task<Void, Never>?
    }

    /// The files of `folder`, named `name` on screen ("~/workspace/sail"), `home` the person's
    /// home folder.
    public convenience init(folder: String, named name: String, home: String) {
        self.init(folder: folder, named: name, home: home, limit: Self.limit) { try await Task.sleep(for: $0) }
    }

    package init(folder: String, named name: String, home: String, limit: Int, sleep: @escaping @Sendable (Duration) async throws -> Void) {
        self.folder = FileName(folder)
        self.name = name
        self.home = home
        self.limit = limit
        self.sleep = sleep
        (events, sink) = AsyncStream.makeStream(of: FilesSession.Event.self, bufferingPolicy: .unbounded)
    }

    /// Admitted at once, and watching from now on.
    public func start() {
        let first = state.withLock { state -> Bool in
            guard !state.started, !state.closed else { return false }
            state.started = true
            state.watcher = Task { [weak self] in await self?.watch() }
            return true
        }
        guard first else { return }
        sink.yield(.phase(.connected))
        sink.yield(.admitted)
    }

    /// Takes what the tree asks: a listing answered from the disk, the watch set replaced, a
    /// request ended; anything else a tree may ask, which changes or opens a file, is refused.
    public func send(_ frames: [Frame]) {
        for frame in frames {
            switch frame {
            case let .filesList(id, path):
                lister.async { [weak self] in self?.answer(id, listing: path) }
            case let .filesWatch(paths):
                state.withLock { state in
                    state.watched = Dictionary(paths.filter { $0.path == folder || $0.path.isUnder(folder) }.map { ($0.path, $0.version) }) { first, _ in first }
                }
            case let .filesCancel(id):
                state.withLock { _ = $0.cancelled.insert(id) }
            default:
                if let (id, path) = Self.request(frame) {
                    sink.yield(.frame(.filesRefused(id: id, kind: .known(.failed), message: "Sail only lists \(shown(path)) on this Mac.")))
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

    private func answer(_ id: Int32, listing path: FileName) {
        let cancelled = state.withLock { $0.cancelled.remove(id) != nil || $0.closed }
        guard !cancelled else { return }
        let answer = listing(id, path)
        if path == folder, case .filesRefused = answer { state.withLock { $0.folderRefused = true } }
        sink.yield(.frame(answer))
    }

    /// Folder `path` listed as request `id`, or why not.
    func listing(_ id: Int32, _ path: FileName) -> Frame {
        func refused(_ kind: FileRefusal, _ words: String) -> Frame {
            .filesRefused(id: id, kind: .known(kind), message: words)
        }
        func refused(_ failure: LocalDisk.Failure) -> Frame {
            if failure.loops { return refused(.loop, "\(shown(path)) leads back to itself.") }
            if failure.notPermitted { return refused(.notPermitted, LocalWords.mayNotRead(guardedName(path))) }
            if failure.notFound { return refused(.notFound, "No folder at \(shown(path)).") }
            return refused(.failed, "Sail could not list \(shown(path)).")
        }
        let outside = refused(.outsideHome, "\(shown(path)) is outside \(name), so Sail does not go there.")
        guard path == folder || path.isUnder(folder) else { return outside }
        let resolved = LocalDisk.real(path.bytes).flatMap { real in LocalDisk.node(real, following: true).map { (real, $0) } }
        let (root, real, node): ([UInt8], [UInt8], LocalDisk.Node)
        switch (LocalDisk.real(folder.bytes), resolved) {
        case let (.success(resolvedRoot), .success((resolvedPath, resolvedNode))): (root, real, node) = (resolvedRoot, resolvedPath, resolvedNode)
        case let (.failure(failure), _), let (_, .failure(failure)): return refused(failure)
        }
        guard real == root || FileName(real).isUnder(FileName(root)) else { return outside }
        guard node.kind == .folder else { return refused(.notAFolder, "\(shown(path)) is not a folder.") }
        switch LocalDisk.entries(of: real, limit: limit) {
        case let .failure(failure): return refused(failure)
        case let .success((entries, truncated)):
            return .filesListing(FileListing(id: id, version: node.version, entries: FileTree.sorted(entries.map(Self.entry)), more: false, truncated: truncated))
        }
    }

    /// One beat at a time until closed: the watch looked at, and each fourth beat a tick.
    private func watch() async {
        var beats = 0
        while !Task.isCancelled {
            do { try await sleep(Self.beat) } catch { return }
            beats += 1
            look()
            if beats % Self.beatsPerTick == 0 { sink.yield(.frame(.filesTick)) }
        }
    }

    /// The folder admitted again once it can be read, while it was refused; else every path watched
    /// whose version moved, named at once.
    private func look() {
        let (refused, watched) = state.withLock { ($0.folderRefused, $0.watched) }
        if refused {
            guard case let .success(real) = LocalDisk.real(folder.bytes), case .success = LocalDisk.entries(of: real, limit: 0) else { return }
            state.withLock { $0.folderRefused = false }
            sink.yield(.admitted)
            return
        }
        let now = watched.keys.map { ($0, Self.version(of: $0)) }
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

    /// What `path` leads to now, as a watch set holds it: empty while nothing is there.
    private static func version(of path: FileName) -> String {
        guard case let .success(node) = LocalDisk.node(path.bytes, following: true) else { return "" }
        return node.version
    }

    private static func entry(_ listed: LocalDisk.Entry) -> FileEntry {
        let target: FileKind = switch listed.target {
        case nil: .none
        case let .success(node)?: kind(node.kind)
        case let .failure(failure)?: failure.loops ? .loop : failure.notFound ? .missing : .other
        }
        return FileEntry(
            name: FileName(listed.name), kind: .known(kind(listed.node.kind)), target: .known(target), size: listed.node.size,
            mtimeNanos: listed.node.modifiedNanos, mode: listed.node.mode
        )
    }

    private static func kind(_ kind: LocalDisk.Node.Kind) -> FileKind {
        switch kind {
        case .folder: .folder
        case .file: .file
        case .link: .link
        case .other: .other
        }
    }

    /// The id and path of a request that changes or opens a file.
    private static func request(_ frame: Frame) -> (Int32, FileName)? {
        switch frame {
        case let .filesStat(id, path), let .filesRead(id, path, _, _), let .filesWrite(id, path, _, _, _), let .filesCreate(id, path, _),
             let .filesMove(id, path, _), let .filesRemove(id, path), let .filesDiff(id, path):
            (id, path)
        case let .filesChanges(id):
            (id, "")
        default:
            nil
        }
    }

    /// `path` as a person reads it, under the home as `~`.
    private func shown(_ path: FileName) -> String {
        path.bytes.isEmpty ? name : LocalWorkspaces.shown(path.shown, home: home)
    }

    /// The folder macOS asks the person about when Sail may not read `path`: the guarded folder
    /// of the home holding it, else its own.
    private func guardedName(_ path: FileName) -> String {
        let under = path.shown.hasPrefix(home + "/") ? path.shown.dropFirst(home.count + 1) : ""
        let first = under.split(separator: "/").first.map(String.init)
        return first.flatMap { Self.guarded.contains($0) ? $0 : nil } ?? FileManager.default.displayName(atPath: path.shown)
    }
}
