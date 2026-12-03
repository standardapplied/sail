import Foundation
import SailAPI
@testable import SailFiles
import SailKitTestSupport
import SailTerminal
import SailTerminalWire
import Synchronization
import Testing

/// A drop from this machine's disk against a played runner door speaking the drop frames: a tree
/// sent depth-first with links skipped and `.DS_Store` left out, landed whole; a taken name kept
/// beside; the runner's refusal said in its words; a cut connection resumed from what the runner
/// holds, no finished file sent again; a drop cancelled while it waits to resume ended there; one
/// the runner no longer holds said so.
@Suite(.timeLimit(.minutes(1))) struct FileDropTests {
    /// A folder of this test's own, removed when it ends.
    final class Disk {
        let root: URL

        init() throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("drop-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        }

        deinit {
            try? FileManager.default.removeItem(at: root)
        }

        @discardableResult
        func file(_ path: String, _ bytes: [UInt8], executable: Bool = false) throws -> String {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(bytes).write(to: url)
            if executable { try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path) }
            return url.path
        }

        func path(_ path: String) -> String {
            root.appendingPathComponent(path).path
        }
    }

    static func drop(_ door: FakeRunnerDoor, _ sources: [String], into target: FileDrop.Target = .folder("/home/dev/workspace"), waiting: @escaping @Sendable () -> Void = {}) -> FileDrop {
        FileDrop(
            project: "harbor", workspace: "dock", door: .runner(FilesSessionTests.Desk(door)), target: target, sources: sources, on: .mac,
            timeout: Patience.answer, retry: .zero
        ) { _ in waiting() }
    }

    /// Tickets from `door`, each of the asks numbered in `failing` (from 1) failing as an unreachable
    /// control plane does.
    final class Wobbly: TicketSource {
        let door: FakeRunnerDoor
        let failing: Set<Int>
        private let asked = Mutex(0)

        init(_ door: FakeRunnerDoor, failing: Set<Int>) {
            self.door = door
            self.failing = failing
        }

        func ticket(for request: TicketRequest) async throws(SailError) -> TerminalTicket {
            let ask = asked.withLock { asked in
                asked += 1
                return asked
            }
            if failing.contains(ask) { throw .unreachable("the control plane did not answer") }
            return door.issue(for: request)
        }
    }

    /// A file of this Linux machine whose size says more than a read of it gives: a kernel attribute.
    static let shorterThanItsSize = "/sys/kernel/uevent_seqnum"

    static func bytes(_ count: Int, seed: UInt8) -> [UInt8] {
        (0 ..< count).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ Int(seed)) }
    }

    @Test func aTreeLandsWholeDepthFirstWithLinksSkippedAndNoDSStore() async throws {
        let door = try FakeRunnerDoor()
        let disk = try Disk()
        try disk.file("docs/deep/notes.md", Array("deep".utf8))
        try disk.file("docs/run.sh", Array("echo".utf8), executable: true)
        try disk.file("docs/.DS_Store", [0])
        try FileManager.default.createSymbolicLink(atPath: disk.path("docs/link"), withDestinationPath: "/etc/passwd")
        try disk.file("report.txt", Array("report".utf8))
        let drop = Self.drop(door, [disk.path("docs"), disk.path("report.txt")])
        let last = Mutex<FileDrop.Progress?>(nil)
        let watching = Task { for await progress in drop.progress { last.withLock { $0 = progress } } }
        let outcome = await drop.run()
        await watching.value
        #expect(outcome == .landed(names: ["docs", "report.txt"], skipped: 1))
        #expect(door.dropped == [
            "begin", "entry docs", "entry docs/deep", "entry docs/deep/notes.md", "bytes 4", "file-end", "entry docs/run.sh", "bytes 4",
            "file-end", "entry report.txt", "bytes 6", "file-end", "end",
        ])
        #expect(door.file("/home/dev/workspace/docs/deep/notes.md") == Array("deep".utf8))
        #expect(door.file("/home/dev/workspace/report.txt") == Array("report".utf8))
        #expect(last.withLock { $0 } == FileDrop.Progress(items: 5, bytes: 14, totalItems: 5, totalBytes: 14, resuming: false))
    }

    @Test func theRunnerIsToldEachEntryAsItIsOnThisMachine() throws {
        let disk = try Disk()
        try disk.file("tool", Array("#!".utf8), executable: true)
        try disk.file("Cafe\u{301}.txt", [1, 2])
        var entries: [DropEntry] = []
        let walk = DropWalk(sources: [disk.path("tool"), disk.path("Cafe\u{301}.txt")])
        try walk.walk { entries.append($0.entry); return true }
        #expect(entries.map(\.path) == ["tool", FileName("Caf\u{e9}.txt")])
        #expect(entries.map(\.executable) == [true, false])
        #expect(entries.map(\.size) == [2, 2])
        #expect(entries.allSatisfy { abs($0.mtimeSeconds - Int64(Date().timeIntervalSince1970)) < 600 })
    }

    @Test func aTakenNameIsKeptBesideIt() async throws {
        let door = try FakeRunnerDoor()
        door.setFile("/home/dev/workspace/report.txt", Array("old".utf8))
        let disk = try Disk()
        let report = try disk.file("report.txt", Array("new".utf8))
        let outcome = await Self.drop(door, [report]).run()
        #expect(outcome == .landed(names: ["report.txt 2"], skipped: 0))
        #expect(door.file("/home/dev/workspace/report.txt") == Array("old".utf8))
    }

    @Test func aDropTheRunnerRefusesIsSaidInItsWords() async throws {
        let door = try FakeRunnerDoor()
        door.refuseNextDrop(.noSpace, saying: "The workspace's disk or quota has no room for this drop. Nothing was added.")
        let disk = try Disk()
        let outcome = await Self.drop(door, [try disk.file("a", [1])]).run()
        #expect(outcome == .refused(kind: .known(.noSpace), message: "The workspace's disk or quota has no room for this drop. Nothing was added."))
        #expect(door.dropped == ["begin"])
    }

    @Test func nothingDroppableIsSaidSoAndNothingIsAsked() async throws {
        let door = try FakeRunnerDoor()
        let disk = try Disk()
        try FileManager.default.createSymbolicLink(atPath: disk.path("link"), withDestinationPath: "/etc/passwd")
        let outcome = await Self.drop(door, [disk.path("link")]).run()
        #expect(outcome == .failed("Nothing here can be dropped: links, and what is neither a file nor a folder, are skipped."))
        #expect(door.dropped == [])
    }

    @Test func aDropIntoASessionNamesItsSession() async throws {
        let door = try FakeRunnerDoor()
        let disk = try Disk()
        let outcome = await Self.drop(door, [try disk.file("shot.png", [9, 9])], into: .session("in-dock")).run()
        #expect(outcome == .landed(names: ["shot.png"], skipped: 0))
        #expect(door.file("/drops/in-dock/shot.png") == [9, 9])
    }

    /// A connection cut mid-file resumes on a new ticket from what the runner holds: the file it had
    /// whole is not sent again, the one under way goes on from the runner's bytes, its digest made
    /// again from those read back here.
    @Test func aCutConnectionResumesFromWhatTheRunnerHolds() async throws {
        let door = try FakeRunnerDoor()
        let disk = try Disk()
        let first = Self.bytes(600 << 10, seed: 1), second = Self.bytes(700 << 10, seed: 2)
        try disk.file("drop/a.bin", first)
        try disk.file("drop/b.bin", second)
        door.cutDrop(after: 700 << 10)
        let resuming = Mutex(false)
        let drop = Self.drop(door, [disk.path("drop")])
        let watching = Task { for await progress in drop.progress where progress.resuming { resuming.withLock { $0 = true } } }
        let outcome = await drop.run()
        await watching.value
        #expect(outcome == .landed(names: ["drop"], skipped: 0))
        #expect(resuming.withLock { $0 })
        #expect(door.file("/home/dev/workspace/drop/a.bin") == first)
        #expect(door.file("/home/dev/workspace/drop/b.bin") == second)
        let after = door.dropped.split(separator: "resume", omittingEmptySubsequences: false)
        try #require(after.count == 2)
        #expect(Array(after[1]) == ["entry drop/b.bin", "bytes \(second.count - DropEntry.chunk)", "file-end", "end"])
        #expect(door.dropped.filter { $0 == "entry drop/a.bin" }.count == 1)
    }

    @Test func aConnectionLostForTwoMinutesEndsTheDropSayingSo() async throws {
        let door = try FakeRunnerDoor()
        let disk = try Disk()
        door.cutDrop(after: 1)
        let began = ContinuousClock.now, asked = Mutex(0)
        let drop = FileDrop(
            project: "harbor", workspace: "dock", door: .runner(FilesSessionTests.Desk(door)), target: .folder("/home/dev/workspace"),
            sources: [try disk.file("big.bin", Self.bytes(600 << 10, seed: 5))], on: .mac, timeout: Patience.answer, retry: .zero,
            now: {
                asked.withLock { asked in
                    asked += 1
                    return asked == 1 ? began : began + FileDrop.resumable
                }
            }
        ) { _ in }
        #expect(await drop.run() == .lost)
        #expect(door.dropped.contains("resume") == false)
    }

    @Test func aDropCancelledWhileItWaitsToResumeIsEndedThere() async throws {
        let door = try FakeRunnerDoor()
        let disk = try Disk()
        try disk.file("big.bin", Self.bytes(600 << 10, seed: 3))
        door.cutDrop(after: 1)
        let drop = Mutex<FileDrop?>(nil)
        let made = Self.drop(door, [disk.path("big.bin")]) { drop.withLock { $0?.cancel() } }
        drop.withLock { $0 = made }
        #expect(await made.run() == .cancelled)
        await Self.heard(door, "cancel")
        #expect(door.dropped.suffix(2) == ["resume", "cancel"])
        #expect(door.dropsHeld == 0)
    }

    /// A file that grew, or went, while the drop waited to resume makes the drop no longer what it
    /// declared: the runner is told to cancel it, and nothing lands.
    @Test(arguments: [true, false]) func aFileThatChangesUnderADropEndsItAndNothingLands(grows: Bool) async throws {
        let door = try FakeRunnerDoor()
        let disk = try Disk()
        try disk.file("drop/a.bin", Self.bytes(600 << 10, seed: 5))
        let later = try disk.file("drop/b.bin", [1, 2, 3])
        door.cutDrop(after: 1)
        let outcome = await Self.drop(door, [disk.path("drop")]) {
            if grows {
                try? Data([1, 2, 3, 4]).write(to: URL(fileURLWithPath: later))
            } else {
                try? FileManager.default.removeItem(atPath: later)
            }
        }.run()
        #expect(outcome == .failed("The files changed while they were dropped, so nothing was added; drop them again."))
        await Self.heard(door, "cancel")
        #expect(door.file("/home/dev/workspace/drop/a.bin") == nil)
        #expect(door.dropsHeld == 0)
    }

    /// A connection lost while the runner served the drop is made again after a second, each failure
    /// to reach the runner then waits twice as long, and a connection the runner served again starts
    /// the waits again.
    @Test func eachTryToResumeWaitsTwiceAsLongUntilTheRunnerServesTheDropAgain() async throws {
        let door = try FakeRunnerDoor()
        let disk = try Disk()
        let bytes = Self.bytes(3 * DropEntry.chunk, seed: 6)
        try disk.file("big.bin", bytes)
        door.cutDrop(after: 1)
        let waits = Mutex<[Duration]>([])
        let drop = FileDrop(
            project: "harbor", workspace: "dock", door: .runner(Wobbly(door, failing: [2, 3])), target: .folder("/home/dev/workspace"),
            sources: [disk.path("big.bin")], on: .mac, timeout: Patience.answer, retry: .seconds(1)
        ) { wait in
            let count = waits.withLock { waits in
                waits.append(wait)
                return waits.count
            }
            if count == 3 { door.cutDrop(after: 1) }
        }
        #expect(await drop.run() == .landed(names: ["big.bin"], skipped: 0))
        #expect(waits.withLock { $0 } == [.seconds(1), .seconds(2), .seconds(4), .seconds(1)])
        #expect(door.file("/home/dev/workspace/big.bin") == bytes)
    }

    /// A runner that answers a new drop with progress, as it answers only a resume, is out of turn:
    /// nothing is sent.
    @Test func aBeginAnsweredAsAResumeIsOutOfTurnAndNothingIsSent() async throws {
        let door = try FakeRunnerDoor()
        door.answerNextDrop(with: .dropProgress(entry: 0, received: 0))
        let disk = try Disk()
        let outcome = await Self.drop(door, [try disk.file("a", [1])]).run()
        #expect(outcome == .failed("The runner answered the drop out of turn, so nothing was added."))
        #expect(door.dropped == ["begin"])
    }

    /// A file that reads shorter than its size, as one cut short while it is read does, changed: the
    /// drop is cancelled and nothing lands.
    @Test(.enabled(if: FileManager.default.isReadableFile(atPath: shorterThanItsSize)))
    func aFileThatReadsShorterThanItsSizeEndsTheDrop() async throws {
        let door = try FakeRunnerDoor()
        let outcome = await Self.drop(door, [Self.shorterThanItsSize]).run()
        #expect(outcome == .failed("uevent_seqnum changed while it was dropped, so nothing was added; drop it again."))
        await Self.heard(door, "cancel")
        #expect(door.file("/home/dev/workspace/uevent_seqnum") == nil)
    }

    @Test func aDropTheRunnerNoLongerHoldsIsSaidSo() async throws {
        let door = try FakeRunnerDoor()
        let disk = try Disk()
        try disk.file("big.bin", Self.bytes(600 << 10, seed: 4))
        door.cutDrop(after: 1)
        let outcome = await Self.drop(door, [disk.path("big.bin")]) { door.expireDrops() }.run()
        #expect(outcome == .refused(
            kind: .known(.notResumable),
            message: "That drop cannot be resumed: it ended, or waited more than 2 minutes; drop again whatever is not in the workspace."
        ))
    }

    /// A drop the runner landed while its connection was lost, before its answer came, is landed on
    /// resuming, as the runner answers the resume: never dropped again.
    @Test func aDropThatLandedWhileItsConnectionWasLostIsLandedOnResuming() async throws {
        let door = try FakeRunnerDoor()
        let disk = try Disk()
        try disk.file("big.bin", Self.bytes(600 << 10, seed: 6))
        door.cutDrop(after: 1)
        let outcome = await Self.drop(door, [disk.path("big.bin")]) {
            door.answerNextDrop(with: .dropLanded(names: ["big.bin"]))
        }.run()
        #expect(outcome == .landed(names: ["big.bin"], skipped: 0))
        #expect(door.dropped.filter { $0 == "begin" || $0 == "resume" } == ["begin", "resume"])
    }

    /// A file changed in place while it is read, at the same size, ends the drop naming it: its torn
    /// bytes never land, though their digest is what was read.
    @Test func aFileChangedInPlaceWhileItIsReadEndsTheDropNamingIt() async throws {
        let door = try FakeRunnerDoor()
        let disk = try Disk()
        let size = 32 << 20
        let path = try disk.file("log.bin", [UInt8](repeating: 1, count: size))
        door.pauseDrop(after: 1) {
            let rewritten = FileHandle(forWritingAtPath: path)
            rewritten?.write(Data([2]))
            try? rewritten?.close()
            try? FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 60)], ofItemAtPath: path)
        }
        let outcome = await Self.drop(door, [path]).run()
        #expect(outcome == .failed("log.bin changed while it was dropped, so nothing was added; drop it again."))
        await Self.heard(door, "cancel")
        #expect(door.file("/home/dev/workspace/log.bin") == nil)
    }

    /// A drop streams on a connection whose writes wait as long as the runner takes nothing, so a
    /// workspace slow to take its bytes holds the drop back rather than losing its connection.
    @Test func aDropStreamsOnAConnectionThatWaitsAsLongAsTheRunnerTakesNothing() async throws {
        let door = try FakeRunnerDoor()
        let disk = try Disk()
        let path = try disk.file("slow.bin", [UInt8](repeating: 1, count: 1 << 20))
        let dropping = Mutex<FileDrop?>(nil)
        let seen = Mutex<Int?>(nil)
        door.pauseDrop(after: 1) {
            let drop = dropping.withLock { $0 }
            seen.withLock { $0 = drop?.sendTimeout }
        }
        let drop = Self.drop(door, [path])
        dropping.withLock { $0 = drop }
        let outcome = await drop.run()
        #expect(outcome == .landed(names: ["slow.bin"], skipped: 0))
        #expect(seen.withLock { $0 } == 0)
    }

    /// A file the walk found is read only as it found it: a link put in its place is never followed,
    /// a FIFO never waited on, and one of another size or time is changed.
    @Test func aFileIsReadOnlyAsTheWalkFoundIt() throws {
        let disk = try Disk()
        let path = try disk.file("a.txt", [1, 2, 3])
        let elsewhere = try disk.file("secret.txt", [4, 5, 6])
        var status = stat()
        #expect(lstat(path, &status) == 0)
        #if canImport(Darwin)
        let seconds = Int64(status.st_mtimespec.tv_sec)
        #else
        let seconds = Int64(status.st_mtim.tv_sec)
        #endif
        let entry = DropEntry(path: "a.txt", folder: false, executable: false, mtimeSeconds: seconds, size: 3)
        #expect(throws: Never.self) { _ = try DropReader(path, as: entry) }
        #expect(throws: DropReader.Refusal.changed) { _ = try DropReader(path, as: DropEntry(path: "a.txt", folder: false, executable: false, mtimeSeconds: seconds, size: 4)) }
        #expect(throws: DropReader.Refusal.changed) { _ = try DropReader(path, as: DropEntry(path: "a.txt", folder: false, executable: false, mtimeSeconds: seconds - 1, size: 3)) }
        try FileManager.default.removeItem(atPath: path)
        try FileManager.default.createSymbolicLink(atPath: path, withDestinationPath: elsewhere)
        #expect(throws: DropReader.Refusal.unreadable) { _ = try DropReader(path, as: entry) }
        try FileManager.default.removeItem(atPath: path)
        #expect(mkfifo(path, 0o600) == 0)
        #expect(throws: DropReader.Refusal.unreadable) { _ = try DropReader(path, as: entry) }
    }

    /// A drop cancelled while it waits for the runner's answer ends at once, its connection closed,
    /// and says what truly happened: the runner had landed it, so it landed, never "cancelled".
    @Test func aDropCancelledWhileItsAnswerIsAwaitedEndsAtOnceSayingItLanded() async throws {
        let door = try FakeRunnerDoor()
        door.withholdLandings()
        let disk = try Disk()
        let drop = Self.drop(door, [try disk.file("a.txt", [1, 2, 3])])
        let running = Task { await drop.run() }
        await Self.heard(door, "end")
        drop.cancel()
        #expect(await running.value == .landed(names: ["a.txt"], skipped: 0))
        #expect(door.dropped.suffix(2) == ["end", "resume"])
        #expect(door.file("/home/dev/workspace/a.txt") == [1, 2, 3])
    }

    /// A drop the runner put in place but whose disk did not finish saving it ends as in place, with
    /// the runner's words, never as refused and never offered again; so does one cancelled while that
    /// answer is awaited, never "cancelled".
    @Test func aDropInPlaceButNotSavedEndsInPlaceEvenWhenCancelledMeanwhile() async throws {
        let words = "The drop is in place (a.txt), but the workspace's disk did not finish saving it within 10 s."
        for cancelling in [false, true] {
            let door = try FakeRunnerDoor()
            door.answerLandings(.dropInPlace(kind: .unflushed, landed: 1, names: ["a.txt"], message: words))
            if cancelling { door.withholdLandings() }
            let disk = try Disk()
            let drop = Self.drop(door, [try disk.file("a.txt", [1, 2, 3])])
            let running = Task { await drop.run() }
            if cancelling {
                await Self.heard(door, "end")
                drop.cancel()
            }
            #expect(await running.value == .unflushed(names: ["a.txt"], skipped: 0, message: words))
        }
    }

    /// A drop only partly put in place names what landed and what did not, the rest being the only
    /// items a later drop may send again.
    @Test func aDropPartlyInPlaceNamesWhatLandedAndTheRest() async throws {
        let words = "Only part of the drop was put in place, 1 of 2: a.txt; the rest was not added."
        let door = try FakeRunnerDoor()
        door.answerLandings(.dropInPlace(kind: .partly, landed: 1, names: ["a.txt"], message: words))
        let disk = try Disk()
        let drop = Self.drop(
            door,
            [try disk.file("a.txt", [1]), try disk.file("b.txt", [2])]
        )
        #expect(await drop.run() == .partly(landed: 1, names: ["a.txt"], rest: ["b.txt"], message: words))
    }

    /// A drop the runner cannot say all of in place (its landing still running, or not counted)
    /// ends unsure, naming what is known in place and offering nothing to send again.
    @Test func aDropUnsureOfWhatIsInPlaceOffersNothingToSendAgain() async throws {
        let words = "Part of the drop is in place, at least 1 of 2: a.txt; the rest may be in place. Look in /home/dev/workspace before dropping any of it again."
        let door = try FakeRunnerDoor()
        door.answerLandings(.dropInPlace(kind: .unsure, landed: 1, names: ["a.txt"], message: words))
        let disk = try Disk()
        let drop = Self.drop(
            door,
            [try disk.file("a.txt", [1]), try disk.file("b.txt", [2])]
        )
        #expect(await drop.run() == .unsure(landed: 1, names: ["a.txt"], message: words))
    }

    /// An answer in place of a kind that is neither only part nor unsaved is read as unsure,
    /// offering nothing to send again, as any of the rest may be in place: the decoder refuses such a
    /// kind on the wire today, so the kit fails safe should one ever pass it.
    @Test func anAnswerInPlaceOfAnotherKindOffersNothingToSendAgain() {
        let words = "Part of the drop is in place, at least 1 of 2: a.txt."
        let totals = DropWalk.Totals(items: 2, bytes: 2, skipped: 0, tops: ["a.txt", "b.txt"])
        #expect(FileDrop.inPlace(.failed, landed: 1, names: ["a.txt"], message: words, totals) == .unsure(landed: 1, names: ["a.txt"], message: words))
        #expect(FileDrop.inPlace(.partly, landed: 1, names: ["a.txt"], message: words, totals) == .partly(landed: 1, names: ["a.txt"], rest: ["b.txt"], message: words))
    }

    /// A drop cancelled while the runner's refusal is awaited ends refused, in the runner's words.
    @Test func aDropCancelledWhileItsRefusalIsAwaitedEndsRefused() async throws {
        let words = "The drop could not be put in place; nothing was added."
        let door = try FakeRunnerDoor()
        door.answerLandings(.filesRefused(id: 0, kind: .known(.failed), message: words))
        door.withholdLandings()
        let disk = try Disk()
        let drop = Self.drop(door, [try disk.file("a.txt", [1, 2, 3])])
        let running = Task { await drop.run() }
        await Self.heard(door, "end")
        drop.cancel()
        #expect(await running.value == .refused(kind: .known(.failed), message: words))
    }

    /// A drop cancelled while it streams is ended at the runner on a connection of its own, so the
    /// runner holds nothing of it.
    @Test func aDropCancelledWhileItStreamsIsEndedAtTheRunner() async throws {
        let door = try FakeRunnerDoor()
        let disk = try Disk()
        try disk.file("big.bin", Self.bytes(4 << 20, seed: 8))
        let dropping = Mutex<FileDrop?>(nil)
        door.pauseDrop(after: 1) { dropping.withLock { $0 }?.cancel() }
        let drop = Self.drop(door, [disk.path("big.bin")])
        dropping.withLock { $0 = drop }
        #expect(await drop.run() == .cancelled)
        await Self.heard(door, "cancel")
        #expect(door.dropsHeld == 0)
    }

    /// A file this Mac cannot read is found before the stream starts, by name, and nothing is asked
    /// of the runner.
    @Test(.enabled(if: getuid() != 0)) func anUnreadableFileIsFoundBeforeTheDropStarts() async throws {
        let door = try FakeRunnerDoor()
        let disk = try Disk()
        try disk.file("drop/a.txt", [1])
        let locked = try disk.file("drop/b.txt", [2])
        #expect(chmod(locked, 0) == 0)
        defer { _ = chmod(locked, 0o600) }
        let outcome = await Self.drop(door, [disk.path("drop")]).run()
        #expect(outcome == .failed("drop/b.txt could not be read on this Mac, so nothing was added."))
        #expect(door.dropped.isEmpty)
    }

    /// A file that turns unreadable once the drop began, after the walk read it, still ends it, by
    /// name, and nothing lands.
    @Test(.enabled(if: getuid() != 0)) func aFileThatTurnsUnreadableMidDropEndsItNamingIt() async throws {
        let door = try FakeRunnerDoor()
        let disk = try Disk()
        try disk.file("drop/a.bin", [UInt8](repeating: 7, count: 600 << 10))
        let later = try disk.file("drop/b.txt", [2])
        defer { _ = chmod(later, 0o600) }
        door.beforeDropReady { _ = chmod(later, 0) }
        let outcome = await Self.drop(door, [disk.path("drop")]).run()
        #expect(outcome == .failed("drop/b.txt could not be read on this Mac, so nothing was added."))
        await Self.heard(door, "cancel")
        #expect(door.file("/home/dev/workspace/drop/a.bin") == nil)
    }

    /// A drop to this Mac's own host is not offered yet: it fails at once, nothing asked.
    @Test func aDropIntoAWorkspaceOnThisMacIsNotOfferedYet() async throws {
        let disk = try Disk()
        let request = DropRequest(project: "harbor", workspace: "dock", folder: "/home/dev/workspace", place: "workspace", sources: [try disk.file("a", [1])])
        let drop = FileDrop(request, door: .local(.unix(path: "/nonexistent/sail.sock")), on: .mac)
        #expect(await drop.run() == .failed("Dropping into a workspace on this Mac comes later; nothing was added."))
    }

    /// What could not be read is said of the device the drop is made from.
    @Test(arguments: [(Device.mac, "Mac"), (.iPhone(.faceID), "iPhone"), (.iPad(.touchID), "iPad")])
    func whatCouldNotBeReadIsSaidOfItsDevice(device: Device, name: String) {
        let path: FileName = "drop/b.txt"
        #expect(FileDrop.unreadable(path, .unreadable, on: device) == "drop/b.txt could not be read on this \(name), so nothing was added.")
        #expect(
            FileDrop.unreadable(DropWalk.Unreadable(path: path, refusal: .notDownloaded), on: device)
                == "drop/b.txt is in iCloud but not on this \(name) yet, so nothing was added; download it, then drop again."
        )
        #expect(FileDrop.unreadable(CocoaError(.fileReadUnknown), on: device) == "The items could not be read on this \(name), so nothing was added.")
    }

    /// The open file's own stat decides whether it reads as the walk found it: not a regular file is
    /// unreadable; another size or time is changed.
    @Test func anOpenFilesStatDecidesWhetherItIsReadAsTheWalkFoundIt() {
        let entry = DropEntry(path: "a.txt", folder: false, executable: false, mtimeSeconds: 1_700_000_000, size: 3)
        var status = stat()
        status.st_mode = S_IFREG | 0o644
        status.st_size = 3
        #if canImport(Darwin)
        status.st_mtimespec.tv_sec = 1_700_000_000
        #else
        status.st_mtim.tv_sec = 1_700_000_000
        #endif
        #expect(DropReader.refusal(status, for: entry) == nil)
        var other = status
        other.st_size = 4
        #expect(DropReader.refusal(other, for: entry) == .changed)
        var fifo = status
        fifo.st_mode = S_IFIFO | 0o644
        #expect(DropReader.refusal(fifo, for: entry) == .unreadable)
    }

    /// A placeholder iCloud has yet to download is found by the walk's own `lstat`, which never
    /// downloads it, and refused by name without being opened, as opening one downloads it: its
    /// path is never asked, so one that is not there is still said not downloaded.
    @Test func aPlaceholderIsRefusedByNameAndNeverOpened() {
        let entry = DropEntry(path: "a.txt", folder: false, executable: false, mtimeSeconds: 1_700_000_000, size: 3)
        let nowhere = "/nonexistent/a.txt"
        #expect(throws: DropReader.Refusal.notDownloaded) {
            _ = try DropReader.opened(DropWalk.Item(local: nowhere, entry: entry, top: false, placeholder: true))
        }
        #expect(throws: DropReader.Refusal.unreadable) {
            _ = try DropReader.opened(DropWalk.Item(local: nowhere, entry: entry, top: false, placeholder: false))
        }
        var status = stat()
        status.st_mode = S_IFREG | 0o644
        #expect(!DropReader.isPlaceholder(status))
        #if canImport(Darwin)
        status.st_flags = 0x4000_0000
        #expect(DropReader.isPlaceholder(status))
        #endif
    }

    /// Two top-level items of one name are refused before anything is asked of the runner.
    @Test func twoItemsOfOneNameAreRefusedBeforeTheRunnerIsAsked() async throws {
        let door = try FakeRunnerDoor()
        let disk = try Disk()
        let one = try disk.file("one/a.txt", [1]), two = try disk.file("two/a.txt", [2])
        let outcome = await Self.drop(door, [one, two]).run()
        #expect(outcome == .failed("Two of the dropped items are named a.txt, and a folder holds one item of a name, so nothing was added."))
        #expect(door.dropped.isEmpty)
    }

    /// Progress is what the runner holds: the bytes of every entry it said it holds whole, and those
    /// it holds of the next; an entry's end the writer sent is kept only until the runner holds it.
    @Test func progressIsWhatTheRunnerHoldsNotWhatWasSent() {
        let totals = DropWalk.Totals(items: 3, bytes: 900, skipped: 0, tops: [])
        var ledger = DropLedger()
        ledger.sent(entry: 1, bytes: 0)
        ledger.sent(entry: 2, bytes: 600)
        ledger.sent(entry: 3, bytes: 900)
        ledger.held(entry: 1, received: 250)
        #expect(ledger.progress(totals, resuming: false) == FileDrop.Progress(items: 1, bytes: 250, totalItems: 3, totalBytes: 900, resuming: false))
        ledger.held(entry: 2, received: 100)
        #expect(ledger.progress(totals, resuming: true) == FileDrop.Progress(items: 2, bytes: 700, totalItems: 3, totalBytes: 900, resuming: true))
        ledger.resume(entry: 2, bytes: 600)
        ledger.held(entry: 2, received: 40)
        #expect(ledger.progress(totals, resuming: false).bytes == 640)
    }

    /// The seam's speed on this machine, printed for a reader and never judged: CryptoKit and
    /// Compression on Apple's platforms, SailKit's own hash and no compression on Linux. A few
    /// chunks, so it takes seconds in a debug build on every lane, an iOS simulator's included.
    @Test func theSeamsSpeedIsPrinted() {
        let chunks = 4
        let words = ["let", "drop", "=", "FileDrop(", "project:", "name,", "workspace:", "door)", "\n", "    ", "guard", "else", "return", "case", "try", "await"]
            .map { Array($0.utf8) + [0x20] }
        var seed: UInt64 = 1
        var text: [UInt8] = []
        while text.count < DropEntry.chunk {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            text += words[Int(seed >> 60)]
        }
        text.removeLast(text.count - DropEntry.chunk)
        var digest = DropSeam.Digest()
        let clock = ContinuousClock()
        let hashing = clock.measure {
            text.withUnsafeBytes { bytes in
                for _ in 0 ..< chunks { digest.update(bytes) }
            }
        }
        #expect(digest.finalize().count == 32)
        var deflated = 0
        let deflating = clock.measure {
            text.withUnsafeBytes { bytes in
                for _ in 0 ..< chunks { deflated += DropSeam.deflated(bytes)?.count ?? DropEntry.chunk }
            }
        }
        let megabytes = Double(chunks * DropEntry.chunk) / 1e6
        let squeezed = DropSeam.compresses
            ? "deflate \(Int(megabytes / Self.seconds(deflating))) MB/s to \(deflated * 100 / (chunks * DropEntry.chunk))% of its size"
            : "no compression on this platform"
        print("drop seam: sha256 \(Int(megabytes / Self.seconds(hashing))) MB/s, \(squeezed), over \(Int(megabytes)) MB")
        #expect(DropSeam.compresses == (deflated < chunks * DropEntry.chunk))
    }

    /// Waits until the door's last drop frame is `last`: it reads the client's last word on a thread
    /// of its own, after the client is done. A test past its time limit stops waiting and fails.
    static func heard(_ door: FakeRunnerDoor, _ last: String) async {
        while door.dropped.last != last, !Task.isCancelled {
            await Task.yield()
        }
    }

    static func seconds(_ duration: Duration) -> Double {
        max(Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18, 1e-9)
    }
}
