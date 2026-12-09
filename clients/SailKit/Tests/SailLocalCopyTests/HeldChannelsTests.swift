#if HAS_SQLITE
import Foundation
import SailAPI
@testable import SailLocalCopy
import Testing

@MainActor
@Suite struct HeldChannelsTests {
    @Test func nothingIsHeldBeforeTheFirstRead() {
        let disk = Disk()
        #expect(disk.copy.me() == nil)
        #expect(disk.copy.thread("t1") == nil)
        #expect(disk.copy.threads(in: "c1") == nil)
        #expect(disk.copy.members(of: "c1") == nil)
        #expect(disk.copy.messages(in: "t1").isEmpty)
        #expect(disk.copy.earliestCursor() == nil)
    }

    @Test func thePersonAndTheirChannelsAreHeldInTheOrderTheServerGaveWithTheCursorTheyAreTrueAt() throws {
        let disk = Disk()
        let answer = me(channels: ["zeta", "alpha"])
        try disk.copy.write { try $0.put(answer, at: Cursor(7)) }
        #expect(disk.copy.me() == Held(answer, at: Cursor(7)))
        #expect(disk.copy.channel("alpha") == Held(Channel(id: "alpha", name: "alpha", agentsPaused: false, unread: false), at: Cursor(7)))
    }

    @Test func aReadOvertakenByWhatTheStreamSaidDoesNotUndoIt() throws {
        let disk = Disk()
        try disk.copy.write { try $0.put(me(), at: Cursor(7)) }
        try disk.copy.write { try $0.put(Channel(id: "c1", name: "renamed", agentsPaused: true, unread: true), at: Cursor(9)) }
        try disk.copy.write { try $0.put(me(), at: Cursor(8)) }
        #expect(disk.copy.channel("c1")?.value.name == "renamed")
        #expect(disk.copy.me()?.cursor == Cursor(8))
    }

    @Test func aMeOlderThanTheOneHeldLeavesThePersonsOwnFieldsAndTakesWhatNothingNewerSays() throws {
        let disk = Disk()
        try disk.copy.write { try $0.put(Me(person: .init(id: ada, name: "Ada"), server: .init(id: "server-1"), channels: [Channel(id: "c1", name: "c1", agentsPaused: false, unread: false)], inboxOpen: 4), at: Cursor(7)) }
        try disk.copy.write { try $0.put(Me(person: .init(id: ada, name: "Ada"), server: .init(id: "server-1"), channels: [Channel(id: "c1", name: "old", agentsPaused: false, unread: false), Channel(id: "c2", name: "c2", agentsPaused: false, unread: false)], inboxOpen: 9), at: Cursor(5)) }
        let held = try #require(disk.copy.me())
        #expect(held.cursor == Cursor(7))
        #expect(held.value.inboxOpen == 4)
        #expect(held.value.channels.map(\.name) == ["c1", "c2"])
    }

    @Test func aLaterMeThatLacksAChannelTakesItAndEverythingUnderItAway() throws {
        let disk = Disk()
        try disk.copy.write { try $0.put(me(channels: ["c1", "c2"]), at: Cursor(1)) }
        try disk.copy.write {
            try $0.put(channelPage([thread("t1", in: "c2")]), in: "c2", after: nil, at: Cursor(1))
            try $0.put(page(1 ... 3, in: "t1"), in: "t1", at: Cursor(1))
            try $0.put(MemberList(members: [Member(channelID: "c2", kind: .known(.person), id: ada, name: "Ada", left: false)]), in: "c2", at: Cursor(1))
        }
        try disk.copy.write { try $0.put(me(channels: ["c1"]), at: Cursor(2)) }
        #expect(disk.copy.channel("c2") == nil)
        #expect(disk.copy.thread("t1") == nil)
        #expect(disk.copy.messages(in: "t1").isEmpty)
        #expect(disk.copy.members(of: "c2") == nil)
    }

    @Test func anotherServersIdDropsEverythingHeldAndTheNewOneIsHeld() throws {
        let disk = Disk()
        try disk.copy.write { writer in
            try writer.put(me(), at: Cursor(5))
            try writer.put(channelPage([thread("t1")]), in: "c1", after: nil, at: Cursor(5))
            try writer.put(page(1 ... 3), in: "t1", at: Cursor(5))
            try writer.send("unsent", in: "t1", clientID: ClientID(rawValue: "x"), delivery: .now, at: at(1))
        }
        let other = me(server: "server-2", channels: ["d1"])
        try disk.copy.write { try $0.put(other, at: Cursor(2)) }
        #expect(disk.copy.me() == Held(other, at: Cursor(2)))
        #expect(disk.copy.thread("t1") == nil)
        #expect(disk.copy.messages(in: "t1").isEmpty)
        #expect(disk.copy.pending(in: "t1").isEmpty)
        #expect(disk.copy.channel("c1") == nil)
    }

    @Test func anotherPersonOnTheSameServerDoesNotSeeWhatTheFirstOneHeld() throws {
        let disk = Disk()
        try disk.copy.write { writer in
            try writer.put(me(), at: Cursor(5))
            try writer.put(channelPage([thread("t1")]), in: "c1", after: nil, at: Cursor(5))
        }
        try disk.copy.write { try $0.put(me(person: bob), at: Cursor(6)) }
        #expect(disk.copy.thread("t1") == nil)
        #expect(disk.copy.me()?.value.person.id == bob)
    }

    @Test func theSameServerAndPersonKeepWhatIsHeld() throws {
        let disk = Disk()
        try disk.copy.write { writer in
            try writer.put(me(), at: Cursor(5))
            try writer.put(channelPage([thread("t1")]), in: "c1", after: nil, at: Cursor(5))
        }
        try disk.copy.write { try $0.put(me(), at: Cursor(6)) }
        #expect(disk.copy.thread("t1") != nil)
    }

    @Test func aChannelRemovedTakesItsThreadsMessagesAndMembersAndTheOthersStay() throws {
        let disk = Disk()
        try disk.copy.write { writer in
            try writer.put(me(channels: ["c1", "c2"]), at: Cursor(1))
            try writer.put(channelPage([thread("t1")]), in: "c1", after: nil, at: Cursor(1))
            try writer.put(channelPage([thread("t2", in: "c2")]), in: "c2", after: nil, at: Cursor(1))
            try writer.put(page(1 ... 2, in: "t1"), in: "t1", at: Cursor(1))
            try writer.put(page(1 ... 2, in: "t2"), in: "t2", at: Cursor(1))
        }
        try disk.copy.write { try $0.removeChannel("c1", at: Cursor(50)) }
        #expect(disk.copy.channel("c1") == nil)
        #expect(disk.copy.thread("t1") == nil)
        #expect(disk.copy.messages(in: "t1").isEmpty)
        #expect(disk.copy.messages(in: "t2").map(\.seq) == [1, 2])
    }

    @Test func membersAreHeldWholeWithThoseWhoLeftAndAChangeReplacesOne() throws {
        let disk = Disk()
        try disk.copy.write { try $0.put(me(), at: Cursor(1)) }
        let members = [
            Member(channelID: "c1", kind: .known(.person), id: ada, name: "Ada", left: false),
            Member(channelID: "c1", kind: .known(.person), id: bob, name: "Bob", left: true),
            Member(channelID: "c1", kind: .known(.agent), id: "agent-1", name: "Claude", left: false, forPerson: ada, harness: .known(.claudeCode)),
        ]
        try disk.copy.write { try $0.put(MemberList(members: members), in: "c1", at: Cursor(3)) }
        #expect(disk.copy.members(of: "c1") == Held(members, at: Cursor(3)))
        let back = Member(channelID: "c1", kind: .known(.person), id: bob, name: "Bob", left: false)
        try disk.copy.write { try $0.put(back, at: Cursor(4)) }
        #expect(disk.copy.members(of: "c1")?.value.first { $0.id == bob } == back)
        try disk.copy.write { try $0.put(Member(channelID: "c1", kind: .known(.person), id: bob, name: "Old", left: true), at: Cursor(2)) }
        #expect(disk.copy.members(of: "c1")?.value.first { $0.id == bob } == back)
    }

    @Test func aMemberListOfAChannelNotHeldIsNotKeptAndAnOvertakenOneIsNot() throws {
        let disk = Disk()
        try disk.copy.write { try $0.put(me(), at: Cursor(1)) }
        let kept = try disk.copy.write { try $0.put(MemberList(members: []), in: "nowhere", at: Cursor(1)) }
        #expect(!kept)
        try disk.copy.write { try $0.put(MemberList(members: [Member(channelID: "c1", kind: .known(.person), id: ada, name: "Ada", left: false)]), in: "c1", at: Cursor(5)) }
        try disk.copy.write { try $0.put(MemberList(members: []), in: "c1", at: Cursor(4)) }
        #expect(disk.copy.members(of: "c1")?.value.map(\.id) == [ada])
    }

    @Test func aChannelReadMarksItReadAndEveryThreadHeldAtThatCursorOrBefore() throws {
        let disk = Disk()
        try disk.copy.write { writer in
            try writer.put(Me(person: .init(id: ada, name: "Ada"), server: .init(id: "s"), channels: [Channel(id: "c1", name: "c1", agentsPaused: false, unread: true)], inboxOpen: 0), at: Cursor(1))
            try writer.put(channelPage([thread("old", last: 4, lastAt: 2), thread("new", last: 9, lastAt: 3)]), in: "c1", after: nil, at: Cursor(5))
            try writer.put(thread("new", last: 9, lastAt: 3), at: Cursor(12))
        }
        try disk.copy.write { try $0.readChannel("c1", at: Cursor(10)) }
        #expect(disk.copy.channel("c1")?.value.unread == true, "a thread unread at 12 keeps the channel unread past a read at 10")
        #expect(disk.copy.thread("old")?.value.lastReadSeq == 4)
        #expect(disk.copy.thread("new")?.value.lastReadSeq == 0)
    }

    @Test func aReadMarkNeverMovesBackwardsWhateverIsToldLater() throws {
        let disk = Disk()
        try disk.copy.write { writer in
            try writer.put(me(), at: Cursor(1))
            try writer.put(channelPage([thread("t1", last: 8)]), in: "c1", after: nil, at: Cursor(2))
            try writer.readThread("t1", through: 6, at: Cursor(3))
            try writer.readThread("t1", through: 3, at: Cursor(4))
        }
        #expect(disk.copy.thread("t1")?.value.lastReadSeq == 6)
        try disk.copy.write { try $0.put(thread("t1", last: 8, read: 2), at: Cursor(3)) }
        #expect(disk.copy.thread("t1")?.value.lastReadSeq == 6)
        try disk.copy.write { try $0.put(thread("t1", last: 8, read: 7), at: Cursor(4)) }
        #expect(disk.copy.thread("t1")?.value.lastReadSeq == 7)
    }
}
#endif
