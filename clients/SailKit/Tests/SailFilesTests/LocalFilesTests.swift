#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif
import Foundation
import SailAPI
@testable import SailFiles
import SailKitTestSupport
import SailTerminal
import SailTerminalWire
import Synchronization
import Testing

/// A local workspace's files, read from this Mac's disk through the tree a workspace's use, in the
/// order the panel drives it: admitted at once; a folder listed only when shown, its entries as
/// the disk holds them, links shown and never followed out of the workspace; a folder that may not
/// be read or is gone said in words, the workspace's own with Open Settings or coming back with
/// its folder; a change named within a beat, a tick each fourth.
@Suite(.timeLimit(.minutes(1))) struct LocalFilesTests {
    /// The watch's beats, given by the test one at a time: no clock runs.
    final class Beats: Sendable {
        private let state = Mutex<(waiting: CheckedContinuation<Void, Never>?, given: Int)>((nil, 0))

        func sleep() async {
            await withCheckedContinuation { waiting in
                let now = state.withLock { state -> Bool in
                    guard state.given == 0 else {
                        state.given -= 1
                        return true
                    }
                    state.waiting = waiting
                    return false
                }
                if now { waiting.resume() }
            }
        }

        func beat() {
            let waiting = state.withLock { state in
                defer { state.waiting = nil }
                if state.waiting == nil { state.given += 1 }
                return state.waiting
            }
            waiting?.resume()
        }
    }

    /// A panel's tree over a source, driven as the panel drives it: each event taken, what the tree
    /// asks sent back, every frame the source sent heard.
    final class Panel {
        var tree: FileTree
        let files: LocalFiles
        let beats = Beats()
        var heard: [Frame] = []
        var admissions = 0
        private var events: AsyncStream<FilesSession.Event>.AsyncIterator
        var now = 0.0

        init(_ folder: String, home: String, limit: Int = LocalFiles.limit) {
            let beats = beats
            files = LocalFiles(folder: folder, named: LocalWorkspaces.shown(folder, home: home), home: home, limit: limit) { _ in await beats.sleep() }
            tree = FileTree(folder: FileName(folder), named: LocalWorkspaces.shown(folder, home: home), home: home)
            events = files.events.makeAsyncIterator()
            files.start()
        }

        deinit {
            files.close()
        }

        /// Takes events until `holds` does.
        func until(_ holds: (Panel) -> Bool) async {
            while !holds(self), let event = await events.next() {
                switch event {
                case .phase: break
                case .admitted:
                    admissions += 1
                    files.send(tree.admitted())
                case let .frame(frame):
                    heard.append(frame)
                    files.send(tree.receive(frame, at: now))
                }
            }
        }

        var names: [String] {
            tree.rows.map { String(repeating: "  ", count: $0.depth) + $0.name }
        }

        func row(_ name: String) -> FileTree.Row? {
            tree.rows.first { $0.name == name }
        }

        func line() -> FilesLine? {
            FilesLine(tree: tree, phase: .connected, workspace: "", at: now, treeHoldsKeys: false) { _ in "" }
        }
    }

    @Test func aFolderIsListedAsTheDiskHoldsItAndOnlyWhenShown() async throws {
        let disk = Scratch()
        let home = disk.folder("home"), sail = disk.folder("home/workspace/sail")
        disk.file("home/workspace/sail/README.md", "# sail")
        disk.file("home/workspace/sail/clients/SailKit/Package.swift")
        disk.folder("home/workspace/sail/docs")
        disk.link("home/workspace/sail/readme", to: "README.md")
        disk.link("home/workspace/sail/docs-link", to: "docs")
        disk.link("home/workspace/sail/nowhere", to: "gone")
        disk.link("home/workspace/sail/self", to: "self")
        #expect(mkfifo(sail + "/pipe", 0o600) == 0)
        let panel = Panel(sail, home: home)
        await panel.until { $0.tree.rootKnown }
        #expect(panel.names == ["clients", "docs", "docs-link", "nowhere", "pipe", "readme", "README.md", "self"], "\(panel.names)")
        #expect(panel.row("docs-link")?.kind == .folder && panel.row("readme")?.kind == .file && panel.row("pipe")?.kind == .other)
        #expect(panel.row("nowhere")?.kind == .brokenLink && panel.row("self")?.kind == .brokenLink)
        let readme = try #require(panel.tree.entry(at: FileName(sail + "/README.md")))
        #expect(readme.size == 6 && readme.mode & 0o400 != 0 && readme.mtimeNanos > 0)
        #expect(panel.heard.filter { if case .filesListing = $0 { true } else { false } }.count == 1, "a folder not shown was listed: \(panel.heard)")
        #expect(panel.tree.watchSet.map(\.path) == [FileName(sail)] && panel.tree.watchSet[0].version != "")
        panel.files.send(panel.tree.open(FileName(sail + "/clients")))
        await panel.until { $0.row("SailKit") != nil }
        #expect(panel.names.prefix(2) == ["clients", "  SailKit"], "\(panel.names)")
        _ = panel.tree.open(FileName(sail + "/nowhere"))
        #expect(panel.names.contains("  This link leads nowhere."))
    }

    @Test func aLargeFolderListsAsManyAsItsLimitAndSaysSo() async {
        let disk = Scratch()
        let home = disk.folder("home"), big = disk.folder("home/big")
        for index in 0 ..< 12 {
            disk.file("home/big/f\(index)")
        }
        let panel = Panel(big, home: home, limit: 10)
        await panel.until { $0.tree.rootKnown }
        #expect(panel.tree.folders[FileName(big)]?.entries.count == 10 && panel.tree.folders[FileName(big)]?.truncated == true)
        #expect(panel.names.last == FileTree.truncatedNote(10))
    }

    @Test func aFolderThatMayNotBeReadIsSaidAndTheWorkspacesOwnOffersSettings() async throws {
        let disk = Scratch()
        let home = disk.folder("home"), sail = disk.folder("home/sail"), secret = disk.folder("home/sail/secret")
        disk.file("home/sail/secret/key")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: secret)
        let panel = Panel(sail, home: home)
        await panel.until { $0.tree.rootKnown }
        panel.files.send(panel.tree.open(FileName(secret)))
        await panel.until { $0.tree.refusals[FileName(secret)] != nil }
        #expect(panel.names == ["secret", "  Sail may not read secret."], "\(panel.names)")
        disk.link("home/sail/key", to: "secret/key")
        panel.files.send([.filesList(id: 90, path: FileName(sail))])
        await panel.until { $0.heard.contains { if case .filesListing(let listing) = $0 { listing.id == 90 } else { false } } }
        let listed = panel.heard.compactMap { frame -> FileListing? in if case let .filesListing(listing) = frame, listing.id == 90 { listing } else { nil } }.first
        #expect(listed?.entries.first { $0.name == "key" }?.target == .known(.other), "a link into a folder that may not be searched was not said as unknown")
        let away = disk.folder("away/papers")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: away)
        #expect(LocalFiles(folder: away, named: away, home: home).listing(1, FileName(away)) == .filesRefused(id: 1, kind: .known(.notPermitted), message: "Sail may not read papers."))
        #expect(panel.line() == nil, "a refused folder inside spoke for the whole tree")

        let papers = disk.folder("home/Documents/papers")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: papers)
        let refused = Panel(papers, home: home)
        await refused.until { $0.tree.rootKnown }
        #expect(refused.line() == FilesLine(words: "Sail may not read Documents.", mark: .bad, action: .openSettings))
        #expect(refused.tree.rows.isEmpty)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: papers)
        disk.file("home/Documents/papers/draft.md")
        refused.beats.beat()
        await refused.until { $0.row("draft.md") != nil }
        #expect(refused.admissions == 2 && refused.line() == nil, "a folder let in again did not come back")
    }

    @Test func aRefusalOnTheRunnerOffersNoSettings() throws {
        var tree = FileTree()
        let id = try #require(FileTreeTests.id(listing: FileTree().root, in: tree.admitted()))
        _ = tree.receive(.filesRefused(id: id, kind: .known(.notPermitted), message: "The workspace's user may not open ~/workspace."), at: 0)
        #expect(FilesLine(tree: tree, phase: .connected, workspace: "dock", at: 0, treeHoldsKeys: false) { _ in "" }
            == FilesLine(words: "The workspace's user may not open ~/workspace.", mark: .bad))
    }

    @Test func aGoneFolderIsSaidAndComesBackWithItsFolder() async throws {
        let disk = Scratch()
        let home = disk.folder("home"), notes = disk.folder("home/notes")
        disk.file("home/notes/todo.md")
        let panel = Panel(notes, home: home)
        await panel.until { $0.tree.rootKnown }
        try FileManager.default.moveItem(atPath: notes, toPath: home + "/moved")
        panel.beats.beat()
        await panel.until { $0.tree.refusals[FileName(notes)] != nil }
        #expect(panel.line() == FilesLine(words: "No folder at ~/notes.", mark: .bad) && panel.tree.rows.isEmpty)
        for _ in 0 ..< LocalFiles.beatsPerTick {
            panel.beats.beat()
        }
        await panel.until { $0.heard.contains(.filesTick) }
        #expect(panel.admissions == 1, "a folder still gone was admitted again")
        try FileManager.default.moveItem(atPath: home + "/moved", toPath: notes)
        panel.beats.beat()
        await panel.until { $0.row("todo.md") != nil }
        #expect(panel.line() == nil)
    }

    @Test func aChangeIsNamedWithinABeatAndATickEachFourth() async throws {
        let disk = Scratch()
        let home = disk.folder("home"), sail = disk.folder("home/sail")
        disk.folder("home/sail/src")
        let panel = Panel(sail, home: home)
        await panel.until { $0.tree.rootKnown }
        panel.files.send(panel.tree.open(FileName(sail + "/src")))
        await panel.until { $0.tree.folders[FileName(sail + "/src")] != nil }
        disk.file("home/sail/src/main.swift")
        disk.file("home/sail/Package.swift")
        panel.beats.beat()
        await panel.until { $0.row("main.swift") != nil && $0.row("Package.swift") != nil }
        let changed = panel.heard.compactMap { frame -> [FileName]? in if case let .filesChanged(paths) = frame { paths } else { nil } }
        #expect(changed == [[FileName(sail), FileName(sail + "/src")]], "\(changed)")
        #expect(!panel.heard.contains(.filesTick))
        for _ in 0 ..< 3 {
            panel.beats.beat()
        }
        await panel.until { $0.heard.contains(.filesTick) }
        #expect(panel.tree.isLive(at: 0))
        #expect(panel.heard.filter { $0 == .filesTick }.count == 1)
    }

    @Test func nothingOutsideTheWorkspacesFolderIsRead() async throws {
        let disk = Scratch()
        let home = disk.folder("home"), sail = disk.folder("home/sail"), elsewhere = disk.folder("elsewhere")
        disk.file("elsewhere/secret")
        disk.link("home/sail/out", to: elsewhere)
        disk.link("home/sail/up", to: "..")
        let panel = Panel(sail, home: home)
        await panel.until { $0.tree.rootKnown }
        #expect(panel.row("out")?.kind == .folder && panel.row("up")?.kind == .folder)
        panel.files.send(panel.tree.open(FileName(sail + "/out")))
        panel.files.send(panel.tree.open(FileName(sail + "/up")))
        await panel.until { $0.tree.refusals.count == 2 }
        #expect(panel.names == ["out", "  ~/sail/out is outside ~/sail, so Sail does not go there.", "up", "  ~/sail/up is outside ~/sail, so Sail does not go there."], "\(panel.names)")
        let direct = panel.files.listing(7, FileName(elsewhere))
        #expect(direct == .filesRefused(id: 7, kind: .known(.outsideHome), message: "\(elsewhere) is outside ~/sail, so Sail does not go there."))
        let around = panel.files.listing(8, FileName(sail + "/../../elsewhere"))
        guard case .filesRefused(8, .known(.outsideHome), _) = around else { Issue.record("\(around)"); return }
    }

    @Test func aPathThatLeadsBackOrIsNoFolderIsRefusedInWords() throws {
        let disk = Scratch()
        let home = disk.folder("home"), sail = disk.folder("home/sail")
        disk.file("home/sail/README.md")
        disk.link("home/sail/loop", to: "loop")
        let files = LocalFiles(folder: sail, named: "~/sail", home: home)
        #expect(files.listing(1, FileName(sail + "/README.md")) == .filesRefused(id: 1, kind: .known(.notAFolder), message: "~/sail/README.md is not a folder."))
        #expect(files.listing(2, FileName(sail + "/loop")) == .filesRefused(id: 2, kind: .known(.loop), message: "~/sail/loop leads back to itself."))
        #expect(files.listing(3, FileName(sail + "/none")) == .filesRefused(id: 3, kind: .known(.notFound), message: "No folder at ~/sail/none."))
        #expect(files.listing(4, FileName(Array(sail.utf8) + [0x2F, 0x61, 0x00])) == .filesRefused(id: 4, kind: .known(.failed), message: "Sail could not list ~/sail/a\u{0}."))
    }

    /// Every frame request `id` was answered with.
    static func answers(_ id: Int32, in heard: [Frame]) -> [Frame] {
        heard.filter { frame in
            switch frame {
            case let .filesListing(listing): listing.id == id
            case let .filesData(answered, _, _, _, _, _), let .filesEntry(answered, _, _), let .filesRefused(answered, _, _): answered == id
            default: false
            }
        }
    }

    /// Whether request `id` has had its last answer.
    static func ended(_ id: Int32, in heard: [Frame]) -> Bool {
        answers(id, in: heard).contains { frame in
            switch frame {
            case let .filesData(_, _, _, _, _, digest): !digest.isEmpty
            default: true
            }
        }
    }

    /// The SHA-256 of `bytes` in hex, as a read's last frame carries it.
    static func digest(_ bytes: [UInt8]) -> String {
        var hash = SHA256()
        hash.update(bytes)
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    @Test func aFileIsReadWholeInFramesItsLastCarryingTheDigestAsTheRunnerReadsIt() async throws {
        let disk = Scratch()
        let home = disk.folder("home"), sail = disk.folder("home/sail")
        let bytes = (0 ..< 2 * LocalFiles.chunk + 5).map { UInt8(truncatingIfNeeded: $0 &* 31) }
        try Data(bytes).write(to: URL(filePath: sail + "/blob.bin"))
        let panel = Panel(sail, home: home)
        await panel.until { $0.tree.rootKnown }
        let path = FileName(sail + "/blob.bin")
        panel.files.send([.filesRead(id: 5, path: path, offset: 0, length: OpenFile.limit + 1), .filesRead(id: 6, path: path, offset: 3, length: 4), .filesRead(id: 7, path: path, offset: Int64(bytes.count), length: 10)])
        await panel.until { panel in [5, 6, 7].allSatisfy { Self.ended($0, in: panel.heard) } }
        let version = try LocalDisk.node(path.bytes, following: true).get().version
        let whole = Self.answers(5, in: panel.heard)
        #expect(whole.count == 3)
        guard case let .filesData(_, lastVersion, _, eof, entire, digest) = whole.last else { Issue.record("\(whole)"); return }
        let sent = whole.flatMap { frame -> [UInt8] in if case let .filesData(_, _, piece, _, _, _) = frame { piece } else { [] } }
        #expect(sent == bytes && lastVersion == version && eof && entire && digest == Self.digest(bytes))
        #expect(whole.dropLast().allSatisfy { if case let .filesData(_, at, piece, false, false, "") = $0 { at == version && piece.count == LocalFiles.chunk } else { false } })
        #expect(Self.answers(6, in: panel.heard) == [.filesData(id: 6, version: version, bytes: Array(bytes[3 ..< 7]), eof: false, whole: false, digest: Self.digest(Array(bytes[3 ..< 7])))])
        #expect(Self.answers(7, in: panel.heard) == [.filesData(id: 7, version: version, bytes: [], eof: true, whole: false, digest: Self.digest([]))])
    }

    /// A file past what a pane shows is read to that bound and no further, never to its end: the
    /// pane says it is too large, as it says of a runner's.
    @Test func aFilePastWhatAPaneShowsIsReadToThatBoundAlone() async throws {
        let disk = Scratch()
        let home = disk.folder("home"), sail = disk.folder("home/sail")
        let large = try FileHandle(forWritingTo: URL(filePath: disk.file("home/sail/large.log")))
        try large.truncate(atOffset: UInt64(LocalFiles.readCap) + 10)
        try large.close()
        let panel = Panel(sail, home: home)
        await panel.until { $0.tree.rootKnown }
        panel.files.send([.filesRead(id: 8, path: FileName(sail + "/large.log"), offset: 0, length: OpenFile.limit + 1)])
        await panel.until { Self.ended(8, in: $0.heard) }
        let read = Self.answers(8, in: panel.heard)
        let total = read.reduce(0) { total, frame in if case let .filesData(_, _, piece, _, _, _) = frame { total + piece.count } else { total } }
        guard case let .filesData(_, _, _, eof, whole, digest) = read.last else { Issue.record("\(read.last as Any)"); return }
        #expect(Int64(total) == LocalFiles.readCap && !eof && !whole && digest.count == 64)
    }

    @Test func aReadOrAStatThatCannotBeAnsweredIsRefusedInWords() async throws {
        let disk = Scratch()
        let home = disk.folder("home"), sail = disk.folder("home/sail"), outside = disk.folder("home/outside")
        disk.file("home/outside/secret", "secret")
        disk.folder("home/sail/docs")
        disk.file("home/sail/shut", "shut")
        disk.link("home/sail/out", to: outside + "/secret")
        disk.link("home/sail/loop", to: "loop")
        #expect(mkfifo(sail + "/pipe", 0o600) == 0)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: sail + "/shut")
        let files = LocalFiles(folder: sail, named: "~/sail", home: home)
        var events = files.events.makeAsyncIterator()
        files.start()
        let asks: [(Int32, String)] = [(1, "/docs"), (2, "/pipe"), (3, "/none"), (4, "/out"), (5, "/../outside/secret"), (6, "/shut"), (7, "/loop"), (8, ""), (13, "/" + String(repeating: "a", count: 300))]
        files.send(asks.map { .filesRead(id: $0.0, path: FileName(sail + $0.1), offset: 0, length: 10) } + [.filesRead(id: 9, path: FileName(sail + "/shut"), offset: -1, length: 10)])
        files.send([.filesStat(id: 10, path: FileName(sail + "/none")), .filesStat(id: 11, path: FileName(sail + "/out")), .filesStat(id: 12, path: FileName(sail + "/loop"))])
        var said: [Int32: String] = [:]
        while said.count < 13, let event = await events.next() {
            if case let .frame(.filesRefused(id, _, message)) = event { said[id] = message }
        }
        files.close()
        #expect(said[2] == "~/sail/pipe is not a file (a pipe, a socket or a device), so Sail does not read it.")
        #expect(said[3] == "No file at ~/sail/none." && said[10] == "No file at ~/sail/none.")
        #expect(said[4] == "~/sail/out is outside ~/sail, so Sail does not go there." && said[11] == said[4])
        #expect(said[5] == "~/sail/../outside/secret is outside ~/sail, so Sail does not go there.")
        #expect(said[6] == "Sail may not read shut." && said[7] == "~/sail/loop leads back to itself." && said[12] == said[7])
        #expect(said[8] == "~/sail is a folder, so it is listed, not read.")
        #expect(said[9] == "A read starts at 0 or later and takes 0 bytes or more.")
        #expect(said[13] == "Sail could not read ~/sail/\(String(repeating: "a", count: 300)).", "a name too long for the disk was said otherwise")
        #expect(said[1] == "~/sail/docs is a folder, so it is listed, not read.")
    }

    /// A file swapped for another between its look and its open is not read as the one looked at.
    @Test func aFileSwappedBeforeItIsOpenedIsRefusedAsChanged() throws {
        let disk = Scratch()
        let home = disk.folder("home"), sail = disk.folder("home/sail")
        let looked = try LocalDisk.node(Array(disk.file("home/sail/a.md", "first").utf8), following: false).get()
        let other = disk.file("home/sail/b.md", "second")
        let files = LocalFiles(folder: sail, named: "~/sail", home: home)
        let read = LocalDisk.reading(Array(other.utf8)) { files.sent(3, FileName(sail + "/a.md"), $0, as: looked, from: 0, length: 10) }
        #expect(read == .success(.filesRefused(id: 3, kind: .known(.changed), message: "~/sail/a.md changed while it was read; read it again.")))
    }

    /// A path a terminal shows, cmd-clicked in a local shell, is looked for and found on this Mac's
    /// disk, as on a runner's.
    @Test func aPathInALocalTerminalIsFoundOnTheDisk() async throws {
        let disk = Scratch()
        let home = disk.folder("home"), sail = disk.folder("home/sail")
        disk.file("home/sail/src/a.ts", "export {}")
        disk.link("home/sail/docs", to: "src")
        let panel = Panel(sail, home: home)
        await panel.until { $0.tree.rootKnown }
        func look(_ path: String, cwd: String?) async -> TerminalPath.Lookup.Next {
            var lookup = TerminalPath.Lookup(path: path, cwd: cwd, workspace: "sail", root: panel.tree.root, home: home, firstID: 100)
            var next = lookup.start()
            while case let .ask(frame) = next {
                panel.heard = []
                panel.files.send([frame])
                guard case let .filesStat(id, _) = frame else { return next }
                await panel.until { Self.ended(id, in: $0.heard) }
                next = lookup.receive(Self.answers(id, in: panel.heard)[0])
            }
            return next
        }
        guard case let .found(place, entry) = await look("src/a.ts", cwd: sail + "/docs") else { Issue.record("not found"); return }
        #expect(place == FileName(sail + "/src/a.ts") && entry.kind == .known(.file) && entry.size == 9)
        #expect(await look("~/sail/src", cwd: nil) == .said("~/sail/src is a folder."))
        #expect(await look("gone.ts", cwd: sail) == .said("No file at gone.ts in sail."))
        guard case let .found(_, link) = await look("docs/a.ts", cwd: nil) else { Issue.record("not found through a link"); return }
        #expect(link.kind == .known(.file))
        let docs = panel.files.stat(1, FileName(sail + "/docs"))
        guard case let .filesEntry(1, entry, version) = docs else { Issue.record("\(docs)"); return }
        let src = try LocalDisk.node(Array((sail + "/src").utf8), following: true).get()
        #expect(entry.name == "docs" && entry.kind == .known(.link) && entry.target == .known(.folder) && version == src.version)
    }

    @Test func whatChangesAFileIsRefusedInOneSentenceAndNothingIsWritten() async throws {
        let disk = Scratch()
        let home = disk.folder("home"), sail = disk.folder("home/sail")
        let readme = disk.file("home/sail/README.md", "# sail")
        let panel = Panel(sail, home: home)
        await panel.until { $0.admissions == 1 }
        let path = FileName(readme)
        panel.files.send([
            .filesWrite(id: 5, path: path, base: "absent", seen: "", size: 1), .putChunk(id: 5, offset: 0, bytes: [0x41]), .putEnd(id: 5, sha256: []),
            .filesCreate(id: 6, path: FileName(sail + "/new"), folder: true), .filesMove(id: 7, from: path, to: FileName(sail + "/moved")),
            .filesRemove(id: 8, path: path), .filesChanges(id: 9), .filesDiff(id: 10, path: path), .filesList(id: 100, path: FileName(sail)),
        ])
        await panel.until { Self.ended(100, in: $0.heard) }
        for id: Int32 in 5 ... 10 {
            #expect(Self.answers(id, in: panel.heard) == [.filesRefused(id: id, kind: .known(.failed), message: "Sail only reads files on this Mac.")], "\(id)")
        }
        #expect(try String(contentsOfFile: readme, encoding: .utf8) == "# sail" && !FileManager.default.fileExists(atPath: sail + "/new"))
    }

    /// A request cancelled before it is answered is never answered, a read stopped mid-way included;
    /// one asked again by an id under way is refused, as the runner's host refuses it.
    @Test func aCancelledRequestIsNotAnsweredAndAnIdUnderWayIsNotTakenTwice() async throws {
        let disk = Scratch()
        let home = disk.folder("home"), sail = disk.folder("home/sail")
        try Data(count: 3 * LocalFiles.chunk).write(to: URL(filePath: sail + "/blob.bin"))
        let panel = Panel(sail, home: home)
        await panel.until { $0.admissions == 1 }
        panel.files.lister.suspend()
        panel.files.reader.suspend()
        panel.files.send([.filesList(id: 99, path: FileName(sail)), .filesCancel(id: 99), .filesStat(id: 7, path: FileName(sail)), .filesStat(id: 7, path: FileName(sail))])
        panel.files.send([.filesRead(id: 50, path: FileName(sail + "/blob.bin"), offset: 0, length: OpenFile.limit), .filesCancel(id: 50), .filesCancel(id: 51)])
        panel.files.lister.resume()
        panel.files.reader.resume()
        panel.files.send([.filesList(id: 100, path: FileName(sail)), .filesRead(id: 101, path: FileName(sail + "/blob.bin"), offset: 0, length: 1)])
        await panel.until { Self.ended(100, in: $0.heard) && Self.ended(101, in: $0.heard) }
        #expect(Self.answers(99, in: panel.heard).isEmpty && Self.answers(50, in: panel.heard).isEmpty, "a cancelled request was answered")
        let seven = Self.answers(7, in: panel.heard)
        #expect(seven.count == 2 && seven.contains(.filesRefused(id: 7, kind: .known(.failed), message: "Request 7 is under way already, so this one was not started.")), "\(seven)")
    }

    /// A watched link into the workspace's folder follows where it leads; one that leads out, or is
    /// swapped in to lead out, or a path that climbs out, is watched as nothing: what changes out
    /// there is never named.
    @Test func theWatchFollowsALinkInsideAndNeverOneLeadingOut() async throws {
        let disk = Scratch()
        let home = disk.folder("home"), sail = disk.folder("home/sail"), outside = disk.folder("home/outside"), docs = disk.folder("home/sail/docs")
        disk.folder("home/sail/sub")
        disk.link("home/sail/docs-link", to: "docs")
        func aged() throws {
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -60)], ofItemAtPath: docs)
        }
        try aged()
        disk.link("home/sail/out", to: outside)
        let beats = Beats()
        let files = LocalFiles(folder: sail, named: "~/sail", home: home, limit: 10) { _ in await beats.sleep() }
        var events = files.events.makeAsyncIterator()
        files.start()
        func version(_ name: String) -> String {
            if case let .filesEntry(_, _, version) = files.stat(1, FileName(sail + "/" + name)) { version } else { "" }
        }
        func changedUntilTheTick() async -> [[FileName]] {
            for _ in 0 ..< LocalFiles.beatsPerTick {
                beats.beat()
            }
            var changed: [[FileName]] = []
            while let event = await events.next() {
                if case .frame(.filesTick) = event { break }
                if case let .frame(.filesChanged(paths)) = event { changed.append(paths) }
            }
            return changed
        }
        files.send([.filesWatch(["docs-link", "out", "sub", "../outside"].map { WatchedPath(path: FileName(sail + "/" + $0), version: version($0)) })])
        disk.file("home/sail/docs/new.md")
        disk.file("home/outside/new.md")
        try FileManager.default.removeItem(atPath: sail + "/sub")
        disk.link("home/sail/sub", to: "../outside")
        let first = await changedUntilTheTick()
        #expect(first == [[FileName(sail + "/docs-link"), FileName(sail + "/sub")]], "\(first)")
        try aged()
        files.send([.filesWatch(["docs-link", "out", "sub", "../outside"].map { WatchedPath(path: FileName(sail + "/" + $0), version: version($0)) })])
        disk.file("home/outside/more.md")
        disk.file("home/sail/docs/more.md")
        let again = await changedUntilTheTick()
        #expect(again == [[FileName(sail + "/docs-link")]], "\(again)")
        files.close()
    }

    /// The one test on the clock: the watch's own beats make a tick within its second, and a close
    /// ends it mid-beat.
    @Test func aSourceOnTheClockTicksAndEndsItsWatchWhenClosed() async {
        let disk = Scratch()
        let files = LocalFiles(folder: disk.path, named: "scratch", home: disk.path)
        var events = files.events.makeAsyncIterator()
        files.start()
        var said: [String] = []
        while let event = await events.next() {
            said.append("\(event)")
            if case .frame(.filesTick) = event { break }
        }
        files.close()
        while let event = await events.next() {
            said.append("\(event)")
        }
        #expect(said == ["phase(SailFiles.FilesSession.Phase.connected)", "admitted", "frame(SailTerminalWire.Frame.filesTick)"], "\(said)")
    }

    @Test func tryingAgainAdmitsAgainAndAClosedSourceSaysNothingMore() async {
        let disk = Scratch()
        let home = disk.folder("home"), sail = disk.folder("home/sail")
        let panel = Panel(sail, home: home)
        await panel.until { $0.tree.rootKnown }
        panel.files.reconnectNow()
        await panel.until { $0.admissions == 2 }
        panel.files.start()
        panel.files.close()
        panel.files.reconnectNow()
        panel.files.send([.filesList(id: 50, path: FileName(sail))])
        await panel.until { _ in false }
        #expect(panel.admissions == 2 && !panel.heard.contains { if case .filesListing(let listing) = $0 { listing.id == 50 } else { false } })
    }
}
