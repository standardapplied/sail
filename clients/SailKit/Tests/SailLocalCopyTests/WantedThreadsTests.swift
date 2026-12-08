#if HAS_SQLITE
import Foundation
import SailAPI
@testable import SailLocalCopy
import Testing

/// A message added to a thread the copy does not hold, in a channel whose list it holds, puts that
/// thread at the top of the list: the list stays shown and the screen is told to read the thread.
@MainActor
@Suite struct WantedThreadsTests {
    private func listed() throws -> Disk {
        let disk = Disk()
        try disk.copy.write { try $0.put(me(channels: ["c1", "c2"]), at: Cursor(1)) }
        try disk.copy.write { try $0.put(channelPage([thread("a", lastAt: 9, activity: 10, by: bob), thread("b", lastAt: 8, activity: 9, by: bob)], next: "p2"), in: "c1", after: nil, at: Cursor(10)) }
        return disk
    }

    private func wanted(_ disk: Disk, _ id: String = "z", in channel: String = "c1") -> Int {
        disk.told.filter { $0 == .threadWanted(channel: channel, thread: id) }.count
    }

    @Test func aMessageOfAThreadNotHeldInAHeldListIsToldOnceAndLeavesTheListShown() throws {
        let disk = try listed()
        try disk.copy.write { try $0.messageAdded(message(7, in: "z", by: bob), in: "c1", at: Cursor(20)) }
        #expect(wanted(disk) == 1)
        #expect(disk.copy.wantedThreads(in: "c1") == ["z"])
        #expect(disk.copy.threads(in: "c1")?.threads.map(\.id) == ["a", "b"])
    }

    @Test func theSameMessageHeardTwiceIsToldOnce() throws {
        let disk = try listed()
        try disk.copy.write { try $0.messageAdded(message(7, in: "z", by: bob), in: "c1", at: Cursor(20)) }
        try disk.copy.write { try $0.messageAdded(message(8, in: "z", by: bob), in: "c1", at: Cursor(21)) }
        #expect(wanted(disk) == 1)
        #expect(disk.copy.wantedThreads(in: "c1") == ["z"])
    }

    @Test func theThreadReadFromTheServerTakesTheTopWithTheHeardLineAndIsUnread() throws {
        let disk = try listed()
        try disk.copy.write { try $0.messageAdded(message(7, in: "z", by: bob, text: "news"), in: "c1", at: Cursor(20)) }
        try disk.copy.write { try $0.put(thread("z", last: 6, read: 6, activity: 3, by: ada), at: Cursor(15)) }
        let top = try #require(disk.copy.threads(in: "c1")?.threads.first)
        #expect(top.id == "z")
        #expect(top.last.seq == 7)
        #expect(top.last.text == "news")
        #expect(top.isUnread)
        #expect(disk.copy.wantedThreads(in: "c1").isEmpty)
    }

    @Test func aChannelWhoseListIsNotHeldWantsNothing() throws {
        let disk = try listed()
        try disk.copy.write { try $0.messageAdded(message(7, in: "y", by: bob), in: "c2", at: Cursor(20)) }
        #expect(wanted(disk, "y", in: "c2") == 0)
        #expect(disk.copy.wantedThreads(in: "c2").isEmpty)
    }

    @Test func aThreadHeldIsNotWanted() throws {
        let disk = try listed()
        try disk.copy.write { try $0.messageAdded(message(7, in: "a", by: bob), in: "c1", at: Cursor(20)) }
        #expect(disk.copy.wantedThreads(in: "c1").isEmpty)
    }

    @Test func aChangeOfAMessageWantsNothing() throws {
        let disk = try listed()
        try disk.copy.write { try $0.messageChanged(message(7, in: "z", by: bob), in: "c1", at: Cursor(20)) }
        #expect(disk.copy.wantedThreads(in: "c1").isEmpty)
    }

    @Test func aChannelRemovedOrResetForgetsWhatWasWanted() throws {
        let disk = try listed()
        try disk.copy.write { try $0.messageAdded(message(7, in: "z", by: bob), in: "c1", at: Cursor(20)) }
        try disk.copy.write { try $0.reset(.channel("c1"), at: Cursor(21)) }
        #expect(disk.copy.wantedThreads(in: "c1").isEmpty)
        let removed = try listed()
        try removed.copy.write { try $0.messageAdded(message(7, in: "z", by: bob), in: "c1", at: Cursor(20)) }
        try removed.copy.write { try $0.removeChannel("c1", at: Cursor(21)) }
        #expect(removed.copy.wantedThreads(in: "c1").isEmpty)
    }

    @Test func aFirstPageAtOrAfterTheMessageClearsWhatWasWantedEvenWithoutTheThread() throws {
        let disk = try listed()
        try disk.copy.write { try $0.messageAdded(message(7, in: "z", by: bob), in: "c1", at: Cursor(20)) }
        try disk.copy.write { try $0.put(channelPage([thread("a", activity: 10, by: bob)], next: "p2"), in: "c1", after: nil, at: Cursor(22)) }
        #expect(disk.copy.wantedThreads(in: "c1").isEmpty)
    }

    @Test func aFreshFirstPageCoversWhatWasWantedBeforeIt() throws {
        let disk = try listed()
        try disk.copy.write { try $0.messageAdded(message(7, in: "z", by: bob), in: "c1", at: Cursor(20)) }
        try disk.copy.write { try $0.put(channelPage([thread("z", activity: 20, by: bob), thread("a", activity: 10, by: bob)], next: "p2"), in: "c1", after: nil, at: Cursor(22)) }
        #expect(disk.copy.wantedThreads(in: "c1").isEmpty)
        #expect(disk.copy.threads(in: "c1")?.threads.map(\.id) == ["z", "a"])
    }

    @Test func aPersonChangeWipesWhatWasWanted() throws {
        let disk = try listed()
        try disk.copy.write { try $0.messageAdded(message(7, in: "z", by: bob), in: "c1", at: Cursor(20)) }
        try disk.copy.write { try $0.put(me(person: bob, channels: ["c1"]), at: Cursor(30)) }
        #expect(disk.copy.wantedThreads(in: "c1").isEmpty)
    }

    @Test func moreWantedThanTheLimitForgetsTheListInsteadOfLosingOneUnseen() throws {
        let disk = try listed()
        disk.copy.tombstoneLimit = 2
        try disk.copy.write { writer in
            for number in 0 ..< 3 { try writer.messageAdded(message(1, in: "w\(number)", by: bob), in: "c1", at: Cursor(20 + number)) }
        }
        #expect(disk.copy.threads(in: "c1") == nil)
        #expect(disk.copy.wantedThreads(in: "c1").count <= 2)
    }

    @Test func aLateListOfAnotherChannelIsNotRefusedByTheEvictionOfThisOne() throws {
        let disk = Disk()
        try disk.copy.write { try $0.put(me(channels: ["c1", "c2"]), at: Cursor(1)) }
        try disk.copy.write { try $0.put(channelPage([thread("a", activity: 50, by: bob)]), in: "c1", after: nil, at: Cursor(50)) }
        try disk.copy.setCeiling(Ceiling(bytes: 1))
        try disk.copy.setCeiling(Ceiling(bytes: 100_000_000))
        try disk.copy.write { try $0.put(channelPage([thread("x", in: "c2", activity: 40, by: bob)]), in: "c2", after: nil, at: Cursor(45)) }
        #expect(disk.copy.threads(in: "c2")?.threads.map(\.id) == ["x"])
        try disk.copy.write { try $0.put(channelPage([thread("a", activity: 40, by: bob)]), in: "c1", after: nil, at: Cursor(45)) }
        #expect(disk.copy.threads(in: "c1") == nil)
    }

    @Test func aFirstPageOlderThanAMessageHeardOfAThreadNotHeldIsNotTheList() throws {
        let disk = Disk()
        try disk.copy.write { try $0.put(me(), at: Cursor(1)) }
        try disk.copy.write { try $0.messageAdded(message(7, in: "z", by: bob), in: "c1", at: Cursor(20)) }
        try disk.copy.write { try $0.put(channelPage([thread("a", activity: 10, by: bob)]), in: "c1", after: nil, at: Cursor(15)) }
        #expect(disk.copy.threads(in: "c1") == nil)
        #expect(disk.copy.thread("a") != nil)
        try disk.copy.write { try $0.put(channelPage([thread("z", activity: 20, by: bob), thread("a", activity: 10, by: bob)]), in: "c1", after: nil, at: Cursor(21)) }
        #expect(disk.copy.threads(in: "c1")?.threads.map(\.id) == ["z", "a"])
    }

    @Test func aMessagePageOlderThanTheMessageHeardBeforeTheThreadCameIsRefused() throws {
        let disk = Disk()
        try disk.copy.write { try $0.put(me(), at: Cursor(1)) }
        try disk.copy.write { try $0.messageChanged(message(2, in: "t1", by: bob, text: "changed"), in: "c1", at: Cursor(21)) }
        try disk.copy.write { try $0.put(thread("t1", last: 2, by: bob), at: Cursor(19)) }
        try disk.copy.write { try $0.put(MessagePage(messages: [message(2, in: "t1", by: bob, text: "old")]), in: "t1", at: Cursor(20)) }
        #expect(disk.copy.messages(in: "t1").isEmpty)
    }

    @Test func aReadMarkHeardIsNotUndoneByAnOlderReadAfterTheThreadWasLetGo() throws {
        let disk = Disk()
        try disk.copy.write { try $0.put(me(), at: Cursor(1)) }
        try disk.copy.write { try $0.put(channelPage([thread("a", last: 1, activity: 5, by: bob)]), in: "c1", after: nil, at: Cursor(20)) }
        try disk.copy.write { try $0.readThread("a", through: 1, at: Cursor(22)) }
        try disk.copy.setCeiling(Ceiling(bytes: 1))
        try disk.copy.setCeiling(Ceiling(bytes: 100_000_000))
        try disk.copy.write { try $0.put(channelPage([thread("a", last: 1, read: 0, activity: 5, by: bob)]), in: "c1", after: nil, at: Cursor(21)) }
        #expect(disk.copy.thread("a") == nil)
    }

    @Test func aPageOlderThanAChannelThatCameBackIsRefusedOnceItsRemovalIsForgotten() throws {
        let disk = Disk()
        disk.tombstoneLimit = 1
        try disk.copy.write { try $0.put(me(channels: ["c1"]), at: Cursor(1)) }
        try disk.copy.write { try $0.removeChannel("c1", at: Cursor(4)) }
        try disk.copy.write { try $0.removeChannel("c2", at: Cursor(5)) }
        try disk.copy.write { try $0.put(Channel(id: "c1", name: "c1", agentsPaused: false, unread: false), at: Cursor(7)) }
        try disk.copy.write { try $0.put(channelPage([thread("t8", activity: 3, by: bob)]), in: "c1", after: nil, at: Cursor(3)) }
        #expect(disk.copy.thread("t8") == nil)
    }
}
#endif
