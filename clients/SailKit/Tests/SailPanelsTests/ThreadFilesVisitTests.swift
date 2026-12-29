import Foundation
import SailAPI
import SailFiles
import SailKitTestSupport
import SailPanels
import SailTerminalWire
import Synchronization
import Testing

/// A visit to a thread's files over a fake door (WIRE.md 4k): one ticket and one connection for the visit; Changed from the host's
/// changes answer; a folder listed while shown and let go after; a file read whole into a file of the app's own; Find asked of the
/// server, as the recorded find answers it; a dropped connection said once with Try again; a stopped computer opened again once it
/// runs.
@MainActor
@Suite struct ThreadFilesVisitTests {
    private static let root = "/home/dev/workspace"

    @Test func aVisitAsksOneTicketAndListsWhatChangedUnderTheComputersFolder() async throws {
        let (visit, door, files) = Self.visit()
        visit.start()
        #expect(await eventually { visit.connection == .open })
        #expect(door.opened == 1)
        #expect(await eventually { if case .listed = visit.changes { true } else { false } })
        guard case let .listed(changed, cut, failures) = visit.changes else { Issue.record("no changes"); return }
        #expect(changed.map(\.name) == ["README.md", "pricing.md", "renewal-note.md", "notes.txt"])
        #expect(changed.map(\.folder) == ["", "docs/northwind", "docs/northwind", "~"])
        #expect(changed.map(\.mark) == ["M", "M", "A", "U"])
        #expect(changed.map(\.said) == ["Modified", "Modified", "Added", "Untracked"])
        #expect(!cut && failures.isEmpty)
        #expect(files.sent.filter(\.isChanges).count == 1)
        #expect(visit.items(in: FileName(Self.root))?.map(\.name) == ["docs", "node_modules", "README.md"], "the root listed at admission, folders first")
    }

    @Test func aFolderIsListedWhileShownAndLetGoAfter() async throws {
        let (visit, _, files) = Self.visit()
        visit.start()
        #expect(await eventually { visit.items(in: FileName(Self.root)) != nil })
        let docs = FileName(Self.root + "/docs")
        visit.show(folder: docs)
        #expect(await eventually { visit.items(in: docs) != nil })
        #expect(visit.items(in: docs)?.map(\.kind) == [.folder, .file])
        visit.hide(folder: docs)
        #expect(visit.items(in: docs) == nil)
        #expect(files.sent.contains { if case let .filesWatch(paths) = $0 { !paths.contains { $0.path == docs } } else { false } })
    }

    @Test func aTextFileIsReadWholeAndNotTextIsSaidWithItsSize() async throws {
        let (visit, _, _) = Self.visit()
        visit.start()
        #expect(await eventually { visit.connection == .open && visit.items(in: FileName(Self.root)) != nil })
        let text = visit.read(FileName(Self.root + "/README.md"))
        #expect(await eventually { if case .text = text.state { true } else { false } })
        let file = try #require(text.file)
        #expect(try String(contentsOf: file, encoding: .utf8) == "# Northwind\n")
        #expect(file.lastPathComponent == "README.md", "Share names it as the computer does")
        let binary = visit.read(FileName(Self.root + "/logo.bin"))
        #expect(await eventually { binary.file != nil })
        #expect(binary.state == .notText("logo.bin isn’t text · 4 bytes", try #require(binary.file)))
        let missing = visit.read(FileName(Self.root + "/gone.md"))
        #expect(await eventually { missing.state == .refused("gone.md is not there.") })
        visit.close()
        #expect(!FileManager.default.fileExists(atPath: file.path), "a visit's files go with it")
    }

    @Test func findAsksTheServerForTheTypedWordsAndNamesEachFileUnderTheComputersFolder() async throws {
        let (visit, door, files) = Self.visit()
        door.found = .success(try Self.recorded("thread-documents-search", .documents(thread: "t1", matching: "app", limit: 2)))
        let found = try await visit.find("  app  ", cap: 2)
        #expect(door.finds.map(\.words) == ["app"] && door.finds.map(\.limit) == [2], "asked once, the words trimmed, before any connection")
        #expect(found.files.map(\.relative) == ["src/App.swift", "docs/app-guide.md"])
        #expect(found.files.map(\.path) == [FileName(Self.root + "/src/App.swift"), FileName(Self.root + "/docs/app-guide.md")])
        #expect(found.files.map(\.changed) == [true, false] && found.more, "the server's order kept, and more matched than it lists")
        #expect(try await visit.find(" \t ").files.isEmpty && door.finds.count == 1, "nothing typed asks nothing")
        #expect(files.sent.isEmpty, "a find walks no folder")
    }

    @Test func aFindsWordsAreCutToTheWiresLongest() async throws {
        let (visit, door, _) = Self.visit()
        door.found = .success(ThreadDocuments(documents: []))
        _ = try await visit.find(String(repeating: "pricing ", count: 40))
        let words = try #require(door.finds.first?.words)
        #expect(words.utf16.count <= ThreadDocuments.longestWords && words.hasPrefix("pricing pricing") && !words.hasSuffix(" "), "q is 200 characters at most (W5)")
    }

    @Test func aFindTheServerRefusedIsThrownInItsWords() async throws {
        let (visit, door, _) = Self.visit()
        door.found = .failure(.refused(Refusal(code: .known(.conflict), message: "This thread's computer is not running.")))
        await #expect(throws: SailError.refused(Refusal(code: .known(.conflict), message: "This thread's computer is not running."))) {
            _ = try await visit.find("pricing")
        }
    }

    @Test func aFoundPathThatIsNoPathUnderTheWorkspaceIsLeftOut() async throws {
        let (visit, door, _) = Self.visit()
        let at = Date(timeIntervalSince1970: 0)
        let documents = ["../etc/passwd", "docs//guide.md", "", "docs/guide.md"].map { (path: String) -> ThreadDocument in
            ThreadDocument(path: path, name: "guide.md", kind: .known(.markdown), sizeBytes: 1, modifiedAt: at)
        }
        door.found = .success(ThreadDocuments(documents: documents))
        #expect(try await visit.find("guide").files.map(\.relative) == ["docs/guide.md"])
    }

    /// A pull asks what changed again and returns as the list is heard whole, as the host refuses it, and as the connection drops
    /// or the visit closes with the ask unanswered; with no connection admitted it asks nothing and returns at once.
    @Test func aPullOfTheChangesEndsAsTheyAreHeardRefusedOrTheConnectionGoes() async throws {
        let (visit, _, files) = Self.visit()
        await visit.changesRefreshed()
        #expect(files.sent.isEmpty, "not admitted: nothing asked, nothing waited for")
        visit.start()
        #expect(await eventually { if case .listed = visit.changes { true } else { false } })
        await visit.changesRefreshed()
        #expect(files.sent.filter(\.isChanges).count == 2, "asked again, and heard")
        files.changes = .refused("Git is not installed here.")
        await visit.changesRefreshed()
        #expect(visit.changes == .failed("Git is not installed here."))
        files.changes = .unanswered
        let dropped = Task { await visit.changesRefreshed() }
        #expect(await eventually { files.sent.filter(\.isChanges).count == 4 })
        files.say(.phase(.unreachable("The runner did not answer.")))
        await dropped.value
        #expect(visit.connection == .lost("The runner did not answer."))
        files.changes = .listed
        files.start()
        #expect(await eventually { if case .listed = visit.changes { files.sent.filter(\.isChanges).count == 5 } else { false } }, "admitted again, it asks by itself")
        files.changes = .unanswered
        let closed = Task { await visit.changesRefreshed() }
        #expect(await eventually { files.sent.filter(\.isChanges).count == 6 })
        visit.close()
        await closed.value
    }

    @Test func aDroppedConnectionIsSaidOnceAndTryAgainAsksAgain() async throws {
        let (visit, _, files) = Self.visit()
        visit.start()
        #expect(await eventually { visit.connection == .open })
        files.say(.phase(.unreachable("The runner did not answer.")))
        #expect(await eventually { visit.connection == .lost("The runner did not answer.") })
        visit.tryAgain()
        #expect(files.reconnects == 1)
    }

    @Test func aComputerStoppedUnderTheVisitIsOpenedAgainOnceItRuns() async throws {
        let (visit, door, files) = Self.visit()
        visit.start()
        #expect(await eventually { visit.connection == .open })
        files.say(.phase(.stopped("This thread's computer is stopped: start it to open its files.")))
        #expect(await eventually { if case .stopped = visit.connection { true } else { false } })
        visit.told(ChannelThread.Computer(kind: .known(.workspace), state: .known(.starting)))
        #expect(door.opened == 1, "nothing is asked of a computer that does not run")
        visit.told(ChannelThread.Computer(kind: .known(.workspace), state: .known(.running)))
        #expect(await eventually { door.opened == 2 && visit.connection == .open })
        #expect(files.closed && !door.files.closed, "the stopped connection is let go and a new one opened")
    }

    @Test func aTicketTheServerRefusedIsSaidInItsWords() async throws {
        let refusal = Refusal(code: .known(.forbidden), message: "Only this thread's owner opens its files. Ask them, or start a thread of your own.")
        let door = FakeDoor(files: FakeFiles(), refusal: .refused(refusal))
        let visit = ThreadFilesVisit(thread: "t1", door: door, clock: { 0 })
        visit.start()
        #expect(await eventually { visit.connection == .refused(refusal.message) })
    }

    @Test func closingEndsTheConnection() async throws {
        let (visit, _, files) = Self.visit()
        visit.start()
        #expect(await eventually { visit.connection == .open })
        visit.close()
        #expect(files.closed)
    }

    /// The app left the front and came back while the ticket was asked: the first open's late failure is not the visit's, and starts
    /// no third open; the second's connection is the visit's.
    @Test func anOpenEndedBeforeItsTicketFailedLeavesTheNextOpenAlone() async throws {
        let (visit, door, _) = Self.visit()
        door.holds = true
        visit.start()
        #expect(await eventually { door.waiting == 1 })
        visit.suspend()
        visit.resume()
        #expect(await eventually { door.waiting == 2 })
        door.answer(with: .failure(.unsendable("cancelled")))
        #expect(await eventually(turns: 20) { visit.connection != .opening } == false, "the ended open's failure says nothing")
        visit.told(ChannelThread.Computer(kind: .known(.workspace), state: .known(.running)))
        visit.tryAgain()
        #expect(await eventually(turns: 20) { door.opened > 2 } == false, "the open under way is not asked again")
        door.answer(with: .success((ThreadPlace(project: "acme", workspace: "t-00000001"), door.files)))
        #expect(await eventually { visit.connection == .open })
    }

    /// Try again on a stopped connection while an earlier ticket had already answered: the earlier connection is closed and never
    /// heard; the visit holds the newer one alone.
    @Test func anOpenEndedAfterItsTicketCameClosesItsConnectionUnheard() async throws {
        let (visit, door, _) = Self.visit()
        door.holds = true
        visit.start()
        #expect(await eventually { door.waiting == 1 })
        let earlier = door.files
        visit.suspend()
        visit.resume()
        #expect(await eventually { door.waiting == 2 })
        let later = door.files
        let place = ThreadPlace(project: "acme", workspace: "t-00000001")
        door.answer(with: .success((place, earlier)))
        #expect(await eventually { earlier.closed })
        door.answer(with: .success((place, later)))
        #expect(await eventually { visit.connection == .open })
        earlier.say(.phase(.unreachable("The earlier runner did not answer.")))
        #expect(await eventually(turns: 20) { visit.connection != .open } == false, "a superseded connection is never heard")
        #expect(!later.closed)
        visit.close()
        #expect(later.closed)
    }

    @Test func aReadAskedWhileTheTicketIsAskedEndsWithTheOpensFailure() async throws {
        let (visit, door, _) = Self.visit()
        door.holds = true
        visit.start()
        #expect(await eventually { door.waiting == 1 })
        let read = visit.read(FileName(Self.root + "/README.md"))
        door.answer(with: .failure(.unreachable("The server did not answer.")))
        #expect(await eventually { if case .lost = visit.connection { true } else { false } })
        guard case let .lost(why) = visit.connection else { Issue.record("not lost"); return }
        #expect(read.state == .ended(why), "a read waiting for the connection ends in its words")
    }

    @Test func closingTellsTheDoorTheVisitIsOver() async throws {
        let (visit, door, _) = Self.visit()
        visit.start()
        #expect(await eventually { visit.connection == .open })
        visit.close()
        #expect(door.closings == ["t1"])
    }

    /// The recorded answer `name` (`wire/`) as the client decodes it with `endpoint`.
    private static func recorded<Response>(_ name: String, _ endpoint: Endpoint<Response>) throws -> Response {
        let exchange = try Goldens.object("wire/\(name).json")
        let response = try #require(exchange["response"] as? [String: Any])
        let body = try JSONSerialization.data(withJSONObject: try #require(response["body"]))
        return try endpoint.decode(HTTPResponse(status: response["status"] as? Int ?? 200, body: body))
    }

    private static func visit() -> (ThreadFilesVisit, FakeDoor, FakeFiles) {
        let files = FakeFiles()
        let door = FakeDoor(files: files)
        return (ThreadFilesVisit(thread: "t1", door: door, clock: { 0 }), door, files)
    }
}

@MainActor
private final class FakeDoor: ThreadFilesDoor {
    typealias Opened = (place: ThreadPlace, source: any FilesSource)

    /// The source the latest open answered: each open answers a new one, as a new connection is.
    private(set) var files: FakeFiles
    let refusal: SailError?
    private(set) var opened = 0
    /// The threads whose visit closed, in order.
    private(set) var closings: [String] = []
    /// Whether an open waits for the test to answer it (``answer(_:with:)``), as a ticket the server is slow to give does.
    var holds = false
    private var held: [CheckedContinuation<Result<Opened, SailError>, Never>] = []

    init(files: FakeFiles, refusal: SailError? = nil) {
        self.files = files
        self.refusal = refusal
    }

    /// How many opens wait for an answer.
    var waiting: Int {
        held.count
    }

    func open(thread _: String) async throws(SailError) -> Opened {
        opened += 1
        if let refusal { throw refusal }
        if opened > 1 { files = FakeFiles() }
        let made: Opened = (ThreadPlace(project: "acme", workspace: "t-00000001"), files)
        guard holds else { return made }
        let answer = await withCheckedContinuation { (wait: CheckedContinuation<Result<Opened, SailError>, Never>) in held.append(wait) }
        return try answer.get()
    }

    /// What a find answers, and each find asked: its words and how many it asked for.
    var found: Result<ThreadDocuments, SailError> = .success(ThreadDocuments(documents: []))
    private(set) var finds: [(words: String, limit: Int)] = []

    func documents(thread _: String, matching words: String, limit: Int) async throws(SailError) -> ThreadDocuments {
        finds.append((words, limit))
        return try found.get()
    }

    /// Answers the oldest open still waiting with `result`.
    func answer(with result: Result<Opened, SailError>) {
        guard !held.isEmpty else { return }
        held.removeFirst().resume(returning: result)
    }

    func told(_: ChannelThread.Computer?, thread _: String) -> Bool {
        false
    }

    func closed(thread: String) {
        closings.append(thread)
    }
}

/// A computer's files as a host answers them: a small tree, one repository's changes, and each file's bytes.
private final class FakeFiles: FilesSource, @unchecked Sendable {
    private static let root = "/home/dev/workspace"
    private static let folders: [String: [(String, FileKind)]] = [
        root: [("README.md", .file), ("docs", .folder), ("node_modules", .folder)],
        root + "/docs": [("northwind", .folder), ("guide.md", .file)],
        root + "/docs/northwind": [("pricing.md", .file), ("renewal-note.md", .file)],
        root + "/node_modules": [("left-pad", .folder)],
    ]
    private static let bytes: [String: [UInt8]] = [root + "/README.md": Array("# Northwind\n".utf8), root + "/logo.bin": [0x00, 0x01, 0x02, 0x03]]

    /// How a changes ask is answered: its list, the host's refusal in `words`, or nothing yet.
    enum ChangesAnswer: Equatable {
        case listed, refused(String), unanswered
    }

    var changes: ChangesAnswer {
        get { answering.withLock { $0 } }
        set { answering.withLock { $0 = newValue } }
    }

    private let answering = Mutex(ChangesAnswer.listed)
    private let state = Mutex<(sent: [Frame], reconnects: Int, closed: Bool)>(([], 0, false))
    let events: AsyncStream<FilesSession.Event>
    private let sink: AsyncStream<FilesSession.Event>.Continuation

    init() {
        (events, sink) = AsyncStream.makeStream(of: FilesSession.Event.self)
    }

    var sent: [Frame] { state.withLock { $0.sent } }
    var reconnects: Int { state.withLock { $0.reconnects } }
    var closed: Bool {
        get { state.withLock { $0.closed } }
        set { state.withLock { $0.closed = newValue } }
    }

    func say(_ event: FilesSession.Event) {
        sink.yield(event)
    }

    func start() {
        sink.yield(.phase(.connecting))
        sink.yield(.phase(.connected))
        sink.yield(.admitted)
    }

    func send(_ frames: [Frame]) {
        state.withLock { $0.sent += frames }
        for frame in frames { answer(frame) }
    }

    func reconnectNow() {
        state.withLock { $0.reconnects += 1 }
    }

    func close() {
        state.withLock { $0.closed = true }
    }

    private func answer(_ frame: Frame) {
        switch frame {
        case let .filesList(id, path):
            let entries = (Self.folders[path.shown] ?? []).map { name, kind in
                FileEntry(name: FileName(name), kind: .known(kind), target: .known(.none), size: 10, mtimeNanos: 0, mode: 0o644)
            }
            sink.yield(.frame(.filesListing(FileListing(id: id, version: "v1", entries: FileTree.sorted(entries, onThisMac: false), more: false, truncated: false))))
        case let .filesChanges(id):
            switch changes {
            case .listed: break
            case let .refused(words):
                sink.yield(.frame(.filesRefused(id: id, kind: .known(.notFound), message: words)))
                return
            case .unanswered: return
            }
            let entries = [
                FileChange(path: FileName(Self.root + "/docs/northwind/renewal-note.md"), state: .known(.added), from: FileName("")),
                FileChange(path: FileName(Self.root + "/docs/northwind/pricing.md"), state: .known(.modified), from: FileName("")),
                FileChange(path: FileName(Self.root + "/README.md"), state: .known(.modified), from: FileName("")),
                FileChange(path: FileName("/home/dev/notes.txt"), state: .known(.untracked), from: FileName("")),
            ]
            let list = FileChangeList(id: id, tookMillis: 3, root: FileName(Self.root), branch: "main", entries: entries, ignored: [], truncated: false, more: false)
            sink.yield(.frame(.filesChangeList(list)))
        case let .filesRead(id, path, _, _):
            guard let bytes = Self.bytes[path.shown] else {
                sink.yield(.frame(.filesRefused(id: id, kind: .known(.notFound), message: "\(path.leaf.shown) is not there.")))
                return
            }
            sink.yield(.frame(.filesData(id: id, version: "v1", bytes: bytes, eof: true, whole: true, digest: "d")))
        default:
            break
        }
    }
}

private extension Frame {
    var isChanges: Bool {
        if case .filesChanges = self { true } else { false }
    }
}
