#if HAS_SQLITE
import Foundation
import SailAPI
@testable import SailLocalCopy
import Testing

/// What a thread's agent and a message's mentions are to the copy: fields the server sent, held and read back
/// as the newest source said them, across a launch.
@MainActor
@Suite struct HeldAgentTests {
    private let agent = ChannelThread.Agent(id: "codex", forPerson: ada, direct: .known(.participants), directEffective: .known(.owner))

    private func withAgent(_ agent: ChannelThread.Agent?) -> ChannelThread {
        let base = thread("t1")
        return ChannelThread(
            id: base.id, channelID: base.channelID, title: base.title, visibility: base.visibility, owner: base.owner,
            participants: base.participants, last: base.last, activity: 5, lastReadSeq: 0, computer: base.computer, createdAt: base.createdAt,
            agent: agent
        )
    }

    @Test func aThreadsAgentIsHeldReplacedByALaterChangeTakenAwayByOneWithoutAndKeptAcrossALaunch() throws {
        let disk = Disk()
        try disk.copy.write { try $0.put(me(), at: Cursor(1)) }
        try disk.copy.write { try $0.put(withAgent(agent), at: Cursor(2)) }
        #expect(disk.copy.thread("t1")?.value.agent == agent)
        disk.reopen()
        #expect(disk.copy.thread("t1")?.value.agent == agent)
        let other = ChannelThread.Agent(id: "codex", forPerson: ada, direct: .known(.owner), directEffective: .known(.owner))
        try disk.copy.write { try $0.putShared(withAgent(other), at: Cursor(3), as: .changed) }
        #expect(disk.copy.thread("t1")?.value.agent == other)
        try disk.copy.write { try $0.putShared(withAgent(agent), at: Cursor(2), as: .changed) }
        #expect(disk.copy.thread("t1")?.value.agent == other, "an older change does not take it back")
        try disk.copy.write { try $0.putShared(withAgent(nil), at: Cursor(4), as: .changed) }
        #expect(disk.copy.thread("t1")?.value.agent == nil)
    }

    @Test func aMessagesMentionsAreHeldInTheOrderSentAndAMessageWithNoneHoldsNone() throws {
        let disk = Disk()
        try disk.copy.write { try $0.put(me(), at: Cursor(1)) }
        try disk.copy.write { try $0.put(thread("t1", last: 0), at: Cursor(1)) }
        let mentioning = ChannelMessage(id: "t1.1", threadID: "t1", seq: 1, author: bob, at: at(1), kind: .known(.text), text: "hi", mentions: [ada, "codex"], turnID: "turn-1")
        let plain = message(2, in: "t1", by: bob)
        try disk.copy.write { _ = try $0.put(MessagePage(messages: [plain, mentioning]), in: "t1", at: Cursor(3)) }
        disk.reopen()
        #expect(disk.copy.messages(in: "t1").map(\.mentions) == [[ada, "codex"], nil])
        #expect(disk.copy.messages(in: "t1").map(\.turnID) == ["turn-1", nil])
    }
}
#endif
