import Foundation
@testable import SailFiles
import SailKitTestSupport
import SailTerminal
import SailTerminalWire
import Synchronization
import Testing

/// A tab's drops against a played runner door, their two waits owned by the test: what the strip is
/// given to say while a drop runs, once it landed and when it did not; that a quick drop says
/// nothing; Stop, Try Again and close; a second drop waiting its turn; a tab that goes.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct DropsTests {
    static let quiet = Duration.milliseconds(300)

    /// Everything a `Drops` said, in order, one entry a change.
    @MainActor final class Heard {
        var said: [DropSaid?] = []

        init(_ drops: Drops) {
            drops.onChange = { [unowned self, unowned drops] in said.append(drops.said) }
        }
    }

    static func drops(
        _ door: FakeRunnerDoor, _ waits: HeldWaits, desk: FilesSessionTests.Desk? = nil, now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }
    ) -> Drops {
        Drops(quiet: quiet, start: { request in
            FileDrop(request, door: .runner(desk ?? FilesSessionTests.Desk(door)), on: .mac, timeout: Patience.answer, retry: .zero, now: now) { _ in }
        }, fetch: { request in
            FileDownload(request, door: .runner(desk ?? FilesSessionTests.Desk(door)), on: .mac, timeout: Patience.answer, range: 100_000, room: { _ in nil }, stage: FileDownloadTests.stage)
        }, sleep: { await waits.sleep($0) })
    }

    static func request(_ sources: [String]) -> DropRequest {
        DropRequest(project: "harbor", workspace: "dock", folder: "/home/dev/workspace/docs", place: "docs", sources: sources)
    }

    static func until(_ holds: () -> Bool) async {
        while !holds(), !Task.isCancelled {
            await Task.yield()
        }
    }

    @Test func aQuickDropLandsInItsFolderAndSaysNothing() async throws {
        let door = try FakeRunnerDoor(), disk = try FileDropTests.Disk(), waits = HeldWaits()
        let drops = Self.drops(door, waits), heard = Heard(drops)
        drops.add(Self.request([try disk.file("report.txt", Array("report".utf8))]))
        await Self.until { heard.said.count == 2 }
        #expect(heard.said == [nil, nil])
        #expect(door.file("/home/dev/workspace/docs/report.txt") == Array("report".utf8))
    }

    @Test func aDropPastTheQuietIsSaidInItemsAndBytesThenCopiedThenGone() async throws {
        let door = try FakeRunnerDoor(), disk = try FileDropTests.Disk(), waits = HeldWaits()
        try disk.file("drop/a.bin", FileDropTests.bytes(600 << 10, seed: 1))
        try disk.file("drop/b.bin", FileDropTests.bytes(700 << 10, seed: 2))
        let paused = DropPause(door, after: 700 << 10)
        let drops = Self.drops(door, waits)
        drops.add(Self.request([disk.path("drop")]))
        #expect(drops.said == nil)
        await waits.end(Self.quiet)
        await Self.until { drops.said?.words == "Copying 3 of 3 to docs" && drops.said?.detail == "600 KB of 1.3 MB" }
        #expect(drops.said?.kind == .copying(fraction: Double(600 << 10) / Double(1300 << 10)))
        paused.go()
        await Self.until { drops.said?.kind == .copied }
        #expect(drops.said?.words == "Copied 3 items" && drops.said?.detail == "to docs")
        drops.close()
        #expect(drops.said == nil)
    }

    @Test func aFolderOfTwoThousandFilesLandsWholeAndIsCounted() async throws {
        let door = try FakeRunnerDoor(), disk = try FileDropTests.Disk(), waits = HeldWaits()
        for index in 0 ..< 2000 { try disk.file("many/f\(index).txt", [UInt8(truncatingIfNeeded: index)]) }
        let paused = DropPause(door)
        let drops = Self.drops(door, waits)
        drops.add(Self.request([disk.path("many")]))
        await waits.end(Self.quiet)
        await Self.until { paused.reached && drops.said?.words.hasPrefix("Copying 1 of") == true }
        #expect(drops.said?.words == "Copying 1 of 2,001 to docs" && drops.said?.detail == "0 bytes of 2.0 KB")
        paused.go()
        await Self.until { drops.said?.kind == .copied }
        #expect(drops.said?.words == "Copied 2,001 items" && drops.said?.detail == "to docs")
        #expect(door.dropped.count { $0.hasPrefix("entry ") } == 2001)
        #expect(door.file("/home/dev/workspace/docs/many/f1999.txt") == [UInt8(truncatingIfNeeded: 1999)])
    }

    @Test func aLinkSkippedIsSaidEvenOfAQuickDrop() async throws {
        let door = try FakeRunnerDoor(), disk = try FileDropTests.Disk(), waits = HeldWaits()
        try disk.file("pair/a.txt", [1])
        try FileManager.default.createSymbolicLink(atPath: disk.path("pair/link"), withDestinationPath: "/etc/passwd")
        let drops = Self.drops(door, waits)
        drops.add(Self.request([disk.path("pair")]))
        await Self.until { drops.said != nil }
        #expect(drops.said == DropSaid(words: "Copied 2 items", detail: "to docs · 1 link skipped", kind: .copied))
    }

    @Test func stopEndsTheDropAtTheRunnerAndTheStripGoes() async throws {
        let door = try FakeRunnerDoor(), disk = try FileDropTests.Disk(), waits = HeldWaits()
        let paused = DropPause(door)
        let drops = Self.drops(door, waits)
        drops.add(Self.request([try disk.file("big.bin", [UInt8](repeating: 3, count: DropPause.unsent))]))
        await waits.end(Self.quiet)
        await Self.until { paused.reached && drops.said != nil }
        drops.stop()
        paused.go()
        await Self.until { drops.said == nil }
        await FileDropTests.heard(door, "cancel")
        #expect(door.dropsHeld == 0)
        #expect(door.file("/home/dev/workspace/docs/big.bin") == nil)
        #expect(drops.said == nil)
    }

    /// Stop pressed once a small drop's end is written: the runner lands it whatever follows, so the
    /// strip says what happened, never that it stopped while its rows arrive.
    @Test func stopAfterTheEndWasSentSaysCopiedAndTheFileIsThere() async throws {
        let door = try FakeRunnerDoor(), disk = try FileDropTests.Disk(), waits = HeldWaits()
        door.withholdLandings()
        let drops = Self.drops(door, waits), heard = Heard(drops)
        drops.add(Self.request([try disk.file("a.txt", [1, 2, 3])]))
        await waits.end(Self.quiet)
        await FileDropTests.heard(door, "end")
        await Self.until { drops.said != nil }
        let shown = heard.said.count
        drops.stop()
        await Self.until { drops.said?.kind == .copied }
        #expect(drops.said == DropSaid(words: "Copied 1 item", detail: "to docs", kind: .copied))
        #expect(heard.said.dropFirst(shown).allSatisfy { $0 != nil && $0?.kind != .failed(again: true) }, "the strip went or said a failure: \(heard.said)")
        #expect(door.dropped.suffix(2) == ["end", "resume"])
        #expect(door.file("/home/dev/workspace/docs/a.txt") == [1, 2, 3])
    }

    /// The workspace stopped while a drop streams: its connection ends and the ticket to resume it
    /// is refused, so the host's words for the stop are said until closed, and nothing was added.
    @Test func aWorkspaceStoppedMidDropIsSaidInTheHostsWords() async throws {
        let door = try FakeRunnerDoor(), disk = try FileDropTests.Disk(), waits = HeldWaits(), desk = FilesSessionTests.Desk(door)
        let words = "Workspace dock of harbor was stopped by ana. Start it to use its files."
        door.beforeDropReady { desk.refuse(FilesSessionTests.refusal(.workspaceStopped, words)) }
        door.cutDrop(after: 1)
        let drops = Self.drops(door, waits, desk: desk)
        drops.add(Self.request([try disk.file("big.bin", [7, 7])]))
        await Self.until { drops.said != nil }
        #expect(drops.said == DropSaid(words: words, kind: .failed(again: true)))
        #expect(desk.requests.count == 2 && door.file("/home/dev/workspace/docs/big.bin") == nil)
        drops.close()
        #expect(drops.said == nil)
    }

    @Test func aConnectionLostForTwoMinutesIsSaidAndTryAgainSendsItAgain() async throws {
        let door = try FakeRunnerDoor(), disk = try FileDropTests.Disk(), waits = HeldWaits()
        door.cutDrop(after: 1)
        let began = ContinuousClock.now, asked = Mutex(0)
        let drops = Self.drops(door, waits) {
            asked.withLock { asked in
                asked += 1
                return asked == 1 ? began : began + FileDrop.resumable + .seconds(1)
            }
        }
        drops.add(Self.request([try disk.file("big.bin", [7, 7])]))
        await Self.until { drops.said != nil }
        #expect(drops.said == DropSaid(words: "Lost dock for 2 minutes.", detail: "Nothing was added to docs.", kind: .failed(again: true)))
        #expect(door.file("/home/dev/workspace/docs/big.bin") == nil)
        let heard = Heard(drops)
        drops.tryAgain()
        await Self.until { heard.said.count == 2 }
        #expect(heard.said == [nil, nil])
        #expect(door.file("/home/dev/workspace/docs/big.bin") == [7, 7])
    }

    @Test func aRefusalIsSaidInTheRunnersWordsUntilItIsClosed() async throws {
        let door = try FakeRunnerDoor(), disk = try FileDropTests.Disk(), waits = HeldWaits()
        door.refuseNextDrop(.noSpace, saying: "The workspace's disk has no room for this drop. Nothing was added.")
        let drops = Self.drops(door, waits)
        drops.add(Self.request([try disk.file("a.txt", [1])]))
        await Self.until { drops.said != nil }
        #expect(drops.said == DropSaid(words: "The workspace's disk has no room for this drop. Nothing was added.", kind: .failed(again: true)))
        drops.close()
        #expect(drops.said == nil)
        drops.close()
        #expect(drops.said == nil)
    }

    @Test func aSecondDropWaitsItsTurnAndIsCounted() async throws {
        let door = try FakeRunnerDoor(), disk = try FileDropTests.Disk(), waits = HeldWaits()
        let paused = DropPause(door)
        let drops = Self.drops(door, waits)
        drops.add(Self.request([try disk.file("first.txt", [1])]))
        drops.add(Self.request([try disk.file("second.txt", [2])]))
        await waits.end(Self.quiet)
        await Self.until { paused.reached && drops.said?.words.hasPrefix("Copying 1 of") == true }
        #expect(drops.said?.words == "Copying 1 of 1 to docs" && drops.said?.detail == "0 bytes of 1 byte · 1 more waiting")
        paused.go()
        await Self.until { door.dropped.count { $0 == "end" } == 2 && drops.said?.kind == .copied }
        let frames = door.dropped
        #expect(try #require(frames.firstIndex(of: "end")) < (try #require(frames.lastIndex(of: "begin"))), "the second began before the first ended")
        #expect(drops.said?.words == "Copied 1 item" && drops.said?.detail == "to docs")
        #expect(door.file("/home/dev/workspace/docs/first.txt") == [1])
        #expect(door.file("/home/dev/workspace/docs/second.txt") == [2])
    }

    // MARK: Several jobs

    @Test func aDropRunsBesideADownloadEachSaidByItsOwnJobFromStartToResult() async throws {
        let door = try FakeRunnerDoor(), disk = try FileDropTests.Disk(), here = try DropDisk(), waits = HeldWaits(), place = here.root.lastPathComponent
        door.setFile("/home/dev/workspace/big.bin", FileDropTests.bytes(250_000, seed: 1))
        let paused = ReadPause(door), drops = Self.drops(door, waits)
        drops.download(Self.download(here, ["big.bin"]))
        await waits.end(Self.quiet)
        await Self.until { paused.reached && drops.jobs.first?.said.detail == "98 KB of 244 KB" }
        drops.add(TerminalDropsTests.request([try disk.file("shot.png", [1])]))
        await Self.until { drops.jobs.count == 2 }
        #expect(drops.jobs.map(\.id) == [1, 2], "a drop waited for a download: \(drops.jobs)")
        #expect(drops.jobs.map(\.said.words) == ["Downloading big.bin from dock", "Uploaded shot.png (1 byte)"])
        #expect(drops.jobs.first?.said.kind == .copying(fraction: 0.4), "the download ended or stood still under the drop")
        drops.close(2)
        #expect(drops.jobs.map(\.id) == [1], "closing the result took the download with it")
        paused.go()
        await Self.until { drops.jobs.first?.said.kind == .downloaded(paths: [here.path("big.bin")]) }
        #expect(drops.jobs == [Drops.Job(id: 1, said: DropSaid(words: "Downloaded big.bin", detail: "to \(place)", kind: .downloaded(paths: [here.path("big.bin")])))], "its result is the same job's")
    }

    @Test func aFailureStaysWhileResultsComeAndGoAndIsSentAgainAsANewJob() async throws {
        let door = try FakeRunnerDoor(), disk = try FileDropTests.Disk(), waits = HeldWaits()
        door.refuseNextDrop(.noSpace, saying: "No room.")
        let drops = Self.drops(door, waits), heard = Heard(drops)
        drops.add(TerminalDropsTests.request([try disk.file("a.png", [1])]))
        await Self.until { drops.said?.kind == .failed(again: true) }
        drops.add(TerminalDropsTests.request([try disk.file("b.png", [2])], taken: 1))
        await Self.until { drops.jobs.count == 2 }
        drops.refuse("Take the keyboard to paste files.")
        drops.refuse("Nothing on the clipboard can be pasted here.")
        #expect(drops.jobs.map(\.id) == [1, 2, 3, 4] && drops.jobs.map(\.said.kind) == [.failed(again: true), .copied, .failed(again: false), .failed(again: false)], "\(drops.jobs)")
        let changes = heard.said.count
        drops.close(2)
        drops.close(2)
        drops.stop(1)
        drops.tryAgain(3)
        #expect(drops.jobs.map(\.id) == [1, 3, 4] && heard.said.count == changes + 1, "a result closed took more than itself, or what a job does not offer changed something")
        drops.tryAgain(1)
        await Self.until { drops.jobs.last?.said.kind == .copied }
        #expect(drops.jobs.map(\.id) == [3, 4, 5] && door.dropped.count { $0 == "begin" } == 3, "\(drops.jobs)")
    }

    @Test func whatWaitsIsCountedBehindTheJobOfItsOwnKind() async throws {
        let door = try FakeRunnerDoor(), disk = try FileDropTests.Disk(), here = try DropDisk(), waits = HeldWaits()
        door.setFile("/home/dev/workspace/big.bin", FileDropTests.bytes(250_000, seed: 1))
        let paused = ReadPause(door), drops = Self.drops(door, waits)
        drops.download(Self.download(here, ["big.bin"]))
        drops.download(Self.download(here, ["big.bin"]))
        await waits.end(Self.quiet)
        await Self.until { paused.reached && drops.said?.detail == "98 KB of 244 KB · 1 more waiting" }
        drops.add(TerminalDropsTests.request([try disk.file("shot.png", [1])]))
        await Self.until { drops.jobs.count == 2 }
        #expect(drops.jobs.first?.said.detail == "98 KB of 244 KB · 1 more waiting", "a drop was counted as waiting behind a download")
        drops.end()
        paused.go()
    }

    @Test func aDropPartlyInPlaceSendsOnlyTheRestAgain() async throws {
        let words = "Only part of the drop was put in place, 1 of 2: a.txt; the rest was not added."
        let door = try FakeRunnerDoor(), disk = try FileDropTests.Disk(), waits = HeldWaits()
        door.answerLandings(.dropInPlace(kind: .partly, landed: 1, names: ["a.txt"], message: words))
        let drops = Self.drops(door, waits)
        drops.add(Self.request([try disk.file("a.txt", [1]), try disk.file("b.txt", [2])]))
        await Self.until { drops.said != nil }
        #expect(drops.said == DropSaid(words: words, kind: .failed(again: true)))
        drops.tryAgain()
        await Self.until { door.dropped.count { $0 == "end" } == 2 }
        #expect(door.dropped.suffix(5) == ["begin", "entry b.txt", "bytes 1", "file-end", "end"])
    }

    @Test(arguments: [FileRefusal.unsure, .unflushed]) func whatMayBeInPlaceIsNeverOfferedAgain(kind: FileRefusal) async throws {
        let door = try FakeRunnerDoor(), disk = try FileDropTests.Disk(), waits = HeldWaits()
        door.answerLandings(.dropInPlace(kind: kind, landed: 1, names: ["a.txt"], message: "Look in docs before dropping any of it again."))
        let drops = Self.drops(door, waits)
        drops.add(Self.request([try disk.file("a.txt", [1])]))
        await Self.until { drops.said != nil }
        #expect(drops.said == DropSaid(words: "Look in docs before dropping any of it again.", kind: .failed(again: false)))
        drops.tryAgain()
        #expect(drops.said?.kind == .failed(again: false))
        #expect(door.dropped.count { $0 == "begin" } == 1)
    }

    @Test func aTabThatGoesStopsItsDropAndSaysNothingMore() async throws {
        let door = try FakeRunnerDoor(), disk = try FileDropTests.Disk(), waits = HeldWaits()
        let paused = DropPause(door)
        let drops = Self.drops(door, waits), heard = Heard(drops)
        drops.add(Self.request([try disk.file("big.bin", [UInt8](repeating: 4, count: DropPause.unsent))]))
        drops.add(Self.request([try disk.file("never.txt", [1])]))
        await waits.end(Self.quiet)
        await Self.until { paused.reached && drops.said != nil }
        let said = heard.said.count
        drops.end()
        paused.go()
        await FileDropTests.heard(door, "cancel")
        #expect(drops.said == nil)
        #expect(heard.said.count == said)
        #expect(door.dropped.count { $0 == "begin" } == 1)
    }

    @Test func aClashIsANameTheFolderHoldsAsTheRunnerIsToldIt() {
        func entry(_ name: String) -> FileEntry {
            FileEntry(name: FileName(name), kind: .known(.file), target: .known(.none), size: 0, mtimeNanos: 0, mode: 0)
        }
        let request = Self.request(["/Users/me/Cafe\u{301}.txt", "/Users/me/new.txt", "/Volumes/x/docs"])
        let listed = [entry("Caf\u{e9}.txt"), entry("docs"), entry("other")]
        #expect(request.clashes(in: listed) == [FileName("Caf\u{e9}.txt"), "docs"])
        #expect(request.clashes(in: [entry("other")]) == [])
        #expect(request.question(["report.pdf"]) == "report.pdf is already in docs.")
        #expect(request.question(["report.pdf", "notes"]) == "2 items are already in docs.")
    }

    // MARK: Downloads

    /// A download held before its read numbered `read` until told to go on.
    final class ReadPause: Sendable {
        private let gate = DispatchSemaphore(value: 0)
        private let at = Mutex(false)

        init(_ door: FakeRunnerDoor, before read: Int = 2) {
            door.beforeRead { [self] number in
                guard number == read else { return }
                at.withLock { $0 = true }
                gate.wait()
            }
        }

        var reached: Bool {
            at.withLock { $0 }
        }

        func go() {
            gate.signal()
        }
    }

    static func download(_ disk: DropDisk, _ names: [String]) -> DownloadRequest {
        FileDownloadTests.request(disk, names)
    }

    @Test func aDownloadPastTheQuietIsSaidInBytesThenDownloadedWithWhereItIsThenGone() async throws {
        let door = try FakeRunnerDoor(), disk = try DropDisk(), waits = HeldWaits(), place = disk.root.lastPathComponent
        door.setFile("/home/dev/workspace/big.bin", FileDropTests.bytes(250_000, seed: 1))
        let paused = ReadPause(door), drops = Self.drops(door, waits)
        drops.download(Self.download(disk, ["big.bin"]))
        #expect(drops.said == nil)
        await waits.end(Self.quiet)
        await Self.until { drops.said?.words == "Downloading big.bin from dock" && drops.said?.detail == "98 KB of 244 KB" }
        #expect(drops.said?.kind == .copying(fraction: 0.4))
        paused.go()
        await Self.until { drops.said?.kind == .downloaded(paths: [disk.path("big.bin")]) }
        #expect(drops.said?.words == "Downloaded big.bin" && drops.said?.detail == "to \(place)")
        drops.close()
        #expect(drops.said == nil)
    }

    @Test func aQuickDownloadStillSaysWhereItWentUnderTheNameItWasGiven() async throws {
        let door = try FakeRunnerDoor(), disk = try DropDisk(), waits = HeldWaits(), place = disk.root.lastPathComponent
        try disk.file("notes.md", [1])
        door.setFile("/home/dev/workspace/notes.md", [2])
        let drops = Self.drops(door, waits), heard = Heard(drops)
        drops.download(Self.download(disk, ["notes.md"]))
        await Self.until { drops.said != nil }
        #expect(drops.said == DropSaid(words: "Downloaded notes 2.md", detail: "to \(place)", kind: .downloaded(paths: [disk.path("notes 2.md")])))
        #expect(heard.said.count == 2)
    }

    @Test func severalDownloadedAreCountedAndTheNextWaitsItsTurn() async throws {
        let door = try FakeRunnerDoor(), disk = try DropDisk(), waits = HeldWaits(), place = disk.root.lastPathComponent
        door.setFile("/home/dev/workspace/a.bin", FileDropTests.bytes(1024, seed: 1))
        door.setFile("/home/dev/workspace/b.bin", FileDropTests.bytes(2048, seed: 2))
        let paused = ReadPause(door), drops = Self.drops(door, waits)
        drops.download(Self.download(disk, ["a.bin", "b.bin"]))
        drops.download(Self.download(disk, ["a.bin"]))
        await waits.end(Self.quiet)
        await Self.until { paused.reached && drops.said?.words.hasPrefix("Downloading 2 of 2") == true }
        #expect(drops.said?.words == "Downloading 2 of 2 from dock" && drops.said?.detail == "1 KB of 3 KB · 1 more waiting")
        paused.go()
        await Self.until { drops.jobs.count == 2 && drops.said?.kind != .copying(fraction: 0) }
        #expect(drops.jobs.map(\.said.words) == ["Downloaded 2 items", "Downloaded a 2.bin"] && drops.jobs.allSatisfy { $0.said.detail == "to \(place)" })
        #expect(try FileDownloadTests.held(disk) == ["a 2.bin", "a.bin", "b.bin"])
    }

    @Test func stopEndsTheDownloadAndLeavesNothing() async throws {
        let door = try FakeRunnerDoor(), disk = try DropDisk(), waits = HeldWaits()
        door.setFile("/home/dev/workspace/big.bin", FileDropTests.bytes(250_000, seed: 1))
        let paused = ReadPause(door), drops = Self.drops(door, waits), heard = Heard(drops)
        drops.download(Self.download(disk, ["big.bin"]))
        await waits.end(Self.quiet)
        await Self.until { paused.reached && drops.said != nil }
        drops.stop()
        paused.go()
        await Self.until { drops.said == nil }
        #expect(heard.said.last == .some(nil))
        #expect(try FileDownloadTests.held(disk).isEmpty)
    }

    @Test func aCutDownloadIsSaidAndTryAgainGoesOnFromTheByteItReached() async throws {
        let door = try FakeRunnerDoor(), disk = try DropDisk(), waits = HeldWaits()
        door.setFile("/home/dev/workspace/big.bin", FileDropTests.bytes(250_000, seed: 1))
        door.beforeRead { if $0 == 2 { door.dropFiles() } }
        let drops = Self.drops(door, waits)
        drops.download(Self.download(disk, ["big.bin"]))
        await Self.until { drops.said != nil }
        #expect(drops.said == DropSaid(words: "Lost dock while downloading. 98 KB of big.bin is kept.", kind: .failed(again: true)))
        door.beforeRead(nil)
        drops.tryAgain()
        await Self.until { drops.said?.kind == .downloaded(paths: [disk.path("big.bin")]) }
        #expect(FileDownloadTests.reads(door) == [0, 100_000, 100_000, 200_000])
        #expect(try Array(Data(contentsOf: URL(filePath: disk.path("big.bin")))) == FileDropTests.bytes(250_000, seed: 1))
    }

    @Test(arguments: [true, false]) func aCutDownloadClosedOrItsTabGoneKeepsNothing(closed: Bool) async throws {
        let door = try FakeRunnerDoor(), disk = try DropDisk(), waits = HeldWaits()
        door.setFile("/home/dev/workspace/big.bin", FileDropTests.bytes(250_000, seed: 1))
        door.beforeRead { if $0 == 2 { door.dropFiles() } }
        let drops = Self.drops(door, waits)
        drops.download(Self.download(disk, ["big.bin"]))
        await Self.until { drops.said != nil }
        #expect(try FileDownloadTests.held(disk).count == 1)
        if closed { drops.close() } else { drops.end() }
        #expect(try FileDownloadTests.held(disk).isEmpty)
        #expect(drops.said == nil)
    }

    /// The tab closes, or the app quits, with one download under way and a cut one sent again
    /// waiting behind it: the temporary files of both are gone as `end` returns, which is all the
    /// time a quitting app gives.
    @Test func theTabGoneWithOneRunningAndOneWaitingAgainLeavesNoTemporaryFile() async throws {
        let door = try FakeRunnerDoor(), disk = try DropDisk(), waits = HeldWaits()
        door.setFile("/home/dev/workspace/big.bin", FileDropTests.bytes(250_000, seed: 1))
        door.setFile("/home/dev/workspace/other.bin", FileDropTests.bytes(250_000, seed: 2))
        door.beforeRead { if $0 == 2 { door.dropFiles() } }
        let drops = Self.drops(door, waits)
        drops.download(Self.download(disk, ["big.bin"]))
        await Self.until { drops.said?.kind == .failed(again: true) }
        let paused = ReadPause(door, before: 4)
        drops.download(Self.download(disk, ["other.bin"]))
        await Self.until { paused.reached }
        drops.tryAgain()
        #expect(try FileDownloadTests.held(disk).count == 2)
        drops.end()
        #expect(try FileDownloadTests.held(disk).isEmpty)
        paused.go()
    }

    @Test func stoppedWithSomeDownloadedSaysHowManyWithWhereTheyAre() async throws {
        let door = try FakeRunnerDoor(), disk = try DropDisk(), waits = HeldWaits(), place = disk.root.lastPathComponent
        door.setFile("/home/dev/workspace/a.bin", FileDropTests.bytes(1024, seed: 1))
        door.setFile("/home/dev/workspace/b.bin", FileDropTests.bytes(2048, seed: 2))
        let paused = ReadPause(door), drops = Self.drops(door, waits)
        drops.download(Self.download(disk, ["a.bin", "b.bin"]))
        await waits.end(Self.quiet)
        await Self.until { paused.reached && drops.said != nil }
        drops.stop()
        paused.go()
        await Self.until { drops.said?.kind == .downloaded(paths: [disk.path("a.bin")]) }
        #expect(drops.said?.words == "Stopped" && drops.said?.detail == "1 of 2 downloaded to \(place)")
        #expect(try FileDownloadTests.held(disk) == ["a.bin"])
        drops.close()
        #expect(drops.said == nil)
    }

    @Test func aDownloadThatWouldEndTheSameOffersNoTryAgain() async throws {
        let door = try FakeRunnerDoor(), disk = try DropDisk(), waits = HeldWaits()
        door.setFolder("/home/dev/workspace/docs", [])
        let drops = Self.drops(door, waits)
        drops.download(Self.download(disk, ["docs"]))
        await Self.until { drops.said != nil }
        #expect(drops.said == DropSaid(words: "docs is not a file, and only files are downloaded.", kind: .failed(again: false)))
        drops.tryAgain()
        #expect(drops.said?.kind == .failed(again: false))
    }
}

/// A test of one job at a time reads and presses the newest job, the only one there.
extension Drops {
    var said: DropSaid? {
        jobs.last?.said
    }

    func stop() {
        jobs.last.map { stop($0.id) }
    }

    func tryAgain() {
        jobs.last.map { tryAgain($0.id) }
    }

    func close() {
        jobs.last.map { close($0.id) }
    }
}
