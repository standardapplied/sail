#if HAS_SQLITE
import Foundation
import SailAPI
@testable import SailLocalCopy
import Testing

@MainActor
@Suite struct HeldThreadsTests {
    private func held(_ channels: [String] = ["c1"]) throws -> Disk {
        let disk = Disk()
        try disk.copy.write { try $0.put(me(channels: channels), at: Cursor(1)) }
        return disk
    }

    private func ids(_ disk: Disk, _ channel: String = "c1") -> [String] {
        disk.copy.threads(in: channel)?.threads.map(\.id) ?? []
    }

    @Test func aPageOfThreadsIsListedNewestActivityFirstAndTiesGoByIdDescending() throws {
        let disk = try held()
        let page = channelPage([thread("a", lastAt: 5), thread("b", lastAt: 9), thread("c", lastAt: 9), thread("d", lastAt: 1)])
        try disk.copy.write { try $0.put(page, in: "c1", after: nil, at: Cursor(4)) }
        #expect(ids(disk) == ["c", "b", "a", "d"])
        #expect(disk.copy.threads(in: "c1")?.cursor == Cursor(4))
        #expect(disk.copy.threads(in: "c1")?.next == nil)
    }

    @Test func aThreadReadAgainReplacesItAndTheListFollowsItsNewestMessage() throws {
        let disk = try held()
        try disk.copy.write { try $0.put(channelPage([thread("a", lastAt: 5), thread("b", lastAt: 9)]), in: "c1", after: nil, at: Cursor(4)) }
        try disk.copy.write { try $0.put(thread("a", last: 2, lastAt: 20, title: "Renamed"), at: Cursor(6)) }
        #expect(ids(disk) == ["a", "b"])
        #expect(disk.copy.thread("a")?.value.title == "Renamed")
        try disk.copy.write { try $0.put(thread("a", last: 1, lastAt: 1, title: "Old"), at: Cursor(5)) }
        #expect(disk.copy.thread("a")?.value.title == "Renamed")
    }

    @Test func theNewestPageIsTheTruthOfTheTopOfTheListSoAThreadItLacksIsGone() throws {
        let disk = try held()
        try disk.copy.write {
            try $0.put(channelPage([thread("a", last: 2, lastAt: 9), thread("b", lastAt: 8), thread("c", lastAt: 7)]), in: "c1", after: nil, at: Cursor(2))
            try $0.put(page(1 ... 2, in: "a"), in: "a", at: Cursor(2))
        }
        try disk.copy.write { try $0.put(channelPage([thread("a", last: 2, lastAt: 9), thread("c", lastAt: 7)]), in: "c1", after: nil, at: Cursor(3)) }
        #expect(ids(disk) == ["a", "c"])
        #expect(disk.copy.thread("b") == nil)
        #expect(disk.copy.messages(in: "a").map(\.seq) == [1, 2])
    }

    @Test func aNewestPageThatEndsTheListTakesEveryThreadItLacksEvenBelowIt() throws {
        let disk = try held()
        try disk.copy.write { try $0.put(channelPage([thread("a", lastAt: 9), thread("z", lastAt: 1)]), in: "c1", after: nil, at: Cursor(2)) }
        try disk.copy.write { try $0.put(channelPage([thread("a", lastAt: 9)]), in: "c1", after: nil, at: Cursor(3)) }
        #expect(disk.copy.thread("z") == nil)
        #expect(ids(disk) == ["a"])
    }

    @Test func aThreadBelowTheNewestPagesLastIsKeptButNotListedUntilItsPageIsRead() throws {
        let disk = try held()
        try disk.copy.write { try $0.put(channelPage([thread("a", lastAt: 9), thread("b", lastAt: 8)], next: "p2"), in: "c1", after: nil, at: Cursor(2)) }
        try disk.copy.write { try $0.put(thread("z", lastAt: 1), at: Cursor(2)) }
        #expect(ids(disk) == ["a", "b"])
        #expect(disk.copy.thread("z") != nil)
        try disk.copy.write { try $0.put(channelPage([thread("z", lastAt: 1)]), in: "c1", after: "p2", at: Cursor(3)) }
        #expect(ids(disk) == ["a", "b", "z"])
        #expect(disk.copy.threads(in: "c1")?.next == nil)
    }

    @Test func aNewestPageThatSaysThereIsMoreKeepsTheTokenForTheNextAndTheNextMovesIt() throws {
        let disk = try held()
        try disk.copy.write { try $0.put(channelPage([thread("a", lastAt: 9)], next: "p2"), in: "c1", after: nil, at: Cursor(2)) }
        #expect(disk.copy.threads(in: "c1")?.next == "p2")
        try disk.copy.write { try $0.put(channelPage([thread("b", lastAt: 5)], next: "p3"), in: "c1", after: "p2", at: Cursor(3)) }
        #expect(disk.copy.threads(in: "c1")?.next == "p3")
        #expect(disk.copy.threads(in: "c1")?.cursor == Cursor(2))
    }

    @Test func aLaterPageThatIsNotTheOneAskedForIsNotKept() throws {
        let disk = try held()
        try disk.copy.write { try $0.put(channelPage([thread("a", lastAt: 9)], next: "p2"), in: "c1", after: nil, at: Cursor(2)) }
        let kept = try disk.copy.write { try $0.put(channelPage([thread("b", lastAt: 5)]), in: "c1", after: "p9", at: Cursor(3)) }
        #expect(!kept)
        #expect(ids(disk) == ["a"])
    }

    @Test func aPageOfAChannelNotHeldIsNotKeptAndOnlyItsOwnThreadsAreTaken() throws {
        let disk = try held(["c1", "c2"])
        #expect(try disk.copy.write { try $0.put(channelPage([thread("a")]), in: "nowhere", after: nil, at: Cursor(2)) } == false)
        try disk.copy.write { try $0.put(channelPage([thread("a"), thread("b", in: "c2")]), in: "c1", after: nil, at: Cursor(2)) }
        #expect(ids(disk) == ["a"])
        #expect(disk.copy.thread("b") == nil)
    }

    @Test func aListThatWasReadAndIsEmptyIsHeldAndOneNeverReadIsNot() throws {
        let disk = try held(["c1", "c2"])
        try disk.copy.write { try $0.put(channelPage([]), in: "c1", after: nil, at: Cursor(2)) }
        #expect(disk.copy.threads(in: "c1")?.threads.isEmpty == true)
        #expect(disk.copy.threads(in: "c2") == nil)
    }

    @Test func aThreadRemovedTakesItsMessagesAndLeavesTheOthers() throws {
        let disk = try held()
        try disk.copy.write {
            try $0.put(channelPage([thread("a", lastAt: 9), thread("b", lastAt: 8)]), in: "c1", after: nil, at: Cursor(2))
            try $0.put(page(1 ... 2, in: "a"), in: "a", at: Cursor(2))
            try $0.put(page(1 ... 2, in: "b"), in: "b", at: Cursor(2))
            try $0.removeThread("a", at: Cursor(50))
        }
        #expect(ids(disk) == ["b"])
        #expect(disk.copy.messages(in: "a").isEmpty)
        #expect(disk.copy.messages(in: "b").map(\.seq) == [1, 2])
    }

    @Test func aResetOfAThreadNotHeldMakesItsChannelsListUnknownAndNoOtherChannelsFor() throws {
        let disk = try held(["c1", "c2"])
        try disk.copy.write {
            try $0.put(channelPage([]), in: "c1", after: nil, at: Cursor(2))
            try $0.put(channelPage([]), in: "c2", after: nil, at: Cursor(2))
            try $0.reset(.thread("nobody", in: "c1"), at: Cursor(5))
        }
        #expect(disk.copy.threads(in: "c1") == nil)
        #expect(disk.copy.threads(in: "c2") != nil)
    }

    @Test func aResetOfAChannelDropsItsThreadsMembersAndMessagesButNotTheChannelOrTheOthers() throws {
        let disk = try held(["c1", "c2"])
        try disk.copy.write {
            try $0.put(channelPage([thread("a")]), in: "c1", after: nil, at: Cursor(2))
            try $0.put(channelPage([thread("b", in: "c2")]), in: "c2", after: nil, at: Cursor(2))
            try $0.put(page(1 ... 2, in: "a"), in: "a", at: Cursor(2))
            try $0.put(MemberList(members: [Member(channelID: "c1", kind: .known(.person), id: ada, name: "Ada", left: false)]), in: "c1", at: Cursor(2))
            try $0.reset(.channel("c1"), at: Cursor(50))
        }
        #expect(disk.copy.channel("c1") != nil)
        #expect(disk.copy.threads(in: "c1") == nil)
        #expect(disk.copy.members(of: "c1") == nil)
        let members = try disk.copy.database.rows("SELECT COUNT(*) FROM members") { $0.int(0) }
        #expect(members == [0])
        #expect(disk.copy.messages(in: "a").isEmpty)
        #expect(ids(disk, "c2") == ["b"])
    }

    @Test func aResetOfAThreadDropsItAndItsMessagesAndMakesItsChannelsListUnknownButKeepsTheOtherThread() throws {
        let disk = try held()
        try disk.copy.write {
            try $0.put(channelPage([thread("a", lastAt: 2), thread("b", lastAt: 1)]), in: "c1", after: nil, at: Cursor(2))
            try $0.put(page(1 ... 2, in: "a"), in: "a", at: Cursor(2))
            try $0.put(page(1 ... 2, in: "b"), in: "b", at: Cursor(2))
            try $0.reset(.thread("a", in: "c1"), at: Cursor(50))
        }
        #expect(disk.copy.threads(in: "c1") == nil)
        #expect(disk.copy.thread("b") != nil)
        #expect(disk.copy.messages(in: "a").isEmpty)
        #expect(disk.copy.messages(in: "b").map(\.seq) == [1, 2])
    }

    @Test func aResetOfEverythingDropsWhatWasReadButKeepsWhoIsSignedInAndWhatIsUnsent() throws {
        let disk = try held()
        try disk.copy.write {
            try $0.put(channelPage([thread("a")]), in: "c1", after: nil, at: Cursor(2))
            try $0.put(page(1 ... 2, in: "a"), in: "a", at: Cursor(2))
            try $0.send("unsent", in: "a", clientID: ClientID(rawValue: "u"), delivery: .afterThisStep, at: at(3))
            try $0.reset(.all, at: Cursor(50))
        }
        #expect(disk.copy.channel("c1") == nil)
        #expect(disk.copy.thread("a") == nil)
        #expect(disk.copy.messages(in: "a").isEmpty)
        #expect(disk.copy.pending(in: "a").map(\.text) == ["unsent"])
        try disk.copy.write { try $0.put(me(), at: Cursor(60)) }
        #expect(disk.copy.channel("c1") != nil)
    }

    @Test func threadsAreOrderedByActivityWhateverTheirLastMessagesSay() throws {
        let disk = try held()
        let page = channelPage([thread("a", lastAt: 9, activity: 10), thread("b", lastAt: 1, activity: 30), thread("c", lastAt: 5, activity: 20)])
        try disk.copy.write { try $0.put(page, in: "c1", after: nil, at: Cursor(4)) }
        #expect(ids(disk) == ["b", "c", "a"])
    }

    @Test func threadsWithNoActivityAreOrderedByTheirLastMessageThenIdAndComeAfterThoseWithOne() throws {
        let disk = try held()
        let page = channelPage([thread("a", lastAt: 9), thread("b", lastAt: 9), thread("c", lastAt: 1), thread("d", lastAt: 0, activity: 3)])
        try disk.copy.write { try $0.put(page, in: "c1", after: nil, at: Cursor(4)) }
        #expect(ids(disk) == ["d", "b", "a", "c"])
    }

    @Test func aThreadPutWithASmallerActivityIsNotMovedBack() throws {
        let disk = try held()
        try disk.copy.write { try $0.put(channelPage([thread("a", activity: 50), thread("b", activity: 40)]), in: "c1", after: nil, at: Cursor(4)) }
        try disk.copy.write { try $0.put(thread("b", title: "Renamed", activity: 10), at: Cursor(5)) }
        try disk.copy.write { try $0.put(thread("b", title: "Renamed", activity: 60), at: Cursor(6)) }
        #expect(disk.copy.thread("b")?.value.activity == 60)
        try disk.copy.write { try $0.put(thread("b", activity: 20), at: Cursor(7)) }
        #expect(disk.copy.thread("b")?.value.activity == 60)
        #expect(ids(disk) == ["b", "a"])
    }

    @Test func aThreadWithNoActivityIsHeldAsWithoutOneAndOneWithOneComesFirst() throws {
        let disk = try held()
        try disk.copy.write {
            try $0.put(channelPage([thread("a", last: 1, lastAt: 1, activity: 50), thread("n", lastAt: 9)]), in: "c1", after: nil, at: Cursor(4))
        }
        #expect(disk.copy.thread("n")?.value.activity == nil)
        #expect(ids(disk) == ["a", "n"])
    }

    @Test func pagesOfThreadsContinueByActivity() throws {
        let disk = try held()
        try disk.copy.write { try $0.put(channelPage([thread("a", activity: 50), thread("b", activity: 40)], next: "p2"), in: "c1", after: nil, at: Cursor(4)) }
        try disk.copy.write { try $0.put(thread("z", lastAt: 99, activity: 5), at: Cursor(4)) }
        #expect(ids(disk) == ["a", "b"])
        try disk.copy.write { try $0.put(channelPage([thread("z", lastAt: 99, activity: 5)]), in: "c1", after: "p2", at: Cursor(5)) }
        #expect(ids(disk) == ["a", "b", "z"])
    }
}
#endif
