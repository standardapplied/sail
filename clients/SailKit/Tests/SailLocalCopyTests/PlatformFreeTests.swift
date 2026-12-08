import Foundation
import SailAPI
@testable import SailLocalCopy
import Testing

@Suite struct HeldRangeTests {
    @Test func aPageThatTouchesOrOverlapsTheHeldRangeExtendsIt() {
        let held = HeldRange(lo: 10, hi: 20)
        #expect(HeldRange.merge(HeldRange(lo: 1, hi: 9), into: held) == .extended(HeldRange(lo: 1, hi: 20)))
        #expect(HeldRange.merge(HeldRange(lo: 21, hi: 30), into: held) == .extended(HeldRange(lo: 10, hi: 30)))
        #expect(HeldRange.merge(HeldRange(lo: 5, hi: 12), into: held) == .extended(HeldRange(lo: 5, hi: 20)))
        #expect(HeldRange.merge(HeldRange(lo: 12, hi: 14), into: held) == .extended(held))
    }

    @Test func aNewerPageThatLeavesAHoleReplacesTheRangeSoNoHoleIsHeld() {
        #expect(HeldRange.merge(HeldRange(lo: 23, hi: 30), into: HeldRange(lo: 10, hi: 20)) == .replaced(HeldRange(lo: 23, hi: 30)))
    }

    @Test func anOlderPageThatLeavesAHoleIsNotKept() {
        #expect(HeldRange.merge(HeldRange(lo: 1, hi: 7), into: HeldRange(lo: 10, hi: 20)) == .ignored)
    }

    @Test func withNothingHeldAPageIsTheRange() {
        #expect(HeldRange.merge(HeldRange(lo: 4, hi: 6), into: nil) == .replaced(HeldRange(lo: 4, hi: 6)))
    }

    @Test func seqsAreARangeOnlyWhenOneFollowsTheOtherWithNoneTwice() {
        #expect(HeldRange(seqs: [3, 5, 4]) == HeldRange(lo: 3, hi: 5))
        #expect(HeldRange(seqs: [3, 5]) == nil)
        #expect(HeldRange(seqs: [3, 3, 4]) == nil)
        #expect(HeldRange(seqs: []) == nil)
    }

    @Test func theStartIsReachedAtSeqOne() {
        #expect(HeldRange(lo: 1, hi: 4).reachedStart)
        #expect(!HeldRange(lo: 2, hi: 4).reachedStart)
    }
}

@Suite struct EvictionTests {
    private func held(_ thread: String, opened: Int, count: Int) -> Eviction.Held {
        Eviction.Held(thread: thread, openedAt: at(opened), count: count)
    }

    @Test func olderMessagesGoBeforeWholeThreadsAndThreadListsGoLast() {
        let steps = Eviction.plan(
            threads: [held("new", opened: 9, count: 80), held("old", opened: 1, count: 80), held("short", opened: 5, count: 10)],
            channels: [Eviction.Opened(channel: "b", openedAt: at(8)), Eviction.Opened(channel: "a", openedAt: at(2))],
            pinned: Pinned(), keeping: 50
        )
        #expect(steps == [
            .trim(thread: "old", keeping: 50), .trim(thread: "new", keeping: 50),
            .dropMessages(thread: "old"), .dropMessages(thread: "short"), .dropMessages(thread: "new"),
            .dropThreads(channel: "a"), .dropThreads(channel: "b"),
        ])
    }

    @Test func whatIsPinnedIsInNoStep() {
        let steps = Eviction.plan(
            threads: [held("shown", opened: 1, count: 80), held("other", opened: 2, count: 80)],
            channels: [Eviction.Opened(channel: "open", openedAt: at(1)), Eviction.Opened(channel: "other", openedAt: at(2))],
            pinned: Pinned(threads: ["shown"], channels: ["open"]), keeping: 50
        )
        #expect(steps == [.trim(thread: "other", keeping: 50), .dropMessages(thread: "other"), .dropThreads(channel: "other")])
    }
}

@Suite struct CeilingTests {
    @Test func aMacStartsAtHalfAGigabyteAndAPhoneAtAThird() {
        #expect(Ceiling.standard(on: .mac) == Ceiling(bytes: 500_000_000))
        #expect(Ceiling.standard(on: .iPhone(.faceID)) == Ceiling(bytes: 150_000_000))
        #expect(Ceiling.standard(on: .iPad(.touchID)) == Ceiling(bytes: 150_000_000))
    }

    @Test func thePersonsChoiceIsKeptAndANonsenseOneIsNot() throws {
        let defaults = try #require(UserDefaults(suiteName: "local-copy-\(UUID().uuidString)"))
        let preferences = LocalCopyPreferences(defaults)
        #expect(preferences.ceiling(on: .mac) == .standard(on: .mac))
        preferences.choose(Ceiling(bytes: 42_000_000))
        #expect(preferences.ceiling(on: .mac) == Ceiling(bytes: 42_000_000))
        defaults.set(-5, forKey: LocalCopyPreferences.ceilingKey)
        #expect(preferences.ceiling(on: .iPhone(.faceID)) == .standard(on: .iPhone(.faceID)))
    }
}

@Suite struct LocalCopyFileTests {
    private func plane(_ address: String) throws -> ControlPlane {
        try ControlPlane(address: address)
    }

    @Test func eachControlPlaneHasAFileOfItsOwnInTheAppsFolder() throws {
        let support = URL(filePath: "/support")
        let first = LocalCopyFile.url(for: try plane("https://main.acme.dev"), in: support)
        let second = LocalCopyFile.url(for: try plane("https://main.acme.dev:8443"), in: support)
        #expect(first.path == "/support/Sail/LocalCopy/https%3A%2F%2Fmain.acme.dev.sqlite3")
        #expect(first != second)
        #expect(second.deletingLastPathComponent() == first.deletingLastPathComponent())
    }

    @Test func removingTheCopyTakesTheFileAndTheTwoThatGoWithIt() throws {
        let folder = TempFolder()
        let url = folder.file
        for file in LocalCopyFile.files(of: url) { try Data("x".utf8).write(to: file) }
        try LocalCopyFile.remove(at: url)
        let left = try FileManager.default.contentsOfDirectory(atPath: folder.url.path)
        #expect(left.isEmpty)
        try LocalCopyFile.remove(at: url)
    }
}
