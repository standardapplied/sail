#if LOCAL_HOST
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif
import Foundation
@testable import SailAPI
@testable import SailFiles
import SailKitTestSupport
import SailTerminal
import SailTerminalWire
import Synchronization
import Testing

/// A local workspace's files, read from this Mac's disk through the tree a workspace's use, in the
/// order the panel drives it: admitted at once; a folder listed only when shown, its entries as
/// the disk holds them, links shown and never followed out of the workspace, even through a folder
/// swapped for a link mid-way; a folder that may not be read or is gone said in words, Open
/// Settings offered only for this Mac's privacy, the workspace's own coming back with its folder; a
/// change named within a beat, a tick each fourth, the disk looked at on the source's own queue.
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

        init(_ folder: String, home: String, limit: Int = LocalFiles.limit, readCap: Int64 = OpenFile.limit) {
            let beats = beats
            files = LocalFiles(folder: folder, named: LocalWorkspaces.shown(folder, home: home), home: home, limit: limit, readCap: readCap) { _ in await beats.sleep() }
            tree = FileTree(folder: FileName(folder), home: home)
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

    /// A source whose folder is the disk's top (a workspace opened there): it lists the top, takes
    /// a folder deep in it as the root and makes a file there.
    @Test func aSourceAtTheDisksTopListsItAndMakesDeepInIt() async throws {
        let disk = Scratch()
        let home = disk.folder("home"), sail = disk.folder("home/workspace/sail")
        disk.file("home/workspace/sail/README.md")
        let panel = Panel("/", home: home)
        await panel.until { $0.tree.rootKnown }
        #expect(panel.tree.folders["/"] != nil && panel.tree.rows.allSatisfy { $0.path.isUnder("/") && !$0.path.shown.hasPrefix("//") }, "\(panel.tree.rows.map(\.path))")
        panel.files.send(panel.tree.reroot(FileName(sail)))
        await panel.until { $0.tree.root == FileName(sail) }
        #expect(panel.names == ["README.md"], "\(panel.names)")
        panel.files.send([.filesCreate(id: 900, path: FileName(sail + "/notes.md"), folder: false)])
        await panel.until { $0.heard.contains(.filesDone(id: 900)) }
        #expect(try LocalDisk.node(Array((sail + "/notes.md").utf8), following: false).get().kind == .file)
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

    /// A folder whose own permissions keep Sail out is said in words, with nothing to open in
    /// Settings, which cannot change them.
    @Test func aFolderThatMayNotBeReadIsSaidAndItsPermissionsOfferNoSettings() async throws {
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
        #expect(LocalFiles(folder: away, named: away, home: home).listing(1, FileName(away)) == .filesRefused(id: 1, kind: .known(.failed), message: "Sail may not read papers."))
        #expect(panel.line() == nil, "a refused folder inside spoke for the whole tree")

        let papers = disk.folder("home/Documents/papers")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: papers)
        let refused = Panel(papers, home: home)
        await refused.until { $0.tree.rootKnown }
        #expect(refused.line() == FilesLine(words: "Sail may not read Documents.", mark: .bad), "Settings was offered for a folder's own permissions")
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

    /// On this Mac a refusal by its privacy offers Open Settings, on the line for the workspace's own
    /// folder and from a refused folder's note; a refusal for any other reason offers nothing.
    @Test func aRefusalOnThisMacOffersSettingsOnlyForItsPrivacy() throws {
        for (kind, offers) in [(FileRefusal.notPermitted, true), (.failed, false)] {
            var papers = FileTree(folder: "/Users/ud/Documents/papers", home: "/Users/ud")
            let id = try #require(FileTreeTests.id(listing: papers.root, in: papers.admitted()))
            _ = papers.receive(.filesRefused(id: id, kind: .known(kind), message: "Sail may not read Documents."), at: 0)
            #expect(FilesLine(tree: papers, phase: .connected, workspace: "papers", at: 0, treeHoldsKeys: false) { _ in "" }
                == FilesLine(words: "Sail may not read Documents.", mark: .bad, action: offers ? .openSettings : nil), "\(kind)")
            var home = FileTree(folder: "/Users/ud", home: "/Users/ud")
            let listed = try #require(FileTreeTests.id(listing: home.root, in: home.admitted()))
            _ = home.receive(.filesListing(FileListing(id: listed, version: "v1", entries: [FileTreeTests.folder("Documents")], more: false, truncated: false)), at: 0)
            let opened = try #require(FileTreeTests.id(listing: "/Users/ud/Documents", in: home.expand("/Users/ud/Documents")))
            _ = home.receive(.filesRefused(id: opened, kind: .known(kind), message: "Sail may not read Documents."), at: 0)
            let note = try #require(home.rows.first { $0.kind == .note }?.refusal, "\(home.rows)")
            #expect(note.words == "Sail may not read Documents." && home.offersSettings(note) == offers, "\(kind)")
            #expect(FilesLine(tree: home, phase: .connected, workspace: "Home", at: 0, treeHoldsKeys: true) { _ in "" }
                == (offers ? FilesLine(words: "Sail may not read Documents.", mark: .bad, action: .openSettings) : nil), "\(kind): the line under a refused folder inside")
        }
    }

    /// A local tree is made in as a runner's is: its empty folder names ⌥⌘N while the tree holds
    /// the keys.
    @Test func anEmptyFolderOnThisMacNamesNewFile() throws {
        var notes = FileTree(folder: "/Users/ud/notes", home: "/Users/ud")
        let id = try #require(FileTreeTests.id(listing: notes.root, in: notes.admitted()))
        _ = notes.receive(.filesListing(FileListing(id: id, version: "v1", entries: [], more: false, truncated: false)), at: 0)
        #expect(FilesLine(tree: notes, phase: .connected, workspace: "notes", at: 0, treeHoldsKeys: true) { _ in "" } == FilesLine(words: "~/notes is empty. ⌥⌘N makes a file.", mark: .none))
        #expect(FilesLine(tree: notes, phase: .connected, workspace: "notes", at: 0, treeHoldsKeys: false) { _ in "" } == FilesLine(words: "~/notes is empty.", mark: .none))
    }

    /// A workspace's folder Sail may open but not search stays refused, beat after beat, until it
    /// can be listed: never admitted only to be refused again.
    @Test func aFolderThatMayBeReadButNotSearchedStaysRefusedUntilItCanBeListed() async throws {
        let disk = Scratch()
        let home = disk.folder("home"), notes = disk.folder("home/notes")
        disk.file("home/notes/todo.md")
        try FileManager.default.setAttributes([.posixPermissions: 0o400], ofItemAtPath: notes)
        let panel = Panel(notes, home: home)
        await panel.until { $0.tree.rootKnown }
        #expect(panel.line() == FilesLine(words: "Sail may not read notes.", mark: .bad))
        for _ in 0 ..< LocalFiles.beatsPerTick {
            panel.beats.beat()
        }
        await panel.until { $0.heard.contains(.filesTick) }
        #expect(panel.admissions == 1, "a folder that may not be searched was admitted again")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: notes)
        panel.beats.beat()
        await panel.until { $0.row("todo.md") != nil }
        #expect(panel.admissions == 2)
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

    /// A link that leads out of the workspace's folder, to a folder, a file or nothing, is a link
    /// of unknown kind: never followed, and what is out there never said. Opened, it says so.
    @Test func nothingOutsideTheWorkspacesFolderIsRead() async throws {
        let disk = Scratch()
        let home = disk.folder("home"), sail = disk.folder("home/sail"), elsewhere = disk.folder("elsewhere")
        disk.file("elsewhere/secret")
        disk.link("home/sail/out", to: elsewhere)
        disk.link("home/sail/out-file", to: elsewhere + "/secret")
        disk.link("home/sail/out-gone", to: elsewhere + "/gone")
        disk.link("home/sail/up", to: "..")
        disk.link("home/sail/via", to: "up/elsewhere")
        let panel = Panel(sail, home: home)
        await panel.until { $0.tree.rootKnown }
        let links = try #require(panel.tree.folders[FileName(sail)]).entries
        #expect(links.count == 5 && links.allSatisfy { $0.kind == .known(.link) && $0.target == .known(.other) }, "\(links)")
        #expect(panel.tree.rows.allSatisfy { $0.kind == .folder }, "\(panel.tree.rows)")
        panel.files.send(panel.tree.open(FileName(sail + "/out")))
        await panel.until { $0.tree.refusals[FileName(sail + "/out")] != nil }
        #expect(panel.names.contains("  ~/sail/out is outside ~/sail, so Sail does not go there."), "\(panel.names)")
        #expect(panel.files.listing(6, FileName(sail + "/out")) == .filesRefused(id: 6, kind: .known(.outsideHome), message: "~/sail/out is outside ~/sail, so Sail does not go there."))
        let direct = panel.files.listing(7, FileName(elsewhere))
        #expect(direct == .filesRefused(id: 7, kind: .known(.outsideHome), message: "\(elsewhere) is outside ~/sail, so Sail does not go there."))
        let around = panel.files.listing(8, FileName(sail + "/../../elsewhere"))
        guard case .filesRefused(8, .known(.outsideHome), _) = around else { Issue.record("\(around)"); return }
    }

    /// A tree of this Mac's asked to be rooted above its workspace's folder, beside it, or at a link
    /// in it that leads out, is refused by the source in words, and stays where it was: nothing out
    /// there is listed, whatever asked (Up, Open as Root, a kept root, a typed path).
    @Test func noRootOutsideTheWorkspacesFolderIsTaken() async throws {
        let disk = Scratch()
        let home = disk.folder("home"), sail = disk.folder("home/sail"), elsewhere = disk.folder("elsewhere")
        disk.folder("home/sailboat")
        disk.file("home/sail/README.md")
        disk.file("elsewhere/secret")
        disk.link("home/sail/out", to: elsewhere)
        disk.link("home/sail/up", to: "..")
        let panel = Panel(sail, home: home)
        await panel.until { $0.tree.rootKnown }
        for asked in [home, "/", home + "/sailboat", elsewhere, sail + "/out", sail + "/up", sail + "/../elsewhere"] {
            panel.files.send(panel.tree.reroot(FileName(asked)))
            await panel.until { $0.tree.rooting == nil }
            #expect(panel.tree.root == FileName(sail) && Set(panel.names) == ["out", "README.md", "up"], "rooting at \(asked) left the tree at \(panel.tree.root): \(panel.names)")
            #expect(panel.tree.refusedRoot?.contains("outside ~/sail") == true, "rooting at \(asked) was refused for \(panel.tree.refusedRoot ?? "nothing")")
        }
        #expect(panel.heard.filter { if case .filesListing = $0 { true } else { false } }.count == 1, "a folder outside was listed: \(panel.heard)")
    }

    /// A link in the home leading inside a folder macOS asks about (a cloud drive's, inside the
    /// Library; one in Documents), however it is written, is listed as a link of unknown kind, so
    /// opening Files on Home asks nothing by itself. It is shown as a folder, among the folders, and
    /// opening it in the tree, the person's own act, lists what it leads to, or says under it that
    /// it leads nowhere or to no folder; it stays open when the home is listed again.
    @Test func aLinkIntoAGuardedFolderIsNotFollowedUntilOpened() async throws {
        let disk = Scratch()
        let home = disk.folder("home")
        disk.file("home/Library/CloudStorage/Dropbox/paper.md")
        disk.file("home/Documents/x/draft.md")
        disk.file("home/Documents/memo.txt")
        disk.file("home/notes.txt")
        disk.folder("home/work")
        disk.link("home/Dropbox", to: home + "/Library/CloudStorage/Dropbox")
        disk.link("home/drive", to: "Library/CloudStorage/Dropbox")
        disk.link("home/x", to: "Documents/x")
        disk.link("home/via", to: "Dropbox")
        disk.link("home/gone", to: "Documents/gone")
        disk.link("home/memo", to: "Documents/memo.txt")
        disk.link("home/lib", to: "Library")
        disk.link("home/work-link", to: "work")
        let panel = Panel(home, home: home)
        await panel.until { $0.tree.rootKnown }
        let entries = try #require(panel.tree.folders[FileName(home)]).entries
        let targets = Dictionary(uniqueKeysWithValues: entries.map { ($0.name.shown, $0.target) })
        let unknown = ["Dropbox", "drive", "x", "via", "gone", "memo"]
        #expect(unknown.allSatisfy { targets[$0] == .known(.other) }, "a listing looked inside a guarded folder: \(targets)")
        #expect(targets["lib"] == .known(.folder) && targets["work-link"] == .known(.folder), "\(targets)")
        #expect(unknown.allSatisfy { panel.row($0)?.kind == .folder }, "\(panel.tree.rows)")
        #expect(panel.tree.rows.last?.name == "notes.txt", "a link opened as a folder is not among the folders: \(panel.names)")
        for name in unknown {
            panel.files.send(panel.tree.open(FileName(home + "/" + name)))
        }
        let opened = { (panel: Panel) in unknown.allSatisfy { panel.tree.folders[FileName(home + "/" + $0)] != nil || panel.tree.refusals[FileName(home + "/" + $0)] != nil } }
        await panel.until(opened)
        for name in ["Dropbox", "drive", "via"] {
            #expect(panel.tree.folders[FileName(home + "/" + name)]?.entries.map(\.name) == ["paper.md"], "\(name)")
        }
        #expect(panel.tree.folders[FileName(home + "/x")]?.entries.map(\.name) == ["draft.md"])
        #expect(panel.names.contains("  No folder at ~/gone.") && panel.names.contains("  ~/memo is not a folder."), "\(panel.names)")
        let shown = panel.names, heard = panel.heard.count
        panel.files.reconnectNow()
        await panel.until { $0.admissions == 2 && $0.heard.count == heard + 1 + unknown.count }
        #expect(panel.names == shown, "the home listed again shut a link opened in it")
    }

    /// A listing guards the home's folders by name, as the list does, never looking behind one that
    /// is a link: a Documents that is itself a link guards nothing, so it and a link into the folder
    /// it leads to are followed as any link inside the workspace.
    @Test func aDocumentsThatIsALinkGuardsNothing() async throws {
        let disk = Scratch()
        let home = disk.folder("home")
        disk.file("home/real-docs/papers/draft.md")
        disk.link("home/Documents", to: "real-docs")
        disk.link("home/papers", to: "real-docs/papers")
        let panel = Panel(home, home: home)
        await panel.until { $0.tree.rootKnown }
        for name in ["Documents", "papers"] {
            let entry = panel.tree.entry(at: FileName(home + "/" + name))
            #expect(entry?.target == .known(.folder), "\(name) was guarded through a linked Documents: \(String(describing: entry))")
        }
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
    /// pane says it is too large, as it says of a runner's. The bound is the pane's; a small one
    /// proves it here.
    @Test func aFilePastWhatAPaneShowsIsReadToThatBoundAlone() async throws {
        let disk = Scratch()
        let home = disk.folder("home"), sail = disk.folder("home/sail")
        #expect(LocalFiles(folder: sail, named: "~/sail", home: home).readCap == OpenFile.limit)
        let cap: Int64 = 10
        disk.file("home/sail/large.log", String(repeating: "x", count: Int(cap) + 10))
        let panel = Panel(sail, home: home, readCap: cap)
        await panel.until { $0.tree.rootKnown }
        panel.files.send([.filesRead(id: 8, path: FileName(sail + "/large.log"), offset: 0, length: OpenFile.limit + 1)])
        await panel.until { Self.ended(8, in: $0.heard) }
        let read = Self.answers(8, in: panel.heard)
        let total = read.reduce(0) { total, frame in if case let .filesData(_, _, piece, _, _, _) = frame { total + piece.count } else { total } }
        guard case let .filesData(_, _, _, eof, whole, digest) = read.last else { Issue.record("\(read.last as Any)"); return }
        #expect(Int64(total) == cap && !eof && !whole && digest.count == 64)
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
        disk.file("home/sail/b.md", "second")
        let files = LocalFiles(folder: sail, named: "~/sail", home: home)
        let other = try #require(LocalDisk.Place.folder(Array(sail.utf8)).get().walked(Array("/b.md".utf8))).get()
        let read = other.reading { files.sent(3, FileName(sail + "/a.md"), $0, as: looked, from: 0, length: 10) }
        #expect(read == .success(.filesRefused(id: 3, kind: .known(.changed), message: "~/sail/a.md changed while it was read; read it again.")))
    }

    /// A folder on the way swapped for a link to outside once the walk passed it: the listing, the
    /// read and the stat answered from where the walk got are of what is inside, and a folder or a
    /// file swapped for a link where the walk ended is refused as changed, never followed.
    @Test func aFolderSwappedForALinkMidWayIsListedReadAndLookedAtInsideOnly() throws {
        let disk = Scratch()
        let home = disk.folder("home"), sail = disk.folder("home/sail"), outside = disk.folder("outside")
        disk.file("home/sail/a/sub/f", "inside")
        disk.link("home/sail/a/sub/l", to: "f")
        disk.file("outside/sub/f", "OUTSIDE")
        disk.file("outside/sub/SECRET")
        let files = LocalFiles(folder: sail, named: "~/sail", home: home)
        let root = try LocalDisk.Place.folder(Array(sail.utf8)).get()
        func place(_ relative: String, following: Bool = true) throws -> LocalDisk.Place {
            try #require(root.walked(Array(relative.utf8), following: following)).get()
        }
        let sub = try place("/a/sub"), f = try place("/a/sub/f"), l = try place("/a/sub/l", following: false)
        try FileManager.default.moveItem(atPath: sail + "/a", toPath: sail + "/a-was")
        disk.link("home/sail/a", to: outside)
        let listed = files.listing(1, FileName(sail + "/a/sub"), at: sub)
        guard case let .filesListing(listing) = listed else { Issue.record("\(listed)"); return }
        #expect(listing.entries.map(\.name) == ["f", "l"], "a listing went outside")
        let read = files.read(2, FileName(sail + "/a/sub/f"), at: f, from: 0, length: 100)
        guard case let .filesData(2, _, bytes, true, true, _) = read else { Issue.record("\(read as Any)"); return }
        #expect(bytes == Array("inside".utf8), "a read went outside")
        let inside = try LocalDisk.node(Array((sail + "/a-was/sub/f").utf8), following: false).get()
        guard case let .filesEntry(3, entry, version) = files.stat(3, FileName(sail + "/a/sub/l"), at: l) else { Issue.record("not a stat"); return }
        #expect(entry.kind == .known(.link) && entry.target == .known(.file) && version == inside.version, "a stat went outside")
        #expect(files.listing(4, FileName(sail + "/a/sub")) == .filesRefused(id: 4, kind: .known(.outsideHome), message: "~/sail/a/sub is outside ~/sail, so Sail does not go there."))
        try FileManager.default.moveItem(atPath: sail + "/a-was/sub", toPath: sail + "/a-was/sub-was")
        disk.link("home/sail/a-was/sub", to: outside + "/sub")
        #expect(files.listing(5, FileName(sail + "/a/sub"), at: sub) == .filesRefused(id: 5, kind: .known(.changed), message: "~/sail/a/sub changed while it was listed."))
        try FileManager.default.moveItem(atPath: sail + "/a-was/sub-was/f", toPath: sail + "/a-was/sub-was/f-was")
        disk.link("home/sail/a-was/sub-was/f", to: outside + "/sub/f")
        #expect(files.read(6, FileName(sail + "/a/sub/f"), at: f, from: 0, length: 100) == .filesRefused(id: 6, kind: .known(.changed), message: "~/sail/a/sub/f changed while it was read; read it again."))
    }

    /// An open file as a test gives it: what it is at each look, and its bytes at each read.
    final class Given: LocalDisk.Readable {
        private var nodes: [LocalDisk.Node]
        private var reads: [Result<[UInt8], LocalDisk.Failure>]

        init(_ nodes: [LocalDisk.Node], _ reads: [Result<[UInt8], LocalDisk.Failure>]) {
            self.nodes = nodes
            self.reads = reads
        }

        var node: LocalDisk.Node {
            nodes.count > 1 ? nodes.removeFirst() : nodes[0]
        }

        func bytes(at offset: Int64, count: Int) -> Result<[UInt8], LocalDisk.Failure> {
            reads.removeFirst()
        }
    }

    /// A file written, cut short or failing while it is read is never sent as read: changed, and
    /// the pane reads again; or why not, Open Settings offered only for this Mac's privacy.
    @Test func aFileThatChangesWhileReadIsRefusedAsChanged() throws {
        let disk = Scratch()
        let home = disk.folder("home"), sail = disk.folder("home/sail"), file = disk.file("home/sail/a.md", "0123456789")
        let before = try LocalDisk.node(Array(file.utf8), following: false).get()
        disk.file("home/sail/a.md", "0123456789 and more")
        let after = try LocalDisk.node(Array(file.utf8), following: false).get()
        let files = LocalFiles(folder: sail, named: "~/sail", home: home)
        func read(_ given: Given) -> Frame? {
            files.sent(4, FileName(file), given, as: before, from: 0, length: 100)
        }
        let changed = Frame.filesRefused(id: 4, kind: .known(.changed), message: "~/sail/a.md changed while it was read; read it again.")
        #expect(read(Given([before, after], [.success(Array("0123456789".utf8))])) == changed, "a file written while read was sent")
        #expect(read(Given([before], [.success([])])) == changed, "a file cut short while read was sent")
        #expect(read(Given([before], [.success(Array("0123456789".utf8))])) == .filesData(id: 4, version: before.version, bytes: Array("0123456789".utf8), eof: true, whole: true, digest: Self.digest(Array("0123456789".utf8))))
        #expect(read(Given([before], [.failure(LocalDisk.Failure(code: EIO))])) == .filesRefused(id: 4, kind: .known(.failed), message: "Sail could not read ~/sail/a.md."))
        #expect(read(Given([before], [.failure(LocalDisk.Failure(code: EPERM))])) == .filesRefused(id: 4, kind: .known(.notPermitted), message: "Sail may not read a.md."))
        #expect(read(Given([before], [.failure(LocalDisk.Failure(code: EACCES))])) == .filesRefused(id: 4, kind: .known(.failed), message: "Sail may not read a.md."))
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
            var lookup = TerminalPath.Lookup(path: path, cwd: cwd, workspace: "sail", in: panel.tree, firstID: 100)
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
        let files = LocalFiles(folder: sail, named: "~/sail", home: home, limit: 10, readCap: OpenFile.limit) { _ in await beats.sleep() }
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

    /// A watch set naming one path twice holds it once, at the version it was named with first.
    @Test func aWatchSetNamingAPathTwiceHoldsItsFirstVersion() async throws {
        let disk = Scratch()
        let home = disk.folder("home"), sail = disk.folder("home/sail")
        let beats = Beats()
        let files = LocalFiles(folder: sail, named: "~/sail", home: home, limit: 10, readCap: OpenFile.limit) { _ in await beats.sleep() }
        var events = files.events.makeAsyncIterator()
        files.start()
        let version = try LocalDisk.node(Array(sail.utf8), following: false).get().version
        files.send([.filesWatch([WatchedPath(path: FileName(sail), version: version), WatchedPath(path: FileName(sail), version: "older")])])
        for _ in 0 ..< LocalFiles.beatsPerTick {
            beats.beat()
        }
        var changed: [[FileName]] = []
        while let event = await events.next() {
            if case .frame(.filesTick) = event { break }
            if case let .frame(.filesChanged(paths)) = event { changed.append(paths) }
        }
        files.close()
        #expect(changed.isEmpty, "a path named twice was held at its second version: \(changed)")
    }

    /// The watch looks at the disk on the source's lister, after what the lister was asked already,
    /// never on the shared pool of Swift's tasks.
    @Test func theWatchLooksOnTheListerAfterWhatItWasAskedFirst() async {
        let disk = Scratch()
        let home = disk.folder("home"), sail = disk.folder("home/sail")
        for index in 0 ..< 200 {
            disk.file("home/sail/f\(index)")
        }
        let panel = Panel(sail, home: home)
        await panel.until { $0.tree.rootKnown }
        panel.files.lister.suspend()
        panel.files.send([.filesList(id: 77, path: FileName(sail))])
        for _ in 0 ..< LocalFiles.beatsPerTick {
            panel.beats.beat()
        }
        panel.files.lister.resume()
        await panel.until { $0.heard.contains(.filesTick) }
        let listed = panel.heard.firstIndex { if case let .filesListing(listing) = $0 { listing.id == 77 } else { false } }
        #expect(listed.map { $0 < panel.heard.firstIndex(of: .filesTick)! } == true, "the watch looked ahead of the lister")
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
#endif
