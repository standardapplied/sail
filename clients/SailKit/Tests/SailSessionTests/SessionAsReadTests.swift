import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailSession
import Testing

private let far = "00000000-0000-7000-8000-000000000005"
private let other = "00000000-0000-7000-8000-000000000006"

/// What the store holds after a change is what a read of the server would hold then: the first live check against a real server
/// found each of these held otherwise.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SessionAsReadTests {
    /// Posting in a thread reads that thread for its author (WIRE.md section 2): the post's answer, and the event of a post from the
    /// person's other device, read the thread to the post, in its list and open.
    @Test(arguments: [true, false])
    func aPostReadsItsThreadForItsAuthor(_ answered: Bool) async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await bench.open(channel: channelID)
        try await bench.open(thread: threadID)
        if answered {
            let id = try #require(bench.store.post("Ready."))
            try await bench.asked("POST /v1/threads/\(threadID)/messages").answer(try Wire.answer("message-posted", seq: 9) { answer in
                answer = posted(id, answer)
                answer["author"] = bob
            })
        } else {
            stream.write(try Wire.frame("message-added", id: 9) { frame in
                var message = posted(ClientID(), frame["object"])
                message["author"] = bob
                frame["object"] = message
            })
        }
        await bench.until { bench.store.messages.count == 3 && bench.store.running == 1 }
        #expect(bench.store.thread?.lastReadSeq == 3 && bench.store.threads[channelID]?.first?.lastReadSeq == 3)
    }

    /// A channel read means every thread of it is read as of its cursor (WIRE.md section 3): a thread held whose activity is at or
    /// below `read_up_to` is read to its last message, in its list and open, whether the read's answer or the person's own
    /// `channel.changed` says so.
    @Test(arguments: [true, false])
    func aChannelReadReadsEachHeldThreadToItsEnd(_ answered: Bool) async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await bench.open(channel: channelID)
        try await bench.open(thread: threadID)
        if answered {
            bench.store.read(channel: channelID, upTo: Cursor(8))
            try await bench.asked("POST /v1/channels/\(channelID):read").answer(try Wire.answer("channel-read", seq: 9))
        } else {
            stream.write(try Wire.frame("channel-changed", id: 21))
        }
        await bench.until { bench.store.me?.channels.first?.unread == false && bench.store.running == 1 }
        #expect(bench.store.threads[channelID]?.first?.lastReadSeq == 2 && bench.store.thread?.lastReadSeq == 2)
        #expect(bench.desk.asked.count == 0)
    }

    /// What is heard after a channel read but at or below its cursor was read by it: a message, and a thread first met, the store
    /// had not heard when the read answered (the live check, seed 1, operation 102); a message after the cursor is not.
    @Test func whatIsHeardLateAtOrBelowAChannelReadsCursorIsRead() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await bench.open(channel: channelID)
        bench.store.read(channel: channelID, upTo: Cursor(8))
        try await bench.asked("POST /v1/channels/\(channelID):read").answer(try Wire.answer("channel-read", seq: 9))
        await bench.until { bench.store.threads[channelID]?.first?.lastReadSeq == 2 && bench.store.running == 1 }
        stream.write(
            try Wire.frame("thread-added", id: 6) { $0["object"] = added($0["object"], by: ada, activity: 6) },
            try Wire.frame("message-added", id: 7) { line(&$0, nextThread, seq: 1, event: 7, text: "Ready to ship.") },
            try Wire.frame("message-added", id: 8) { line(&$0, threadID, seq: 3, event: 8, text: "Read by the channel.") },
            try Wire.frame("message-added", id: 10) { line(&$0, nextThread, seq: 2, event: 10, text: "After it.") }
        )
        await bench.until { bench.store.cursor == Cursor(10) }
        let marks = bench.store.threads[channelID]?.map { [$0.id: $0.lastReadSeq ?? -1] }
        #expect(marks == [[nextThread: 1], [threadID: 3]])
    }

    /// A held thread a message moved past the channel read's cursor is read again, once, for its mark: which of its messages came
    /// before the cursor is not held.
    /// It is read again only when the channel's read cursor rises: the same cursor told again, while the read is on its way or after
    /// it answered, asks nothing more.
    @Test func aThreadMovedPastAChannelReadsCursorIsReadOnceForItsMark() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await bench.open(channel: channelID)
        try await bench.open(thread: threadID)
        stream.write(try Wire.frame("channel-changed", id: 21) { readUpTo(&$0, 6) })
        stream.write(try Wire.frame("channel-changed", id: 22) { readUpTo(&$0, 6) })
        try await bench.asked("GET /v1/threads/\(threadID)").answer(try Wire.answer("thread", seq: 22) { $0["last_read_seq"] = 1 })
        await bench.until { bench.store.threads[channelID]?.first?.lastReadSeq == 1 && bench.store.running == 1 }
        for told in 23 ... 25 { stream.write(try Wire.frame("channel-changed", id: told) { readUpTo(&$0, 6) }) }
        bench.store.read(channel: channelID, upTo: Cursor(6))
        try await bench.asked("POST /v1/channels/\(channelID):read").answer(try Wire.answer("channel-read", seq: 26) { $0["read_up_to"] = 6 })
        await bench.until { bench.store.cursor == Cursor(25) && bench.store.running == 1 }
        #expect(bench.store.thread?.lastReadSeq == 1 && bench.desk.asked.count == 0)
        #expect(bench.gets.filter { $0 == "GET /v1/threads/\(threadID)" }.count == 2, "the open thread's own read, and one read for its mark")
    }

    /// A new thread's first message is the next event, so the thread is held as its `thread.added` left it only until then: an event
    /// after it this app cannot read ends that too, and a channel read above it reads the thread.
    @Test func aThreadHeldAsItsThreadAddedLeftItIsSoOnlyUntilTheNextEvent() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await bench.open(channel: channelID)
        stream.write(
            try Wire.frame("thread-added", id: 30) { $0["object"] = added($0["object"], by: ada, activity: 30) },
            Wire.sse("change", id: 31, ["type": "message.added", "channel_id": channelID, "thread_id": nextThread, "object": "unreadable", "schema_version": 1]),
            try Wire.frame("channel-changed", id: 32) { readUpTo(&$0, 40) }
        )
        await bench.until { bench.store.cursor == Cursor(32) }
        #expect(bench.store.threads[channelID]?.first { $0.id == nextThread }?.lastReadSeq == 1 && bench.desk.asked.count == 0)
    }

    /// The open thread, not in its channel's list, read again for its mark by a channel read: it takes the mark, and the list gains
    /// no row a message did not move up.
    @Test func theOpenThreadReadForItsMarkJoinsNoList() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        bench.store.open(channel: channelID)
        try await bench.answerChannel(at: 0) { $0["threads"] = [row(try! recordedThread(), other, activity: 5, author: ada, read: 2)] }
        await bench.until { bench.store.threads[channelID] != nil }
        try await bench.open(thread: threadID)
        stream.write(try Wire.frame("channel-changed", id: 21) { readUpTo(&$0, 6) })
        try await bench.asked("GET /v1/threads/\(threadID)").answer(try Wire.answer("thread", seq: 21) { $0["last_read_seq"] = 1 })
        await bench.until { bench.store.thread?.lastReadSeq == 1 && bench.store.running == 1 }
        #expect(bench.store.threads[channelID]?.map(\.id) == [other])
    }

    /// The read for missed words, answered after a newer `thread.changed` closed the turn, brings back no words.
    @Test func aLateReadForMissedWordsBringsBackNoWords() async throws {
        let bench = Bench()
        let stream = try await bench.launch(at: 9)
        try await bench.open(thread: turnThread, "thread-turn-open", "thread-messages-turn", at: 9)
        stream.write(words(3, " late"))
        let read = try await bench.asked("GET /v1/threads/\(turnThread)")
        stream.write(try Wire.frame("thread-changed-turn-closed", id: 12))
        await bench.until { bench.store.thread?.turn == nil }
        read.answer(try Wire.answer("thread-turn-open", seq: 11))
        await bench.until { bench.store.running == 1 }
        #expect(bench.store.thread?.turn == nil && bench.store.spoken == nil)
    }

    /// A thread held with no activity is not taken as read by a channel read: it is read again for its mark.
    @Test func aThreadHeldWithNoActivityIsReadAgainForItsMark() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        bench.store.open(channel: channelID)
        try await bench.answerChannel(at: 0) { page in page["threads"] = (page["threads"] as? [[String: Any]])?.map { row in row.filter { $0.key != "activity" } } }
        await bench.until { bench.store.threads[channelID]?.first?.activity == nil && bench.store.running == 1 }
        stream.write(try Wire.frame("channel-changed", id: 21))
        try await bench.asked("GET /v1/threads/\(threadID)").answer(try Wire.answer("thread", seq: 21) { ($0["last_read_seq"], $0["activity"]) = (1, nil) })
        await bench.until { bench.store.threads[channelID]?.first?.lastReadSeq == 1 && bench.store.running == 1 }
    }

    /// A channel read up to a new thread's own `thread.added` reads none of it: its first message is the next event, above the
    /// cursor (`threadsSeen`: its activity is the first message's event), whichever of the read and the thread is heard first.
    @Test(arguments: [true, false])
    func aChannelReadUpToANewThreadsOwnEventReadsNoneOfIt(_ threadFirst: Bool) async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await bench.open(channel: channelID)
        let start = try Wire.frame("thread-added", id: 30) { $0["object"] = added($0["object"], by: ada, activity: 30) }
        if threadFirst {
            stream.write(start)
            await bench.until { bench.store.cursor == Cursor(30) }
        }
        bench.store.read(channel: channelID, upTo: Cursor(30))
        try await bench.asked("POST /v1/channels/\(channelID):read").answer(try Wire.answer("channel-read", seq: 32) { $0["read_up_to"] = 30; $0["unread"] = true })
        await bench.until { bench.store.running == 1 }
        if !threadFirst { stream.write(start) }
        stream.write(try Wire.frame("message-added", id: 31) { line(&$0, nextThread, seq: 1, event: 31, text: "Ready to ship.") })
        await bench.until { bench.store.cursor == Cursor(31) && bench.store.running == 1 }
        #expect(bench.store.threads[channelID]?.first { $0.id == nextThread }?.lastReadSeq == 0 && bench.desk.asked.count == 0)
    }

    /// A thread first met in its `thread.added` is read through its first message when the person wrote it, and else not at all
    /// (WIRE.md section 4, "What the app holds for a thread it first meets in a shared event").
    @Test(arguments: [(bob, 1), (ada, 0)])
    func aThreadStartedElsewhereIsReadThroughItsFirstMessageOnlyByItsAuthor(_ author: String, _ read: Int) async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await bench.open(channel: channelID)
        stream.write(try Wire.frame("thread-added", id: 30) { $0["object"] = added($0["object"], by: author, activity: 30) })
        await bench.until { bench.store.cursor == Cursor(30) }
        #expect(bench.store.threads[channelID]?.first { $0.id == nextThread }?.lastReadSeq == read)
    }

    /// A new thread's `thread.added` carries its own id as its activity, and its first message's `message.added` raises it to that
    /// event's (WIRE.md sections 2 and 9i).
    @Test func aNewThreadsFirstMessageRaisesItsActivity() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await bench.open(channel: channelID)
        stream.write(
            try Wire.frame("thread-added", id: 30) { $0["object"] = added($0["object"], by: ada, activity: 30) },
            try Wire.frame("message-added", id: 31) { line(&$0, nextThread, seq: 1, event: 31, text: "Ready to ship.") }
        )
        await bench.until { bench.store.cursor == Cursor(31) }
        #expect(bench.store.threads[channelID]?.map(\.id) == [nextThread, threadID] && bench.store.threads[channelID]?.first?.activity == 31)
    }

    /// A thread's preview is its message's first 280 Unicode scalars, as the server cuts it (`Strings.clip`, code points): inside a
    /// family's emoji, and between a letter and its accent, alike.
    @Test(arguments: [
        ("👩‍👩‍👧 ", 100, String(repeating: "👩‍👩‍👧 ", count: 46) + "👩\u{200D}👩\u{200D}"),
        ("e\u{301}", 300, String(repeating: "e\u{301}", count: 140)),
    ])
    func aPreviewIsCutAt280Scalars(_ unit: String, _ count: Int, _ preview: String) async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await bench.open(channel: channelID)
        try await bench.open(thread: threadID)
        stream.write(try Wire.frame("message-added", id: 9) { line(&$0, threadID, seq: 3, event: 9, text: String(repeating: unit, count: count)) })
        await bench.until { bench.store.cursor == Cursor(9) }
        #expect(bench.store.threads[channelID]?.first.map { Array($0.last.text.unicodeScalars) } == Array(preview.unicodeScalars))
        #expect(bench.store.thread.map { Array($0.last.text.unicodeScalars) } == Array(preview.unicodeScalars))
    }

    /// A message in a thread beyond the pages held reads that thread, once, and lists it by its activity (WIRE.md section 4); the
    /// next page, read before the message, lists the rest once each.
    @Test func aThreadBeyondThePagesHeldThatAMessageMovesUpIsReadOnceAndListed() async throws {
        let bench = Bench()
        let stream = try await bench.launch(unread: false)
        bench.store.open(channel: channelID)
        try await bench.answerChannel(at: 0) { $0["next"] = "Nw" }
        await bench.until { bench.store.threads[channelID] != nil }
        bench.store.more(channel: channelID)
        let page = try await bench.asked("GET /v1/channels/\(channelID)/threads?before=Nw&limit=50")
        stream.write(
            try Wire.frame("message-added", id: 30) { line(&$0, far, seq: 4, event: 30, text: "Moved up.") },
            try Wire.frame("message-added", id: 31) { line(&$0, far, seq: 5, event: 31, text: "Again.") }
        )
        try await bench.asked("GET /v1/threads/\(far)").answer(try Wire.answer("thread", seq: 31) { thread in
            thread = row(thread, far, activity: 31, author: ada, read: 3)
            thread["last"] = ["seq": 5, "author": ada, "text": "Again.", "at": "2026-11-11T09:00:00.656Z"]
        })
        await bench.until { bench.store.threads[channelID]?.first?.id == far }
        #expect(bench.store.me?.channels.first?.unread == true, "another's message shows its channel unread, its thread held or not")
        let recorded = try recordedThread()
        page.answer(try Wire.answer("channel-threads", seq: 29) { $0["threads"] = [row(recorded, far, activity: 3, author: ada, read: 3), row(recorded, other, activity: 2, author: ada, read: 2)] })
        await bench.until { bench.store.threads[channelID]?.count == 3 && bench.store.running == 1 }
        #expect(bench.store.threads[channelID]?.map(\.id) == [far, threadID, other] && bench.store.next[channelID] == nil)
        #expect(bench.store.threads[channelID]?.first.map { [$0.activity, $0.last.seq, $0.lastReadSeq] } == [31, 5, 3] && bench.desk.asked.count == 0)
    }

    /// A member who joins while the members are held is listed where the server lists them: people by id, then agents.
    @Test func aMemberWhoJoinsIsListedInTheServersOrder() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        bench.store.open(channel: channelID)
        try await bench.asked("GET /v1/channels/\(channelID)/threads?limit=50").answer(try Wire.answer("channel-threads", seq: 0))
        try await bench.asked("GET /v1/channels/\(channelID)/members").answer(try Wire.answer("channel-members", seq: 0) { list in
            let people = list["members"] as? [[String: Any]] ?? []
            list["members"] = people + [["channel_id": channelID, "kind": "agent", "id": "claude-code", "name": "Claude Code", "left": false]]
        })
        await bench.until { bench.store.members[channelID] != nil }
        let carol = "fde_00000000000000000000000000000000", dan = "fde_00000000000000000000000000000003"
        stream.write(
            try Wire.frame("member-added", id: 5) { member(&$0, id: dan, name: "Dan") },
            try Wire.frame("member-added", id: 6) { member(&$0, id: carol, name: "Carol") }
        )
        await bench.until { bench.store.cursor == Cursor(6) }
        #expect(bench.store.members[channelID]?.map(\.id) == [carol, ada, bob, dan, "claude-code"])
    }
}

/// The recorded new thread as `author` started it elsewhere: thread `nextThread`, its activity its own event's.
func added(_ recorded: Any?, by author: String, activity: Int) -> [String: Any] {
    var thread = started(ClientID(), recorded)
    var last = thread["last"] as? [String: Any] ?? [:]
    last["author"] = author
    thread["last"] = last
    thread["owner"] = author
    thread["activity"] = activity
    return thread
}

/// The recorded `message.added` as message `seq` of `thread`, by Ada, at `event`.
func line(_ frame: inout [String: Any], _ thread: String, seq: Int, event: Int, text: String) {
    var message = frame["object"] as? [String: Any] ?? [:]
    (message["thread_id"], message["seq"], message["id"], message["text"]) = (thread, seq, "\(thread).\(seq)", text)
    message["client_id"] = ClientID().rawValue
    message["event"] = event
    frame["object"] = message
    frame["thread_id"] = thread
}

func readUpTo(_ frame: inout [String: Any], _ cursor: Int) {
    var channel = frame["object"] as? [String: Any] ?? [:]
    channel["read_up_to"] = cursor
    frame["object"] = channel
}
