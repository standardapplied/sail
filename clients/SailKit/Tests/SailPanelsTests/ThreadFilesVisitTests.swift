import Foundation
import SailAPI
import SailFiles
import SailPanels
import SailTerminalWire
import Synchronization
import Testing

/// A visit to a thread's files over a fake door (WIRE.md 4k): one ticket and one connection for the visit; Changed from the host's
/// changes answer; a folder listed while shown and let go after; a file read whole into a file of the app's own; Find over what is
/// listed and a bounded walk; a dropped connection said once with Try again; a stopped computer opened again once it runs.
@MainActor
@Suite struct ThreadFilesVisitTests {
    private static let root = "/home/dev/workspace"

    @Test func aVisitAsksOneTicketAndListsWhatChangedUnderTheComputersFolder() async throws {
        let (visit, door, files) = Self.visit()
        visit.start()
        #expect(await Support.until { visit.connection == .open })
        #expect(door.opened == 1)
        #expect(await Support.until { if case .listed = visit.changes { true } else { false } })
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
        #expect(await Support.until { visit.items(in: FileName(Self.root)) != nil })
        let docs = FileName(Self.root + "/docs")
        visit.show(folder: docs)
        #expect(await Support.until { visit.items(in: docs) != nil })
        #expect(visit.items(in: docs)?.map(\.kind) == [.folder, .file])
        visit.hide(folder: docs)
        #expect(visit.items(in: docs) == nil)
        #expect(files.sent.contains { if case let .filesWatch(paths) = $0 { !paths.contains { $0.path == docs } } else { false } })
    }

    @Test func aTextFileIsReadWholeAndNotTextIsSaidWithItsSize() async throws {
        let (visit, _, _) = Self.visit()
        visit.start()
        #expect(await Support.until { visit.connection == .open && visit.items(in: FileName(Self.root)) != nil })
        let text = visit.read(FileName(Self.root + "/README.md"))
        #expect(await Support.until { if case .text = text.state { true } else { false } })
        let file = try #require(text.file)
        #expect(try String(contentsOf: file, encoding: .utf8) == "# Northwind\n")
        #expect(file.lastPathComponent == "README.md", "Share names it as the computer does")
        let binary = visit.read(FileName(Self.root + "/logo.bin"))
        #expect(await Support.until { binary.file != nil })
        #expect(binary.state == .notText("logo.bin isn’t text · 4 bytes", try #require(binary.file)))
        let missing = visit.read(FileName(Self.root + "/gone.md"))
        #expect(await Support.until { missing.state == .refused("gone.md is not there.") })
        visit.close()
        #expect(!FileManager.default.fileExists(atPath: file.path), "a visit's files go with it")
    }

    @Test func findMatchesEveryWordOverABoundedWalkLeavingOutWhatBuildsLeave() async throws {
        let (visit, _, files) = Self.visit()
        visit.start()
        #expect(await Support.until { visit.connection == .open && visit.items(in: FileName(Self.root)) != nil })
        let found = await visit.find("north pric")
        #expect(found.map(\.relative) == ["docs/northwind/pricing.md"])
        let listedModules = files.sent.contains { if case let .filesList(_, path) = $0 { path.shown.contains("node_modules") } else { false } }
        #expect(!listedModules, "the walk never enters what a dependency install leaves")
        let capped = await visit.find("m", cap: 2)
        #expect(capped.count == 2)
        #expect(await visit.find("   ").isEmpty)
    }

    @Test func theAtListFindsFilesByTheirPathUnderTheWorkspaceMarkedWhereTheyChangedAndNoFolder() async throws {
        let (visit, _, _) = Self.visit()
        visit.start()
        #expect(await Support.until { if case .listed = visit.changes { true } else { false } })
        let found = await visit.findReferences("north", cap: 20)
        #expect(found == [ReferenceFile(path: "docs/northwind/pricing.md", changed: true), ReferenceFile(path: "docs/northwind/renewal-note.md", changed: true)])
        #expect(await visit.findReferences("guide", cap: 20) == [ReferenceFile(path: "docs/guide.md")])
    }

    @Test func aDroppedConnectionIsSaidOnceAndTryAgainAsksAgain() async throws {
        let (visit, _, files) = Self.visit()
        visit.start()
        #expect(await Support.until { visit.connection == .open })
        files.say(.phase(.unreachable("The runner did not answer.")))
        #expect(await Support.until { visit.connection == .lost("The runner did not answer.") })
        visit.tryAgain()
        #expect(files.reconnects == 1)
    }

    @Test func aComputerStoppedUnderTheVisitIsOpenedAgainOnceItRuns() async throws {
        let (visit, door, files) = Self.visit()
        visit.start()
        #expect(await Support.until { visit.connection == .open })
        files.say(.phase(.stopped("This thread's computer is stopped: start it to open its files.")))
        #expect(await Support.until { if case .stopped = visit.connection { true } else { false } })
        visit.told(ChannelThread.Computer(kind: .known(.workspace), state: .known(.starting)))
        #expect(door.opened == 1, "nothing is asked of a computer that does not run")
        visit.told(ChannelThread.Computer(kind: .known(.workspace), state: .known(.running)))
        #expect(await Support.until { door.opened == 2 && visit.connection == .open })
        #expect(files.closed && !door.files.closed, "the stopped connection is let go and a new one opened")
    }

    @Test func aTicketTheServerRefusedIsSaidInItsWords() async throws {
        let refusal = Refusal(code: .known(.forbidden), message: "Only this thread's owner opens its files. Ask them, or start a thread of your own.")
        let door = FakeDoor(files: FakeFiles(), refusal: .refused(refusal))
        let visit = ThreadFilesVisit(thread: "t1", door: door, clock: { 0 })
        visit.start()
        #expect(await Support.until { visit.connection == .refused(refusal.message) })
    }

    @Test func closingEndsTheConnection() async throws {
        let (visit, _, files) = Self.visit()
        visit.start()
        #expect(await Support.until { visit.connection == .open })
        visit.close()
        #expect(files.closed)
    }

    private static func visit() -> (ThreadFilesVisit, FakeDoor, FakeFiles) {
        let files = FakeFiles()
        let door = FakeDoor(files: files)
        return (ThreadFilesVisit(thread: "t1", door: door, clock: { 0 }), door, files)
    }
}

@MainActor
private final class FakeDoor: ThreadFilesDoor {
    /// The source the latest open answered: each open answers a new one, as a new connection is.
    private(set) var files: FakeFiles
    let refusal: SailError?
    private(set) var opened = 0

    init(files: FakeFiles, refusal: SailError? = nil) {
        self.files = files
        self.refusal = refusal
    }

    func open(thread _: String) async throws(SailError) -> (place: ThreadPlace, source: any FilesSource) {
        opened += 1
        if let refusal { throw refusal }
        if opened > 1 { files = FakeFiles() }
        return (ThreadPlace(project: "acme", workspace: "t-00000001"), files)
    }

    func told(_: ChannelThread.Computer?, thread _: String) -> Bool {
        false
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
