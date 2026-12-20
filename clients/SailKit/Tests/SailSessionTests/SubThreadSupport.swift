import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailSession
import Testing

/// The recorded sub-thread and the person the recordings sign in (`wire-next/thread-children`, `wire/me`).
let childID = "00000000-0000-7000-8000-000000000063"
let (recordedAda, recordedBob) = ("fde_00000000000000000000000000000001", "fde_00000000000000000000000000000002")

/// The recorded sub-thread, as one of `parent` in the recorded channel, as `change` leaves it.
func recordedChild(of parent: String = threadID, _ change: (inout [String: Any]) -> Void = { _ in }) throws -> [String: Any] {
    let answer = try #require(try Goldens.object("wire-next/thread-children.json")["response"] as? [String: Any])
    var child = try #require(((answer["body"] as? [String: Any])?["threads"] as? [[String: Any]])?.first)
    child["parent_thread_id"] = parent
    child["channel_id"] = channelID
    change(&child)
    return child
}

/// The recorded sub-thread as another, `id`, made `minutes` after it.
func sibling(_ id: String, title: String, minutes: Int, of parent: String = threadID, _ change: (inout [String: Any]) -> Void = { _ in }) throws -> [String: Any] {
    try recordedChild(of: parent) { child in
        child["id"] = id
        child["title"] = title
        child["created_at"] = "2026-11-11T09:\(String(format: "%02d", minutes)):00.656Z"
        change(&child)
    }
}

/// The recorded frame of a thread changed (or `name`), carrying `thread` in place of its own.
func frame(_ name: String = "thread-changed", of thread: [String: Any], id: Int) throws -> [UInt8] {
    try Wire.frame(name, id: id) { data in
        data["object"] = thread
        data["thread_id"] = thread["id"]
        data["channel_id"] = thread["channel_id"]
    }
}

/// The recorded note of a sub-thread started (`wire-next/thread-messages-after`), as message `seq` of the recorded thread naming
/// sub-thread `child`.
func spawnNote(seq: Int, child: String = childID, title: String = "Drive steps") throws -> [String: Any] {
    let answer = try #require(try Goldens.object("wire-next/thread-messages-after.json")["response"] as? [String: Any])
    let messages = try #require((answer["body"] as? [String: Any])?["messages"] as? [[String: Any]])
    var note = try #require(messages.first { $0["reason"] as? String == ChannelMessage.Spawned.reason })
    note["thread_id"] = threadID
    note["id"] = "\(threadID).\(seq)"
    note["seq"] = seq
    note["client_id"] = "note-\(seq)"
    note["child_thread_id"] = child
    note["child_title"] = title
    note["text"] = "Started sub-thread: \(title)"
    return note
}

extension Bench {
    /// Lists the recorded thread's sub-threads and answers their read with `children`, at `cursor`.
    func list(children: [[String: Any]], of parent: String = threadID, at cursor: Int = 0, next: String? = nil) async throws {
        store.list(childrenOf: store.listedChildren.union([parent]))
        try await answerChildren(children, of: parent, at: cursor, next: next)
    }

    /// Answers the read of `parent`'s sub-threads with `children`, at `cursor`.
    func answerChildren(_ children: [[String: Any]], of parent: String = threadID, at cursor: Int = 0, next: String? = nil) async throws {
        try await asked("GET /v1/threads/\(parent)/children?limit=50").answer(try Wire.answer("thread-children", in: "wire-next", seq: cursor) { page in
            page["threads"] = children
            page["next"] = next
        })
        await until { store.childrenAt[parent] == Cursor(cursor) }
    }

    /// Opens the recorded thread with `notes` after its recorded messages, and answers its reads at `cursor`.
    func open(notes: [[String: Any]], at cursor: Int = 0) async throws {
        store.open(thread: threadID)
        try await asked("GET /v1/threads/\(threadID)").answer(try Wire.answer("thread", seq: cursor))
        try await asked("GET /v1/threads/\(threadID)/messages?limit=50").answer(try Wire.answer("thread-messages", seq: cursor) { page in
            page["messages"] = notes.reversed() + (page["messages"] as? [[String: Any]] ?? [])
        })
        await until { store.thread != nil }
    }
}
