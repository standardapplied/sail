import Foundation
import SailAPI
@testable import SailFiles
import SailKitTestSupport
import SailTerminal
import SailTerminalWire
import Synchronization
import Testing

/// A download into a folder of this machine's disk from a played runner door speaking the files
/// frames: a file read in ranges and placed whole under its name with the permissions and time it
/// had; a taken name never written over; a cut link kept and gone on from; Stop, a changed file
/// and damaged bytes leaving nothing; the folder's room and its permission said before a byte.
@Suite(.timeLimit(.minutes(1))) struct FileDownloadTests {
    static let home = "/home/dev/workspace"

    static func request(_ disk: DropDisk, _ names: [String]) -> DownloadRequest {
        DownloadRequest(project: "harbor", workspace: "dock", paths: names.map { FileName("\(home)/\($0)") }, folder: disk.root.path)
    }

    static func download(_ door: FakeRunnerDoor, _ request: DownloadRequest, range: Int64 = 100_000, room: Int64? = nil) -> FileDownload {
        FileDownload(request, door: .runner(FilesSessionTests.Desk(door)), on: .mac, timeout: Patience.answer, range: range, room: { _ in room }, stage: stage)
    }

    /// Where a test's temporary files go: a folder beside the one downloaded into, made when asked.
    static let stage: @Sendable (String) throws -> String = { folder in
        let stage = folder + ".stage"
        try FileManager.default.createDirectory(atPath: stage, withIntermediateDirectories: true)
        return stage
    }

    /// What this process withholds from a file it makes.
    static let withheld: Int = {
        let mask = umask(0)
        umask(mask)
        return Int(mask)
    }()

    /// Everything a download has on this machine: what is in its folder, then its temporary files.
    static func held(_ disk: DropDisk) throws -> [String] {
        try held(at: disk.root.path)
    }

    static func held(at root: String) throws -> [String] {
        let staged = (try? FileManager.default.contentsOfDirectory(atPath: root + ".stage")) ?? []
        return try FileManager.default.contentsOfDirectory(atPath: root).sorted() + staged
    }

    /// Whether the folder `held` opens still stands at `path`: a folder held open keeps its inode,
    /// so another folder made at the same path since is told apart from it.
    static func stands(_ path: String, as held: Int32) -> Bool {
        var mine = stat(), now = stat()
        return fstat(held, &mine) == 0 && stat(path, &now) == 0 && mine.st_dev == now.st_dev && mine.st_ino == now.st_ino
    }

    static func placed(_ disk: DropDisk) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: disk.root.path).sorted()
    }

    static func reads(_ door: FakeRunnerDoor) -> [Int64] {
        door.filesReceived.compactMap { if case let .filesRead(_, _, offset, _) = $0 { offset } else { nil } }
    }

    static func failure(_ outcome: FileDownload.Outcome) -> (words: String, held: FileDownload.Held?)? {
        if case let .failed(words, held) = outcome { (words, held) } else { nil }
    }

    @Test func aFileIsReadInRangesAndPlacedWholeUnderItsName() async throws {
        let door = try FakeRunnerDoor(), disk = try DropDisk(), bytes = FileDropTests.bytes(250_000, seed: 3)
        door.setFile("\(Self.home)/notes.md", bytes)
        let download = Self.download(door, Self.request(disk, ["notes.md"]))
        let last = Mutex<FileDrop.Progress?>(nil)
        let watching = Task { for await progress in download.progress { last.withLock { $0 = progress } } }
        #expect(await download.run() == .downloaded([disk.path("notes.md")]))
        await watching.value
        #expect(try Self.held(disk) == ["notes.md"])
        #expect(try Array(Data(contentsOf: URL(filePath: disk.path("notes.md")))) == bytes)
        #expect(Self.reads(door) == [0, 100_000, 200_000])
        #expect(last.withLock { $0 } == FileDrop.Progress(items: 0, bytes: 250_000, totalItems: 1, totalBytes: 250_000, resuming: false))
        let attributes = try FileManager.default.attributesOfItem(atPath: disk.path("notes.md"))
        #expect(attributes[.posixPermissions] as? Int == 0o644)
        #expect(attributes[.modificationDate] as? Date == Date(timeIntervalSince1970: 0))
    }

    @Test func anEmptyFileIsPlacedEmpty() async throws {
        let door = try FakeRunnerDoor(), disk = try DropDisk()
        door.setFile("\(Self.home)/empty", [])
        #expect(await Self.download(door, Self.request(disk, ["empty"])).run() == .downloaded([disk.path("empty")]))
        #expect(try Data(contentsOf: URL(filePath: disk.path("empty"))).isEmpty)
    }

    @Test func aTakenNameIsNeverWrittenOverTheFileIsNumberedAsFinderDoes() async throws {
        let door = try FakeRunnerDoor(), disk = try DropDisk()
        try disk.file("notes.md", Array("mine".utf8))
        try disk.file("notes 2.md", Array("mine too".utf8))
        door.setFile("\(Self.home)/notes.md", Array("theirs".utf8))
        #expect(await Self.download(door, Self.request(disk, ["notes.md"])).run() == .downloaded([disk.path("notes 3.md")]))
        #expect(try Self.held(disk) == ["notes 2.md", "notes 3.md", "notes.md"])
        #expect(try String(contentsOfFile: disk.path("notes.md"), encoding: .utf8) == "mine")
        #expect(try String(contentsOfFile: disk.path("notes 2.md"), encoding: .utf8) == "mine too")
        #expect(try String(contentsOfFile: disk.path("notes 3.md"), encoding: .utf8) == "theirs")
    }

    @Test func severalFilesLandInOrderEachCounted() async throws {
        let door = try FakeRunnerDoor(), disk = try DropDisk()
        door.setFile("\(Self.home)/a.txt", Array("one".utf8))
        door.setFile("\(Self.home)/docs/a.txt", Array("three".utf8))
        door.setFile("\(Self.home)/b.txt", Array("twenty".utf8))
        let download = Self.download(door, Self.request(disk, ["a.txt", "docs/a.txt", "b.txt"]))
        let seen = Mutex<[FileDrop.Progress]>([])
        let watching = Task { for await progress in download.progress { seen.withLock { $0.append(progress) } } }
        #expect(await download.run() == .downloaded([disk.path("a.txt"), disk.path("a 2.txt"), disk.path("b.txt")]))
        await watching.value
        #expect(try String(contentsOfFile: disk.path("a 2.txt"), encoding: .utf8) == "three")
        #expect(seen.withLock { $0.last } == FileDrop.Progress(items: 2, bytes: 14, totalItems: 3, totalBytes: 14, resuming: false))
    }

    @Test func aCutLinkKeepsWhatCameAndTheNextRunGoesOnFromThatByte() async throws {
        let door = try FakeRunnerDoor(), disk = try DropDisk(), bytes = FileDropTests.bytes(250_000, seed: 5)
        door.setFile("\(Self.home)/first.bin", Array("done".utf8))
        door.setFile("\(Self.home)/big.bin", bytes)
        door.beforeRead { if $0 == 3 { door.dropFiles() } }
        let request = Self.request(disk, ["first.bin", "big.bin"])
        let cut = try #require(Self.failure(await Self.download(door, request).run()))
        #expect(cut.words == "Lost dock while downloading. 98 KB of big.bin is kept. 1 of 2 downloaded.")
        let held = try #require(cut.held)
        #expect(held.landed == [disk.path("first.bin")])
        #expect(held.part?.bytes == 100_000)
        #expect(try Self.held(disk).count == 2)
        #expect(try Self.placed(disk) == ["first.bin"], "the file under way is in the folder a person sees")
        door.beforeRead(nil)
        #expect(await Self.download(door, request.resuming(held)).run() == .downloaded([disk.path("first.bin"), disk.path("big.bin")]))
        #expect(Self.reads(door) == [0, 0, 100_000, 100_000, 200_000])
        #expect(try Array(Data(contentsOf: URL(filePath: disk.path("big.bin")))) == bytes)
        #expect(try Self.held(disk) == ["big.bin", "first.bin"])
    }

    @Test(arguments: ["changed", "shorter", "gone"]) func whatWasKeptIsNotGoneOnFromOnceItIsNotTheSameFile(how: String) async throws {
        let door = try FakeRunnerDoor(), disk = try DropDisk(), bytes = FileDropTests.bytes(250_000, seed: 5)
        door.setFile("\(Self.home)/big.bin", bytes)
        door.beforeRead { if $0 == 2 { door.dropFiles() } }
        let request = Self.request(disk, ["big.bin"])
        let held = try #require(Self.failure(await Self.download(door, request).run())?.held)
        let temp = try #require(held.part?.temp)
        door.beforeRead(nil)
        var now = bytes
        switch how {
        case "changed":
            now = FileDropTests.bytes(250_000, seed: 9)
            door.setFile("\(Self.home)/big.bin", now)
        case "shorter": try Data([1]).write(to: URL(filePath: temp))
        default: try FileManager.default.removeItem(atPath: temp)
        }
        #expect(await Self.download(door, request.resuming(held)).run() == .downloaded([disk.path("big.bin")]))
        #expect(Self.reads(door) == [0, 100_000, 0, 100_000, 200_000])
        #expect(try Array(Data(contentsOf: URL(filePath: disk.path("big.bin")))) == now)
        #expect(try Self.held(disk) == ["big.bin"])
    }

    @Test func stoppedItLeavesNothing() async throws {
        let door = try FakeRunnerDoor(), disk = try DropDisk()
        door.setFile("\(Self.home)/big.bin", FileDropTests.bytes(250_000, seed: 5))
        let download = Self.download(door, Self.request(disk, ["big.bin"]))
        let root = disk.root.path
        let (stopped, sink) = AsyncStream.makeStream(of: (under: [String], left: [String]).self)
        door.beforeRead { number in
            guard number == 2 else { return }
            let under = (try? Self.held(at: root)) ?? []
            download.cancel()
            sink.yield((under, (try? Self.held(at: root)) ?? []))
        }
        #expect(await download.run() == .cancelled(landed: []))
        var seen = stopped.makeAsyncIterator()
        let stop = try #require(await seen.next())
        #expect(stop.under.count == 1, "the temporary file was not there to be removed: the stop came before the second read")
        #expect(stop.left == [], "the temporary file outlived the stop: an app that quits then leaves it")
        #expect(try Self.held(disk).isEmpty)
    }

    @Test func stoppedBeforeItIsConnectedItAsksForNoByteAndLeavesNothing() async throws {
        let door = try FakeRunnerDoor(), disk = try DropDisk()
        door.setFile("\(Self.home)/big.bin", FileDropTests.bytes(250_000, seed: 5))
        let download = Self.download(door, Self.request(disk, ["big.bin"]))
        download.cancel()
        #expect(await download.run() == .cancelled(landed: []))
        #expect(Self.reads(door).isEmpty)
        #expect(try Self.held(disk).isEmpty)
    }

    @Test func stoppedAfterSomeLandedTheyStayAndAreSaid() async throws {
        let door = try FakeRunnerDoor(), disk = try DropDisk()
        ["a.bin", "b.bin", "c.bin"].forEach { door.setFile("\(Self.home)/\($0)", FileDropTests.bytes(1000, seed: 5)) }
        let download = Self.download(door, Self.request(disk, ["a.bin", "b.bin", "c.bin"]))
        door.beforeRead { if $0 == 3 { download.cancel() } }
        #expect(await download.run() == .cancelled(landed: [disk.path("a.bin"), disk.path("b.bin")]))
        #expect(try Self.held(disk) == ["a.bin", "b.bin"])
    }

    @Test func aFailureAfterSomeLandedSaysHowManyOfThemAll() async throws {
        let door = try FakeRunnerDoor(), disk = try DropDisk()
        ["a.bin", "b.bin", "c.bin"].forEach { door.setFile("\(Self.home)/\($0)", FileDropTests.bytes(1000, seed: 5)) }
        door.beforeRead { if $0 == 2 { door.setFile("\(Self.home)/b.bin", FileDropTests.bytes(1000, seed: 6)) } }
        let request = Self.request(disk, ["a.bin", "b.bin", "c.bin"])
        let failed = try #require(Self.failure(await Self.download(door, request).run()))
        #expect(failed.words == "b.bin changed while it was downloading, so it was not downloaded. 1 of 3 downloaded.")
        #expect(failed.held?.landed == [disk.path("a.bin")])
        #expect(try Self.held(disk) == ["a.bin"])
        door.beforeRead(nil)
        #expect(await Self.download(door, request.resuming(try #require(failed.held))).run() == .downloaded(["a.bin", "b.bin", "c.bin"].map(disk.path)))
    }

    @Test func sizesNoDeviceHoldsAreRefusedInWordsBeforeAByte() async throws {
        let door = try FakeRunnerDoor(), disk = try DropDisk()
        door.setFile("\(Self.home)/a.img", [1])
        door.setFile("\(Self.home)/b.img", [2])
        door.sendAnswers { frame in
            guard case let .filesEntry(id, entry, version) = frame else { return [frame] }
            return [.filesEntry(id: id, entry: FileEntry(name: entry.name, kind: entry.kind, target: entry.target, size: Int64.max / 2 + 1, mtimeNanos: 0, mode: entry.mode), version: version)]
        }
        let failed = try #require(Self.failure(await Self.download(door, Self.request(disk, ["a.img", "b.img"])).run()))
        #expect(failed.words == "The 2 items are more than this Mac can hold, so nothing was downloaded.")
        #expect(failed.held == nil)
        #expect(Self.reads(door).isEmpty)
        #expect(try Self.held(disk).isEmpty)
    }

    @Test(arguments: [true, false]) func anAnswerToAnotherRequestStopsIt(entry: Bool) async throws {
        let door = try FakeRunnerDoor(), disk = try DropDisk()
        door.setFile("\(Self.home)/a.bin", [1])
        door.sendAnswers { frame in
            switch frame {
            case let .filesEntry(id, found, version) where entry: [.filesEntry(id: id + 1, entry: found, version: version)]
            case let .filesData(id, version, bytes, eof, whole, digest) where !entry: [.filesData(id: id + 1, version: version, bytes: bytes, eof: eof, whole: whole, digest: digest)]
            default: [frame]
            }
        }
        let failed = try #require(Self.failure(await Self.download(door, Self.request(disk, ["a.bin"])).run()))
        #expect(failed.words == "The runner answered the download out of turn, so it stopped.")
        #expect(try Self.placed(disk).isEmpty)
    }

    @Test func stoppedAfterAFailureWhatWasKeptIsRemoved() async throws {
        let door = try FakeRunnerDoor(), disk = try DropDisk()
        door.setFile("\(Self.home)/big.bin", FileDropTests.bytes(250_000, seed: 5))
        door.beforeRead { if $0 == 2 { door.dropFiles() } }
        let held = try #require(Self.failure(await Self.download(door, Self.request(disk, ["big.bin"])).run())?.held)
        #expect(try Self.held(disk).count == 1 && Self.placed(disk).isEmpty)
        FileDownload.discard(held)
        #expect(try Self.held(disk).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: disk.root.path + ".stage"), "the folder made for the temporary file stayed")
    }

    @Test func aFileThatChangesBetweenTwoRangesIsSaidAndNothingOfItIsLeft() async throws {
        let door = try FakeRunnerDoor(), disk = try DropDisk()
        door.setFile("\(Self.home)/log.txt", FileDropTests.bytes(250_000, seed: 5))
        door.beforeRead { if $0 == 2 { door.setFile("\(Self.home)/log.txt", FileDropTests.bytes(250_000, seed: 6)) } }
        let failed = try #require(Self.failure(await Self.download(door, Self.request(disk, ["log.txt"])).run()))
        #expect(failed.words == "log.txt changed while it was downloading, so it was not downloaded.")
        #expect(failed.held == FileDownload.Held())
        #expect(try Self.held(disk).isEmpty)
    }

    @Test func aReadTheWorkspaceRefusesAsChangedIsSaidTheSame() async throws {
        let door = try FakeRunnerDoor(), disk = try DropDisk()
        door.setFile("\(Self.home)/log.txt", FileDropTests.bytes(10, seed: 5))
        door.sendAnswers { frame in
            if case let .filesData(id, _, _, _, _, _) = frame { [.filesRefused(id: id, kind: .known(.changed), message: "It changed.")] } else { [frame] }
        }
        let failed = try #require(Self.failure(await Self.download(door, Self.request(disk, ["log.txt"])).run()))
        #expect(failed.words == "log.txt changed while it was downloading, so it was not downloaded.")
        #expect(failed.held == FileDownload.Held())
        #expect(try Self.held(disk).isEmpty)
    }

    /// What the runner sends is bounded by what it said: bytes past the range asked, a file that
    /// ends short of its size or goes on past it, and bytes that are not the ones it hashed.
    @Test(arguments: ["damaged", "doubled", "shorter", "longer"]) func bytesThatAreNotWhatTheRunnerSaidAreNeverPlaced(how: String) async throws {
        let door = try FakeRunnerDoor(), disk = try DropDisk()
        door.setFile("\(Self.home)/log.txt", FileDropTests.bytes(600_000, seed: 5))
        door.sendAnswers { frame in
            switch (frame, how) {
            case let (.filesData(id, version, bytes, eof, whole, digest), "damaged"):
                [.filesData(id: id, version: version, bytes: bytes.map { $0 ^ 1 }, eof: eof, whole: whole, digest: digest)]
            case let (.filesData(_, _, _, _, _, digest), "doubled") where digest.isEmpty: [frame, frame]
            case let (.filesEntry(id, entry, version), "shorter"), let (.filesEntry(id, entry, version), "longer"):
                [.filesEntry(id: id, entry: FileEntry(name: entry.name, kind: entry.kind, target: entry.target, size: entry.size + (how == "longer" ? -100_000 : 1), mtimeNanos: 0, mode: entry.mode), version: version)]
            default: [frame]
            }
        }
        door.beforeRead { if $0 > 2 { door.dropFiles() } }
        let failed = try #require(Self.failure(await Self.download(door, Self.request(disk, ["log.txt"]), range: 300_000).run()))
        #expect(Self.reads(door).count <= 2, "a range was asked past the end the runner's sizes gave")
        #expect(failed.words == (how == "damaged" ? "log.txt did not arrive as dock sent it, so it was not downloaded." : "log.txt changed while it was downloading, so it was not downloaded."))
        #expect(failed.held == FileDownload.Held())
        #expect(try Self.held(disk).isEmpty)
    }

    @Test func aFolderWithoutTheRoomIsSaidBeforeAByteIsAskedOrWritten() async throws {
        let door = try FakeRunnerDoor(), disk = try DropDisk()
        door.setFile("\(Self.home)/a.bin", FileDropTests.bytes(3000, seed: 1))
        door.setFile("\(Self.home)/b.bin", FileDropTests.bytes(3000, seed: 2))
        let failed = try #require(Self.failure(await Self.download(door, Self.request(disk, ["a.bin", "b.bin"]), room: 5999).run()))
        #expect(failed.words == "The 2 items are 5.9 KB, and this Mac has 5.9 KB free, so nothing was downloaded.")
        #expect(failed.held == FileDownload.Held())
        #expect(Self.reads(door).isEmpty)
        #expect(try Self.held(disk).isEmpty)
        #expect(await Self.download(door, Self.request(disk, ["a.bin", "b.bin"]), room: 6000).run() == .downloaded([disk.path("a.bin"), disk.path("b.bin")]))
    }

    @Test func theRoomAskedIsWhatIsStillToCome() async throws {
        let door = try FakeRunnerDoor(), disk = try DropDisk()
        door.setFile("\(Self.home)/big.bin", FileDropTests.bytes(250_000, seed: 5))
        door.beforeRead { if $0 == 2 { door.dropFiles() } }
        let request = Self.request(disk, ["big.bin"])
        let held = try #require(Self.failure(await Self.download(door, request).run())?.held)
        door.beforeRead(nil)
        let failed = try #require(Self.failure(await Self.download(door, request.resuming(held), room: 149_999).run()))
        #expect(failed.words == "big.bin is 244 KB, and this Mac has 146 KB free, so the rest was not downloaded.")
        #expect(failed.held == held)
        #expect(await Self.download(door, request.resuming(held), room: 150_000).run() == .downloaded([disk.path("big.bin")]))
    }

    @Test(.enabled(if: getuid() != 0)) func aFolderSailMayNotWriteToIsSaidWithWhatToDo() async throws {
        let door = try FakeRunnerDoor(), disk = try DropDisk()
        door.setFile("\(Self.home)/a.bin", [1])
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: disk.root.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: disk.root.path) }
        let failed = try #require(Self.failure(await Self.download(door, Self.request(disk, ["a.bin"])).run()))
        let place = disk.root.lastPathComponent
        #expect(failed.words == "Sail may not write to \(place) on this Mac. Allow it in System Settings, under Privacy & Security, Files and Folders, then try again.")
        #expect(failed.held == FileDownload.Held())
        #expect(Self.reads(door).isEmpty, "bytes were asked for a folder that takes none")
    }

    /// The folder for the temporary file fails as the file system itself fails it, a real error of
    /// `FileManager`'s each time: one under a folder that is not there, one under a folder closed
    /// to this process.
    @Test(.enabled(if: getuid() != 0), arguments: [false, true]) func aTemporaryFileThatCannotBeMadeIsSaidByWhatTheFileSystemSaidAndNothingIsLeft(closed: Bool) async throws {
        let door = try FakeRunnerDoor(), disk = try DropDisk(), shut = try DropDisk()
        door.setFile("\(Self.home)/a.bin", [1])
        if closed { try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: shut.root.path) }
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: shut.root.path) }
        let under = closed ? shut.root.path : shut.root.path + "/gone"
        let download = FileDownload(Self.request(disk, ["a.bin"]), door: .runner(FilesSessionTests.Desk(door)), on: .mac, timeout: Patience.answer, range: 100, room: { _ in nil }) { _ in
            do {
                try FileManager.default.createDirectory(atPath: under + "/stage", withIntermediateDirectories: false)
            } catch {
                errno = 0
                throw error
            }
            return under + "/stage"
        }
        let failed = try #require(Self.failure(await download.run()))
        let place = disk.root.lastPathComponent
        #expect(failed.words == (closed ? FileDownload.notAllowed(place, on: .mac) : "Sail could not write to \(place) on this Mac: No such file or directory."))
        #expect(try Self.placed(disk).isEmpty && Self.reads(door).isEmpty)
    }

    /// The download as the app runs it, against this machine's own file system and nothing played
    /// but the runner: the system's own folder for a file being replaced (``FileDownload/staging``),
    /// a name the folder holds, the placing that cannot write over it, and on a Mac the mark a
    /// downloaded file carries, read back. The folder is held open from its making, so that it is
    /// judged gone by what it is, not by its path: on Linux the system names these folders by the
    /// lowest number free, and hands a gone one's path to the next test that asks for one.
    @Test func intoARealFolderItLandsBesideATakenNameMarkedAsDownloadedAndNothingElseIsLeft() async throws {
        let door = try FakeRunnerDoor(), disk = try DropDisk(), bytes = FileDropTests.bytes(250_000, seed: 9)
        try disk.file("tool.sh", Array("mine".utf8))
        door.setFile("\(Self.home)/tool.sh", bytes)
        let staged = Mutex<[(path: String, held: Int32)]>([])
        defer { staged.withLock { $0.forEach { close($0.held) } } }
        let download = FileDownload(Self.request(disk, ["tool.sh"]), door: .runner(FilesSessionTests.Desk(door)), on: .mac, timeout: Patience.answer, range: 100_000, room: FileDownload.free) { folder in
            let made = try FileDownload.staging(folder)
            staged.withLock { $0.append((made, open(made, O_RDONLY | O_DIRECTORY))) }
            return made
        }
        #expect(await download.run() == .downloaded([disk.path("tool 2.sh")]))
        #expect(try Self.placed(disk) == ["tool 2.sh", "tool.sh"])
        #expect(try Array(Data(contentsOf: URL(filePath: disk.path("tool 2.sh")))) == bytes)
        #expect(try Array(Data(contentsOf: URL(filePath: disk.path("tool.sh")))) == Array("mine".utf8))
        let made = staged.withLock { $0 }
        #expect(made.count == 1 && made[0].held >= 0 && !Self.stands(made[0].path, as: made[0].held), "the folder made for the temporary file stayed")
        #if os(macOS)
        var mark = [UInt8](repeating: 0, count: 64)
        let length = getxattr(disk.path("tool 2.sh"), FileDownload.quarantined, &mark, mark.count, 0, 0)
        let fields = String(decoding: mark.prefix(max(length, 0)), as: UTF8.self).split(separator: ";", omittingEmptySubsequences: false)
        try #require(fields.count == 4, "the mark is \(fields)")
        #expect(fields[0] == "0081" && fields[2] == "Sail")
        let marked = try #require(Int(fields[1], radix: 16))
        #expect(abs(Date().timeIntervalSince1970 - Double(marked)) < 3600)
        #endif
    }

    @Test func aTimeBeforeTheEpochIsKeptAndNeverWhyADownloadFails() async throws {
        let door = try FakeRunnerDoor(), disk = try DropDisk()
        door.setFile("\(Self.home)/old", [1])
        door.sendAnswers { frame in
            guard case let .filesEntry(id, entry, version) = frame else { return [frame] }
            return [.filesEntry(id: id, entry: FileEntry(name: entry.name, kind: entry.kind, target: entry.target, size: entry.size, mtimeNanos: -500_000_000, mode: entry.mode), version: version)]
        }
        #expect(await Self.download(door, Self.request(disk, ["old"])).run() == .downloaded([disk.path("old")]))
        #expect(try FileManager.default.attributesOfItem(atPath: disk.path("old"))[.modificationDate] as? Date == Date(timeIntervalSince1970: -0.5))
    }

    @Test func whatIsNotAFileIsRefusedAndNotOfferedAgain() async throws {
        let door = try FakeRunnerDoor(), disk = try DropDisk()
        door.setFile("\(Self.home)/a.bin", [1])
        door.setFolder("\(Self.home)/docs", [])
        let failed = try #require(Self.failure(await Self.download(door, Self.request(disk, ["a.bin", "docs"])).run()))
        #expect(failed.words == "docs is not a file, and only files are downloaded.")
        #expect(failed.held == nil)
        #expect(try Self.held(disk).isEmpty)
    }

    /// The runner answers a link to a file in the workspace with the size, the time and the mode of
    /// the file it leads to (the host's `FileScripts.STAT`, proved there on a real link).
    @Test func aLinkToAFileIsDownloadedAsTheFile() async throws {
        let door = try FakeRunnerDoor(), disk = try DropDisk()
        door.setFile("\(Self.home)/link", Array("through".utf8))
        door.sendAnswers { frame in
            guard case let .filesEntry(id, entry, version) = frame else { return [frame] }
            return [.filesEntry(id: id, entry: FileEntry(name: entry.name, kind: .known(.link), target: .known(.file), size: entry.size, mtimeNanos: 1_700_000_000_500_000_000, mode: 0o104755), version: version)]
        }
        #expect(await Self.download(door, Self.request(disk, ["link"])).run() == .downloaded([disk.path("link")]))
        let attributes = try FileManager.default.attributesOfItem(atPath: disk.path("link"))
        #expect(attributes[.posixPermissions] as? Int == 0o755 & ~Self.withheld | 0o600)
        #expect(attributes[.modificationDate] as? Date == Date(timeIntervalSince1970: 1_700_000_000.5))
        #expect(attributes[.type] as? FileAttributeType == .typeRegular)
    }

    @Test(arguments: [(0o100000, 0o600), (0o100444, 0o644), (0o107777, 0o777), (0o100666, 0o666)])
    func aFileKeepsItsPermissionBitsAloneLessWhatThisProcessWithholdsAndItsOwnerCanAlwaysWriteIt(mode: Int32, kept: Int) async throws {
        let door = try FakeRunnerDoor(), disk = try DropDisk()
        door.setFile("\(Self.home)/tool", [1])
        door.sendAnswers { frame in
            guard case let .filesEntry(id, entry, version) = frame else { return [frame] }
            return [.filesEntry(id: id, entry: FileEntry(name: entry.name, kind: entry.kind, target: entry.target, size: entry.size, mtimeNanos: 0, mode: mode), version: version)]
        }
        #expect(await Self.download(door, Self.request(disk, ["tool"])).run() == .downloaded([disk.path("tool")]))
        #expect(Self.withheld & 0o077 != 0, "this process withholds nothing, so nothing here proves it is applied")
        #expect(try FileManager.default.attributesOfItem(atPath: disk.path("tool"))[.posixPermissions] as? Int == kept & ~Self.withheld | 0o600)
    }

    @Test func aRefusalOfTheWorkspaceIsSaidInItsWordsAndMayBeTriedAgain() async throws {
        let door = try FakeRunnerDoor(), disk = try DropDisk()
        let failed = try #require(Self.failure(await Self.download(door, Self.request(disk, ["gone.txt"])).run()))
        #expect(failed.words == "No file at \(Self.home)/gone.txt.")
        #expect(failed.held == FileDownload.Held())
    }

    @Test func aWorkspaceOnThisMacHasItsFilesHereAlready() async throws {
        let disk = try DropDisk()
        let download = FileDownload(Self.request(disk, ["a"]), door: .local(.unix(path: "/nowhere")), on: .mac)
        #expect(await download.run() == .failed("The files of a workspace on this Mac are here already.", held: nil))
    }

    @Test func aNameOfTheWorkspaceIsOnlyEverANameInTheFolder() async throws {
        let door = try FakeRunnerDoor(), disk = try DropDisk()
        door.setFile("\(Self.home)/~root\nrm -rf", Array("x".utf8))
        door.setFile("\(Self.home)/..", Array("y".utf8))
        let request = Self.request(disk, ["~root\nrm -rf", ".."])
        #expect(await Self.download(door, request).run() == .downloaded([disk.path("_root_rm -rf"), disk.path("download")]))
        #expect(try Self.held(disk) == ["_root_rm -rf", "download"])
    }

    @Test(arguments: [
        ("notes.md", "notes.md"), ("it's \"q\" & $(x) `y`.txt", "it's \"q\" & $(x) `y`.txt"), ("-rf", "-rf"), ("naïve 文件.txt", "naïve 文件.txt"),
        ("", "download"), (".", "download"), ("..", "download"), ("a/b", "a_b"), ("/etc/passwd", "_etc_passwd"), ("../../x", ".._.._x"),
        ("a\u{0}b", "a_b"), ("a\nb\r\tc\u{7F}\u{85}", "a_b__c__"), ("~", "_"), ("~/x", "__x"), ("a~", "a~"), (".env", ".env"), ("...", "..."),
        ("report\u{202E}fdp.command", "report_fdp.command"), ("a\u{202A}\u{202B}\u{202C}\u{202D}b", "a____b"), ("a\u{2066}\u{2067}\u{2068}\u{2069}b", "a____b"),
        ("\u{200E}a\u{200F}b\u{061C}", "_a_b_"), ("a\u{200D}b\u{200C}c", "a\u{200D}b\u{200C}c"), ("👩\u{200D}💻.txt", "👩\u{200D}💻.txt"),
    ]) func aNameIsMadeOnePathComponent(raw: String, safe: String) {
        #expect(LocalName.safe(raw) == safe)
    }

    @Test func aLongNameIsCutToWhatAFolderTakesKeepingItsKind() {
        let long = String(repeating: "é", count: 200)
        #expect(LocalName.safe(long + ".tar") == String(repeating: "é", count: 118) + ".tar")
        #expect(LocalName.safe(long + ".tar").utf8.count == 240)
        #expect(LocalName.safe(String(repeating: "a", count: 240)) == String(repeating: "a", count: 240))
        #expect(LocalName.safe(String(repeating: "a", count: 241)).utf8.count == 240)
        #expect(LocalName.safe("a." + String(repeating: "b", count: 300)).utf8.count == 240)
        #expect(LocalName.numbered(LocalName.safe(long), 99999).utf8.count <= 255)
    }

    @Test(arguments: [("notes.md", 1, "notes.md"), ("notes.md", 2, "notes 2.md"), ("a.tar.gz", 3, "a.tar 3.gz"), ("Makefile", 2, "Makefile 2"), (".env", 2, ".env 2"), ("end.", 2, "end. 2")])
    func aTakenNameIsNumberedBeforeItsKind(name: String, number: Int, numbered: String) {
        #expect(LocalName.numbered(name, number) == numbered)
    }
}
