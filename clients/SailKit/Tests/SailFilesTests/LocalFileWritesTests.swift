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
import Testing

/// A local workspace's files made, saved, renamed, moved and deleted on a real folder, in the
/// frames and by the rules the runner's host answers them, each refusal in its words with the path
/// as this Mac shows it: never over a name there, never over a newer version, never outside the
/// workspace's folder, a link as itself; a save whole or not at all, no temporary left; the tree
/// told by the watch.
@Suite(.timeLimit(.minutes(1))) struct LocalFileWritesTests {
    typealias Panel = LocalFilesTests.Panel

    /// A workspace `~/sail` on a scratch disk, its panel listed.
    struct Workspace {
        let disk = Scratch()
        let home: String
        let sail: String
        let panel: Panel

        init() async {
            home = disk.folder("home")
            sail = disk.folder("home/sail")
            panel = Panel(sail, home: home)
            await panel.until { $0.tree.rootKnown }
        }

        func path(_ relative: String) -> FileName {
            FileName(sail + "/" + relative)
        }

        /// What `frames` are answered, by request.
        func ask(_ frames: [Frame]) async -> [Int32: Frame] {
            let ids = Set(frames.compactMap(LocalFileWritesTests.asked))
            panel.files.send(frames)
            await panel.until { panel in ids.allSatisfy { LocalFileWritesTests.answer($0, in: panel.heard) != nil } }
            return Dictionary(uniqueKeysWithValues: ids.map { ($0, LocalFileWritesTests.answer($0, in: panel.heard)!) })
        }

        func ask(_ frame: Frame) async -> Frame {
            await ask([frame]).values.first!
        }

        /// Save `id` of `bytes` as `path` on `base`, sent as a pane sends it, and its answer.
        func save(_ id: Int32, _ relative: String, base: String, seen: String = "", _ bytes: [UInt8]) async -> Frame {
            await save(id, path(relative), base: base, seen: seen, bytes)
        }

        func save(_ id: Int32, _ path: FileName, base: String, seen: String = "", _ bytes: [UInt8]) async -> Frame {
            var upload = FileUpload(id: id, path: path, base: base, seen: seen, bytes: bytes)
            panel.files.send(upload.start())
            await panel.until { panel in LocalFileWritesTests.answer(id, in: panel.heard) != nil || panel.heard.contains { if case .putAck(id, _) = $0 { true } else { false } } }
            while LocalFileWritesTests.answer(id, in: panel.heard) == nil {
                let acked = panel.heard.compactMap { frame -> Int64? in if case let .putAck(answered, received) = frame, answered == id { received } else { nil } }.max() ?? 0
                panel.files.send(upload.acked(acked))
                let heard = panel.heard.count
                await panel.until { $0.heard.count > heard }
            }
            return LocalFileWritesTests.answer(id, in: panel.heard)!
        }

        /// The whole file `relative`, read as a pane reads it: its version and its digest.
        func read(_ id: Int32, _ relative: String) async -> (version: String, digest: String) {
            panel.files.send([.filesRead(id: id, path: path(relative), offset: 0, length: OpenFile.limit + 1)])
            await panel.until { LocalFilesTests.ended(id, in: $0.heard) }
            guard case let .filesData(_, version, _, _, true, digest)? = LocalFilesTests.answers(id, in: panel.heard).last else { return ("", "") }
            return (version, digest)
        }

        func text(_ relative: String) -> String? {
            try? String(contentsOfFile: sail + "/" + relative, encoding: .utf8)
        }

        func exists(_ relative: String) -> Bool {
            if case .success = LocalDisk.node(Array((sail + "/" + relative).utf8), following: false) { true } else { false }
        }

        /// Every name a save could have left in `folder`.
        func temporaries(in folder: String) -> [String] {
            ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).filter { $0.hasPrefix(".sail-save-") }
        }
    }

    static func asked(_ frame: Frame) -> Int32? {
        switch frame {
        case let .filesCreate(id, _, _), let .filesMove(id, _, _), let .filesRemove(id, _), let .filesWrite(id, _, _, _, _): id
        default: nil
        }
    }

    /// The last answer to write `id`: done, written, a conflict or a refusal.
    static func answer(_ id: Int32, in heard: [Frame]) -> Frame? {
        heard.last { frame in
            switch frame {
            case let .filesDone(answered), let .filesWritten(answered, _, _), let .filesConflict(answered, _), let .filesRefused(answered, _, _): answered == id
            default: false
            }
        }
    }

    static func refused(_ id: Int32, _ kind: FileRefusal, _ words: String) -> Frame {
        .filesRefused(id: id, kind: .known(kind), message: words)
    }

    static func bytes(_ text: String) -> [UInt8] {
        Array(text.utf8)
    }

    @Test func aFileAndAFolderAreMadeNeverOverANameThereAndTheWatchTellsTheTree() async throws {
        let work = await Workspace()
        work.disk.file("home/sail/taken")
        work.disk.link("home/sail/nowhere", to: "gone")
        let made = await work.ask([
            .filesCreate(id: 1, path: work.path("notes.md"), folder: false), .filesCreate(id: 2, path: work.path("docs"), folder: true),
            .filesCreate(id: 3, path: work.path("taken"), folder: true), .filesCreate(id: 4, path: work.path("nowhere"), folder: false),
            .filesCreate(id: 5, path: work.path("gone/deeper"), folder: true), .filesCreate(id: 6, path: work.path("taken/inside"), folder: false),
        ])
        #expect(made[1] == .filesDone(id: 1) && made[2] == .filesDone(id: 2))
        #expect(made[3] == Self.refused(3, .exists, "taken is already there.") && made[4] == Self.refused(4, .exists, "nowhere is already there."))
        #expect(made[5] == Self.refused(5, .notFound, "No file at ~/sail/gone/deeper."))
        #expect(made[6] == Self.refused(6, .notAFolder, "~/sail/taken/inside is not a folder, so it has nothing to list."))
        let notes = try LocalDisk.node(work.path("notes.md").bytes, following: false).get()
        #expect(notes.kind == .file && notes.size == 0 && notes.mode & 0o600 == 0o600)
        #expect(try LocalDisk.node(work.path("docs").bytes, following: false).get().kind == .folder)
        #expect(try LocalDisk.node(work.path("nowhere").bytes, following: false).get().kind == .link, "a link that leads nowhere was replaced")
        #expect(work.panel.row("notes.md") == nil, "the tree guessed before the watch said")
        work.panel.beats.beat()
        await work.panel.until { $0.row("notes.md") != nil && $0.row("docs") != nil }
        #expect(work.panel.heard.contains(.filesChanged(paths: [FileName(work.sail)])))
    }

    @Test func aNameIsMovedAsItselfNeverOverANameThereNorIntoItself() async throws {
        let work = await Workspace()
        work.disk.file("home/sail/a.txt", "a")
        work.disk.file("home/sail/b.txt", "b")
        work.disk.file("home/sail/src/main.swift", "main")
        work.disk.folder("home/sail/docs")
        let target = work.disk.file("home/sail/target.md", "target")
        work.disk.link("home/sail/link", to: "target.md")
        let moved = await work.ask([
            .filesMove(id: 1, from: work.path("a.txt"), to: work.path("renamed.txt")), .filesMove(id: 2, from: work.path("src"), to: work.path("docs/src")),
            .filesMove(id: 3, from: work.path("b.txt"), to: work.path("target.md")), .filesMove(id: 4, from: work.path("link"), to: work.path("docs/link")),
            .filesMove(id: 5, from: work.path("docs"), to: work.path("docs/src/docs")), .filesMove(id: 6, from: work.path("none"), to: work.path("some")),
            .filesMove(id: 7, from: FileName(work.sail), to: work.path("moved")),
        ])
        #expect(moved[1] == .filesDone(id: 1) && work.text("renamed.txt") == "a" && !work.exists("a.txt"))
        #expect(moved[2] == .filesDone(id: 2) && work.text("docs/src/main.swift") == "main" && !work.exists("src"))
        #expect(moved[3] == Self.refused(3, .exists, "target.md is already there.") && work.text("target.md") == "target" && work.text("b.txt") == "b")
        #expect(moved[4] == .filesDone(id: 4) && (try? FileManager.default.destinationOfSymbolicLink(atPath: work.sail + "/docs/link")) == "target.md")
        #expect(work.text("target.md") == "target" && FileManager.default.fileExists(atPath: target))
        #expect(moved[5] == Self.refused(5, .unsafe, "Sail does not make ~/sail/docs: a name it makes is UTF-8 with no control character, and a folder never moves into itself."))
        #expect(moved[6] == Self.refused(6, .notFound, "No file at ~/sail/none."))
        #expect(moved[7] == Self.refused(7, .notPermitted, "Sail may not change sail.") && FileManager.default.fileExists(atPath: work.sail))
    }

    /// A folder moved into its own child through a link inside, which the names alone do not show,
    /// is refused by the disk, in the same words.
    @Test func aFolderMovedIntoItselfThroughALinkIsRefused() async throws {
        let work = await Workspace()
        work.disk.folder("home/sail/docs/deep")
        work.disk.link("home/sail/into", to: "docs/deep")
        let moved = await work.ask(.filesMove(id: 1, from: work.path("docs"), to: work.path("into/docs")))
        #expect(moved == Self.refused(1, .unsafe, "Sail does not make ~/sail/docs: a name it makes is UTF-8 with no control character, and a folder never moves into itself."))
        #expect(work.exists("docs/deep"))
    }

    @Test func aDeleteIsForGoodALinkAsItselfAndWhatIsLeftIsSaid() async throws {
        let work = await Workspace()
        work.disk.file("home/sail/old.log", "old")
        work.disk.file("home/sail/build/out/a.o", "a")
        work.disk.link("home/sail/build/out/self", to: "..")
        let keep = work.disk.file("home/sail/keep/precious", "precious")
        work.disk.link("home/sail/keep-link", to: "keep")
        work.disk.file("home/sail/locked/inner/file", "x")
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: work.sail + "/locked/inner")
        let removed = await work.ask([
            .filesRemove(id: 1, path: work.path("old.log")), .filesRemove(id: 2, path: work.path("build")), .filesRemove(id: 3, path: work.path("keep-link")),
            .filesRemove(id: 4, path: work.path("locked")), .filesRemove(id: 5, path: work.path("none")), .filesRemove(id: 6, path: FileName(work.sail)),
        ])
        #expect(removed[1] == .filesDone(id: 1) && !work.exists("old.log"))
        #expect(removed[2] == .filesDone(id: 2) && !work.exists("build"))
        #expect(removed[3] == .filesDone(id: 3) && !work.exists("keep-link") && (try? String(contentsOfFile: keep, encoding: .utf8)) == "precious")
        #expect(removed[4] == Self.refused(4, .partlyRemoved, "Some of locked could not be deleted.") && work.text("locked/inner/file") == "x")
        #expect(removed[5] == Self.refused(5, .notFound, "No file at ~/sail/none."))
        #expect(removed[6] == Self.refused(6, .notPermitted, "Sail may not change sail.") && FileManager.default.fileExists(atPath: work.sail))
        #expect(work.temporaries(in: work.home).isEmpty && FileManager.default.fileExists(atPath: work.home), "a delete went above its folder")
    }

    /// A delete descends no deeper than ``LocalDisk/deepest`` levels, so no tree, however deep,
    /// can overflow the app's stack: what lies deeper is left and said, nothing beside it touched.
    @Test func aTreeDeeperThanADeleteDescendsIsDeletedInPartAndSaid() async throws {
        let work = await Workspace()
        let levels = { (count: Int) in Array(repeating: "d/", count: count).joined() }
        work.disk.file("home/sail/deep/top.md", "top")
        work.disk.file("home/sail/deep/" + levels(LocalDisk.deepest - 1) + "edge.md", "edge")
        let past = work.disk.file("home/sail/deep/" + levels(LocalDisk.deepest) + "past.md", "past")
        let bottom = work.disk.file("home/sail/deep/" + levels(LocalDisk.deepest + 8) + "bottom.md", "bottom")
        work.disk.file("home/sail/beside.md", "beside")
        let removed = await work.ask(.filesRemove(id: 1, path: work.path("deep")))
        #expect(removed == Self.refused(1, .partlyRemoved, "Some of deep could not be deleted."))
        #expect(!work.exists("deep/top.md") && !work.exists("deep/" + levels(LocalDisk.deepest - 1) + "edge.md"))
        #expect(FileManager.default.fileExists(atPath: past) && FileManager.default.fileExists(atPath: bottom) && work.text("beside.md") == "beside")
    }

    @Test func aSaveReplacesTheFileWholeAtItsBaseKeepingItsModeAndALink() async throws {
        let work = await Workspace()
        let readme = work.disk.file("home/sail/README.md", "# sail\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: readme)
        work.disk.link("home/sail/readme", to: "README.md")
        let read = await work.read(101, "README.md")
        let first = await work.save(2, "README.md", base: read.digest, seen: read.version, Self.bytes("# sail, saved\n"))
        let now = try LocalDisk.node(work.path("README.md").bytes, following: false).get()
        #expect(first == .filesWritten(id: 2, digest: LocalFilesTests.digest(Self.bytes("# sail, saved\n")), version: now.version))
        #expect(work.text("README.md") == "# sail, saved\n" && now.mode == 0o640)
        let second = await work.save(3, "readme", base: LocalFilesTests.digest(Self.bytes("# sail, saved\n")), seen: now.version, Self.bytes("through the link\n"))
        guard case .filesWritten(3, _, _) = second else { Issue.record("\(second)"); return }
        #expect(work.text("README.md") == "through the link\n" && (try? FileManager.default.destinationOfSymbolicLink(atPath: work.sail + "/readme")) == "README.md")
        let large = (0 ..< 3 * FileUpload.chunk + 7).map { UInt8(truncatingIfNeeded: $0 &* 13) }
        let made = await work.save(4, "data.bin", base: OpenFile.absent, large)
        guard case .filesWritten(4, LocalFilesTests.digest(large), _) = made else { Issue.record("\(made)"); return }
        #expect(FileManager.default.contents(atPath: work.sail + "/data.bin") == Data(large))
        let acks = work.panel.heard.compactMap { frame -> Int64? in if case let .putAck(4, received) = frame { received } else { nil } }
        let chunk = Int64(FileUpload.chunk), sent: [Int64] = [chunk, 2 * chunk, 3 * chunk, Int64(large.count)]
        #expect(acks == sent, "\(acks)")
        #expect(work.temporaries(in: work.sail).isEmpty)
    }

    @Test func aSaveNeverLandsOverANewerVersion() async throws {
        let work = await Workspace()
        let notes = work.disk.file("home/sail/notes.md", "one\n")
        work.disk.file("home/sail/taken.md", "mine")
        let read = await work.read(101, "notes.md")
        try Data("two\n".utf8).write(to: URL(filePath: notes))
        let stale = await work.save(2, "notes.md", base: read.digest, seen: read.version, Self.bytes("three\n"))
        #expect(stale == .filesConflict(id: 2, digest: LocalFilesTests.digest(Self.bytes("two\n"))) && work.text("notes.md") == "two\n")
        let handle = try FileHandle(forWritingTo: URL(filePath: notes))
        let attributes = try FileManager.default.attributesOfItem(atPath: notes)
        try handle.write(contentsOf: Data("TWO\n".utf8))
        try handle.close()
        try FileManager.default.setAttributes([.modificationDate: attributes[.modificationDate]!], ofItemAtPath: notes)
        let sameSize = await work.save(3, "notes.md", base: LocalFilesTests.digest(Self.bytes("two\n")), seen: read.version, Self.bytes("four\n"))
        #expect(sameSize == .filesConflict(id: 3, digest: LocalFilesTests.digest(Self.bytes("TWO\n"))) && work.text("notes.md") == "TWO\n")
        try FileManager.default.removeItem(atPath: notes)
        let gone = await work.save(4, "notes.md", base: LocalFilesTests.digest(Self.bytes("TWO\n")), Self.bytes("five\n"))
        #expect(gone == .filesConflict(id: 4, digest: OpenFile.absent) && !work.exists("notes.md"))
        let taken = await work.save(5, "taken.md", base: OpenFile.absent, Self.bytes("theirs"))
        #expect(taken == Self.refused(5, .exists, "taken.md is already there.") && work.text("taken.md") == "mine")
        #expect(work.temporaries(in: work.sail).isEmpty)
    }

    @Test func aSaveIsRefusedAsTheRunnerRefusesItAndNothingIsWritten() async throws {
        let work = await Workspace()
        let locked = work.disk.file("home/sail/locked.md", "locked")
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: locked)
        work.disk.folder("home/sail/docs")
        #expect(mkfifo(work.sail + "/pipe", 0o600) == 0)
        let lockedRead = await work.read(101, "locked.md")
        let digest = LocalFilesTests.digest(Self.bytes("x"))
        let refused = await work.ask([
            .filesWrite(id: 2, path: work.path("a"), base: OpenFile.absent, seen: "", size: -1),
            .filesWrite(id: 3, path: work.path("a"), base: String(repeating: "A", count: 64), seen: "", size: 1),
            .filesWrite(id: 4, path: work.path("a"), base: digest, seen: "1\u{0}2", size: 1),
            .filesWrite(id: 5, path: work.path("a"), base: OpenFile.absent, seen: "", size: OpenFile.limit + 1),
            .filesWrite(id: 6, path: work.path("bad\nname"), base: OpenFile.absent, seen: "", size: 1),
        ])
        #expect(refused[2] == Self.refused(2, .failed, "A save carries 0 bytes or more."))
        #expect(refused[3] == Self.refused(3, .failed, "A save names the content it was based on: the SHA-256 of a whole read, in lowercase hex, or absent."))
        #expect(refused[4] == Self.refused(4, .failed, "A save names the version it read its base at, which holds no NUL."))
        #expect(refused[5] == Self.refused(5, .tooLarge, "~/sail/a is over the 20 MB Sail reads or saves whole, so it was not saved."))
        #expect(refused[6] == Self.refused(6, .unsafe, "Sail does not make ~/sail/bad\nname: a name it makes is UTF-8 with no control character, and a folder never moves into itself."))
        #expect(await work.save(7, "locked.md", base: lockedRead.digest, Self.bytes("mine")) == Self.refused(7, .notPermitted, "Sail may not change locked.md."))
        #expect(await work.save(8, "docs", base: digest, Self.bytes("x")) == Self.refused(8, .isFolder, "~/sail/docs is a folder, so it is listed, not read."))
        #expect(await work.save(9, "pipe", base: digest, Self.bytes("x")) == Self.refused(9, .notAFile, "~/sail/pipe is not a file (a pipe, a socket or a device), so Sail does not read it."))
        work.panel.files.send([.filesWrite(id: 10, path: work.path("b"), base: OpenFile.absent, seen: "", size: 2), .putChunk(id: 10, offset: 1, bytes: [1])])
        work.panel.files.send([.filesWrite(id: 11, path: work.path("c"), base: OpenFile.absent, seen: "", size: 1), .putChunk(id: 11, offset: 0, bytes: [1, 2])])
        work.panel.files.send([.filesWrite(id: 12, path: work.path("d"), base: OpenFile.absent, seen: "", size: 2), .putChunk(id: 12, offset: 0, bytes: [1]), .putEnd(id: 12, sha256: [])])
        work.panel.files.send([.filesWrite(id: 13, path: work.path("e"), base: OpenFile.absent, seen: "", size: 1), .putChunk(id: 13, offset: 0, bytes: [1]), .putEnd(id: 13, sha256: [1])])
        await work.panel.until { panel in (10 ... 13).allSatisfy { Self.answer($0, in: panel.heard) != nil } }
        #expect(Self.answer(10, in: work.panel.heard) == Self.refused(10, .failed, "~/sail/b was not saved: its bytes did not arrive in order and within its size; nothing was changed."))
        #expect(Self.answer(11, in: work.panel.heard) == Self.refused(11, .failed, "~/sail/c was not saved: its bytes did not arrive in order and within its size; nothing was changed."))
        #expect(Self.answer(12, in: work.panel.heard) == Self.refused(12, .failed, "~/sail/d was not saved: it ended before its size, or twice; nothing was changed."))
        #expect(Self.answer(13, in: work.panel.heard) == Self.refused(13, .failed, "~/sail/e was not saved: the bytes Sail received are not the bytes sent."))
        #expect(work.text("locked.md") == "locked" && ["a", "b", "c", "d", "e", "bad\nname"].allSatisfy { !work.exists($0) })
        #expect(work.temporaries(in: work.sail).isEmpty)
    }

    /// A file larger than a whole read may be is never saved over, its bytes never compared, as no
    /// whole read of it gives a base. The bound is the pane's; a small one proves it here.
    @Test func aFilePastAWholeReadIsNeverSavedOver() async throws {
        let disk = Scratch()
        let home = disk.folder("home"), sail = disk.folder("home/sail")
        disk.file("home/sail/large.log", "0123456789AB")
        let panel = Panel(sail, home: home, readCap: 10)
        await panel.until { $0.tree.rootKnown }
        var upload = FileUpload(id: 1, path: FileName(sail + "/large.log"), base: LocalFilesTests.digest(Array("0123456789AB".utf8)), seen: "", bytes: [1])
        panel.files.send(upload.start())
        await panel.until { Self.answer(1, in: $0.heard) != nil }
        #expect(Self.answer(1, in: panel.heard) == Self.refused(1, .tooLarge, "~/sail/large.log is over the 10 bytes Sail reads or saves whole, so it was not saved."))
        #expect(try String(contentsOfFile: sail + "/large.log", encoding: .utf8) == "0123456789AB")
    }

    @Test func nothingOutsideTheWorkspacesFolderIsTouched() async throws {
        let work = await Workspace()
        let outside = work.disk.folder("home/outside")
        let secret = work.disk.file("home/outside/secret", "secret")
        work.disk.link("home/sail/out", to: outside)
        work.disk.link("home/sail/out-file", to: secret)
        work.disk.link("home/sail/up", to: "..")
        work.disk.folder("home/sail/docs")
        let outsideWords = { (relative: String) in "~/sail/\(relative) is outside ~/sail, so Sail does not go there." }
        let saved = await work.save(11, "out-file", base: LocalFilesTests.digest(Self.bytes("secret")), Self.bytes("mine"))
        #expect(saved == Self.refused(11, .outsideHome, outsideWords("out-file")))
        let made = await work.save(12, "out/new", base: OpenFile.absent, Self.bytes("mine"))
        #expect(made == Self.refused(12, .outsideHome, outsideWords("out/new")))
        let asked = await work.ask([
            .filesCreate(id: 1, path: work.path("out/made"), folder: false), .filesCreate(id: 2, path: work.path("up/made"), folder: true),
            .filesCreate(id: 3, path: work.path("docs/../../made"), folder: false), .filesMove(id: 4, from: work.path("docs"), to: work.path("out/docs")),
            .filesMove(id: 5, from: work.path("out/secret"), to: work.path("secret")), .filesRemove(id: 6, path: work.path("out/secret")),
            .filesRemove(id: 7, path: work.path("docs/..")), .filesCreate(id: 8, path: FileName(outside + "/made"), folder: false),
            .filesRemove(id: 9, path: work.path("out")), .filesCreate(id: 10, path: work.path("docs/"), folder: true),
            .filesRemove(id: 13, path: work.path("docs/.")), .filesMove(id: 14, from: work.path("./docs"), to: work.path("moved")),
        ])
        #expect(asked[1] == Self.refused(1, .outsideHome, outsideWords("out/made")) && asked[2] == Self.refused(2, .outsideHome, outsideWords("up/made")))
        #expect(asked[3] == Self.refused(3, .outsideHome, outsideWords("docs/../../made")) && asked[4] == Self.refused(4, .outsideHome, outsideWords("out/docs")))
        #expect(asked[5] == Self.refused(5, .outsideHome, outsideWords("out/secret")) && asked[6] == Self.refused(6, .outsideHome, outsideWords("out/secret")))
        #expect(asked[7] == Self.refused(7, .outsideHome, outsideWords("docs/..")))
        #expect(asked[8] == Self.refused(8, .outsideHome, "~/outside/made is outside ~/sail, so Sail does not go there."))
        #expect(asked[10] == Self.refused(10, .outsideHome, outsideWords("docs/")))
        #expect(asked[13] == Self.refused(13, .outsideHome, outsideWords("docs/.")) && asked[14] == Self.refused(14, .outsideHome, outsideWords("./docs")) && work.exists("docs"))
        #expect(asked[9] == .filesDone(id: 9) && !work.exists("out"), "a link out of the folder was not removed as itself")
        #expect((try? FileManager.default.contentsOfDirectory(atPath: outside)) == ["secret"] && (try? String(contentsOfFile: secret, encoding: .utf8)) == "secret")
        let sailor = work.disk.folder("home/sailor")
        let bare = String(repeating: "a", count: work.sail.utf8.count + 5)
        let malformed = await work.ask([
            .filesCreate(id: 15, path: FileName(bare), folder: false), .filesMove(id: 16, from: FileName(bare), to: work.path("moved")),
            .filesMove(id: 17, from: work.path("docs"), to: FileName(bare)), .filesRemove(id: 18, path: FileName(bare)),
            .filesCreate(id: 19, path: FileName(sailor + "/made"), folder: false), .filesMove(id: 20, from: work.path("docs"), to: FileName(sailor + "/docs")),
        ])
        let bareWords = "\(bare) is outside ~/sail, so Sail does not go there.", sailorWords = "~/sailor/made is outside ~/sail, so Sail does not go there."
        #expect([15, 16, 17, 18].allSatisfy { malformed[$0] == Self.refused($0, .outsideHome, bareWords) }, "\(malformed)")
        #expect(malformed[19] == Self.refused(19, .outsideHome, sailorWords) && malformed[20] == Self.refused(20, .outsideHome, "~/sailor/docs is outside ~/sail, so Sail does not go there."))
        #expect(await work.save(21, FileName(bare), base: OpenFile.absent, Self.bytes("mine")) == Self.refused(21, .outsideHome, bareWords))
        #expect(await work.save(22, FileName(bare), base: LocalFilesTests.digest(Self.bytes("x")), Self.bytes("mine")) == Self.refused(22, .outsideHome, bareWords))
        #expect(await work.save(23, FileName(sailor + "/made"), base: OpenFile.absent, Self.bytes("mine")) == Self.refused(23, .outsideHome, sailorWords))
        #expect(work.exists("docs") && (try? FileManager.default.contentsOfDirectory(atPath: sailor)) == [] && !FileManager.default.fileExists(atPath: bare))
        #expect((try? FileManager.default.contentsOfDirectory(atPath: work.home).sorted()) == ["outside", "sail", "sailor"])
        chmod(work.sail, 0)
        let unopened = await work.ask(.filesCreate(id: 24, path: FileName(sailor + "/made"), folder: false))
        chmod(work.sail, 0o755)
        #expect(unopened == Self.refused(24, .outsideHome, sailorWords), "a path outside was refused only when the folder opened")
    }

    /// Names are bytes, as the runner's: one with spaces, a leading dash or 255 bytes is made,
    /// moved and deleted as itself; one Sail does not make (a newline, not UTF-8) is refused as a
    /// new name, yet moved and deleted as itself when it is there already.
    @Test func oddNamesAreTakenAsTheirBytes() async throws {
        let work = await Workspace()
        let long = String(repeating: "n", count: 255)
        let made = await work.ask([
            .filesCreate(id: 1, path: work.path("with spaces"), folder: false), .filesCreate(id: 2, path: work.path("-dash"), folder: true),
            .filesCreate(id: 3, path: work.path(long), folder: false), .filesCreate(id: 4, path: work.path(long + "x"), folder: false),
            .filesCreate(id: 5, path: work.path("new\nline"), folder: false), .filesCreate(id: 6, path: FileName(Array((work.sail + "/bad").utf8) + [0xFF]), folder: false),
            .filesCreate(id: 7, path: work.path(".sail-save-abcdefghij.part"), folder: false),
        ])
        #expect(made[1] == .filesDone(id: 1) && made[2] == .filesDone(id: 2) && made[3] == .filesDone(id: 3))
        #expect(made[4] == Self.refused(4, .failed, "Sail could not change ~/sail/\(long)x; nothing was changed."))
        #expect(made[5] == Self.refused(5, .unsafe, "Sail does not make ~/sail/new\nline: a name it makes is UTF-8 with no control character, and a folder never moves into itself."))
        #expect(made[6] == Self.refused(6, .unsafe, "Sail does not make ~/sail/bad\u{FFFD}: a name it makes is UTF-8 with no control character, and a folder never moves into itself."))
        #expect(made[7] == Self.refused(7, .unsafe, "Sail does not make ~/sail/.sail-save-abcdefghij.part: a name it makes is UTF-8 with no control character, and a folder never moves into itself."))
        work.disk.file("home/sail/there\nalready", "x")
        let moved = await work.ask([
            .filesMove(id: 8, from: work.path("with spaces"), to: work.path("-dash/with spaces")), .filesMove(id: 9, from: work.path(long), to: work.path("-dash/" + long)),
            .filesMove(id: 10, from: work.path("there\nalready"), to: work.path("plain")), .filesMove(id: 11, from: work.path("plain"), to: work.path("back\nagain")),
        ])
        #expect(moved[8] == .filesDone(id: 8) && moved[9] == .filesDone(id: 9) && moved[10] == .filesDone(id: 10))
        #expect(moved[11] == Self.refused(11, .unsafe, "Sail does not make ~/sail/back\nagain: a name it makes is UTF-8 with no control character, and a folder never moves into itself."))
        #expect(work.exists("-dash/with spaces") && work.exists("-dash/" + long) && work.text("plain") == "x")
        work.disk.file("home/sail/gone\nnext", "x")
        let removed = await work.ask([.filesRemove(id: 13, path: work.path("-dash")), .filesRemove(id: 14, path: work.path("gone\nnext"))])
        #expect(removed[13] == .filesDone(id: 13) && removed[14] == .filesDone(id: 14) && !work.exists("-dash") && !work.exists("gone\nnext"))
    }

    #if os(Linux)
    /// A name that is not UTF-8, there already, is moved and deleted as its bytes, and the name a
    /// lossy reading would give it is never touched. (A Mac's disk holds only UTF-8 names.)
    @Test func aNameThatIsNotUTF8IsMovedAndDeletedAsItsBytes() async throws {
        let work = await Workspace()
        let invalid = FileName(Array((work.sail + "/bad").utf8) + [0xFF]), other = FileName(Array((work.sail + "/odd").utf8) + [0xFE])
        for name in [invalid, other] {
            let created = (name.bytes + [0]).withUnsafeBufferPointer { $0.withMemoryRebound(to: CChar.self) { open($0.baseAddress!, O_CREAT | O_WRONLY | O_EXCL, 0o644) } }
            #expect(created >= 0)
            close(created)
        }
        work.disk.file("home/sail/bad\u{FFFD}", "lookalike")
        work.disk.file("home/sail/odd\u{FFFD}", "lookalike")
        let asked = await work.ask([.filesMove(id: 1, from: invalid, to: work.path("valid")), .filesRemove(id: 2, path: other)])
        #expect(asked[1] == .filesDone(id: 1) && asked[2] == .filesDone(id: 2) && work.exists("valid"))
        if case .success = LocalDisk.node(other.bytes, following: false) { Issue.record("a name not UTF-8 was not deleted") }
        #expect(work.text("bad\u{FFFD}") == "lookalike" && work.text("odd\u{FFFD}") == "lookalike")
    }
    #endif

    @Test func aReadOnlyFolderIsSaidInLocalWordsAndNothingIsChanged() async throws {
        let work = await Workspace()
        work.disk.file("home/sail/shut/inside.md", "inside")
        let shut = work.sail + "/shut"
        let read = await work.read(101, "shut/inside.md")
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: shut)
        let asked = await work.ask([
            .filesCreate(id: 2, path: work.path("shut/new"), folder: false), .filesCreate(id: 3, path: work.path("shut/folder"), folder: true),
            .filesMove(id: 4, from: work.path("shut/inside.md"), to: work.path("inside.md")),
        ])
        let words = Self.refused(0, .notPermitted, LocalWords.mayNotChange("new"))
        #expect(words == Self.refused(0, .notPermitted, "Sail may not change new."))
        #expect(asked[2] == Self.refused(2, .notPermitted, "Sail may not change new.") && asked[3] == Self.refused(3, .notPermitted, "Sail may not change folder."))
        #expect(asked[4] == Self.refused(4, .notPermitted, "Sail may not change inside.md."))
        #expect(await work.save(5, "shut/inside.md", base: read.digest, seen: read.version, Self.bytes("mine")) == Self.refused(5, .notPermitted, "Sail may not change inside.md."))
        #expect(await work.save(6, "shut/made.md", base: OpenFile.absent, Self.bytes("mine")) == Self.refused(6, .notPermitted, "Sail may not change made.md."))
        #expect((try? FileManager.default.contentsOfDirectory(atPath: shut)) == ["inside.md"] && work.text("shut/inside.md") == "inside")
    }

    /// A save's temporary is never listed, and one an ended app left is removed by the next save
    /// in its folder once it is older than a save ever takes; a fresh one, and a person's own
    /// `.sail-save-notes`, stay.
    @Test func aTemporaryIsNeverListedAndAStaleOneIsSweptByTheNextSave() async throws {
        let work = await Workspace()
        let stale = work.disk.file("home/sail/.sail-save-AAAAAAAAAA.part", "stale")
        work.disk.file("home/sail/.sail-save-BBBBBBBBBB.part", "fresh")
        work.disk.file("home/sail/.sail-save-notes", "mine")
        work.disk.file("home/sail/.sail-save-ABCDEFGHIJK.part", "mine")
        work.disk.file("home/sail/.sail-save-AB-DEFGHIJ.part", "mine")
        let link = work.disk.link("home/sail/.sail-save-CCCCCCCCCC.part", to: "stale")
        let old = timespec(tv_sec: time(nil) - Int(LocalFiles.staleSeconds) - 60, tv_nsec: 0)
        for aged in [stale, link] {
            #expect(utimensat(AT_FDCWD, aged, [old, old], AT_SYMLINK_NOFOLLOW) == 0)
        }
        let listing = work.panel.files.listing(1, FileName(work.sail))
        guard case let .filesListing(listed) = listing else { Issue.record("\(listing)"); return }
        #expect(Set(listed.entries.map(\.name)) == [".sail-save-AB-DEFGHIJ.part", ".sail-save-ABCDEFGHIJK.part", ".sail-save-notes"], "\(listed.entries.map(\.name))")
        let saved = await work.save(2, "new.md", base: OpenFile.absent, Self.bytes("new"))
        guard case .filesWritten = saved else { Issue.record("\(saved)"); return }
        #expect(Set(work.temporaries(in: work.sail)) == [".sail-save-AB-DEFGHIJ.part", ".sail-save-ABCDEFGHIJK.part", ".sail-save-BBBBBBBBBB.part", ".sail-save-CCCCCCCCCC.part", ".sail-save-notes"])
    }

    /// A full disk says the bytes free only when they are fewer than the save needs, as the
    /// runner's; any other failure to write the temporary is said as what it is.
    @Test func aFullDiskIsSaidAsTheRunnerSaysIt() {
        let files = LocalFiles(folder: "/Users/ud/sail", named: "sail", home: "/Users/ud")
        let path = FileName("/Users/ud/sail/notes.md")
        #expect(files.unwritten(1, path, size: 100, LocalDisk.Failure(code: ENOSPC), free: 40)
            == Self.refused(1, .noSpace, "~/sail/notes.md was not saved: sail's disk has 40 bytes free and the save needs 100; nothing was changed."))
        #expect(files.unwritten(2, path, size: 100, LocalDisk.Failure(code: EDQUOT), free: 4096)
            == Self.refused(2, .noSpace, "~/sail/notes.md was not saved: sail's disk or its quota is full; nothing was changed."))
        #expect(files.unwritten(3, path, size: 100, LocalDisk.Failure(code: EIO), free: 4096) == Self.refused(3, .failed, "Sail could not save ~/sail/notes.md; nothing was changed."))
    }

    /// A write cancelled before it is answered is never answered, its bytes dropped; an id under
    /// way is refused, as the runner's host refuses it; what git says changed is refused in one
    /// sentence.
    @Test func aCancelledWriteIsNotAnsweredAndGitsChangesAreRefused() async throws {
        let work = await Workspace()
        LocalFiles.writer.suspend()
        work.panel.files.send([.filesCreate(id: 1, path: work.path("cancelled"), folder: false), .filesCancel(id: 1), .filesCreate(id: 2, path: work.path("twice"), folder: false)])
        work.panel.files.send([.filesCreate(id: 2, path: work.path("again"), folder: false)])
        work.panel.files.send([.filesWrite(id: 3, path: work.path("dropped"), base: OpenFile.absent, seen: "", size: 1), .putCancel(id: 3), .putChunk(id: 3, offset: 0, bytes: [1]), .putEnd(id: 3, sha256: [])])
        work.panel.files.send([.filesWrite(id: 2, path: work.path("third"), base: OpenFile.absent, seen: "", size: 1)])
        work.panel.files.send([.filesChanges(id: 4), .filesDiff(id: 5, path: work.path("x"))])
        LocalFiles.writer.resume()
        await work.panel.until { panel in [2, 4, 5].allSatisfy { Self.answer($0, in: panel.heard) != nil } && panel.heard.contains(.filesDone(id: 2)) }
        let created = await work.ask(.filesCreate(id: 6, path: work.path("after"), folder: false))
        #expect(created == .filesDone(id: 6))
        #expect(Self.answer(1, in: work.panel.heard) == nil && Self.answer(3, in: work.panel.heard) == nil && !work.panel.heard.contains { if case .putAck(3, _) = $0 { true } else { false } })
        let twice = work.panel.heard.filter { if case .filesRefused(2, _, _) = $0 { true } else { false } }
        #expect(twice == Array(repeating: Self.refused(2, .failed, "Request 2 is under way already, so this one was not started."), count: 2), "\(twice)")
        #expect(Self.answer(4, in: work.panel.heard) == Self.refused(4, .failed, "Sail does not show git's changes on this Mac.") && Self.answer(5, in: work.panel.heard) == Self.refused(5, .failed, "Sail does not show git's changes on this Mac."))
        #expect(!work.exists("cancelled") && work.exists("twice") && !work.exists("again") && !work.exists("dropped") && !work.exists("third"))
    }

    /// A file changed while a save hashed it, by a program outside Sail, is a conflict with what
    /// it holds now; a file that cannot be hashed writes nothing. Neither leaves a temporary. (A
    /// change within the same tick of the disk's clock as the one before it is the stated gap, as
    /// on a runner: the file is aged first.)
    @Test func aFileChangedWhileItIsHashedIsAConflict() async throws {
        let work = await Workspace()
        let notes = work.disk.file("home/sail/notes.md", "one\n")
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -60)], ofItemAtPath: notes)
        let base = LocalFilesTests.digest(Self.bytes("one\n"))
        let save = LocalFiles.Save(path: work.path("notes.md"), base: base, size: 4, bytes: Self.bytes("two\n"))
        let changed = work.panel.files.replaced(1, save, digest: "") { place in
            defer { try? Data("ONE\n".utf8).write(to: URL(filePath: notes)) }
            return work.panel.files.contentDigest(of: place)
        }
        #expect(changed == .filesConflict(id: 1, digest: LocalFilesTests.digest(Self.bytes("ONE\n"))) && work.text("notes.md") == "ONE\n")
        let unread = work.panel.files.replaced(2, LocalFiles.Save(path: save.path, base: LocalFilesTests.digest(Self.bytes("ONE\n")), size: 4, bytes: save.bytes), digest: "") { _ in
            .failure(LocalDisk.Failure(code: EIO))
        }
        #expect(unread == Self.refused(2, .failed, "Sail could not save ~/sail/notes.md; nothing was changed.") && work.text("notes.md") == "ONE\n")
        #expect(work.temporaries(in: work.sail).isEmpty)
    }

    /// A file made read-only while it is hashed is not saved over, as the runner's looks again
    /// just before its rename.
    @Test func aFileMadeReadOnlyWhileItIsHashedIsNotSavedOver() async throws {
        let work = await Workspace()
        let notes = work.disk.file("home/sail/notes.md", "one\n")
        let save = LocalFiles.Save(path: work.path("notes.md"), base: LocalFilesTests.digest(Self.bytes("one\n")), size: 4, bytes: Self.bytes("two\n"))
        let answer = work.panel.files.replaced(1, save, digest: "") { place in
            defer { chmod(notes, 0o444) }
            return work.panel.files.contentDigest(of: place)
        }
        #expect(answer == Self.refused(1, .notPermitted, "Sail may not change notes.md.") && work.text("notes.md") == "one\n")
        #expect(work.temporaries(in: work.sail).isEmpty)
    }

    /// A file deleted while it is hashed, or its name made a link meanwhile, changed: a conflict,
    /// never a refusal that blames permissions.
    @Test func aFileDeletedOrMadeALinkWhileItIsHashedIsAConflict() async throws {
        let work = await Workspace()
        let notes = work.disk.file("home/sail/notes.md", "one\n")
        work.disk.file("home/sail/other.md", "other\n")
        let save = LocalFiles.Save(path: work.path("notes.md"), base: LocalFilesTests.digest(Self.bytes("one\n")), size: 4, bytes: Self.bytes("two\n"))
        let deleted = work.panel.files.replaced(1, save, digest: "") { place in
            defer { unlink(notes) }
            return work.panel.files.contentDigest(of: place)
        }
        #expect(deleted == .filesConflict(id: 1, digest: OpenFile.absent) && !work.exists("notes.md"))
        work.disk.file("home/sail/notes.md", "one\n")
        var linked = false
        let swapped = work.panel.files.replaced(2, save, digest: "") { place in
            defer {
                if !linked { linked = unlink(notes) == 0 && symlink("other.md", notes) == 0 }
            }
            return work.panel.files.contentDigest(of: place)
        }
        guard case .filesConflict(2, _) = swapped else { Issue.record("\(swapped)"); return }
        #expect(linked && work.text("other.md") == "other\n" && work.temporaries(in: work.sail).isEmpty)
    }

    /// A file Sail may no longer read when its temporary takes what it carries is refused in
    /// words: nothing Sail could compare changed, so it is no conflict.
    @Test func aFileWhoseModeCannotBeTakenIsRefusedNotAConflict() async throws {
        let work = await Workspace()
        let notes = work.disk.file("home/sail/notes.md", "one\n")
        let save = LocalFiles.Save(path: work.path("notes.md"), base: LocalFilesTests.digest(Self.bytes("one\n")), size: 4, bytes: Self.bytes("two\n"))
        let answer = work.panel.files.replaced(1, save, digest: "") { place in
            defer { chmod(notes, 0o200) }
            return work.panel.files.contentDigest(of: place)
        }
        chmod(notes, 0o600)
        #expect(answer == Self.refused(1, .notPermitted, "Sail may not change notes.md.") && work.text("notes.md") == "one\n")
        #expect(work.temporaries(in: work.sail).isEmpty)
    }

    /// A save's temporary is removed as the file it is, by its name alone: a folder found at its
    /// name is never deleted with what it holds.
    @Test func aTemporaryIsRemovedAsAFileNeverAsAFolder() async throws {
        let work = await Workspace()
        work.disk.file("home/sail/notes.md", "one\n")
        let save = LocalFiles.Save(path: work.path("notes.md"), base: LocalFilesTests.digest(Self.bytes("one\n")), size: 4, bytes: Self.bytes("two\n"))
        var planted = ""
        let answer = work.panel.files.replaced(1, save, digest: "") { _ in
            guard planted.isEmpty, let name = work.temporaries(in: work.sail).first, unlink(work.sail + "/" + name) == 0 else { return .success("other") }
            planted = work.disk.file("home/sail/" + name + "/person.md", "theirs")
            #if os(macOS)
            Self.permitted(work.sail + "/" + name, Self.deniesDelete)
            #endif
            return .success("other")
        }
        #expect(answer == .filesConflict(id: 1, digest: "other") && (try? String(contentsOfFile: planted, encoding: .utf8)) == "theirs")
        #if os(macOS)
        let folder = (planted as NSString).deletingLastPathComponent
        #expect(Self.permissions(folder).contains("deny"), "a folder at a temporary's name had its access list cleared")
        Self.permitted(folder, nil)
        #endif
        #expect(work.text("notes.md") == "one\n")
    }

    /// A save's bytes are in a temporary only its owner may read until, just before its rename,
    /// it takes the mode of the file it replaces: a file only its owner may read is never, at any
    /// moment, in one others may.
    @Test func aSavesBytesAreItsOwnersAloneUntilTheyTakeTheFilesMode() async throws {
        let work = await Workspace()
        for (id, name, mode) in [(Int32(1), ".env", mode_t(0o600)), (2, "notes.md", 0o644)] {
            chmod(work.disk.file("home/sail/" + name, "one\n"), mode)
            var held: [Int32] = []
            let save = LocalFiles.Save(path: work.path(name), base: LocalFilesTests.digest(Self.bytes("one\n")), size: 4, bytes: Self.bytes("two\n"))
            let answer = work.panel.files.replaced(id, save, digest: "") { place in
                held = work.temporaries(in: work.sail).compactMap { try? LocalDisk.node(Array((work.sail + "/" + $0).utf8), following: false).get().mode }
                return work.panel.files.contentDigest(of: place)
            }
            guard case .filesWritten(id, _, _) = answer else { Issue.record("\(answer)"); continue }
            #expect(held == [0o600], "\(name)'s temporary held its bytes as \(held.map { String($0, radix: 8) })")
            #expect(work.text(name) == "two\n" && (try? LocalDisk.node(work.path(name).bytes, following: false).get().mode) == Int32(mode))
        }
        #expect(work.temporaries(in: work.sail).isEmpty)
    }

    /// A save drops the set-user-id and set-group-id bits, as any write to a file drops them, and
    /// keeps the file's group where Sail may set it.
    @Test func aSaveDropsTheSetIDBitsAndKeepsTheGroup() async throws {
        let work = await Workspace()
        let run = work.disk.file("home/sail/run.sh", "one\n")
        var folder = stat()
        stat(work.sail, &folder)
        var groups = [gid_t](repeating: 0, count: Int(getgroups(0, nil)))
        let held = Int(getgroups(Int32(groups.count), &groups))
        groups = Array(groups.prefix(max(held, 0)))
        let other = groups.first { $0 != folder.st_gid && $0 != getegid() && chown(run, uid_t.max, $0) == 0 }
        #expect(chmod(run, 0o6775) == 0)
        let read = await work.read(101, "run.sh")
        guard case .filesWritten = await work.save(1, "run.sh", base: read.digest, seen: read.version, Self.bytes("two\n")) else { Issue.record("not saved"); return }
        var saved = stat()
        stat(run, &saved)
        #expect(work.text("run.sh") == "two\n" && saved.st_mode & 0o7777 == 0o775, "\(String(saved.st_mode & 0o7777, radix: 8))")
        if let other { #expect(saved.st_gid == other, "the file's group \(other) became \(saved.st_gid)") }
    }

    /// The mode a save's new bytes take: the file's, less the set-id bits, and less its group's
    /// bits when the file's group could not be kept, so no other group gains them.
    @Test func aModeTakenOntoNewBytesNeverGivesAnotherGroupItsBits() {
        #expect(LocalDisk.carried(0o6775, inItsGroup: true) == 0o775)
        #expect(LocalDisk.carried(0o6775, inItsGroup: false) == 0o705)
        #expect(LocalDisk.carried(0o1664, inItsGroup: false) == 0o1604)
    }

    #if os(macOS)
    /// A save on a Mac keeps what the file carried beyond its bytes, as a Mac's own save does: its
    /// extended attributes (Finder's tags and comments among them), its creation date and whether
    /// Finder hides it.
    @Test func aSaveOnAMacKeepsTheFilesAttributesAndCreationDate() async throws {
        let work = await Workspace()
        let notes = work.disk.file("home/sail/notes.md", "one\n")
        let tag = Array("red".utf8), created = Date(timeIntervalSince1970: 1_000_000_000)
        #expect(setxattr(notes, "sail.kept", tag, tag.count, 0, XATTR_NOFOLLOW) == 0)
        try FileManager.default.setAttributes([.creationDate: created], ofItemAtPath: notes)
        #expect(chflags(notes, UInt32(UF_HIDDEN)) == 0)
        let read = await work.read(101, "notes.md")
        guard case .filesWritten = await work.save(1, "notes.md", base: read.digest, seen: read.version, Self.bytes("two\n")) else { Issue.record("not saved"); return }
        var kept = [UInt8](repeating: 0, count: 8)
        let count = getxattr(notes, "sail.kept", &kept, kept.count, 0, XATTR_NOFOLLOW)
        #expect(work.text("notes.md") == "two\n" && count == tag.count && Array(kept.prefix(max(count, 0))) == tag)
        #expect(try FileManager.default.attributesOfItem(atPath: notes)[.creationDate] as? Date == created)
        var saved = stat()
        lstat(notes, &saved)
        #expect(saved.st_flags & UInt32(UF_HIDDEN) != 0, "Finder shows a file it hid")
    }

    /// A save of a file whose access list denies its delete is refused, as the rename over it is,
    /// and leaves no temporary: one that took that list has it cleared before it is removed.
    @Test func aFileThatDeniesItsDeleteIsNotSavedOverAndLeavesNoTemporary() async throws {
        let work = await Workspace()
        let notes = work.disk.file("home/sail/notes.md", "one\n")
        defer {
            for path in [notes] + work.temporaries(in: work.sail).map({ work.sail + "/" + $0 }) {
                Self.permitted(path, nil)
            }
        }
        Self.permitted(notes, Self.deniesDelete)
        #expect(Self.permissions(notes).contains("deny"))
        let read = await work.read(101, "notes.md")
        let saved = await work.save(1, "notes.md", base: read.digest, seen: read.version, Self.bytes("two\n"))
        #expect(saved == Self.refused(1, .notPermitted, "Sail may not change notes.md.") && work.text("notes.md") == "one\n")
        #expect(work.temporaries(in: work.sail).isEmpty, "a temporary that denies its delete was left")
    }

    /// Everyone denied the delete of what an access list is set on.
    static let deniesDelete = "!#acl 1\ngroup:ABCDEFAB-CDEF-ABCD-EFAB-CDEF0000000C:everyone:12:deny:delete\n"

    /// `path`'s access list set from `text`, or emptied for nil; never through a link.
    static func permitted(_ path: String, _ text: String?) {
        let made: acl_t? = if let text { acl_from_text(text) } else { acl_init(0) }
        guard let list = made else {
            Issue.record("\(text ?? "") is no access list")
            return
        }
        defer { acl_free(UnsafeMutableRawPointer(list)) }
        #expect(acl_set_link_np(path, ACL_TYPE_EXTENDED, list) == 0, "\(path): \(String(cString: strerror(errno)))")
    }

    /// `path`'s access list as text, empty when it has none.
    static func permissions(_ path: String) -> String {
        guard let list = acl_get_link_np(path, ACL_TYPE_EXTENDED) else { return "" }
        defer { acl_free(UnsafeMutableRawPointer(list)) }
        guard let text = acl_to_text(list, nil) else { return "" }
        defer { acl_free(text) }
        return String(cString: text)
    }
    #endif

    /// Two saves on one base, asked together: exactly one is written, the other is a conflict, as
    /// the writes of one workspace go one at a time.
    @Test func twoSavesOnOneBaseNeverBothWin() async throws {
        let work = await Workspace()
        work.disk.file("home/sail/notes.md", "one\n")
        let read = await work.read(101, "notes.md")
        LocalFiles.writer.suspend()
        for (id, text) in [(Int32(1), "mine\n"), (2, "theirs\n")] {
            var upload = FileUpload(id: id, path: work.path("notes.md"), base: read.digest, seen: read.version, bytes: Self.bytes(text))
            work.panel.files.send(upload.start())
        }
        LocalFiles.writer.resume()
        await work.panel.until { panel in Self.answer(1, in: panel.heard) != nil && Self.answer(2, in: panel.heard) != nil }
        guard case .filesWritten = Self.answer(1, in: work.panel.heard) else { Issue.record("\(work.panel.heard)"); return }
        #expect(Self.answer(2, in: work.panel.heard) == .filesConflict(id: 2, digest: LocalFilesTests.digest(Self.bytes("mine\n"))) && work.text("notes.md") == "mine\n")
    }

    /// A name moved onto another name of the same file, a hard link in this folder or another, is
    /// taken, as the runner's says, and so is another file whose name differs only in case: only a
    /// name in another case of the same file, in its own folder, on a disk that holds the two as
    /// one, is renamed.
    @Test func aNameMovedOntoAnotherNameOfTheSameFileIsTaken() async throws {
        let work = await Workspace()
        let one = work.disk.file("home/sail/one", "x")
        work.disk.folder("home/sail/docs")
        try FileManager.default.linkItem(atPath: one, toPath: work.sail + "/two")
        try FileManager.default.linkItem(atPath: one, toPath: work.sail + "/docs/One")
        #if os(Linux)
        work.disk.file("home/sail/case", "lower")
        work.disk.file("home/sail/CASE", "upper")
        let recased = await work.ask(.filesMove(id: 3, from: work.path("case"), to: work.path("CASE")))
        #expect(recased == Self.refused(3, .exists, "CASE is already there.") && work.text("CASE") == "upper" && work.text("case") == "lower")
        let lower = work.disk.file("home/sail/x", "x")
        try FileManager.default.linkItem(atPath: lower, toPath: work.sail + "/X")
        let linked = await work.ask(.filesMove(id: 4, from: work.path("x"), to: work.path("X")))
        #expect(linked == Self.refused(4, .exists, "X is already there.") && work.exists("x") && work.exists("X"))
        #endif
        let moved = await work.ask([.filesMove(id: 1, from: work.path("one"), to: work.path("two")), .filesMove(id: 2, from: work.path("one"), to: work.path("docs/One"))])
        #expect(moved[1] == Self.refused(1, .exists, "two is already there.") && moved[2] == Self.refused(2, .exists, "One is already there."))
        #expect(work.exists("one") && work.exists("two") && work.exists("docs/One"))
    }

    /// What the disk refuses of a move is said as the runner's says it, another disk among them,
    /// which no scratch folder can show.
    @Test func aMoveTheDiskRefusesIsSaidAsTheRunnerSaysIt() {
        let files = LocalFiles(folder: "/Users/ud/sail", named: "sail", home: "/Users/ud")
        let from = FileName("/Users/ud/sail/a"), to = FileName("/Users/ud/sail/b/a")
        #expect(files.unmoved(1, from, to, LocalDisk.Failure(code: EXDEV)) == Self.refused(1, .failed, "~/sail/a is on another disk than ~/sail/b/a would be, so Sail does not move it; nothing was changed."))
        #expect(files.unmoved(2, from, to, LocalDisk.Failure(code: EINVAL)) == Self.refused(2, .unsafe, "Sail does not make ~/sail/a: a name it makes is UTF-8 with no control character, and a folder never moves into itself."))
        #expect(files.unmoved(3, from, to, LocalDisk.Failure(code: ENOTEMPTY)) == Self.refused(3, .exists, "a is already there."))
        #expect(files.unmoved(4, from, to, LocalDisk.Failure(code: EACCES)) == Self.refused(4, .notPermitted, "Sail may not change a."))
        #expect(files.unmoved(5, from, to, LocalDisk.Failure(code: EIO)) == Self.refused(5, .failed, "Sail could not change ~/sail/a; nothing was changed."))
        #expect(files.unmoved(6, from, to, LocalDisk.Failure(code: ENOTSUP)) == Self.refused(6, .failed, "This disk cannot rename without replacing, so Sail does not rename or move here."))
    }

    /// A write takes one name in a folder, never `.`, `..`, an empty name or a path; a delete
    /// never leaves its folder's disk, which no scratch folder can show but by naming another.
    @Test func aWriteTakesOneNameAndADeleteStaysOnItsDisk() throws {
        let disk = Scratch()
        let sail = disk.folder("sail")
        disk.file("sail/docs/guide.md", "guide")
        disk.file("sail/plain", "plain")
        let place = try LocalDisk.real(Array(sail.utf8)).flatMap(LocalDisk.Place.folder).get()
        #expect([".", "..", "", "a/b", "a\u{0}"].allSatisfy { place.spot(Array($0.utf8)) == nil })
        let docs = try #require(place.spot(Array("docs".utf8)))
        let folder = open(sail, O_RDONLY | O_DIRECTORY)
        defer { close(folder) }
        for name in ["docs", "plain"] {
            LocalDisk.removing(folder, Array(name.utf8), try LocalDisk.node(Array((sail + "/" + name).utf8), following: false).get(), device: -1)
        }
        #expect(FileManager.default.fileExists(atPath: sail + "/docs/guide.md"), "a folder on another disk was removed")
        docs.remove()
        #expect(!FileManager.default.fileExists(atPath: sail + "/plain") && !FileManager.default.fileExists(atPath: sail + "/docs"))
    }

    #if os(macOS)
    /// On a disk that holds names in any case as one, a name renamed to itself in another case is
    /// renamed, not refused as taken.
    @Test func aNameRenamedInAnotherCaseIsRenamed() async throws {
        let work = await Workspace()
        work.disk.file("home/sail/readme.md", "read me")
        let moved = await work.ask(.filesMove(id: 1, from: work.path("readme.md"), to: work.path("README.md")))
        #expect(moved == .filesDone(id: 1) && (try? FileManager.default.contentsOfDirectory(atPath: work.sail)) == ["README.md"])
    }
    #endif
}
#endif
