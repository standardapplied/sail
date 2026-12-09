#if HAS_SQLITE
import Foundation
import SailAPI
@testable import SailLocalCopy
import Testing

/// A read that was overtaken by what the stream said never undoes it, and what was removed or
/// reset stays so: each fact is as the newest source said it.
@MainActor
@Suite struct StaleReadsTests {
    private func held(_ channels: [String] = ["c1"]) throws -> Disk {
        let disk = Disk()
        try disk.copy.write { try $0.put(me(channels: channels), at: Cursor(1)) }
        return disk
    }

    private func member(_ id: String, left: Bool) -> Member {
        Member(channelID: "c1", kind: .known(.person), id: id, name: id, left: left)
    }

    @Test func aNewestPageReadBeforeAThreadWasAddedDoesNotDeleteIt() throws {
        let disk = try held()
        try disk.copy.write { try $0.put(channelPage([thread("a", lastAt: 1)]), in: "c1", after: nil, at: Cursor(2)) }
        try disk.copy.write {
            try $0.put(thread("b", lastAt: 9), at: Cursor(10))
            try $0.put(page(1 ... 1, in: "b"), in: "b", at: Cursor(10))
        }
        try disk.copy.write { try $0.put(channelPage([thread("a", lastAt: 1)]), in: "c1", after: nil, at: Cursor(8)) }
        #expect(disk.copy.thread("b") != nil)
        #expect(disk.copy.messages(in: "b").map(\.seq) == [1])
        #expect(disk.copy.threads(in: "c1")?.threads.map(\.id) == ["b", "a"])
    }

    @Test func aLastPageReadBeforeAThreadWasAddedDoesNotDeleteItEither() throws {
        let disk = try held()
        try disk.copy.write { try $0.put(channelPage([thread("a", lastAt: 5)]), in: "c1", after: nil, at: Cursor(2)) }
        try disk.copy.write { try $0.put(thread("old", lastAt: 1), at: Cursor(10)) }
        try disk.copy.write { try $0.put(channelPage([thread("a", lastAt: 5)]), in: "c1", after: nil, at: Cursor(8)) }
        #expect(disk.copy.thread("old") != nil)
    }

    @Test func aPageThatSaysThereIsMoreReadBeforeAThreadWasAddedDoesNotDeleteItEither() throws {
        let disk = try held()
        try disk.copy.write { try $0.put(channelPage([thread("a", lastAt: 1)], next: "p2"), in: "c1", after: nil, at: Cursor(2)) }
        try disk.copy.write { try $0.put(thread("b", lastAt: 9), at: Cursor(10)) }
        try disk.copy.write { try $0.put(channelPage([thread("a", lastAt: 1)], next: "p2"), in: "c1", after: nil, at: Cursor(8)) }
        #expect(disk.copy.thread("b") != nil)
    }

    @Test func aMeReadBeforeAChannelWasAddedDoesNotDeleteIt() throws {
        let disk = try held()
        try disk.copy.write { try $0.put(Channel(id: "c2", name: "c2", agentsPaused: false, unread: false), at: Cursor(10)) }
        try disk.copy.write { try $0.put(me(channels: ["c1"]), at: Cursor(8)) }
        #expect(disk.copy.channel("c2") != nil)
    }

    @Test func aThreadRemovedIsNotBroughtBackByAThreadReadBeforeItsRemoval() throws {
        let disk = try held()
        try disk.copy.write { try $0.put(channelPage([thread("a", lastAt: 2), thread("b", lastAt: 1)]), in: "c1", after: nil, at: Cursor(2)) }
        try disk.copy.write { try $0.removeThread("b", at: Cursor(10)) }
        try disk.copy.write { try $0.put(thread("b", lastAt: 1), at: Cursor(8)) }
        try disk.copy.write { try $0.put(channelPage([thread("a", lastAt: 2), thread("b", lastAt: 1)]), in: "c1", after: nil, at: Cursor(9)) }
        #expect(disk.copy.thread("b") == nil)
        #expect(disk.copy.threads(in: "c1")?.threads.map(\.id) == ["a"])
    }

    @Test func aThreadAddedAgainAfterItsRemovalIsHeld() throws {
        let disk = try held()
        try disk.copy.write { try $0.put(thread("b", lastAt: 1), at: Cursor(2)) }
        try disk.copy.write { try $0.removeThread("b", at: Cursor(10)) }
        try disk.copy.write { try $0.put(thread("b", lastAt: 1), at: Cursor(10)) }
        #expect(disk.copy.thread("b") == nil)
        try disk.copy.write { try $0.put(thread("b", lastAt: 1), at: Cursor(11)) }
        #expect(disk.copy.thread("b") != nil)
    }

    @Test func aThreadAListReadTookAwayIsNotBroughtBackByAnOlderRead() throws {
        let disk = try held()
        try disk.copy.write { try $0.put(channelPage([thread("a", lastAt: 2), thread("b", lastAt: 1)]), in: "c1", after: nil, at: Cursor(2)) }
        try disk.copy.write { try $0.put(channelPage([thread("a", lastAt: 2)]), in: "c1", after: nil, at: Cursor(10)) }
        try disk.copy.write { try $0.put(thread("b", lastAt: 1), at: Cursor(6)) }
        #expect(disk.copy.thread("b") == nil)
    }

    @Test func aChannelRemovedIsNotBroughtBackByAMeReadBeforeItsRemoval() throws {
        let disk = try held(["c1", "c2"])
        try disk.copy.write { try $0.removeChannel("c2", at: Cursor(10)) }
        try disk.copy.write { try $0.put(me(channels: ["c1", "c2"]), at: Cursor(8)) }
        try disk.copy.write { try $0.put(Channel(id: "c2", name: "c2", agentsPaused: false, unread: false), at: Cursor(9)) }
        #expect(disk.copy.channel("c2") == nil)
        try disk.copy.write { try $0.put(me(channels: ["c1", "c2"]), at: Cursor(12)) }
        #expect(disk.copy.channel("c2") != nil)
    }

    @Test func onlyTheNewestRemovalsAreRememberedAndWhatWasForgottenRefusesAnOlderReadOfWhatIsNotHeld() throws {
        let disk = try held()
        disk.copy.tombstoneLimit = 3
        try disk.copy.write { writer in
            for number in 0 ..< 6 { try writer.removeThread("gone-\(number)", at: Cursor(100 + number)) }
        }
        let remembered = try disk.copy.database.rows("SELECT COUNT(*) FROM gone WHERE kind = 'thread-gone'") { $0.int(0) }
        #expect(remembered == [3])
        try disk.copy.write { try $0.put(thread("gone-5"), at: Cursor(50)) }
        try disk.copy.write { try $0.put(thread("gone-0"), at: Cursor(50)) }
        try disk.copy.write { try $0.put(thread("elsewhere"), at: Cursor(101)) }
        #expect(disk.copy.thread("gone-5") == nil)
        #expect(disk.copy.thread("gone-0") == nil)
        #expect(disk.copy.thread("elsewhere") == nil)
        try disk.copy.write { try $0.put(thread("at-the-cut"), at: Cursor(102)) }
        #expect(disk.copy.thread("at-the-cut") != nil)
        try disk.copy.write { try $0.put(thread("gone-0"), at: Cursor(200)) }
        #expect(disk.copy.thread("gone-0") != nil)
    }

    @Test func resetsAreBoundedLikeRemovalsAndTheForgottenOnesStillRefuse() throws {
        let disk = try held()
        disk.copy.tombstoneLimit = 2
        try disk.copy.write { writer in
            for number in 0 ..< 5 { try writer.reset(.thread("r-\(number)", in: "c1"), at: Cursor(100 + number)) }
        }
        let remembered = try disk.copy.database.rows("SELECT COUNT(*) FROM gone WHERE kind = 'thread'") { $0.int(0) }
        #expect(remembered == [2])
        try disk.copy.write { try $0.put(thread("r-0"), at: Cursor(99)) }
        #expect(disk.copy.thread("r-0") == nil)
    }

    @Test func aMessagePageReadBeforeAThreadWasResetIsNotKeptAfterItIsHeldAgain() throws {
        let disk = try held()
        try disk.copy.write { try $0.put(channelPage([thread("t1", last: 3)]), in: "c1", after: nil, at: Cursor(2)) }
        try disk.copy.write { try $0.reset(.thread("t1", in: "c1"), at: Cursor(10)) }
        try disk.copy.write { try $0.put(thread("t1", last: 3), at: Cursor(10)) }
        try disk.copy.write { try $0.put(page(1 ... 3, in: "t1"), in: "t1", at: Cursor(8)) }
        #expect(disk.copy.held(in: "t1") == nil)
        try disk.copy.write { try $0.put(page(1 ... 3, in: "t1"), in: "t1", at: Cursor(10)) }
        #expect(disk.copy.held(in: "t1") != nil)
    }

    @Test func aMessagePageReadBeforeItsChannelOrEverythingWasResetIsNotKept() throws {
        let disk = try held()
        for scope in [LocalCopy.Scope.channel("c1"), .all] {
            try disk.copy.write { try $0.put(me(), at: Cursor(1)) }
            try disk.copy.write { try $0.put(channelPage([thread("t1", last: 3)]), in: "c1", after: nil, at: Cursor(2)) }
            try disk.copy.write { try $0.reset(scope, at: Cursor(10)) }
            try disk.copy.write { try $0.put(me(), at: Cursor(10)) }
            try disk.copy.write { try $0.put(thread("t1", last: 3), at: Cursor(10)) }
            try disk.copy.write { try $0.put(page(1 ... 3, in: "t1"), in: "t1", at: Cursor(8)) }
            #expect(disk.copy.held(in: "t1") == nil, "\(scope)")
            try disk.copy.write { try $0.reset(.all, at: Cursor(10)) }
        }
    }

    @Test func aMessagePageReadBeforeItsThreadWasRemovedIsNotKept() throws {
        let disk = try held()
        try disk.copy.write { try $0.put(thread("t1", last: 3), at: Cursor(2)) }
        try disk.copy.write { try $0.removeThread("t1", at: Cursor(10)) }
        try disk.copy.write { try $0.put(thread("t1", last: 3), at: Cursor(11)) }
        try disk.copy.write { try $0.put(page(1 ... 3, in: "t1"), in: "t1", at: Cursor(9)) }
        #expect(disk.copy.held(in: "t1") == nil)
    }

    @Test func aChannelReadIsRememberedSoAnOlderPageOfAThreadReadAfterItIsRead() throws {
        let disk = try held()
        try disk.copy.write { try $0.put(channelPage([thread("t1", last: 3, read: 3)]), in: "c1", after: nil, at: Cursor(2)) }
        try disk.copy.write { try $0.readChannel("c1", at: Cursor(10)) }
        try disk.copy.write { try $0.put(channelPage([thread("t1", last: 4, lastAt: 1, read: 3)]), in: "c1", after: nil, at: Cursor(8)) }
        #expect(disk.copy.thread("t1")?.value.lastReadSeq == 4)
        #expect(disk.copy.thread("t1")?.value.isUnread == false)
    }

    @Test func aChannelReadIsRememberedForAThreadNotHeldAtTheTime() throws {
        let disk = try held()
        try disk.copy.write { try $0.readChannel("c1", at: Cursor(10)) }
        try disk.copy.write { try $0.put(channelPage([thread("t1", last: 4, read: 2)]), in: "c1", after: nil, at: Cursor(8)) }
        #expect(disk.copy.thread("t1")?.value.lastReadSeq == 4)
    }

    @Test func aMessageThatCameBeforeAChannelReadThatWasHeardOfLateIsRead() throws {
        let disk = try held()
        try disk.copy.write { try $0.put(channelPage([thread("t1", last: 3, read: 3)]), in: "c1", after: nil, at: Cursor(2)) }
        try disk.copy.write { try $0.put(page(1 ... 3, in: "t1"), in: "t1", at: Cursor(2)) }
        try disk.copy.write { try $0.readChannel("c1", at: Cursor(10)) }
        try disk.copy.write { try $0.put(page(1 ... 4, in: "t1"), in: "t1", at: Cursor(8)) }
        try disk.copy.write { try $0.messageAdded(message(5, by: bob), in: "c1", at: Cursor(12)) }
        #expect(disk.copy.thread("t1")?.value.lastReadSeq == 4)
        #expect(disk.copy.thread("t1")?.value.last.seq == 5)
    }

    @Test func theUnreadOfAChannelHasACursorOfItsOwnSoASharedChangeDoesNotKeepItStuck() throws {
        let disk = Disk()
        try disk.copy.write { try $0.put(Me(person: .init(id: ada, name: "Ada"), server: .init(id: "s"), channels: [Channel(id: "c1", name: "c1", agentsPaused: false, unread: true)], inboxOpen: 0), at: Cursor(1)) }
        try disk.copy.write { try $0.putShared(Channel(id: "c1", name: "renamed", agentsPaused: false, unread: false), at: Cursor(12)) }
        try disk.copy.write { try $0.readChannel("c1", at: Cursor(10)) }
        #expect(disk.copy.channel("c1")?.value.unread == false)
        #expect(disk.copy.channel("c1")?.value.name == "renamed")
    }

    @Test func aReadOlderThanTheChannelsReadDoesNotMakeItUnreadAgain() throws {
        let disk = Disk()
        try disk.copy.write { try $0.put(Me(person: .init(id: ada, name: "Ada"), server: .init(id: "s"), channels: [Channel(id: "c1", name: "c1", agentsPaused: false, unread: true)], inboxOpen: 0), at: Cursor(1)) }
        try disk.copy.write { try $0.readChannel("c1", at: Cursor(10)) }
        try disk.copy.write { try $0.put(Channel(id: "c1", name: "c1", agentsPaused: false, unread: true), at: Cursor(8)) }
        #expect(disk.copy.channel("c1")?.value.unread == false)
    }

    @Test func aThreadFirstMetInASharedAddByAnotherIsUnreadAndOneTheCallerStartedIsRead() throws {
        let disk = try held()
        try disk.copy.write { try $0.putShared(thread("n", last: 1, by: bob), at: Cursor(3), as: .added) }
        #expect(disk.copy.thread("n")?.value.isUnread == true)
        #expect(disk.copy.thread("n")?.value.lastReadSeq == 0)
        try disk.copy.write { try $0.putShared(thread("mine", last: 1, by: ada), at: Cursor(4), as: .added) }
        #expect(disk.copy.thread("mine")?.value.isUnread == false)
    }

    @Test func aMessageFromAnotherLeavesTheReadMarkAndMakesTheThreadUnreadWhetherOrNotItsMarkIsKnown() throws {
        let disk = try held()
        try disk.copy.write { try $0.putShared(thread("t1", last: 3, by: bob), at: Cursor(2), as: .added) }
        try disk.copy.write { try $0.put(thread("t1", last: 3, read: 3, by: bob), at: Cursor(3)) }
        #expect(disk.copy.readIsKnown(thread: "t1"))
        try disk.copy.write { try $0.messageAdded(message(4, in: "t1", by: bob), in: "c1", at: Cursor(4)) }
        #expect(disk.copy.thread("t1")?.value.isUnread == true)
        #expect(disk.copy.thread("t1")?.value.lastReadSeq == 3)
        try disk.copy.write { try $0.putShared(thread("u", last: 2, by: bob), at: Cursor(5), as: .added) }
        #expect(!disk.copy.readIsKnown(thread: "u"))
        try disk.copy.write { try $0.messageAdded(message(3, in: "u", by: bob), in: "c1", at: Cursor(6)) }
        #expect(disk.copy.thread("u")?.value.isUnread == true)
        try disk.copy.write { try $0.messageAdded(message(4, in: "u", by: ada), in: "c1", at: Cursor(7)) }
        #expect(disk.copy.thread("u")?.value.isUnread == false)
    }

    @Test func aPersonalReadFillsWhatASharedChangeLeftUnknown() throws {
        let disk = try held()
        try disk.copy.write { try $0.putShared(thread("t9", last: 5, by: bob), at: Cursor(3), as: .added) }
        #expect(!disk.copy.readIsKnown(thread: "t9"))
        try disk.copy.write { try $0.put(thread("t9", last: 6, read: 2, by: bob), at: Cursor(5)) }
        #expect(disk.copy.readIsKnown(thread: "t9"))
        #expect(disk.copy.thread("t9")?.value.lastReadSeq == 2)
    }

    @Test func aResetRefusesWhatWasReadBeforeItAndTakesWhatWasReadAtIt() throws {
        let disk = try held(["c1", "c2"])
        try disk.copy.write { try $0.put(channelPage([thread("a")]), in: "c1", after: nil, at: Cursor(2)) }
        try disk.copy.write { try $0.reset(.channel("c1"), at: Cursor(20)) }
        try disk.copy.write { try $0.put(thread("a"), at: Cursor(19)) }
        try disk.copy.write { try $0.put(channelPage([thread("a")]), in: "c1", after: nil, at: Cursor(19)) }
        #expect(disk.copy.thread("a") == nil)
        try disk.copy.write { try $0.put(channelPage([thread("a")]), in: "c1", after: nil, at: Cursor(20)) }
        #expect(disk.copy.thread("a") != nil)
        try disk.copy.write { try $0.put(channelPage([thread("x", in: "c2")]), in: "c2", after: nil, at: Cursor(5)) }
        #expect(disk.copy.thread("x") != nil)
    }

    @Test func aResetOfAThreadRefusesAnOlderReadOfItAndOneOfEverythingRefusesAnyOlderRead() throws {
        let disk = try held()
        try disk.copy.write { try $0.put(channelPage([thread("a")]), in: "c1", after: nil, at: Cursor(2)) }
        try disk.copy.write { try $0.reset(.thread("a", in: "c1"), at: Cursor(20)) }
        try disk.copy.write { try $0.put(thread("a"), at: Cursor(19)) }
        #expect(disk.copy.thread("a") == nil)
        try disk.copy.write { try $0.put(thread("a"), at: Cursor(20)) }
        #expect(disk.copy.thread("a") != nil)
        try disk.copy.write { try $0.reset(.all, at: Cursor(30)) }
        try disk.copy.write { try $0.put(me(), at: Cursor(25)) }
        #expect(disk.copy.me() == nil)
        try disk.copy.write { try $0.put(me(), at: Cursor(30)) }
        #expect(disk.copy.me()?.cursor == Cursor(30))
    }

    @Test func aResetOfEverythingLeavesNoPersonWithAnEmptySidebarAndNoCursor() throws {
        let disk = try held()
        try disk.copy.write { try $0.reset(.all, at: Cursor(9)) }
        #expect(disk.copy.me() == nil)
        #expect(disk.copy.earliestCursor() == nil)
    }

    @Test func aMemberListReadBeforeAMemberLeftDoesNotBringThemBack() throws {
        let disk = try held()
        try disk.copy.write { try $0.put(MemberList(members: [member(bob, left: false)]), in: "c1", at: Cursor(5)) }
        try disk.copy.write { try $0.put(member(bob, left: true), at: Cursor(10)) }
        try disk.copy.write { try $0.put(MemberList(members: [member(bob, left: false)]), in: "c1", at: Cursor(8)) }
        #expect(disk.copy.members(of: "c1")?.value.first?.left == true)
    }

    @Test func aMemberListReadBeforeAMemberJoinedKeepsThemAndAMemberEventRaisesTheListsCursor() throws {
        let disk = try held()
        try disk.copy.write { try $0.put(MemberList(members: [member(ada, left: false)]), in: "c1", at: Cursor(5)) }
        try disk.copy.write { try $0.put(member(bob, left: false), at: Cursor(10)) }
        try disk.copy.write { try $0.put(MemberList(members: [member(ada, left: false)]), in: "c1", at: Cursor(8)) }
        #expect(disk.copy.members(of: "c1")?.value.map(\.id) == [ada, bob])
        #expect(disk.copy.members(of: "c1")?.cursor == Cursor(10))
    }

    @Test func aThreadReadBeforeAMessageArrivedDoesNotTakeItsLineBack() throws {
        let disk = try held()
        try disk.copy.write {
            try $0.put(channelPage([thread("t1", last: 3, lastAt: 3)]), in: "c1", after: nil, at: Cursor(2))
            try $0.put(page(1 ... 3), in: "t1", at: Cursor(2))
        }
        try disk.copy.write { try $0.messageAdded(message(4, by: bob), in: "c1", at: Cursor(10)) }
        try disk.copy.write { try $0.put(channelPage([thread("t1", last: 3, lastAt: 3, title: "Renamed")]), in: "c1", after: nil, at: Cursor(8)) }
        let row = try #require(disk.copy.thread("t1")?.value)
        #expect(row.last.seq == 4)
        #expect(row.last.author == bob)
        #expect(row.title == "Renamed")
    }

    @Test func aThreadReadAfterAMessageGivesItsNewerLine() throws {
        let disk = try held()
        try disk.copy.write { try $0.put(channelPage([thread("t1", last: 3, lastAt: 3)]), in: "c1", after: nil, at: Cursor(2)) }
        try disk.copy.write { try $0.put(channelPage([thread("t1", last: 5, lastAt: 5)]), in: "c1", after: nil, at: Cursor(8)) }
        #expect(disk.copy.thread("t1")?.value.last.seq == 5)
    }

    @Test func aChannelReadDoesNotMarkAMessageThatArrivedAfterIt() throws {
        let disk = try held()
        try disk.copy.write {
            try $0.put(channelPage([thread("t1", last: 3, lastAt: 3, read: 3)]), in: "c1", after: nil, at: Cursor(5))
            try $0.put(page(1 ... 3), in: "t1", at: Cursor(5))
        }
        try disk.copy.write { try $0.messageAdded(message(4, by: bob), in: "c1", at: Cursor(12)) }
        try disk.copy.write { try $0.readChannel("c1", at: Cursor(10)) }
        #expect(disk.copy.thread("t1")?.value.lastReadSeq == 3)
        #expect(disk.copy.thread("t1")?.value.isUnread == true)
    }

    @Test func aChangeSentToEveryoneKeepsTheUnreadAndTheReadMarkHeld() throws {
        let disk = Disk()
        try disk.copy.write {
            try $0.put(Me(person: .init(id: ada, name: "Ada"), server: .init(id: "s"), channels: [Channel(id: "c1", name: "c1", agentsPaused: false, unread: true)], inboxOpen: 0), at: Cursor(1))
            try $0.put(channelPage([thread("t1", last: 3, read: 2, by: bob)]), in: "c1", after: nil, at: Cursor(2))
        }
        try disk.copy.write {
            try $0.putShared(Channel(id: "c1", name: "renamed", agentsPaused: true, unread: false), at: Cursor(5))
            try $0.putShared(thread("t1", last: 3, read: 0, title: "Renamed", by: bob), at: Cursor(5), as: .added)
        }
        let channel = try #require(disk.copy.channel("c1")?.value)
        #expect(channel.name == "renamed")
        #expect(channel.agentsPaused)
        #expect(channel.unread == true)
        let row = try #require(disk.copy.thread("t1")?.value)
        #expect(row.title == "Renamed")
        #expect(row.lastReadSeq == 2)
    }

    @Test func aMessageHeardOfAThreadNotHeldIsLaidOnTheRowAnOlderReadBrings() throws {
        let disk = try held()
        try disk.copy.write { try $0.messageAdded(message(5, in: "t1", by: bob), in: "c1", at: Cursor(12)) }
        try disk.copy.write { try $0.put(channelPage([thread("t1", last: 4, lastAt: 4, activity: 8)]), in: "c1", after: nil, at: Cursor(10)) }
        #expect(disk.copy.threads(in: "c1")?.threads.map(\.id) == ["t1"])
        let row = try #require(disk.copy.thread("t1")?.value)
        #expect(row.last.seq == 5)
        #expect(row.activity == 12)
        #expect(row.isUnread)
    }

    @Test func aMessageTheCallerWroteHeardOfAThreadNotHeldReadsItWhenTheRowComes() throws {
        let disk = try held()
        try disk.copy.write { try $0.messageAdded(message(5, in: "t1", by: ada), in: "c1", at: Cursor(12)) }
        try disk.copy.write { try $0.putShared(thread("t1", last: 4), at: Cursor(10), as: .added) }
        #expect(disk.copy.thread("t1")?.value.last.seq == 5)
        #expect(disk.copy.thread("t1")?.value.isUnread == false)
    }

    @Test func aReadHeardOfAThreadNotHeldIsLaidOnTheRowAnOlderReadBrings() throws {
        let disk = try held()
        try disk.copy.write { try $0.readThread("t9", through: 4, at: Cursor(10)) }
        try disk.copy.write { try $0.put(thread("t9", last: 4, read: 1, by: bob), at: Cursor(8)) }
        #expect(disk.copy.thread("t9")?.value.lastReadSeq == 4)
    }

    @Test func whatWasHeardOfThreadsNotHeldIsBoundedAndWhatWasDroppedRefusesAnOlderObject() throws {
        let disk = try held()
        disk.copy.tombstoneLimit = 2
        try disk.copy.write { writer in
            for number in 0 ..< 4 { try writer.messageAdded(message(1, in: "h\(number)", by: bob), in: "c1", at: Cursor(10 + number)) }
        }
        let remembered = try disk.copy.database.rows("SELECT COUNT(*) FROM heard") { $0.int(0) }
        #expect(remembered == [2])
        try disk.copy.write { try $0.put(thread("h0", last: 1, by: bob), at: Cursor(9)) }
        #expect(disk.copy.thread("h0") == nil)
        try disk.copy.write { try $0.put(thread("h0", last: 1, by: bob), at: Cursor(11)) }
        #expect(disk.copy.thread("h0") != nil)
    }

    @Test func aNewMessageRaisesTheActivityOfItsThreadToTheEventAndNeverLowersItAndAReadDoesNot() throws {
        let disk = try held()
        try disk.copy.write { try $0.put(channelPage([thread("a", last: 1, lastAt: 5, activity: 10), thread("b", last: 1, lastAt: 1, activity: 5)]), in: "c1", after: nil, at: Cursor(10)) }
        try disk.copy.write { try $0.messageAdded(message(2, in: "b", by: bob), in: "c1", at: Cursor(11)) }
        #expect(disk.copy.threads(in: "c1")?.threads.map(\.id) == ["b", "a"])
        #expect(disk.copy.thread("b")?.value.activity == 11)
        try disk.copy.write { try $0.messageAdded(message(2, in: "a", by: bob), in: "c1", at: Cursor(9)) }
        #expect(disk.copy.thread("a")?.value.activity == 10)
        try disk.copy.write { try $0.put(MessagePage(messages: [message(3, in: "a", by: bob), message(2, in: "a", by: bob)]), in: "a", at: Cursor(40)) }
        #expect(disk.copy.thread("a")?.value.activity == 10)
        try disk.copy.write { try $0.messageChanged(message(3, in: "b", by: bob, text: "changed"), in: "c1", at: Cursor(20)) }
        #expect(disk.copy.thread("b")?.value.activity == 11)
    }

    @Test func aPageWhoseThreadsWereAllRefusedTakesNothingAwayFromBelowIt() throws {
        let disk = try held()
        try disk.copy.write { try $0.put(channelPage([thread("a", lastAt: 1, activity: 10), thread("z", lastAt: 1, activity: 5)]), in: "c1", after: nil, at: Cursor(2)) }
        try disk.copy.write { try $0.removeThread("b", at: Cursor(20)) }
        try disk.copy.write { try $0.put(channelPage([thread("b", lastAt: 1, activity: 30)], next: "p2"), in: "c1", after: nil, at: Cursor(15)) }
        #expect(disk.copy.thread("a") != nil)
        #expect(disk.copy.thread("z") != nil)
    }

    /// A read made while the stream is replayed holds every event at or below its `Seq`: the event
    /// whose id equals it is behind it too, so at a tie the read wins.
    @Test func aMessageToldBeforeTheReadOfAChannelThatCameBeforeTheChannelDoesNotTurnItUnread() throws {
        let disk = Disk()
        try disk.copy.write { try $0.readChannel("c1", at: Cursor(10)) }
        try disk.copy.write { try $0.put(Me(person: .init(id: ada, name: "Ada"), server: .init(id: "s"), channels: [Channel(id: "c1", name: "c1", agentsPaused: false, unread: true)], inboxOpen: 0), at: Cursor(5)) }
        #expect(disk.copy.channel("c1")?.value.unread == false, "read at 10, told unread at 5")
        try disk.copy.write { try $0.messageAdded(ChannelMessage(id: "t1.1", threadID: "t1", seq: 1, author: bob, at: at(1), kind: .known(.text), text: "old"), in: "c1", at: Cursor(7)) }
        #expect(disk.copy.channel("c1")?.value.unread == false, "told at 7, read at 10")
        try disk.copy.write { try $0.messageAdded(ChannelMessage(id: "t1.2", threadID: "t1", seq: 2, author: bob, at: at(2), kind: .known(.text), text: "new"), in: "c1", at: Cursor(11)) }
        #expect(disk.copy.channel("c1")?.value.unread == true)
    }

    @Test func aReadWinsTheTieWithAnEventAtItsCursorForTheFieldsAndTheLineOfAThread() throws {
        let disk = try held()
        try disk.copy.write { try $0.put(channelPage([thread("t1", last: 4, lastAt: 4, title: "New")]), in: "c1", after: nil, at: Cursor(10)) }
        try disk.copy.write { try $0.putShared(thread("t1", last: 3, lastAt: 3, title: "Old"), at: Cursor(10), as: .added) }
        let row = try #require(disk.copy.thread("t1")?.value)
        #expect(row.title == "New")
        #expect(row.last.seq == 4)
        try disk.copy.write { try $0.messageAdded(ChannelMessage(id: "t1.4", threadID: "t1", seq: 4, author: bob, at: at(4), kind: .known(.text), text: "older words"), in: "c1", at: Cursor(10)) }
        #expect(disk.copy.thread("t1")?.value.last.text == "line 4")
        let said = thread("t1", last: 4, lastAt: 4)
        let other = ChannelThread(
            id: said.id, channelID: said.channelID, title: said.title, visibility: said.visibility, owner: said.owner, participants: said.participants,
            last: .init(seq: 4, author: bob, text: "the event's words", at: at(4)), lastReadSeq: 0, computer: said.computer, createdAt: said.createdAt
        )
        try disk.copy.write { try $0.putShared(other, at: Cursor(10), as: .added) }
        #expect(disk.copy.thread("t1")?.value.last.text == "line 4")
    }

    @Test func aReadWinsTheTieWithAnEventAtItsCursorForTheChannelsUnreadAndItsRead() throws {
        let disk = Disk()
        try disk.copy.write { try $0.put(Me(person: .init(id: ada, name: "Ada"), server: .init(id: "s"), channels: [Channel(id: "c1", name: "c1", agentsPaused: false, unread: true)], inboxOpen: 0), at: Cursor(10)) }
        try disk.copy.write { try $0.put(channelPage([thread("t1", last: 4, lastAt: 4, read: 2)]), in: "c1", after: nil, at: Cursor(10)) }
        try disk.copy.write { try $0.readChannel("c1", at: Cursor(10)) }
        #expect(disk.copy.channel("c1")?.value.unread == true)
        try disk.copy.write { try $0.put(Channel(id: "c1", name: "c1", agentsPaused: false, unread: false), at: Cursor(10)) }
        #expect(disk.copy.channel("c1")?.value.unread == true)
        #expect(disk.copy.thread("t1")?.value.lastReadSeq == 2)
        try disk.copy.write { try $0.readChannel("c1", at: Cursor(11)) }
        #expect(disk.copy.channel("c1")?.value.unread == false)
        #expect(disk.copy.thread("t1")?.value.lastReadSeq == 4)
    }

    @Test func aReadWinsTheTieWithAnEventAtItsCursorForMembersAndMessages() throws {
        let disk = try held()
        try disk.copy.write { try $0.put(MemberList(members: [member(bob, left: true)]), in: "c1", at: Cursor(10)) }
        try disk.copy.write { try $0.put(member(bob, left: false), at: Cursor(10)) }
        #expect(disk.copy.members(of: "c1")?.value.first?.left == true)
        try disk.copy.write { try $0.put(channelPage([thread("t1", last: 4)]), in: "c1", after: nil, at: Cursor(10)) }
        try disk.copy.write { try $0.put(MessagePage(messages: [message(4, text: "read")]), in: "t1", at: Cursor(10)) }
        try disk.copy.write { try $0.put(MessagePage(messages: [message(4, text: "event")]), in: "t1", at: Cursor(10)) }
        #expect(disk.copy.messages(in: "t1").first?.text == "read")
    }

    @Test func aReadWinsTheTieWithAnEventAtItsCursorForWhoIsInAList() throws {
        let disk = try held()
        try disk.copy.write { try $0.put(thread("gone", lastAt: 1), at: Cursor(10)) }
        try disk.copy.write { try $0.put(channelPage([thread("a", lastAt: 2)]), in: "c1", after: nil, at: Cursor(10)) }
        #expect(disk.copy.thread("gone") == nil)
        #expect(disk.copy.thread("a") != nil)
    }

    @Test func aPageWhoseThreadsWereAllRefusedKeepsTheFloorOfTheList() throws {
        let disk = try held()
        try disk.copy.write { try $0.put(channelPage([thread("a", lastAt: 9), thread("b", lastAt: 8)], next: "p2"), in: "c1", after: nil, at: Cursor(2)) }
        try disk.copy.write { try $0.put(thread("z", lastAt: 1), at: Cursor(2)) }
        try disk.copy.write { try $0.removeThread("a", at: Cursor(5)) }
        try disk.copy.write { try $0.removeThread("b", at: Cursor(5)) }
        try disk.copy.write { try $0.put(channelPage([thread("a", lastAt: 9), thread("b", lastAt: 8)], next: "p2"), in: "c1", after: nil, at: Cursor(3)) }
        #expect(disk.copy.threads(in: "c1")?.threads.map(\.id) == [])
    }

    @Test func theEarliestCursorReadsALastResetOfAChannelAsTheLaterOfItAndTheRow() throws {
        let disk = Disk()
        try disk.copy.write { try $0.put(Channel(id: "c1", name: "c1", agentsPaused: false, unread: false), at: Cursor(5)) }
        #expect(disk.copy.earliestCursor() == Cursor(5))
        try disk.copy.write { try $0.reset(.channel("c1"), at: Cursor(10)) }
        #expect(disk.copy.earliestCursor() == Cursor(10))
        #expect(disk.copy.channel("c1")?.cursor == Cursor(5))
    }

    @Test func aReadAtTheCutOfWhatWasForgottenIsTakenAndOneBelowItIsNot() throws {
        let disk = try held()
        disk.copy.tombstoneLimit = 1
        try disk.copy.write { try $0.removeThread("x", at: Cursor(5)) }
        try disk.copy.write { try $0.removeThread("y", at: Cursor(6)) }
        try disk.copy.write { try $0.put(thread("below"), at: Cursor(4)) }
        try disk.copy.write { try $0.put(thread("at-the-cut"), at: Cursor(5)) }
        #expect(disk.copy.thread("below") == nil)
        #expect(disk.copy.thread("at-the-cut") != nil)
    }

    @Test func aChannelReadHeardWhileTheChannelWasNotHeldIsLaidOnWhatComesAfterIt() throws {
        let disk = Disk()
        try disk.copy.write { try $0.readChannel("c1", at: Cursor(10)) }
        try disk.copy.write { try $0.put(Channel(id: "c1", name: "c1", agentsPaused: false, unread: true), at: Cursor(8)) }
        try disk.copy.write { try $0.put(thread("t1", last: 4, read: 1, by: bob), at: Cursor(8)) }
        #expect(disk.copy.channel("c1")?.value.unread == false)
        #expect(disk.copy.thread("t1")?.value.isUnread == false)
    }
}
#endif
