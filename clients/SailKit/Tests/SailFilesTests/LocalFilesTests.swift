#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif
import Foundation
import SailAPI
@testable import SailFiles
import SailKitTestSupport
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
            tree = FileTree(folder: FileName(folder), named: LocalWorkspaces.shown(folder, home: home))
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
        let id = try #require(FileTreeTests.id(listing: FileTree.root, in: tree.admitted()))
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

    @Test func whatChangesOrOpensAFileIsRefusedAndACancelledListingIsNotAnswered() async throws {
        let disk = Scratch()
        let home = disk.folder("home"), sail = disk.folder("home/sail")
        disk.file("home/sail/README.md")
        let panel = Panel(sail, home: home)
        await panel.until { $0.admissions == 1 }
        panel.files.send([.filesCancel(id: 99), .filesList(id: 99, path: FileName(sail)), .filesRead(id: 5, path: FileName(sail + "/README.md"), offset: 0, length: 10)])
        panel.files.send([.filesRemove(id: 6, path: FileName(sail + "/README.md")), .filesChanges(id: 9), .filesList(id: 100, path: FileName(sail))])
        await panel.until { $0.heard.contains { if case .filesListing(let listing) = $0 { listing.id == 100 } else { false } } }
        #expect(panel.heard.contains(.filesRefused(id: 5, kind: .known(.failed), message: "Sail only lists ~/sail/README.md on this Mac.")))
        #expect(panel.heard.contains(.filesRefused(id: 6, kind: .known(.failed), message: "Sail only lists ~/sail/README.md on this Mac.")))
        #expect(panel.heard.contains(.filesRefused(id: 9, kind: .known(.failed), message: "Sail only lists ~/sail on this Mac.")))
        #expect(!panel.heard.contains { if case .filesListing(let listing) = $0 { listing.id == 99 } else { false } }, "a cancelled listing was answered")
        #expect(FileManager.default.fileExists(atPath: sail + "/README.md"))
    }

    @Test func aWatchSetHoldsEachPathOnceAndOnlyTheWorkspacesOwn() async {
        let disk = Scratch()
        let home = disk.folder("home"), sail = disk.folder("home/sail"), other = disk.folder("home/other")
        let panel = Panel(sail, home: home)
        await panel.until { $0.admissions == 1 }
        panel.files.send([.filesWatch([WatchedPath(path: FileName(sail), version: "old"), WatchedPath(path: FileName(sail), version: "older"), WatchedPath(path: FileName(other), version: "old")])])
        panel.beats.beat()
        await panel.until { $0.heard.contains { if case .filesChanged = $0 { true } else { false } } }
        #expect(panel.heard.contains(.filesChanged(paths: [FileName(sail)])), "\(panel.heard)")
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
