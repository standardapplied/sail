#if HAS_SQLITE
import Foundation
import SailAPI
@testable import SailLocalCopy
import Testing

@MainActor
@Suite struct HeldMessagesTests {
    private func held(last: Int = 20) throws -> Disk {
        let disk = Disk()
        try disk.copy.write {
            try $0.put(me(), at: Cursor(1))
            try $0.put(channelPage([thread("t1", last: last, lastAt: 5)]), in: "c1", after: nil, at: Cursor(1))
        }
        return disk
    }

    private func seqs(_ disk: Disk, before: Int? = nil, limit: Int = 1000) -> [Int] {
        disk.copy.messages(in: "t1", before: before, limit: limit).map(\.seq)
    }

    @Test func aPageIsReadOldestFirstWhateverOrderItCameIn() throws {
        let disk = try held()
        try disk.copy.write { try $0.put(MessagePage(messages: [message(12), message(10), message(11)]), in: "t1", at: Cursor(2)) }
        #expect(seqs(disk) == [10, 11, 12])
        #expect(disk.copy.held(in: "t1") == Held(HeldRange(lo: 10, hi: 12), at: Cursor(2)))
    }

    @Test func anOlderPageThatTouchesTheRangeExtendsItAndTheStartIsKnownAtSeqOne() throws {
        let disk = try held()
        try disk.copy.write { try $0.put(page(11 ... 20), in: "t1", at: Cursor(2)) }
        try disk.copy.write { try $0.put(page(1 ... 10), in: "t1", at: Cursor(3)) }
        #expect(seqs(disk) == Array(1 ... 20))
        let range = try #require(disk.copy.held(in: "t1"))
        #expect(range.value.reachedStart)
        #expect(range.cursor == Cursor(2))
    }

    @Test func aPageThatCoversWhatWasHeldMakesItAllTrueAtItsCursorAndOneThatDoesNotLeavesTheEarlierOne() throws {
        let disk = try held()
        try disk.copy.write { try $0.put(page(11 ... 20), in: "t1", at: Cursor(2)) }
        try disk.copy.write { try $0.put(page(15 ... 18), in: "t1", at: Cursor(3)) }
        #expect(disk.copy.held(in: "t1")?.cursor == Cursor(2))
        try disk.copy.write { try $0.put(page(10 ... 20), in: "t1", at: Cursor(4)) }
        #expect(disk.copy.held(in: "t1")?.cursor == Cursor(4))
    }

    @Test func aNewerPageThatLeavesAHoleReplacesWhatWasHeldSoThereIsNeverAHole() throws {
        let disk = try held(last: 40)
        try disk.copy.write { try $0.put(page(1 ... 5), in: "t1", at: Cursor(2)) }
        try disk.copy.write { try $0.put(page(31 ... 40), in: "t1", at: Cursor(3)) }
        #expect(seqs(disk) == Array(31 ... 40))
        #expect(disk.copy.held(in: "t1") == Held(HeldRange(lo: 31, hi: 40), at: Cursor(3)))
    }

    @Test func anOlderPageThatLeavesAHoleIsNotKept() throws {
        let disk = try held()
        try disk.copy.write { try $0.put(page(11 ... 20), in: "t1", at: Cursor(2)) }
        let kept = try disk.copy.write { try $0.put(page(1 ... 5), in: "t1", at: Cursor(3)) }
        #expect(!kept)
        #expect(seqs(disk) == Array(11 ... 20))
    }

    @Test func aPageWithAHoleOrASeqTwiceIsRefusedAndNothingOfItIsKept() throws {
        let disk = try held()
        try disk.copy.write { try $0.put(page(11 ... 20), in: "t1", at: Cursor(2)) }
        #expect(throws: LocalCopyError.pageHasHole(thread: "t1")) {
            try disk.copy.write { try $0.put(MessagePage(messages: [message(21), message(23)]), in: "t1", at: Cursor(3)) }
        }
        #expect(throws: LocalCopyError.pageHasHole(thread: "t1")) {
            try disk.copy.write { try $0.put(MessagePage(messages: [message(21), message(21)]), in: "t1", at: Cursor(3)) }
        }
        #expect(seqs(disk) == Array(11 ... 20))
    }

    @Test func aPageOfAThreadNotHeldOrOfNoMessagesIsNotKept() throws {
        let disk = try held()
        #expect(try disk.copy.write { try $0.put(page(1 ... 3, in: "elsewhere"), in: "elsewhere", at: Cursor(2)) } == false)
        #expect(try disk.copy.write { try $0.put(MessagePage(messages: []), in: "t1", at: Cursor(2)) } == false)
        #expect(disk.copy.held(in: "t1") == nil)
    }

    @Test func olderHeldMessagesAreReadBelowASeqAndAShortAnswerMeansTheRestIsToBeAsked() throws {
        let disk = try held()
        try disk.copy.write { try $0.put(page(11 ... 20), in: "t1", at: Cursor(2)) }
        #expect(seqs(disk, limit: 3) == [18, 19, 20])
        #expect(seqs(disk, before: 15, limit: 3) == [12, 13, 14])
        #expect(seqs(disk, before: 13, limit: 5) == [11, 12])
    }

    @Test func aMessageChangedInTheRangeReplacesItAndAStaleOneDoesNot() throws {
        let disk = try held()
        try disk.copy.write { try $0.put(page(11 ... 20), in: "t1", at: Cursor(2)) }
        try disk.copy.write { try $0.messageAdded(message(15, text: "answered"), in: "c1", at: Cursor(5)) }
        try disk.copy.write { try $0.messageAdded(message(15, text: "asked"), in: "c1", at: Cursor(4)) }
        #expect(disk.copy.messages(in: "t1", before: 16, limit: 1).first?.text == "answered")
        #expect(seqs(disk) == Array(11 ... 20))
    }

    @Test func aNewMessageExtendsTheRangeMovesTheThreadsLastAndTheListFollows() throws {
        let disk = try held(last: 20)
        try disk.copy.write { try $0.put(channelPage([thread("t1", last: 20, lastAt: 5), thread("t2", last: 1, lastAt: 8)]), in: "c1", after: nil, at: Cursor(2)) }
        try disk.copy.write { try $0.put(MessagePage(messages: (11 ... 20).reversed().map { message($0, by: bob) }), in: "t1", at: Cursor(2)) }
        try disk.copy.write { try $0.messageAdded(message(21, by: bob, text: String(repeating: "x", count: 400)), in: "c1", at: Cursor(3)) }
        #expect(seqs(disk) == Array(11 ... 21))
        let moved = try #require(disk.copy.thread("t1")?.value)
        #expect(moved.last.seq == 21)
        #expect(moved.last.text == String(repeating: "x", count: 280))
        #expect(moved.last.author == bob)
        #expect(moved.last.at == at(21))
        #expect(moved.lastReadSeq == 0)
        #expect(disk.copy.threads(in: "c1")?.threads.map(\.id) == ["t1", "t2"])
    }

    @Test func aMessageTheSignedInPersonPostsReadsTheThreadForThem() throws {
        let disk = try held(last: 20)
        try disk.copy.write { try $0.put(page(11 ... 20), in: "t1", at: Cursor(2)) }
        try disk.copy.write { try $0.messageAdded(message(21, by: ada), in: "c1", at: Cursor(3)) }
        #expect(disk.copy.thread("t1")?.value.lastReadSeq == 21)
    }

    @Test func aMessageFarPastTheRangeStartsANewOneForAMissedEventLeavesAHole() throws {
        let disk = try held(last: 20)
        try disk.copy.write { try $0.put(page(11 ... 20), in: "t1", at: Cursor(2)) }
        try disk.copy.write { try $0.messageAdded(message(25), in: "c1", at: Cursor(3)) }
        #expect(seqs(disk) == [25])
    }

    @Test func aMessageOfAnotherThreadThanThePageNamesIsLeftOut() throws {
        let disk = try held()
        try disk.copy.write { try $0.put(MessagePage(messages: [message(1), message(2, in: "t2")]), in: "t1", at: Cursor(2)) }
        #expect(seqs(disk) == [1])
    }

    @Test func aMessageKeepsEveryFieldAndAnUnknownKindIsKept() throws {
        let disk = try held()
        let odd = ChannelMessage(id: "t1.1", clientID: ClientID(rawValue: "c-1"), threadID: "t1", seq: 1, author: bob, at: at(3), kind: .unknown("poll"), text: nil)
        try disk.copy.write { try $0.put(MessagePage(messages: [odd]), in: "t1", at: Cursor(2)) }
        #expect(disk.copy.messages(in: "t1") == [odd])
    }
}
#endif
