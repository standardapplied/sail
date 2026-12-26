import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailSession
import Testing

private let secret = "00000000-0000-7000-8000-000000000003"
private let listed = "00000000-0000-7000-8000-000000000004"

/// A thread the list does not hold that a change moves above the lowest position held (someone was added to a restricted thread)
/// is on no later page: it is read once and listed, as the server holds it; one below the pages held, or of a list not held, asks
/// nothing.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SessionBeyondPagesTests {
    /// The person takes part already (`added` false: the shared change alone) or was just added (their own `thread.added` after it).
    @Test(arguments: [false, true])
    func aThreadMovedAboveThePagesHeldIsReadOnceAndListedOnceWithTheServersMark(_ added: Bool) async throws {
        let bench = Bench()
        let stream = try await firstPage(bench)
        stream.write(try Wire.frame("thread-changed", id: 30) { rename(&$0, secret, "Private sync", activity: 30) })
        let read = try await bench.asked("GET /v1/threads/\(secret)")
        if added {
            stream.write(try Wire.frame("thread-added-personal", id: 31) { rename(&$0, secret, "Private sync", activity: 30) })
            await bench.until { bench.store.cursor == Cursor(31) }
            #expect(bench.store.threads[channelID]?.map(\.id) == [secret, listed] && bench.store.me?.channels.first?.unread == true)
        }
        read.answer(try Wire.answer("thread", seq: 31) { above(&$0, read: 1) })
        await bench.until { bench.store.threads[channelID]?.first?.lastReadSeq == 1 && bench.store.running == 1 }
        #expect(bench.store.threads[channelID]?.map(\.id) == [secret, listed] && bench.store.threads[channelID]?.first?.isUnread == true)
        #expect(bench.desk.asked.count == 0)
    }

    /// The bound: one read a thread at a time, and none again after a refusal until another event names the thread.
    @Test func aThreadMovedUpThatTheServerRefusesIsAskedOnceAnEvent() async throws {
        let bench = Bench()
        let stream = try await firstPage(bench)
        stream.write(
            try Wire.frame("thread-changed", id: 30) { rename(&$0, secret, "Private sync", activity: 30) },
            try Wire.frame("thread-changed", id: 31) { rename(&$0, secret, "Private sync", activity: 31) }
        )
        await bench.until { bench.store.cursor == Cursor(31) }
        try await bench.asked("GET /v1/threads/\(secret)").answer(try Wire.answer("refusal-not-found", seq: 31))
        await bench.until { bench.store.running == 1 }
        #expect(bench.store.threads[channelID]?.map(\.id) == [listed] && bench.desk.asked.count == 0 && bench.store.failed.isEmpty)
        stream.write(try Wire.frame("thread-changed", id: 32) { rename(&$0, secret, "Private sync", activity: 32) })
        _ = try await bench.asked("GET /v1/threads/\(secret)")
        #expect(bench.desk.asked.count == 0)
    }

    @Test func aThreadBelowThePagesHeldThatChangesAsksNothing() async throws {
        let bench = Bench()
        let stream = try await firstPage(bench)
        stream.write(try Wire.frame("thread-changed", id: 30) { rename(&$0, secret, "Private sync", activity: 20) })
        await bench.until { bench.store.cursor == Cursor(30) && bench.store.running == 1 }
        #expect(bench.store.threads[channelID]?.map(\.id) == [listed] && bench.desk.asked.count == 0)
    }

    /// A command's answer moves no cursor and reads nothing: the open thread, above the pages held and not listed, marked read.
    @Test func aCommandsAnswerOfAThreadAboveThePagesHeldAsksNothing() async throws {
        let bench = Bench()
        _ = try await firstPage(bench)
        bench.store.open(thread: secret)
        try await bench.asked("GET /v1/threads/\(secret)").answer(try Wire.answer("thread", seq: 25) { above(&$0, read: 0) })
        try await bench.asked("GET /v1/threads/\(secret)/messages?limit=50").answer(try Wire.answer("thread-messages", seq: 25))
        await bench.until { bench.store.writable }
        bench.store.read(thread: secret, through: 1)
        try await bench.asked("POST /v1/threads/\(secret):read").answer(try Wire.answer("thread", seq: 31) { above(&$0, read: 1) })
        await bench.until { bench.store.thread?.lastReadSeq == 1 && bench.store.running == 1 }
        #expect(bench.store.threads[channelID]?.map(\.id) == [listed] && bench.desk.asked.count == 0)
        #expect(bench.store.me?.channels.first?.unread == false, "an answer that does not say the channel leaves its unread as it was")
    }

    /// Only the person's own `thread.added` says their channel unread by its mark: a read of a thread told without its channel
    /// leaves the channel as it was.
    @Test func aReadToldWithoutItsChannelLeavesTheChannelAsItWas() async throws {
        let bench = Bench()
        let stream = try await firstPage(bench)
        stream.write(try Wire.frame("thread-read", id: 30) { frame in
            var thread = frame["object"] as? [String: Any] ?? [:]
            thread.merge(["id": listed, "last_read_seq": 0, "activity": 25]) { $1 }
            thread["channel"] = nil
            frame["object"] = thread
        })
        await bench.until { bench.store.cursor == Cursor(30) }
        #expect(bench.store.threads[channelID]?.first?.isUnread == true && bench.store.me?.channels.first?.unread == false)
    }

    /// A list held to its last page holds every thread of its channel the person may see: one it does not hold is read, an
    /// empty list's too.
    @Test func aThreadAWholeListDoesNotHoldIsReadAndListed() async throws {
        let bench = Bench()
        let stream = try await bench.launch(unread: false)
        bench.store.open(channel: channelID)
        try await bench.answerChannel { $0["threads"] = [] }
        await bench.until { bench.store.threads[channelID] != nil }
        stream.write(try Wire.frame("thread-changed", id: 8) { rename(&$0, secret, "Private sync", activity: 8) })
        try await bench.asked("GET /v1/threads/\(secret)").answer(try Wire.answer("thread", seq: 8) { above(&$0, read: 2) })
        await bench.until { bench.store.threads[channelID]?.isEmpty == false && bench.store.running == 1 }
        #expect(bench.store.threads[channelID]?.map(\.id) == [secret] && bench.desk.asked.count == 0)
    }

    /// A message that moves the thread up reads its row; a change of the thread heard meanwhile asks nothing more.
    @Test func aChangeHeardWhileAMessageReadsTheRowAsksNothingMore() async throws {
        let bench = Bench()
        let stream = try await firstPage(bench)
        stream.write(
            try Wire.frame("message-added", id: 30) { frame in
                var message = frame["object"] as? [String: Any] ?? [:]
                message.merge(["thread_id": secret, "id": "\(secret).3", "seq": 3, "event": 30]) { $1 }
                frame["object"] = message
                frame["thread_id"] = secret
            },
            try Wire.frame("thread-changed", id: 31) { rename(&$0, secret, "Private sync", activity: 31) }
        )
        await bench.until { bench.store.cursor == Cursor(31) }
        try await bench.asked("GET /v1/threads/\(secret)").answer(try Wire.answer("thread", seq: 31) { above(&$0, read: 2) })
        await bench.until { bench.store.threads[channelID]?.count == 2 && bench.store.running == 1 }
        #expect(bench.store.threads[channelID]?.map(\.id) == [secret, listed] && bench.desk.asked.count == 0)
    }

    /// A thread taken away while it is read for its row is not listed by the read's answer, true before it was taken.
    @Test func aThreadRemovedWhileItIsReadForItsRowIsNotListed() async throws {
        let bench = Bench()
        let stream = try await firstPage(bench)
        stream.write(try Wire.frame("thread-changed", id: 30) { rename(&$0, secret, "Private sync", activity: 30) })
        let read = try await bench.asked("GET /v1/threads/\(secret)")
        stream.write(try Wire.frame("thread-removed", id: 31) { rename(&$0, secret, "Private sync", activity: 30) })
        await bench.until { bench.store.cursor == Cursor(31) }
        read.answer(try Wire.answer("thread", seq: 30) { above(&$0, read: 2) })
        await bench.until { bench.store.running == 1 }
        #expect(bench.store.threads[channelID]?.map(\.id) == [listed] && bench.desk.asked.count == 0)
    }

    /// With no list held nothing is asked; the person's own `thread.added` still says their channel holds something unread.
    @Test func aThreadTheyAreAddedToInAChannelNotOpenAsksNothingAndShowsItsChannelUnread() async throws {
        let bench = Bench()
        let stream = try await bench.launch(unread: false)
        stream.write(
            try Wire.frame("thread-changed", id: 30) { rename(&$0, secret, "Private sync", activity: 30) },
            try Wire.frame("thread-added-personal", id: 31) { rename(&$0, secret, "Private sync", activity: 30) }
        )
        await bench.until { bench.store.cursor == Cursor(31) && bench.store.running == 1 }
        #expect(bench.store.threads[channelID] == nil && bench.desk.asked.count == 0)
        #expect(bench.store.sidebar() == [.channel(SidebarChannel(id: channelID, name: "app", unread: true, agentsPaused: false))])
    }
}

/// The store launched, its channel read: the recorded first page, one thread at position 25 and a page after it.
@MainActor
private func firstPage(_ bench: Bench) async throws -> StreamDesk.Opened {
    let stream = try await bench.launch(unread: false)
    bench.store.open(channel: channelID)
    try await bench.asked("GET /v1/channels/\(channelID)/threads?limit=50").answer(try Wire.answer("channel-threads-first-page", seq: 25) { page in
        var threads = page["threads"] as? [[String: Any]] ?? []
        if !threads.isEmpty { threads[0]["activity"] = 25 }
        page["threads"] = threads
    })
    try await bench.asked("GET /v1/channels/\(channelID)/members").answer(try Wire.answer("channel-members", seq: 25))
    await bench.until { bench.store.threads[channelID] != nil }
    return stream
}

/// The recorded thread as the one above the pages held, at position 30, the person's mark at `read` of its two messages.
private func above(_ thread: inout [String: Any], read: Int) {
    thread["id"] = secret
    thread["activity"] = 30
    thread["last_read_seq"] = read
}
