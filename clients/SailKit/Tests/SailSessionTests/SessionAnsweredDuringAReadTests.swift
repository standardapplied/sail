import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailSession
import Testing

/// A command answered while a read of what it changed is on its way, the read having been taken before the command: the read does
/// not take back what the answer placed, and the events the answer stands above, replayed after it, change nothing it placed.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SessionAnsweredDuringAReadTests {
    /// A thread started as the stream drops is answered while its channel is read again: it stays listed, and its events, replayed
    /// on the next connection, raise its activity and ask nothing (the live check lost such a thread, seed 6, operation 572).
    @Test func aThreadStartedWhileItsListIsReadAgainStaysListed() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await bench.open(channel: channelID)
        try await breakStream(bench, stream)
        try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 30))
        let list = try await bench.asked("GET /v1/channels/\(channelID)/threads?limit=50")
        let id = try #require(bench.store.startThread(in: channelID, text: "Ready to ship."))
        try await bench.asked("POST /v1/channels/\(channelID)/threads").answer(try Wire.answer("thread-created", seq: 33) { thread in
            thread = started(id, thread)
            thread["activity"] = 33
        })
        await bench.until { bench.store.threads[channelID]?.first?.clientID == id }
        list.answer(try Wire.answer("channel-threads", seq: 31))
        try await bench.asked("GET /v1/channels/\(channelID)/members").answer(try Wire.answer("channel-members", seq: 31))
        let again = try #require(await bench.desk.opened.next())
        again.write(
            Wire.hello(),
            try Wire.frame("thread-added", id: 32) { frame in
                var thread = started(id, frame["object"])
                thread["activity"] = 32
                frame["object"] = thread
            },
            try Wire.frame("message-added", id: 33) { line(&$0, nextThread, seq: 1, event: 33, text: "Ready to ship.") },
            Wire.live(cursor: 33)
        )
        await bench.until { bench.store.connection == .live }
        #expect(bench.store.threads[channelID]?.map(\.id) == [nextThread, threadID] && bench.store.threads[channelID]?.first?.activity == 33)
        #expect(bench.desk.asked.count == 0 && bench.store.pending.isEmpty)
    }

    /// A read mark, and a post, answered while the open thread is read again: the thread stays read as far as the answer says, and
    /// the post is held once.
    @Test(arguments: [true, false])
    func aMarkOrAPostAnsweredWhileTheThreadIsReadAgainHolds(_ mark: Bool) async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await bench.open(thread: threadID)
        try await breakStream(bench, stream)
        try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 30))
        let read = try await bench.asked("GET /v1/threads/\(threadID)")
        if mark {
            bench.store.read(thread: threadID, through: 2)
            try await bench.asked("POST /v1/threads/\(threadID):read").answer(try Wire.answer("thread-read", seq: 33) { $0["last_read_seq"] = 2 })
            await bench.until { bench.store.thread?.lastReadSeq == 2 }
        } else {
            let id = try #require(bench.store.post("Ready."))
            try await bench.asked("POST /v1/threads/\(threadID)/messages").answer(try Wire.answer("message-posted", seq: 33) { answer in
                answer = posted(id, answer)
                (answer["author"], answer["event"]) = (bob, 33)
            })
            await bench.until { bench.store.pending.isEmpty }
        }
        read.answer(try Wire.answer("thread", seq: 31))
        try await bench.asked("GET /v1/threads/\(threadID)/messages?limit=50").answer(try Wire.answer("thread-messages", seq: 31))
        let again = try #require(await bench.desk.opened.next())
        again.write(Wire.hello())
        if !mark {
            again.write(try Wire.frame("message-added", id: 33) { frame in
                var message = posted(ClientID(), frame["object"])
                (message["author"], message["event"]) = (bob, 33)
                frame["object"] = message
            })
        }
        again.write(Wire.live(cursor: 33))
        await bench.until { bench.store.connection == .live }
        #expect(bench.store.thread?.lastReadSeq == (mark ? 2 : 3) && bench.store.messages.map(\.seq) == (mark ? [1, 2] : [1, 2, 3]))
        #expect(bench.desk.asked.count == 0)
    }

    /// A channel read answered while a thread of it is being opened, and its list read: the read, taken before, holds them read as
    /// far as the channel read says (the live check, seed 11, operation 643).
    @Test func aChannelReadAnsweredWhileItsThreadIsOpenedHolds() async throws {
        let bench = Bench()
        _ = try await bench.launch(unread: true)
        bench.store.open(channel: channelID)
        let list = try await bench.asked("GET /v1/channels/\(channelID)/threads?limit=50")
        bench.store.open(thread: threadID)
        let thread = try await bench.asked("GET /v1/threads/\(threadID)")
        bench.store.read(channel: channelID, upTo: Cursor(8))
        try await bench.asked("POST /v1/channels/\(channelID):read").answer(try Wire.answer("channel-read", seq: 9))
        await bench.until { bench.store.me?.channels.first?.unread == false }
        list.answer(try Wire.answer("channel-threads", seq: 7))
        try await bench.asked("GET /v1/channels/\(channelID)/members").answer(try Wire.answer("channel-members", seq: 7))
        thread.answer(try Wire.answer("thread", seq: 7))
        try await bench.asked("GET /v1/threads/\(threadID)/messages?limit=50").answer(try Wire.answer("thread-messages", seq: 7))
        await bench.until { bench.store.thread != nil && bench.store.threads[channelID] != nil && bench.store.running == 1 }
        #expect(bench.store.thread?.lastReadSeq == 2 && bench.store.threads[channelID]?.first?.lastReadSeq == 2)
    }

    /// A channel read answered while the list's next page, and a thread moved up past the pages, are read: both, read before it, are
    /// held read as far as it says.
    @Test func aChannelReadAnsweredWhileAPageAndARowAreReadHolds() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        bench.store.open(channel: channelID)
        try await bench.answerChannel(at: 0) { $0["next"] = "Nw" }
        await bench.until { bench.store.threads[channelID] != nil }
        bench.store.more(channel: channelID)
        let page = try await bench.asked("GET /v1/channels/\(channelID)/threads?before=Nw&limit=50")
        stream.write(try Wire.frame("message-added", id: 8) { line(&$0, nextThread, seq: 2, event: 8, text: "Moved up.") })
        let alone = try await bench.asked("GET /v1/threads/\(nextThread)")
        bench.store.read(channel: channelID, upTo: Cursor(8))
        try await bench.asked("POST /v1/channels/\(channelID):read").answer(try Wire.answer("channel-read", seq: 9))
        await bench.until { bench.store.me?.channels.first?.unread == false }
        let recorded = try recordedThread()
        page.answer(try Wire.answer("channel-threads", seq: 7) { $0["threads"] = [row(recorded, "00000000-0000-7000-8000-000000000006", activity: 2, author: ada, read: 0)] })
        await bench.until { bench.store.threads[channelID]?.count == 2 }
        alone.answer(try Wire.answer("thread", seq: 8) { $0 = row(recorded, nextThread, activity: 8, author: ada, read: 0) })
        await bench.until { bench.store.threads[channelID]?.count == 3 && bench.store.running == 1 }
        #expect(bench.store.threads[channelID]?.map { $0.lastReadSeq } == [2, 2, 2])
    }

    /// The person's own channel read, heard after the person was read again above it: `GET /v1/me` says no `read_up_to`, so the
    /// event still reads the channel's threads.
    @Test func aChannelReadHeardBelowThePersonsReadStillReadsItsThreads() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await bench.open(channel: channelID)
        bench.store.readMe()
        try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 25) { me in
            me["channels"] = [["id": channelID, "name": "app", "agents_paused": false, "unread": false]]
        })
        await bench.until { bench.store.me?.channels.first?.unread == false && bench.store.running == 1 }
        stream.write(try Wire.frame("channel-changed", id: 21))
        await bench.until { bench.store.cursor == Cursor(21) }
        #expect(bench.store.threads[channelID]?.first?.lastReadSeq == 2)
    }

    /// A stop answered while the thread is read again: the read, taken before, does not bring back the turn's words.
    @Test func aStopAnsweredWhileTheThreadIsReadAgainLeavesNoWords() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await bench.open(thread: turnThread, "thread-turn-open", "thread-messages-turn")
        #expect(bench.store.spoken != nil)
        try await breakStream(bench, stream)
        try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 30))
        let read = try await bench.asked("GET /v1/threads/\(turnThread)")
        bench.store.interrupt()
        try await bench.asked("POST /v1/threads/\(turnThread):interrupt").answer(try Wire.answer("thread-turn-open", seq: 33) { $0["turn"] = nil })
        await bench.until { bench.store.thread?.turn == nil }
        read.answer(try Wire.answer("thread-turn-open", seq: 31))
        try await bench.asked("GET /v1/threads/\(turnThread)/messages?limit=50").answer(try Wire.answer("thread-messages-turn", seq: 31))
        try #require(await bench.desk.opened.next()).write(Wire.hello(), Wire.live(cursor: 33))
        await bench.until { bench.store.connection == .live }
        #expect(bench.store.thread?.turn == nil && bench.store.spoken == nil)
    }

    /// The open thread's mark answered while its channel's list is first read, the list taken before the mark: the mark was placed on
    /// the open thread alone, so its floor is the open thread's, and the person's own `thread.read`, heard meanwhile, mends the row.
    @Test func aMarkAnsweredWhileTheListIsFirstReadMendsTheRow() async throws {
        let bench = Bench()
        let stream = try await bench.launch(unread: true)
        bench.store.open(channel: channelID)
        let list = try await bench.asked("GET /v1/channels/\(channelID)/threads?limit=50")
        try await bench.open(thread: threadID, at: 7)
        try await markRead(bench, through: 2, at: 9)
        stream.write(try readEvent(9, read: 2))
        await bench.until { bench.store.cursor == Cursor(9) }
        list.answer(try Wire.answer("channel-threads", seq: 7))
        try await bench.asked("GET /v1/channels/\(channelID)/members").answer(try Wire.answer("channel-members", seq: 7))
        await bench.until { bench.store.threads[channelID] != nil && bench.store.running == 1 }
        #expect(bench.store.thread?.lastReadSeq == 2 && bench.store.threads[channelID]?.first?.lastReadSeq == 2 && bench.desk.asked.count == 0)
    }

    /// The same while the next page, which lists the open thread, is read.
    @Test func aMarkAnsweredWhileTheNextPageIsReadMendsItsRow() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        let recorded = try recordedThread()
        bench.store.open(channel: channelID)
        try await bench.answerChannel(at: 7) {
            $0["next"] = "Nw"
            $0["threads"] = [row(recorded, another, activity: 7, author: ada, read: 2)]
        }
        await bench.until { bench.store.threads[channelID] != nil }
        try await bench.open(thread: threadID, at: 7)
        bench.store.more(channel: channelID)
        let page = try await bench.asked("GET /v1/channels/\(channelID)/threads?before=Nw&limit=50")
        try await markRead(bench, through: 2, at: 9)
        stream.write(try readEvent(9, read: 2))
        await bench.until { bench.store.cursor == Cursor(9) }
        page.answer(try Wire.answer("channel-threads", seq: 7) { $0["threads"] = [row(recorded, threadID, activity: 5, author: ada, read: 0)] })
        await bench.until { bench.store.threads[channelID]?.count == 2 && bench.store.running == 1 }
        #expect(bench.store.threads[channelID]?.first { $0.id == threadID }?.lastReadSeq == 2 && bench.desk.asked.count == 0)
    }

    /// The same while the open thread's row, moved up past the pages held, is read alone.
    @Test func aMarkAnsweredWhileTheRowIsReadMendsIt() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        let recorded = try recordedThread()
        bench.store.open(channel: channelID)
        try await bench.answerChannel(at: 7) { $0["threads"] = [row(recorded, another, activity: 6, author: ada, read: 2)] }
        await bench.until { bench.store.threads[channelID] != nil }
        try await bench.open(thread: threadID, at: 7)
        stream.write(try Wire.frame("message-added", id: 8) { line(&$0, threadID, seq: 3, event: 8, text: "Moved up.") })
        let alone = try await bench.asked("GET /v1/threads/\(threadID)")
        await bench.until { bench.store.messages.count == 3 }
        bench.store.read(thread: threadID, through: 3)
        try await bench.asked("POST /v1/threads/\(threadID):read").answer(try Wire.answer("thread-read", seq: 10) { thread in
            moved(&thread, read: 3)
        })
        await bench.until { bench.store.thread?.lastReadSeq == 3 }
        stream.write(try readEvent(9, read: 3, lastSeq: 3, activity: 8))
        await bench.until { bench.store.cursor == Cursor(9) }
        alone.answer(try Wire.answer("thread", seq: 8) { thread in moved(&thread, read: 0) })
        await bench.until { bench.store.threads[channelID]?.count == 2 && bench.store.running == 1 }
        #expect(bench.store.thread?.lastReadSeq == 3 && bench.store.threads[channelID]?.first { $0.id == threadID }?.lastReadSeq == 3)
        #expect(bench.desk.asked.count == 0)
    }

    /// Mirrored: a mark answered while the thread, opened again, is shown at no cursor is placed on its row alone; the thread's read,
    /// taken before, lands, and the person's own `thread.read` mends it, and no mark is owed again.
    @Test func aMarkAnsweredWhileTheThreadIsOpenedAgainMendsIt() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await bench.open(channel: channelID)
        try await bench.open(thread: threadID)
        bench.store.read(thread: threadID, through: 2)
        let mark = try await bench.asked("POST /v1/threads/\(threadID):read")
        try await bench.open(thread: turnThread, "thread-turn-open", "thread-messages-turn")
        bench.store.open(thread: threadID)
        let read = try await bench.asked("GET /v1/threads/\(threadID)")
        mark.answer(try Wire.answer("thread-read", seq: 9) { ($0["last_read_seq"], $0["channel"]) = (2, ["id": channelID, "unread": false]) })
        await bench.until { bench.store.threads[channelID]?.first?.lastReadSeq == 2 }
        stream.write(try readEvent(9, read: 2))
        await bench.until { bench.store.cursor == Cursor(9) }
        read.answer(try Wire.answer("thread", seq: 7))
        try await bench.asked("GET /v1/threads/\(threadID)/messages?limit=50").answer(try Wire.answer("thread-messages", seq: 7))
        await bench.until { bench.store.thread != nil && bench.store.running == 1 }
        #expect(bench.store.thread?.lastReadSeq == 2)
    }

    /// Mirrored: a stop answered while the thread, opened again, is shown at no cursor is placed on its row alone; the thread's read,
    /// taken before with the turn open, lands, and the turn's closing `thread.changed` mends it.
    @Test func aStopAnsweredWhileTheThreadIsOpenedAgainMendsIt() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        let recorded = try recordedThread()
        bench.store.open(channel: elsewhere)
        try await bench.answerChannel(elsewhere, at: 0) { page in
            var turn = row(recorded, turnThread, activity: 9, author: ada, read: 0)
            turn["channel_id"] = elsewhere
            page["threads"] = [turn]
        }
        await bench.until { bench.store.threads[elsewhere] != nil }
        try await bench.open(thread: turnThread, "thread-turn-open", "thread-messages-turn")
        bench.store.interrupt()
        let stop = try await bench.asked("POST /v1/threads/\(turnThread):interrupt")
        try await bench.open(thread: threadID)
        bench.store.open(thread: turnThread)
        let read = try await bench.asked("GET /v1/threads/\(turnThread)")
        stop.answer(try Wire.answer("thread-turn-open", seq: 13) { $0["turn"] = nil })
        await bench.until { bench.store.running == 2 }
        stream.write(try Wire.frame("thread-changed-turn-closed", id: 13))
        await bench.until { bench.store.cursor == Cursor(13) }
        read.answer(try Wire.answer("thread-turn-open", seq: 11))
        try await bench.asked("GET /v1/threads/\(turnThread)/messages?limit=50").answer(try Wire.answer("thread-messages-turn", seq: 11))
        await bench.until { bench.store.thread != nil && bench.store.running == 1 }
        #expect(bench.store.thread?.turn == nil && bench.store.spoken == nil)
    }

    /// A row read asked by a channel read is on its way when a higher channel read is told: the answer, taken before the higher one,
    /// is read again once, whether that read answers or fails, and the same cursor told again asks nothing more.
    @Test(arguments: [true, false])
    func aRowReadTakenBeforeAHigherChannelReadIsAskedOnceMore(_ answers: Bool) async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        let recorded = try recordedThread()
        bench.store.open(channel: channelID)
        try await bench.answerChannel(at: 20) { $0["threads"] = [row(recorded, threadID, activity: 30, author: ada, read: 0)] }
        await bench.until { bench.store.threads[channelID] != nil }
        stream.write(try Wire.frame("channel-changed", id: 31) { readUpTo(&$0, 6) })
        let first = try await bench.asked("GET /v1/threads/\(threadID)")
        stream.write(try Wire.frame("channel-changed", id: 32) { readUpTo(&$0, 20) })
        await bench.until { bench.store.cursor == Cursor(32) }
        first.answer(try Wire.answer("thread", seq: 31) { $0 = row($0, threadID, activity: 30, author: ada, read: 0) })
        let second = try await bench.asked("GET /v1/threads/\(threadID)")
        if answers {
            second.answer(try Wire.answer("thread", seq: 32) { $0 = row($0, threadID, activity: 30, author: ada, read: 1) })
        } else {
            second.reply(.failure(.unreachable("gone")))
        }
        await bench.until { bench.store.running == 1 }
        stream.write(try Wire.frame("channel-changed", id: 33) { readUpTo(&$0, 20) })
        await bench.until { bench.store.cursor == Cursor(33) && bench.store.running == 1 }
        #expect(bench.store.threads[channelID]?.first?.lastReadSeq == (answers ? 1 : 0))
        #expect(bench.gets.filter { $0 == "GET /v1/threads/\(threadID)" }.count == 2 && bench.desk.asked.count == 0)
    }

    /// A thread read again for its mark after a rise, that fails, is not asked again for the same rise when another read taken before
    /// the rise lands: one further ask a rise, until the cursor rises again.
    @Test func aFailedReadForAMarkIsNotAskedAgainForTheSameRise() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        let recorded = try recordedThread()
        bench.store.open(channel: channelID)
        try await bench.answerChannel(at: 20) { $0["threads"] = [row(recorded, threadID, activity: 30, author: ada, read: 0)] }
        await bench.until { bench.store.threads[channelID] != nil }
        bench.store.open(thread: threadID)
        let open = try await bench.asked("GET /v1/threads/\(threadID)")
        stream.write(try Wire.frame("channel-changed", id: 31) { readUpTo(&$0, 6) })
        let first = try await bench.asked("GET /v1/threads/\(threadID)")
        stream.write(try Wire.frame("channel-changed", id: 32) { readUpTo(&$0, 20) })
        await bench.until { bench.store.cursor == Cursor(32) }
        first.answer(try Wire.answer("thread", seq: 31) { $0 = row($0, threadID, activity: 30, author: ada, read: 0) })
        try await bench.asked("GET /v1/threads/\(threadID)").reply(.failure(.unreachable("gone")))
        await bench.until { !bench.store.asking.contains(.init(scope: .row(threadID))) }
        open.answer(try Wire.answer("thread", seq: 31) { $0 = row($0, threadID, activity: 30, author: ada, read: 0) })
        try await bench.asked("GET /v1/threads/\(threadID)/messages?limit=50").answer(try Wire.answer("thread-messages", seq: 31))
        await bench.until { bench.store.thread != nil && bench.store.running == 1 }
        #expect(bench.gets.filter { $0 == "GET /v1/threads/\(threadID)" }.count == 3 && bench.desk.asked.count == 0)
    }

    /// A list, a next page or a thread read taken before a channel read rose, landing after it with a thread unread past its cursor:
    /// the thread is read again for its mark, once.
    @Test(arguments: ["list", "page", "thread"])
    func aReadTakenBeforeAChannelReadRoseAsksForTheMarkOnce(_ read: String) async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        let recorded = try recordedThread()
        let moved = row(recorded, threadID, activity: 30, author: ada, read: 0)
        bench.store.open(channel: channelID)
        if read == "list" {
            let list = try await bench.asked("GET /v1/channels/\(channelID)/threads?limit=50")
            stream.write(try Wire.frame("channel-changed", id: 31) { readUpTo(&$0, 20) })
            await bench.until { bench.store.cursor == Cursor(31) }
            list.answer(try Wire.answer("channel-threads", seq: 20) { $0["threads"] = [moved] })
            try await bench.asked("GET /v1/channels/\(channelID)/members").answer(try Wire.answer("channel-members", seq: 20))
        } else {
            try await bench.answerChannel(at: 20) { page in
                page["threads"] = [row(recorded, another, activity: 25, author: ada, read: 2)]
                page["next"] = "MjU"
            }
            await bench.until { bench.store.threads[channelID] != nil }
            if read == "page" {
                bench.store.more(channel: channelID)
                let page = try await bench.asked("GET /v1/channels/\(channelID)/threads?before=MjU&limit=50")
                stream.write(try Wire.frame("channel-changed", id: 31) { readUpTo(&$0, 20) })
                await bench.until { bench.store.cursor == Cursor(31) }
                page.answer(try Wire.answer("channel-threads", seq: 20) { $0["threads"] = [moved] })
            } else {
                bench.store.open(thread: threadID)
                let thread = try await bench.asked("GET /v1/threads/\(threadID)")
                stream.write(try Wire.frame("channel-changed", id: 31) { readUpTo(&$0, 20) })
                await bench.until { bench.store.cursor == Cursor(31) }
                thread.answer(try Wire.answer("thread", seq: 20) { $0 = moved })
                try await bench.asked("GET /v1/threads/\(threadID)/messages?limit=50").answer(try Wire.answer("thread-messages", seq: 20))
            }
        }
        try await bench.asked("GET /v1/threads/\(threadID)").answer(try Wire.answer("thread", seq: 32) { $0 = row($0, threadID, activity: 30, author: ada, read: 1) })
        await bench.until { bench.store.running == 1 && bench.store.threads[channelID]?.first { $0.id == threadID }.map { $0.lastReadSeq == 1 } ?? (bench.store.thread?.lastReadSeq == 1) }
        #expect(bench.desk.asked.count == 0)
    }

    /// A channel read answered while the person is read again: the channel stays read, and so do its threads, listed and open.
    @Test func aChannelReadAnsweredWhileThePersonIsReadAgainHolds() async throws {
        let bench = Bench()
        let stream = try await bench.launch(unread: true)
        try await bench.open(channel: channelID)
        try await bench.open(thread: threadID)
        try await breakStream(bench, stream)
        let me = try await bench.asked("GET /v1/me")
        bench.store.read(channel: channelID, upTo: Cursor(8))
        try await bench.asked("POST /v1/channels/\(channelID):read").answer(try Wire.answer("channel-read", seq: 9))
        await bench.until { bench.store.me?.channels.first?.unread == false }
        me.answer(try Wire.answer("me", seq: 8))
        try await bench.answerChannel(at: 8)
        try await bench.asked("GET /v1/threads/\(threadID)").answer(try Wire.answer("thread", seq: 8))
        try await bench.asked("GET /v1/threads/\(threadID)/messages?limit=50").answer(try Wire.answer("thread-messages", seq: 8))
        try #require(await bench.desk.opened.next()).write(Wire.hello(), Wire.live(cursor: 9))
        await bench.until { bench.store.connection == .live }
        #expect(bench.store.me?.channels.first?.unread == false && bench.store.thread?.lastReadSeq == 2)
        #expect(bench.store.threads[channelID]?.first?.lastReadSeq == 2)
    }
}

private let another = "00000000-0000-7000-8000-000000000006"

/// The person's own `thread.read` of the recorded thread at `id`: read through `read`, its last message `lastSeq`.
private func readEvent(_ id: Int, read: Int, lastSeq: Int = 2, activity: Int = 7) throws -> [UInt8] {
    let recorded = try recordedThread()
    return try Wire.frame("thread-read", id: id) { frame in
        var thread = row(recorded, threadID, activity: activity, author: ada, read: read)
        thread["last"] = ["seq": lastSeq, "author": ada, "text": "Moved up.", "at": "2026-11-11T09:00:00.656Z"]
        thread["channel"] = ["id": channelID, "unread": false]
        frame["object"] = thread
        frame["thread_id"] = threadID
    }
}

/// The recorded thread moved up by its message 3 at event 8, read through `read`.
private func moved(_ thread: inout [String: Any], read: Int) {
    thread["activity"] = 8
    thread["last"] = ["seq": 3, "author": ada, "text": "Moved up.", "at": "2026-11-11T09:00:00.656Z"]
    thread["last_read_seq"] = read
    thread["channel"] = ["id": channelID, "unread": false]
}

/// Marks the open thread read through `seq`, answered at `at`.
@MainActor
private func markRead(_ bench: Bench, through seq: Int, at: Int) async throws {
    bench.store.read(thread: threadID, through: seq)
    try await bench.asked("POST /v1/threads/\(threadID):read").answer(try Wire.answer("thread-read", seq: at) {
        ($0["last_read_seq"], $0["channel"]) = (seq, ["id": channelID, "unread": false])
    })
    await bench.until { bench.store.thread?.lastReadSeq == seq }
}
