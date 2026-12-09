import SailAPI
@testable import SailLocalCopy
import Testing

/// WIRE.md: a new thread sends two events, its `thread.added` and then its first `message.added`. A read of the channel up to the
/// cursor of the first reads nothing of the second.
@MainActor
@Suite struct NewThreadCursorTests {
    private func held() throws -> Disk {
        let disk = Disk()
        try disk.copy.write {
            try $0.put(Me(person: .init(id: ada, name: "Ada"), server: .init(id: "s"), channels: [Channel(id: "c1", name: "c1", agentsPaused: false, unread: true)], inboxOpen: 0), at: Cursor(1))
            try $0.putShared(thread("t9", last: 1, lastAt: 1, read: 0, by: bob), at: Cursor(24), as: .added)
        }
        return disk
    }

    @Test func aChannelReadUpToTheEventThatAddedAThreadDoesNotReadItsFirstMessage() throws {
        let disk = try held()
        try disk.copy.write { try $0.readChannel("c1", at: Cursor(24), inclusive: true) }
        #expect(disk.copy.thread("t9")?.value.isUnread == true, "its message is told at 25")
        try disk.copy.write { try $0.readChannel("c1", at: Cursor(25), inclusive: true) }
        #expect(disk.copy.thread("t9")?.value.isUnread == false)
    }

    @Test func aThreadMetInAPersonalEventKeepsTheCursorItWasToldAt() throws {
        let disk = try held()
        try disk.copy.write { try $0.put(thread("t8", last: 3, lastAt: 3, read: 0, by: bob), at: Cursor(24)) }
        try disk.copy.write { try $0.readChannel("c1", at: Cursor(24), inclusive: true) }
        #expect(disk.copy.thread("t8")?.value.isUnread == false, "a thread told whole with the person's own mark is as of the cursor it was read at")
    }
}
