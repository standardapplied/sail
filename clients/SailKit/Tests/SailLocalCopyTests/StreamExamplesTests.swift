#if HAS_SQLITE
import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailLocalCopy
import Testing

/// The stream's recorded events of `Goldens/wire-next`, laid in the copy as the stream will: a
/// shared event has no `last_read_seq` in its thread, a personal one has it.
@MainActor
@Suite struct StreamExamplesTests {
    private let shared = "00000000-0000-7000-8000-000000000002"
    private let personal = "00000000-0000-7000-8000-000000000003"

    private struct Heard {
        let id: Int
        let type: String
        let channel: String
        let object: [String: Any]
        let hasReadMark: Bool
    }

    private func heard(_ name: String) throws -> Heard {
        let frame = try Goldens.object("wire-next/stream-\(name).json")
        let data = try #require(frame["data"] as? [String: Any])
        let object = try #require(data["object"] as? [String: Any])
        return Heard(
            id: try #require(frame["id"] as? Int), type: try #require(data["type"] as? String), channel: try #require(data["channel_id"] as? String), object: object, hasReadMark: object["last_read_seq"] != nil)
    }

    private func decoded<Value: Decodable>(_ type: Value.Type, _ heard: Heard) throws -> Value {
        var object = heard.object
        if Value.self == ChannelThread.self, object["last_read_seq"] == nil { object["last_read_seq"] = 0 }
        return try SailJSON.decode(type, from: JSONSerialization.data(withJSONObject: object), route: "stream")
    }

    private func put(_ thread: ChannelThread, of event: Heard, with writer: Writer) throws {
        let cursor = Cursor(event.id)
        if event.hasReadMark { try writer.put(thread, at: cursor) } else { try writer.putShared(thread, at: cursor, as: event.type == "thread.added" ? .added : .changed) }
    }

    private func replay(for person: String) throws -> Disk {
        let disk = Disk()
        try disk.copy.write { try $0.put(me(person: person, channels: []), at: Cursor(0)) }
        for name in ["channel-added", "member-added", "thread-added", "message-added", "thread-changed", "member-changed", "thread-added-personal", "thread-read"] {
            let event = try heard(name)
            try disk.copy.write { writer in
                let cursor = Cursor(event.id)
                switch event.type {
                case "channel.added": try writer.put(try decoded(Channel.self, event), at: cursor)
                case "member.added", "member.changed": try writer.put(try decoded(Member.self, event), at: cursor)
                case "thread.added", "thread.changed", "thread.read": try put(try decoded(ChannelThread.self, event), of: event, with: writer)
                case "message.added": try writer.messageAdded(try decoded(ChannelMessage.self, event), in: event.channel, at: cursor)
                default: try writer.messageChanged(try decoded(ChannelMessage.self, event), in: event.channel, at: cursor)
                }
            }
        }
        return disk
    }

    @Test func aThreadStartedByThePersonInASharedAddIsReadForThem() throws {
        let disk = try replay(for: "fde_00000000000000000000000000000001")
        #expect(disk.copy.thread(shared)?.value.isUnread == false)
        #expect(disk.copy.thread(shared)?.value.title == "Launch checklist")
    }

    @Test func theSameSharedAddIsUnreadForAnotherPerson() throws {
        let disk = try replay(for: "fde_00000000000000000000000000000002")
        #expect(disk.copy.thread(shared)?.value.isUnread == true)
        #expect(disk.copy.thread(shared)?.value.lastReadSeq == 0)
    }

    @Test func aPersonalAddAndAThreadReadCarryTheirOwnMark() throws {
        let disk = try replay(for: "fde_00000000000000000000000000000001")
        let row = try #require(disk.copy.thread(personal)?.value)
        #expect(row.lastReadSeq == 1)
        #expect(disk.copy.readIsKnown(thread: personal))
    }

    @Test func theMessageOfASharedEventMovesItsThreadsLine() throws {
        let disk = try replay(for: "fde_00000000000000000000000000000001")
        #expect(disk.copy.thread(shared)?.value.last.seq == 1)
    }

    @Test func aThreadRemovedByASharedEventIsGoneAndItsOlderReadsStayRefused() throws {
        let disk = try replay(for: "fde_00000000000000000000000000000001")
        let removed = try heard("thread-removed")
        try disk.copy.write { try $0.removeThread(personal, at: Cursor(removed.id)) }
        #expect(disk.copy.thread(personal) == nil)
        try disk.copy.write { try $0.put(try decoded(ChannelThread.self, try heard("thread-added-personal")), at: Cursor(18)) }
        #expect(disk.copy.thread(personal) == nil)
    }
}
#endif
