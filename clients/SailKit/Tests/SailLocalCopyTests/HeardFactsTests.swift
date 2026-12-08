#if HAS_SQLITE
import Foundation
import SailAPI
@testable import SailLocalCopy
import Testing

/// What is heard of a thread the copy does not hold keeps each fact at its own cursor: only a
/// `message.added` moves the thread's activity and the cursor its newest `seq` was reached at.
@MainActor
@Suite struct HeardFactsTests {
    private func held() throws -> Disk {
        let disk = Disk()
        try disk.copy.write { try $0.put(me(), at: Cursor(1)) }
        return disk
    }

    private func said(_ seq: Int, in thread: String = "t1", text: String = "words") -> ChannelMessage {
        message(seq, in: thread, by: bob, text: text)
    }

    @Test func aChangeOfAMessageHeardOfAThreadNotHeldDoesNotMoveItsActivity() throws {
        let disk = try held()
        try disk.copy.write { try $0.messageAdded(said(2), in: "c1", at: Cursor(10)) }
        try disk.copy.write { try $0.messageChanged(said(2, text: "changed"), in: "c1", at: Cursor(20)) }
        try disk.copy.write { try $0.put(thread("t1", last: 1, activity: 5, by: bob), at: Cursor(9)) }
        let row = try #require(disk.copy.thread("t1")?.value)
        #expect(row.activity == 10)
        #expect(row.last.text == "changed")
        #expect(row.last.seq == 2)
    }

    @Test func aReadHeardOfAThreadNotHeldDoesNotMoveItsActivity() throws {
        let disk = try held()
        try disk.copy.write { try $0.messageAdded(said(2), in: "c1", at: Cursor(10)) }
        try disk.copy.write { try $0.readThread("t1", through: 1, at: Cursor(15)) }
        try disk.copy.write { try $0.put(thread("t1", last: 1, activity: 5, by: bob), at: Cursor(9)) }
        #expect(disk.copy.thread("t1")?.value.activity == 10)
    }

    @Test func aChannelReadAtTheCursorBeforeAChangeReadsTheMessageAddedBeforeIt() throws {
        let disk = try held()
        try disk.copy.write { try $0.messageAdded(said(2), in: "c1", at: Cursor(10)) }
        try disk.copy.write { try $0.messageChanged(said(2, text: "changed"), in: "c1", at: Cursor(20)) }
        try disk.copy.write { try $0.readThread("t1", through: 0, at: Cursor(15)) }
        try disk.copy.write { try $0.put(thread("t1", last: 1, read: 1, by: bob), at: Cursor(9)) }
        try disk.copy.write { try $0.readChannel("c1", at: Cursor(12)) }
        #expect(disk.copy.thread("t1")?.value.lastReadSeq == 2)
    }

    @Test func aChangeOfTheWordsOfAHeldThreadsNewestMessageDoesNotMoveTheCursorItsSeqWasReachedAt() throws {
        let disk = try held()
        try disk.copy.write { try $0.put(thread("t1", last: 1, by: bob), at: Cursor(5)) }
        try disk.copy.write { try $0.messageAdded(said(2), in: "c1", at: Cursor(10)) }
        try disk.copy.write { try $0.messageChanged(said(2, text: "changed"), in: "c1", at: Cursor(20)) }
        try disk.copy.write { try $0.readChannel("c1", at: Cursor(12)) }
        #expect(disk.copy.thread("t1")?.value.lastReadSeq == 2)
        #expect(disk.copy.thread("t1")?.value.last.text == "changed")
        #expect(disk.copy.thread("t1")?.value.activity == nil || disk.copy.thread("t1")?.value.activity == 10)
    }

    @Test func aMessageHeardAndAChannelReadAfterItAreLaidOnTheRowAnOlderReadBrings() throws {
        let disk = try held()
        try disk.copy.write { try $0.messageAdded(said(2), in: "c1", at: Cursor(13)) }
        try disk.copy.write { try $0.readChannel("c1", at: Cursor(14)) }
        try disk.copy.write { try $0.put(thread("t1", last: 1, by: bob), at: Cursor(12)) }
        #expect(disk.copy.thread("t1")?.value.last.seq == 2)
        #expect(disk.copy.thread("t1")?.value.isUnread == false)
    }

    @Test func aReadHeardBeyondTheNewestLineIsHeldAtTheNewestLine() throws {
        let disk = try held()
        try disk.copy.write { try $0.readThread("t1", through: 9, at: Cursor(10)) }
        try disk.copy.write { try $0.put(thread("t1", last: 4, by: bob), at: Cursor(8)) }
        #expect(disk.copy.thread("t1")?.value.lastReadSeq == 4)
    }

    @Test func aSharedThreadChangedOfAThreadNotHeldMakesNoRowAndLeavesNoTrace() throws {
        let disk = try held()
        try disk.copy.write { try $0.putShared(thread("t1", last: 3, by: bob), at: Cursor(5), as: .changed) }
        #expect(disk.copy.thread("t1") == nil)
        let traces = try disk.copy.database.rows("SELECT (SELECT COUNT(*) FROM heard) + (SELECT COUNT(*) FROM gone)") { $0.int(0) }
        #expect(traces == [0])
        try disk.copy.write { try $0.put(thread("t1", last: 2, by: bob), at: Cursor(4)) }
        #expect(disk.copy.thread("t1") != nil)
    }

    @Test func aSharedThreadChangedOfAThreadHeldIsTakenAndAThreadAddedOrAPersonalObjectOfOneNotHeldMakesARow() throws {
        let disk = try held()
        try disk.copy.write { try $0.putShared(thread("t1", last: 1, by: bob), at: Cursor(2), as: .added) }
        try disk.copy.write { try $0.putShared(thread("t1", last: 1, title: "Renamed", by: bob), at: Cursor(5), as: .changed) }
        #expect(disk.copy.thread("t1")?.value.title == "Renamed")
        try disk.copy.write { try $0.put(thread("t2", last: 1, read: 1, by: bob), at: Cursor(6)) }
        #expect(disk.copy.thread("t2") != nil)
        try disk.copy.write { try $0.putShared(thread("t3", last: 1, by: bob), at: Cursor(7), as: .added) }
        #expect(disk.copy.thread("t3")?.value.isUnread == true)
    }

    @Test func noPathKeepsMessagesOneAndThreeOfAThreadWithoutTwo() throws {
        let disk = try held()
        try disk.copy.write {
            try $0.put(thread("t1", last: 1, by: bob), at: Cursor(2))
            try $0.put(page(1 ... 1, in: "t1"), in: "t1", at: Cursor(2))
            try $0.messageAdded(said(3), in: "c1", at: Cursor(5))
        }
        var seqs = disk.copy.messages(in: "t1").map(\.seq)
        #expect(seqs == [3])
        try disk.copy.write { try $0.put(page(1 ... 1, in: "t1"), in: "t1", at: Cursor(6)) }
        seqs = disk.copy.messages(in: "t1").map(\.seq)
        #expect(seqs == [3])
        try disk.copy.write { try $0.messageAdded(said(2), in: "c1", at: Cursor(7)) }
        seqs = disk.copy.messages(in: "t1").map(\.seq)
        #expect(seqs == [2, 3])
        try disk.copy.write { try $0.put(thread("t2", last: 1, by: bob), at: Cursor(8)) }
        try disk.copy.write { try $0.messageAdded(said(1, in: "t2"), in: "c1", at: Cursor(9)) }
        try disk.copy.write { try $0.messageAdded(said(3, in: "t2"), in: "c1", at: Cursor(10)) }
        #expect(disk.copy.messages(in: "t2").isEmpty)
        #expect(throws: LocalCopyError.pageHasHole(thread: "t2")) {
            try disk.copy.write { try $0.put(MessagePage(messages: [said(3, in: "t2"), said(1, in: "t2")]), in: "t2", at: Cursor(11)) }
        }
        #expect(disk.copy.messages(in: "t2").isEmpty)
    }
}
#endif
