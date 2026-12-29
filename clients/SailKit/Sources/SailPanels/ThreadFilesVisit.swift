import Foundation
import Observation
import SailAPI
import SailChat
import SailFiles
import SailSession
import SailTerminal
import SailTerminalWire

/// What reaches a thread's files, asked by the thread alone: its files connection (WIRE.md 4k), the place its ticket names and the
/// source its frames come from; and the server's find of its workspace's files (4zr W5). The live one asks one `files:ticket` and
/// reaches the runner's door with the thread's tickets, and asks the server for a find (``LiveThreadFilesDoor``); a test's or a demo's
/// answers from what it holds.
@MainActor
public protocol ThreadFilesDoor: AnyObject {
    func open(thread: String) async throws(SailError) -> (place: ThreadPlace, source: any FilesSource)
    /// Thread `thread`'s workspace files whose path holds every one of `words`, closest first, changed ones first, at most `limit`.
    func documents(thread: String, matching words: String, limit: Int) async throws(SailError) -> ThreadDocuments
    /// The store tells thread `thread`'s sandbox as it holds it now: answers whether it newly runs with no ask waiting for it.
    func told(_ computer: ChannelThread.Computer?, thread: String) -> Bool
    /// The visit to thread `thread`'s files closed: what the door kept for it goes.
    func closed(thread: String)
}

/// A thread's files reached through the runner's door, as the Mac reaches them: its first ticket asked once, every one after it (a
/// reconnect's) through the thread's tickets, which wait for its sandbox to run (``ThreadTickets``, ``ComputerWatch``). Tickets are
/// credentials: none is written anywhere.
@MainActor
public final class LiveThreadFilesDoor: ThreadFilesDoor {
    private let current: @MainActor @Sendable () -> (handle: String, client: SailClient)?
    private var watches: [String: ComputerWatch] = [:]

    /// `current` is who is signed in now and the API as them, nil when no one is.
    public init(current: @escaping @MainActor @Sendable () -> (handle: String, client: SailClient)?) {
        self.current = current
    }

    public func open(thread: String) async throws(SailError) -> (place: ThreadPlace, source: any FilesSource) {
        guard let reached = current() else { throw .signIn(.signedOut) }
        let answer = try await reached.client.send(.threadFilesTicket(thread))
        guard !Task.isCancelled else { throw .unsendable(Self.letGo) }
        let watch = watches[thread] ?? ComputerWatch(current: { false })
        watches[thread] = watch
        let tickets = ThreadTickets(thread: thread, handle: reached.handle, first: answer.terminal, files: true, watch: watch, current: current)
        let source = FilesSession(project: answer.place.project, workspace: answer.place.workspace, door: .runner(tickets))
        return (answer.place, source)
    }

    public func documents(thread: String, matching words: String, limit: Int) async throws(SailError) -> ThreadDocuments {
        guard let reached = current() else { throw .signIn(.signedOut) }
        return try await reached.client.send(.documents(thread: thread, matching: words, limit: limit))
    }

    public func told(_ computer: ChannelThread.Computer?, thread: String) -> Bool {
        watches[thread]?.tell(computer) ?? false
    }

    public func closed(thread: String) {
        watches[thread] = nil
    }

    /// Why an open ended before it was made: the visit let it go (no one sees it).
    static let letGo = "The visit let go of its files."
}

/// One visit to a thread's files (WIRE.md 4k, section 5): one connection, opened once and shared by every page of the visit (the files
/// page, the folders pushed over it, a file's reader), closed when the person leaves, opened again on their return and after the app
/// comes back. It holds, read-only:
///
/// - **Changed**: what differs from `HEAD` in each of the sandbox's repositories, as the host's changes answer says it (paths, how
///   each changed), asked at each admission and when asked again.
/// - **The tree**, a folder at a time (``FileTree``): a folder is listed and watched while a page shows it, and let go after.
/// - **A file**, read whole up to ``FileRead/limit`` into a file of the app's own for the reader and Share (``FileRead``).
/// - **Find**: the files under the sandbox's folder whose paths hold typed words, as the server finds them (``find(_:cap:)``), with
///   or without the connection.
///
/// A dropped connection is tried again by the session's own waits; past them it says so once, with Try again, never a spinner for ever.
/// A refusal is said in the host's or the server's words.
@MainActor @Observable
public final class ThreadFilesVisit {
    /// Where the connection stands, as the pages say it.
    public enum Connection: Equatable, Sendable {
        case opening
        case open
        /// Lost, and being tried again: why.
        case reconnecting(String)
        /// Tried for its patience and stopped, or the ticket could not be had: why; ``tryAgain()`` asks again.
        case lost(String)
        /// The sandbox stopped under it: the page says the sandbox's state and offers Start.
        case stopped(String)
        /// Refused for good in the host's or the server's words: who may read it, a sign-in, the sandbox gone.
        case refused(String)
    }

    /// What the sandbox's repositories hold that differs from `HEAD`.
    public enum Changes: Equatable, Sendable {
        case reading
        /// Each changed path, the newest answer's, and whether a repository's list was cut; `failures` git's words for a repository
        /// it could not read.
        case listed([ChangedFile], cut: Bool, failures: [String])
        case failed(String)
    }

    public let thread: String
    public private(set) var connection = Connection.opening
    public private(set) var changes = Changes.reading
    /// Where the thread's sandbox is, once its ticket said it.
    public private(set) var place: ThreadPlace?
    public private(set) var tree: FileTree

    @ObservationIgnored private let door: any ThreadFilesDoor
    @ObservationIgnored private let clock: @MainActor () -> Double
    @ObservationIgnored private var source: (any FilesSource)?
    @ObservationIgnored private var opening: Task<Void, Never>?
    @ObservationIgnored private var listening: Task<Void, Never>?
    /// Which open is the current one: every ``start()`` and every end counts one, so an open that answers after it was ended (the
    /// app left the front and came back, or Try again began another) is told apart, and its connection closed unheard.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var closed = false
    @ObservationIgnored private var admitted = false
    /// The changes ask under way and what of its answer has come.
    @ObservationIgnored private var changesAsked: Int32?
    @ObservationIgnored private var changesHeard: [FileChangeList] = []
    /// The pulls waiting for the changes ask under way to end (``changesRefreshed()``).
    @ObservationIgnored private var changesPulls: [CheckedContinuation<Void, Never>] = []
    @ObservationIgnored private var nextChanges: Int32 = ThreadFilesVisit.changesIDs
    /// The reads under way, by their ids, and the next id a read takes.
    @ObservationIgnored private var reads: [Int32: FileRead] = [:]
    @ObservationIgnored private var nextRead: Int32 = ThreadFilesVisit.readIDs
    /// Reads asked while the connection opens, sent once it is admitted.
    @ObservationIgnored private var unsent: [Frame] = []
    @ObservationIgnored private var folderViews: [FileName: Int] = [:]

    /// Request ids, apart from the tree's (which count from 1): changes, reads.
    static let changesIDs: Int32 = 1 << 27, readIDs: Int32 = 1 << 29

    /// `clock` is the caller's seconds, which the tree's liveness is counted in.
    public init(thread: String, door: any ThreadFilesDoor, clock: @escaping @MainActor () -> Double = { ProcessInfo.processInfo.systemUptime }) {
        self.thread = thread
        self.door = door
        self.clock = clock
        tree = FileTree(openedAt: clock())
    }

    /// The sandbox's own folder, the tree's root: what Changed and Find say paths under.
    public var root: FileName {
        tree.root
    }

    // MARK: The connection

    /// Asks the thread for its files' ticket and opens the connection: once, until it is closed or ended; ``tryAgain()`` after.
    public func start() {
        guard !closed, opening == nil, source == nil else { return }
        connection = .opening
        generation += 1
        let asked = generation
        opening = Task { [weak self, door, thread] in
            let made: Result<(place: ThreadPlace, source: any FilesSource), SailError>
            do throws(SailError) {
                made = .success(try await door.open(thread: thread))
            } catch {
                made = .failure(error)
            }
            guard let self else {
                if case let .success(opened) = made { opened.source.close() }
                return
            }
            self.opened(made, asked: asked)
        }
    }

    /// What open `asked` answered: the current open's is the visit's connection, or its failure; a superseded one's connection is
    /// closed, and nothing of the visit is touched.
    private func opened(_ made: Result<(place: ThreadPlace, source: any FilesSource), SailError>, asked: Int) {
        guard asked == generation, !closed else {
            if case let .success(opened) = made { opened.source.close() }
            return
        }
        opening = nil
        switch made {
        case let .success(opened):
            place = opened.place
            source = opened.source
            let events = opened.source.events
            listening = Task { [weak self] in
                for await event in events {
                    guard let self, self.generation == asked else { return }
                    self.heard(event)
                }
            }
            opened.source.start()
        case let .failure(error):
            connection = Self.connection(failing: error)
            let why = Self.words(failing: error)
            for read in reads.values { read.ended(why) }
            reads = [:]
            unsent = []
        }
    }

    /// A refused or failed open in the server's words, or the failure's own.
    public static func words(failing error: SailError) -> String {
        ChatWords.refusal(error) ?? error.description
    }

    /// Where a ticket the server refused leaves the connection: a sandbox that does not run (stopped, starting, failed, none, gone)
    /// is the page's state to say, with Start; one the person may not read, or a sign-in ended, is refused for good; anything else
    /// (the server out of reach) is lost, with Try again.
    static func connection(failing error: SailError) -> Connection {
        let said = words(failing: error)
        switch error {
        case let .refused(refusal):
            switch refusal.code {
            case .known(.workspaceStopped), .known(.conflict): return .stopped(said)
            case .known(.forbidden), .known(.notFound), .known(.readOnlyCredential): return .refused(said)
            default: return .lost(said)
            }
        case .signIn, .newerThanThisApp: return .refused(said)
        default: return .lost(said)
        }
    }

    /// Asks again what failed: a connection that stopped trying, or one never opened.
    public func tryAgain() {
        guard !closed else { return }
        if let source {
            switch connection {
            case .stopped, .refused:
                end()
                start()
            default:
                source.reconnectNow()
            }
        } else {
            start()
        }
    }

    /// The store tells the thread's sandbox as it holds it now: a connection the stop ended, or one waiting, begins again once it runs.
    public func told(_ computer: ChannelThread.Computer?) {
        let woken = door.told(computer, thread: thread)
        guard computer?.state == .known(.running) else { return }
        switch connection {
        case .stopped, .lost: tryAgain()
        case .opening, .open, .reconnecting, .refused: if woken { source?.reconnectNow() }
        }
    }

    /// The app left the front: the connection ends, as iOS would end it, what is held kept to be shown again.
    public func suspend() {
        end()
        connection = .opening
    }

    /// The app came back: the connection opens again, every folder shown listed again at its admission.
    public func resume() {
        guard !closed, source == nil else { return }
        start()
    }

    /// Ends the visit for good: its connection closed, every read and walk let go, the files its reads made removed.
    public func close() {
        closed = true
        end()
        for read in reads.values { read.ended(nil) }
        reads = [:]
        FileRead.removeFiles(of: thread)
        door.closed(thread: thread)
    }

    private func end() {
        generation += 1
        opening?.cancel()
        opening = nil
        listening?.cancel()
        listening = nil
        source?.close()
        source = nil
        admitted = false
        tree.disconnected()
        changesAsked = nil
        changesHeard = []
        changesSettled()
        for read in reads.values { read.ended(FileReadWords.lost) }
        reads = [:]
        unsent = []
    }

    private func heard(_ event: FilesSession.Event) {
        switch event {
        case let .phase(phase): said(phase)
        case .admitted:
            admitted = true
            send(tree.admitted())
            askChanges()
            send(unsent)
            unsent = []
        case let .frame(frame): take(frame)
        }
    }

    private func said(_ phase: FilesSession.Phase) {
        switch phase {
        case .connecting: if connection != .open { connection = .opening }
        case .connected: connection = .open
        case let .reconnecting(why): disconnected(.reconnecting(why))
        case let .unreachable(why): disconnected(.lost(why))
        case let .stopped(why): disconnected(.stopped(why))
        case let .gone(why): disconnected(.refused(why))
        case let .refused(lines): disconnected(.refused(lines.joined(separator: " ")))
        case let .limited(why): disconnected(.lost(why))
        }
    }

    private func disconnected(_ now: Connection) {
        connection = now
        admitted = false
        tree.disconnected()
        changesAsked = nil
        changesHeard = []
        changesSettled()
        for read in reads.values { read.ended(FileReadWords.lost) }
        reads = [:]
        unsent = []
    }

    private func send(_ frames: [Frame]) {
        guard !frames.isEmpty else { return }
        source?.send(frames)
    }

    private func take(_ frame: Frame) {
        switch frame {
        case let .filesChangeList(list): heardChanges(list)
        case let .filesData(id, _, bytes, eof, _, digest):
            reads[id]?.arrived(bytes, last: !digest.isEmpty, eof: eof)
            if reads[id]?.isOver == true { reads[id] = nil }
        case let .filesRefused(id, _, message):
            if id == changesAsked {
                changesAsked = nil
                changes = .failed(message)
                changesSettled()
            } else if let read = reads.removeValue(forKey: id) {
                read.refused(message)
            } else {
                toTree(frame)
            }
        default:
            toTree(frame)
        }
    }

    private func toTree(_ frame: Frame) {
        send(tree.receive(frame, at: clock()))
    }

    // MARK: Changed

    /// Asks the host again what differs from `HEAD`: once at a time, while the connection is admitted.
    public func refreshChanges() {
        askChanges()
    }

    private func askChanges() {
        guard admitted, changesAsked == nil else { return }
        nextChanges += 1
        changesAsked = nextChanges
        changesHeard = []
        send([.filesChanges(id: nextChanges)])
    }

    private func heardChanges(_ list: FileChangeList) {
        guard list.id == changesAsked else { return }
        changesHeard.append(list)
        guard !list.more else { return }
        changesAsked = nil
        changes = ChangedFile.listed(changesHeard, under: tree.root, home: tree.home)
        changesHeard = []
        changesSettled()
    }

    /// Pull to refresh on what changed: asks the host again (``refreshChanges()``) and returns once the ask under way has ended:
    /// its list heard whole, refused, or let go as the connection dropped, was ended or the visit closed. At once where nothing
    /// is asked (the connection is not admitted).
    public func changesRefreshed() async {
        askChanges()
        guard changesAsked != nil else { return }
        await withCheckedContinuation { changesPulls.append($0) }
    }

    /// No changes ask is under way any more: every pull that waited for it returns, once.
    private func changesSettled() {
        let waiting = changesPulls
        changesPulls = []
        for pull in waiting { pull.resume() }
    }

    // MARK: Folders

    /// A page shows folder `path`: it is listed, and watched while any page shows it.
    public func show(folder path: FileName) {
        folderViews[path, default: 0] += 1
        guard path != tree.root else { return }
        send(tree.expand(path))
    }

    /// A page showing folder `path` went: once none does, it is let go, and no longer watched.
    public func hide(folder path: FileName) {
        let views = (folderViews[path] ?? 1) - 1
        folderViews[path] = views > 0 ? views : nil
        guard views <= 0, path != tree.root else { return }
        send(tree.collapse(path))
    }

    /// Folder `path`'s entries as last listed, folders first; nil until its listing comes.
    public func items(in path: FileName) -> [FileItem]? {
        tree.folders[path].map { folder in folder.entries.map { FileItem(entry: $0, in: path) } }
    }

    /// Why folder `path` could not be listed, in the host's words.
    public func refusal(of path: FileName) -> String? {
        tree.refusals[path]?.words
    }

    /// Whether folder `path` holds more than the host lists.
    public func cut(_ path: FileName) -> Bool {
        tree.folders[path]?.truncated ?? false
    }

    // MARK: A file

    /// Reads file `path` whole, up to ``FileRead/limit``: its bytes kept in a file of the app's own while the visit lasts.
    public func read(_ path: FileName) -> FileRead {
        let read = FileRead(path: path, thread: thread)
        guard source != nil || opening != nil else {
            read.ended(FileReadWords.notConnected)
            return read
        }
        nextRead += 1
        reads[nextRead] = read
        let frame = Frame.filesRead(id: nextRead, path: path, offset: 0, length: FileRead.limit + 1)
        if admitted { send([frame]) } else { unsent.append(frame) }
        return read
    }

    /// Lets go of `read`: its read, if still under way, is cancelled.
    public func letGo(_ read: FileRead) {
        guard let id = reads.first(where: { $0.value === read })?.key else { return }
        reads[id] = nil
        send([.filesCancel(id: id)])
    }

    // MARK: Find

    /// The files under the sandbox's folder whose path holds every typed word, as the server finds them (WIRE.md 4zr W5): changed
    /// files first, then a name that begins with the first word, then one that holds them all, then the shorter path; at most `cap`,
    /// and whether more matched than it lists; the words cut to the wire's longest (``ThreadDocuments/findable(_:)``). Asked of the
    /// server alone, so it finds while the connection opens or is lost; the server's refusal (the sandbox not running, the person not
    /// its owner) is thrown in its words.
    public func find(_ typed: String, cap: Int = 20) async throws(SailError) -> FoundFiles {
        let words = ThreadDocuments.findable(typed.split(whereSeparator: \.isWhitespace).joined(separator: " "))
        guard !words.isEmpty, cap > 0 else { return FoundFiles(files: [], more: false) }
        let found = try await door.documents(thread: thread, matching: words, limit: cap)
        let root = tree.root
        let files = found.documents.compactMap { (document: ThreadDocument) -> FoundFile? in FoundFile(document: document, under: root) }
        return FoundFiles(files: files, more: found.truncated)
    }
}

/// An entry of a folder as a page lists it.
public struct FileItem: Equatable, Identifiable, Sendable {
    public enum Kind: Equatable, Sendable {
        case folder, file, other, brokenLink
    }

    public let path: FileName
    public let name: String
    public let kind: Kind
    public let size: Int64

    public var id: String {
        path.key
    }

    public init(entry: FileEntry, in folder: FileName) {
        path = folder.appending(entry.name)
        name = entry.name.shown
        size = entry.size
        let kind = entry.kind == .known(.link) ? entry.target : entry.kind
        switch kind {
        case .known(.folder): self.kind = .folder
        case .known(.file): self.kind = .file
        case .known(.missing), .known(.loop): self.kind = .brokenLink
        default: self.kind = .other
        }
    }

    /// Whether `entry` is a folder, or a link to one.
    static func isFolder(_ entry: FileEntry) -> Bool {
        entry.kind == .known(.folder) || (entry.kind == .known(.link) && entry.target == .known(.folder))
    }
}

/// A path that differs from `HEAD`, as Changed lists it: its name, the folder it is in under the sandbox's folder (never cut in the
/// middle of a name: the page cuts a folder from its head), the mark that says how, and those words to VoiceOver.
public struct ChangedFile: Equatable, Identifiable, Sendable {
    public let path: FileName
    public let name: String
    /// The folder holding it under the sandbox's folder, "" at its top; under the home ("~/notes") for one outside it.
    public let folder: String
    public let state: Open<ChangeState>
    /// One letter: M, A, D, R, U (untracked), C (conflicted).
    public let mark: String
    public let said: String

    public var id: String {
        path.key
    }

    /// Whether it can be opened: a deleted file is no longer there to read.
    public var opens: Bool {
        state != .known(.deleted)
    }

    public init(path: FileName, state: Open<ChangeState>, under root: FileName, home: String) {
        self.path = path
        self.state = state
        name = path.leaf.shown
        folder = ChangedFile.folder(of: path, under: root, home: home)
        (mark, said) = ChangedFile.mark(state)
    }

    /// Every repository's answer as one list, by folder then name; a repository's failure said in git's words.
    static func listed(_ answers: [FileChangeList], under root: FileName, home: String) -> ThreadFilesVisit.Changes {
        var files: [ChangedFile] = []
        var cut = false
        var failures: [String] = []
        for answer in answers {
            if !answer.failure.isEmpty { failures.append(answer.failure) }
            if answer.truncated { cut = true }
            for change in answer.entries { files.append(ChangedFile(path: change.path, state: change.state, under: root, home: home)) }
        }
        files.sort { ($0.folder, $0.name) < ($1.folder, $1.name) }
        return .listed(files, cut: cut, failures: failures)
    }

    static func folder(of path: FileName, under root: FileName, home: String) -> String {
        guard let holder = path.holder else { return "" }
        if holder == root { return "" }
        let top = root.slashed
        if holder.isUnder(root) { return String(decoding: holder.bytes.dropFirst(top.count), as: UTF8.self) }
        let shown = holder.shown
        if shown == home { return "~" }
        return shown.hasPrefix(home + "/") ? "~" + shown.dropFirst(home.count) : shown
    }

    static func mark(_ state: Open<ChangeState>) -> (String, String) {
        switch state {
        case .known(.modified): ("M", "Modified")
        case .known(.added): ("A", "Added")
        case .known(.deleted): ("D", "Deleted")
        case .known(.renamed): ("R", "Renamed")
        case .known(.untracked): ("U", "Untracked")
        case .known(.conflicted): ("C", "Conflicted")
        case .unknown: ("·", "Changed")
        }
    }
}

/// What Find found: the files, closest first, and whether more matched than the server lists.
public struct FoundFiles: Equatable, Sendable {
    public let files: [FoundFile]
    public let more: Bool

    public init(files: [FoundFile], more: Bool) {
        self.files = files
        self.more = more
    }
}

/// A file Find found: its name, the folder holding it under the sandbox's folder, and whether it differs from the last commit.
public struct FoundFile: Equatable, Identifiable, Sendable {
    public let path: FileName
    public let name: String
    public let folder: String
    public let changed: Bool

    public var id: String {
        path.key
    }

    /// The path under the sandbox's folder: "docs/northwind/pricing.md".
    public var relative: String {
        folder.isEmpty ? name : folder + "/" + name
    }

    /// The server's `document`, its path under the sandbox's folder `root`; none for a path that is not one under it (empty, or
    /// climbing out with `..`).
    init?(document: ThreadDocument, under root: FileName) {
        let parts = document.path.split(separator: "/", omittingEmptySubsequences: false)
        guard !document.path.isEmpty, !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }), let leaf = parts.last else { return nil }
        path = parts.reduce(root) { (folder: FileName, part: Substring) -> FileName in folder.appending(FileName(String(part))) }
        name = String(leaf)
        folder = parts.dropLast().joined(separator: "/")
        changed = document.changed
    }
}

/// One file read whole for the reader, its bytes kept in a file of the app's own (named as the file is, so Share names it so) while
/// the visit lasts: reading, then text, an image, or bytes that are neither (said with their size, Share offered); too large to read
/// here, refused in the host's words, or cut off with the connection.
@MainActor @Observable
public final class FileRead {
    public enum State: Equatable, Sendable {
        /// `read` bytes have come.
        case reading(read: Int64)
        case text(URL)
        case image(URL)
        /// Not text and no image: the words saying so, and the file to share.
        case notText(String, URL)
        case tooLarge(String)
        case refused(String)
        /// The read ended before its last byte: why.
        case ended(String)
    }

    /// The most a file read here holds, the one read's own bound.
    public static let limit: Int64 = OpenFile.limit

    public let path: FileName
    public let name: String
    public private(set) var state = State.reading(read: 0)
    @ObservationIgnored private let thread: String
    @ObservationIgnored private var bytes: [UInt8] = []

    init(path: FileName, thread: String) {
        self.path = path
        self.thread = thread
        name = path.leaf.shown
    }

    /// The bytes the reader and Share hold, once read.
    public var file: URL? {
        switch state {
        case let .text(file), let .image(file), let .notText(_, file): file
        case .reading, .tooLarge, .refused, .ended: nil
        }
    }

    var isOver: Bool {
        if case .reading = state { false } else { true }
    }

    func arrived(_ more: [UInt8], last: Bool, eof _: Bool) {
        guard case .reading = state else { return }
        bytes += more
        guard Int64(bytes.count) <= Self.limit else {
            bytes = []
            state = .tooLarge(FileReadWords.tooLarge(name))
            return
        }
        guard last else {
            state = .reading(read: Int64(bytes.count))
            return
        }
        finished()
    }

    private func finished() {
        guard let file = keep(bytes) else {
            state = .ended(FileReadWords.notKept)
            return
        }
        let size = Int64(bytes.count)
        if ImageKind.of(bytes) != nil {
            state = .image(file)
        } else if Self.isText(bytes) {
            state = .text(file)
        } else {
            state = .notText(FileReadWords.notText(name, OpenFile.amount(size)), file)
        }
        bytes = []
    }

    func refused(_ message: String) {
        guard case .reading = state else { return }
        bytes = []
        state = .refused(message)
    }

    func ended(_ why: String?) {
        guard case .reading = state else { return }
        bytes = []
        state = .ended(why ?? FileReadWords.lost)
    }

    /// Whether `bytes` read as text: UTF-8 with no NUL in what decides it.
    static func isText(_ bytes: [UInt8]) -> Bool {
        let head = bytes.prefix(OpenFile.decidedBy)
        guard !head.contains(0) else { return false }
        return String(validating: bytes, as: UTF8.self) != nil
    }

    /// The folder every thread's reads keep their files in, each thread's in one of its own, under the app's own temporary folder.
    public static let root = FileManager.default.temporaryDirectory.appendingPathComponent("sail-files", isDirectory: true)

    /// The folder this thread's reads keep their files in.
    static func folder(of thread: String) -> URL {
        root.appendingPathComponent(thread, isDirectory: true)
    }

    /// Removes every file a read of an earlier launch kept (one the system ended with a reader open): called once, at launch, before
    /// any visit reads.
    public static func sweepFiles() {
        try? FileManager.default.removeItem(at: root)
    }

    /// Every file this thread's reads kept, removed.
    static func removeFiles(of thread: String) {
        try? FileManager.default.removeItem(at: folder(of: thread))
    }

    /// How a read's file is written: whole, and on a phone sealed while the device is locked.
    private static var writing: Data.WritingOptions {
        #if os(iOS)
        [.atomic, .completeFileProtection]
        #else
        [.atomic]
        #endif
    }

    private func keep(_ bytes: [UInt8]) -> URL? {
        let held = Self.folder(of: thread).appendingPathComponent(UUID().uuidString, isDirectory: true)
        let named = name.isEmpty || name == "." || name == ".." ? "file" : name.replacingOccurrences(of: "/", with: "-")
        let file = held.appendingPathComponent(named)
        do {
            try FileManager.default.createDirectory(at: held, withIntermediateDirectories: true)
            try Data(bytes).write(to: file, options: Self.writing)
            return file
        } catch {
            return nil
        }
    }
}

/// The words of a file's reader, each once.
public enum FileReadWords {
    public static let lost = "The connection to this thread’s sandbox was lost before the file was read."
    public static let notConnected = "Not connected to this thread’s sandbox."
    public static let notKept = "Sail could not keep this file on the phone."

    public static func tooLarge(_ name: String) -> String {
        "\(name) is too large to read on the phone: over \(OpenFile.amount(OpenFile.limit))."
    }

    public static func notText(_ name: String, _ size: String) -> String {
        "\(name) isn’t text · \(size)"
    }
}
