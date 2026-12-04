import Foundation
@testable import SailFiles
import SailKitTestSupport
import SailTerminalWire
import Synchronization
import Testing

/// A tab's drops into its terminals against a played runner door: what lands in the session's
/// drops folder and under which names, what the terminal is then given to paste and in which order,
/// what the strip says of it, and that nothing is typed for a drop that did not land.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct TerminalDropsTests {
    /// Every paste a `Drops` handed its terminal, in order.
    @MainActor final class Typed {
        var pastes: [String] = []

        init(_ drops: Drops) {
            drops.onLanded = { [unowned self] request, names in
                if let paste = request.typed(names) { pastes.append(paste) }
            }
        }
    }

    /// Until a drop is over as the terminal or the strip knows it, whichever says so: a test then
    /// asserts both, so it never waits on the one thing it is there to find missing.
    static func over(_ drops: Drops, _ typed: Typed) async {
        await DropsTests.until { !typed.pastes.isEmpty || drops.said != nil }
    }

    static func request(_ sources: [String], taken: Int = 0) -> DropRequest {
        .session(project: "harbor", workspace: "dock", session: "in-dock", sources: sources, taken: taken)
    }

    @Test func aFileDroppedOnATerminalLandsInItsSessionsFolderAndItsPathIsTyped() async throws {
        let door = try FakeRunnerDoor(), disk = try FileDropTests.Disk(), waits = HeldWaits()
        let drops = DropsTests.drops(door, waits), typed = Typed(drops)
        drops.add(Self.request([try disk.file("shot.png", [UInt8](repeating: 9, count: 412 << 10))]))
        await Self.over(drops, typed)
        #expect(typed.pastes == ["/home/dev/.sail/drops/in-dock/1-shot.png "])
        #expect(door.file("/drops/in-dock/1-shot.png")?.count == 412 << 10)
        #expect(drops.said == DropSaid(words: "Uploaded shot.png (412 KB)", detail: "to dock", kind: .copied), "a terminal's drop always says where it went")
        drops.close()
        #expect(drops.said == nil)
    }

    @Test func aFolderLandsAsOneTreeAndItsPathIsTyped() async throws {
        let door = try FakeRunnerDoor(), disk = try FileDropTests.Disk(), waits = HeldWaits()
        try disk.file("src/a.txt", [1])
        try disk.file("src/deep/b.txt", [2, 2])
        let drops = DropsTests.drops(door, waits), typed = Typed(drops)
        drops.add(Self.request([disk.path("src")]))
        await Self.over(drops, typed)
        #expect(typed.pastes == ["/home/dev/.sail/drops/in-dock/1-src "])
        #expect(door.file("/drops/in-dock/1-src/a.txt") == [1])
        #expect(door.file("/drops/in-dock/1-src/deep/b.txt") == [2, 2])
    }

    /// A name with a space, quotes, a newline, a leading dash or letters outside ASCII lands under a
    /// name a shell reads as it is, and items of one name both land: each is numbered on from what
    /// the tab's terminals took before.
    @Test func everyNameLandsSafeAndNumberedOnAndTwoOfOneNameBothLand() async throws {
        let door = try FakeRunnerDoor(), disk = try FileDropTests.Disk(), waits = HeldWaits()
        let odd = try disk.file("odd/-rf \"it's\"\n.png", [1]), accented = try disk.file("Cafe\u{301}.txt", [2])
        let same = try disk.file("other/Cafe\u{301}.txt", [3])
        let drops = DropsTests.drops(door, waits), typed = Typed(drops)
        drops.add(Self.request([odd, accented, same], taken: 4))
        await Self.over(drops, typed)
        let folder = "/home/dev/.sail/drops/in-dock"
        #expect(typed.pastes == ["\(folder)/5--rf--it-s--.png \(folder)/6-Caf--.txt \(folder)/7-Caf--.txt "])
        #expect(door.file("/drops/in-dock/5--rf--it-s--.png") == [1])
        #expect(door.file("/drops/in-dock/6-Caf--.txt") == [2])
        #expect(door.file("/drops/in-dock/7-Caf--.txt") == [3])
        #expect(drops.said?.words == "Uploaded 3 files (3 bytes)" && drops.said?.detail == "to dock")
    }

    /// A name the session's folder holds already (the count began again with a new window) lands
    /// beside it under the runner's name for it, and that name is the one typed, escaped.
    @Test func aNameTakenLandsBesideItAndThePathTypedIsTheOneItHasNow() async throws {
        let door = try FakeRunnerDoor(), disk = try FileDropTests.Disk(), waits = HeldWaits()
        let drops = DropsTests.drops(door, waits), typed = Typed(drops)
        let shot = try disk.file("shot.png", [9])
        drops.add(Self.request([shot]))
        drops.add(Self.request([shot]))
        await DropsTests.until { typed.pastes.count == 2 }
        #expect(typed.pastes == ["/home/dev/.sail/drops/in-dock/1-shot.png ", "/home/dev/.sail/drops/in-dock/1-shot.png\\ 2 "])
    }

    @Test func aDropPastTheQuietIsSaidAsAnUploadInFilesAndBytes() async throws {
        let door = try FakeRunnerDoor(), disk = try FileDropTests.Disk(), waits = HeldWaits()
        let paused = DropPause(door, after: 700 << 10)
        let drops = DropsTests.drops(door, waits), typed = Typed(drops)
        let sources = [try disk.file("a.bin", FileDropTests.bytes(600 << 10, seed: 1)), try disk.file("b.bin", FileDropTests.bytes(700 << 10, seed: 2))]
        drops.add(Self.request(sources))
        drops.add(Self.request([try disk.file("c.bin", [3])], taken: 2))
        #expect(drops.said == nil)
        await waits.end(DropsTests.quiet)
        await DropsTests.until { paused.reached && drops.said?.detail == "600 KB of 1.3 MB · 1 more waiting" }
        #expect(drops.said?.words == "Uploading 2 files to dock" && drops.said?.detail == "600 KB of 1.3 MB · 1 more waiting")
        #expect(typed.pastes.isEmpty, "nothing is typed before its upload landed")
        paused.go()
        await DropsTests.until { typed.pastes.count == 2 }
        #expect(typed.pastes == [
            "/home/dev/.sail/drops/in-dock/1-a.bin /home/dev/.sail/drops/in-dock/2-b.bin ", "/home/dev/.sail/drops/in-dock/3-c.bin ",
        ], "each drop's paths are typed after its own upload, in the order dropped")
        let frames = door.dropped
        #expect(try #require(frames.firstIndex(of: "end")) < (try #require(frames.lastIndex(of: "begin"))))
        #expect(drops.said?.words == "Uploaded c.bin (1 byte)" && drops.said?.detail == "to dock")
    }

    @Test func stopMidUploadTypesNothingAndLeavesNothing() async throws {
        let door = try FakeRunnerDoor(), disk = try FileDropTests.Disk(), waits = HeldWaits()
        let paused = DropPause(door)
        let drops = DropsTests.drops(door, waits), typed = Typed(drops)
        drops.add(Self.request([try disk.file("big.bin", [UInt8](repeating: 3, count: DropPause.unsent))]))
        await waits.end(DropsTests.quiet)
        await DropsTests.until { paused.reached && drops.said != nil }
        #expect(drops.said?.words.hasPrefix("Uploading 1 file to dock") == true)
        drops.stop()
        paused.go()
        await DropsTests.until { drops.said == nil }
        await FileDropTests.heard(door, "cancel")
        #expect(typed.pastes.isEmpty)
        #expect(door.file("/drops/in-dock/1-big.bin") == nil)
    }

    @Test func aLinkCutForTwoMinutesIsSaidAndTryAgainUploadsThenTypes() async throws {
        let door = try FakeRunnerDoor(), disk = try FileDropTests.Disk(), waits = HeldWaits()
        door.cutDrop(after: 1)
        let began = ContinuousClock.now, asked = Mutex(0)
        let drops = DropsTests.drops(door, waits) {
            asked.withLock { asked in
                asked += 1
                return asked == 1 ? began : began + FileDrop.resumable + .seconds(1)
            }
        }
        let typed = Typed(drops)
        drops.add(Self.request([try disk.file("shot.png", [7, 7])]))
        await DropsTests.until { drops.said != nil }
        #expect(drops.said == DropSaid(words: "Lost dock for 2 minutes.", detail: "Nothing was uploaded.", kind: .failed(again: true)))
        #expect(typed.pastes.isEmpty)
        drops.tryAgain()
        await Self.over(drops, typed)
        #expect(typed.pastes == ["/home/dev/.sail/drops/in-dock/1-shot.png "])
        #expect(door.file("/drops/in-dock/1-shot.png") == [7, 7])
    }

    /// A refusal the same items would meet again (over the runner's limits) offers no Try Again; one
    /// the person can change (room made on the disk) does.
    @Test(arguments: [(FileRefusal.tooLarge, false), (.noSpace, true)])
    func aRefusalByTheRunnerIsSaidInItsWordsAndNothingIsTyped(kind: FileRefusal, again: Bool) async throws {
        let door = try FakeRunnerDoor(), disk = try FileDropTests.Disk(), waits = HeldWaits()
        door.refuseNextDrop(kind, saying: "The runner's own words.")
        let drops = DropsTests.drops(door, waits), typed = Typed(drops)
        drops.add(Self.request([try disk.file("a.txt", [1])]))
        await DropsTests.until { drops.said != nil }
        #expect(drops.said == DropSaid(words: "The runner's own words.", kind: .failed(again: again)))
        #expect(typed.pastes.isEmpty)
        drops.tryAgain()
        if again { await Self.over(drops, typed) }
        #expect(typed.pastes == (again ? ["/home/dev/.sail/drops/in-dock/1-a.txt "] : []))
        #expect(door.dropped.count { $0 == "begin" } == (again ? 2 : 1))
    }

    /// The items of a drop that did land are typed though the rest did not: the strip says so in the
    /// runner's words, and Try Again sends only the rest, typed after its own landing under the name
    /// the runner answered (the played door kept what it called not in place, so the rest lands
    /// beside it).
    @Test func aDropPartlyInPlaceTypesWhatLandedAndTryAgainTypesTheRest() async throws {
        let words = "Only part of the drop was put in place, 1 of 2: 1-a.txt; the rest was not added."
        let door = try FakeRunnerDoor(), disk = try FileDropTests.Disk(), waits = HeldWaits()
        door.answerLandings(.dropInPlace(kind: .partly, landed: 1, names: ["1-a.txt"], message: words))
        let drops = DropsTests.drops(door, waits), typed = Typed(drops)
        drops.add(Self.request([try disk.file("a.txt", [1]), try disk.file("b.txt", [2])]))
        await DropsTests.until { drops.said != nil }
        #expect(typed.pastes == ["/home/dev/.sail/drops/in-dock/1-a.txt "])
        #expect(drops.said == DropSaid(words: words, kind: .failed(again: true)))
        door.answerLandings(nil)
        drops.tryAgain()
        await DropsTests.until { typed.pastes.count == 2 }
        #expect(typed.pastes == ["/home/dev/.sail/drops/in-dock/1-a.txt ", "/home/dev/.sail/drops/in-dock/2-b.txt\\ 2 "])
        #expect(door.dropped.suffix(5) == ["begin", "entry 2-b.txt", "bytes 1", "file-end", "end"])
    }

    /// The 32 are the items a person dropped: a folder is one of them, whatever it holds.
    @Test func aFolderOfFortyFilesIsOneItem() async throws {
        let door = try FakeRunnerDoor(), disk = try FileDropTests.Disk(), waits = HeldWaits()
        for n in 1 ... 40 { try disk.file("album/\(n).png", [UInt8(n)]) }
        let drops = DropsTests.drops(door, waits), typed = Typed(drops)
        drops.add(Self.request([disk.path("album")]))
        await Self.over(drops, typed)
        #expect(typed.pastes == ["/home/dev/.sail/drops/in-dock/1-album "])
        #expect(door.file("/drops/in-dock/1-album/40.png") == [40])
    }

    /// What was never sent (over the limits, a pane only watched) is said in the strip until closed,
    /// behind nothing and offering no Try Again.
    @Test func whatIsRefusedBeforeItIsSentIsSaidUntilClosed() throws {
        let door = try FakeRunnerDoor()
        let drops = DropsTests.drops(door, HeldWaits()), heard = DropsTests.Heard(drops)
        drops.refuse("Take the keyboard to paste files.")
        #expect(drops.said == DropSaid(words: "Take the keyboard to paste files.", kind: .failed(again: false)))
        drops.tryAgain()
        #expect(drops.said?.words == "Take the keyboard to paste files.")
        drops.close()
        #expect(drops.said == nil && heard.said.count == 2 && door.dropped.isEmpty)
    }

    @Test func aTabThatGoesMidUploadTypesNothing() async throws {
        let door = try FakeRunnerDoor(), disk = try FileDropTests.Disk(), waits = HeldWaits()
        let paused = DropPause(door)
        let drops = DropsTests.drops(door, waits), typed = Typed(drops)
        drops.add(Self.request([try disk.file("big.bin", [UInt8](repeating: 3, count: DropPause.unsent))]))
        await DropsTests.until { paused.reached }
        drops.end()
        paused.go()
        await FileDropTests.heard(door, "cancel")
        #expect(typed.pastes.isEmpty && drops.said == nil)
    }

    @Test func aDropIntoAFolderTypesNothing() async throws {
        let door = try FakeRunnerDoor(), disk = try FileDropTests.Disk(), waits = HeldWaits()
        let drops = DropsTests.drops(door, waits)
        var landed: [[FileName]] = []
        var pastes: [String?] = []
        drops.onLanded = { request, names in
            landed.append(names)
            pastes.append(request.typed(names))
        }
        drops.add(DropsTests.request([try disk.file("report.txt", [1])]))
        await DropsTests.until { !landed.isEmpty }
        #expect(landed == [["report.txt"]] && pastes == [nil])
    }
}
