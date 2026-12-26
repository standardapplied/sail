import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailSession
import Testing

let ada = "fde_00000000000000000000000000000001"
let bob = "fde_00000000000000000000000000000002"
let nextThread = "00000000-0000-7000-8000-000000000004"

/// What the channels screens read of the store beyond the stream: members, failures, pages, the requests asked and the wait cut.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SessionReadsTests {
    @Test func aChannelIsReadWithItsMembersWhoNameItsAuthors() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await bench.open(channel: channelID)
        #expect(bench.store.members[channelID]?.map(\.name) == ["Ada Lovelace", "Bob"])
        #expect(bench.store.name(of: ada, in: channelID) == "Ada Lovelace")
        #expect(bench.store.name(of: "fde_00000000000000000000000000000009", in: channelID) == nil)
        #expect(bench.store.name(of: ada, in: elsewhere) == nil)
    }

    @Test func aMemberWhoLeftIsReplacedAndStillNamedAndOneWhoJoinedIsAdded() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await bench.open(channel: channelID, at: 2)
        stream.write(try Wire.frame("member-changed"))
        await bench.until { bench.store.members[channelID]?.last?.left == true }
        #expect(bench.store.members[channelID]?.count == 2 && bench.store.name(of: bob, in: channelID) == "Bob")
        stream.write(try Wire.frame("member-added", id: 15) { member(&$0, id: "fde_00000000000000000000000000000003", name: "Cy") })
        await bench.until { bench.store.members[channelID]?.count == 3 }
        #expect(bench.store.name(of: "fde_00000000000000000000000000000003", in: channelID) == "Cy")
    }

    @Test func aMemberEventAtOrBelowTheListsCursorIsNotAppliedAgain() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await bench.open(channel: channelID, at: 14)
        stream.write(try Wire.frame("member-changed"))
        await bench.until { bench.store.cursor == Cursor(14) }
        #expect(bench.store.members[channelID]?.last?.left == false)
    }

    @Test func aReadAgainReplacesTheMembersHeld() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await bench.open(channel: channelID)
        stream.write(try Wire.frame("member-added", id: 15) { member(&$0, id: "fde_00000000000000000000000000000003", name: "Cy") })
        await bench.until { bench.store.members[channelID]?.count == 3 }
        #expect(await bench.clock.sleeps.next() == SessionStore.silence)
        stream.writer.finish()
        bench.clock.advance(by: try #require(await bench.clock.sleeps.next()))
        try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 30))
        try await bench.answerChannel(at: 30)
        _ = try #require(await bench.desk.opened.next())
        #expect(bench.store.members[channelID]?.map(\.name) == ["Ada Lovelace", "Bob"])
    }

    @Test func aChannelTakenAwayTakesItsMembers() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await bench.open(channel: channelID)
        stream.write(try Wire.frame("channel-removed", id: 40))
        await bench.until { bench.store.cursor == Cursor(40) }
        #expect(bench.store.members[channelID] == nil && bench.store.threads[channelID] == nil)
    }

    @Test func aFailedReadOfAChannelIsSaidAskedAgainAndClearedByItsAnswer() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        bench.store.open(channel: channelID)
        try await bench.asked("GET /v1/channels/\(channelID)/threads?limit=50").reply(.failure(.unreachable("gone")))
        await bench.until { bench.store.failed[.channel(channelID)] != nil }
        #expect(bench.store.failed == [.channel(channelID): .unreachable("gone")] && bench.store.threads[channelID] == nil)
        bench.store.retry(.channel(channelID))
        #expect(bench.store.failed.isEmpty, "asked again, it is no longer said to have failed")
        try await bench.answerChannel()
        await bench.until { bench.store.threads[channelID] != nil }
        #expect(bench.store.failed.isEmpty)
    }

    /// The open channel, read again as the stream is, fails after the person opened it again and its read answered: the channel
    /// stays held at that newer answer.
    @Test func aChannelReadAgainThatFailsDoesNotUndoTheOpenThatAnsweredAfterIt() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        bench.store.open(channel: channelID)
        try await bench.asked("GET /v1/channels/\(channelID)/threads?limit=50").reply(.failure(.unreachable("gone")))
        await bench.until { bench.store.failed[.channel(channelID)] != nil }
        try await breakStream(bench, stream)
        try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 0))
        let again = try await bench.asked("GET /v1/channels/\(channelID)/threads?limit=50")
        bench.store.open(channel: channelID)
        try await bench.answerChannel()
        await bench.until { bench.store.threads[channelID] != nil }
        again.reply(.failure(.unreachable("gone")))
        _ = try #require(await bench.desk.opened.next())
        #expect(bench.store.failed.isEmpty && bench.store.listsAt[channelID] == Cursor(0) && bench.store.threads[channelID] != nil)
    }

    /// The same read answering instead, older than the open's: the open's answer stays held, at its cursor.
    @Test func aChannelReadAgainThatAnswersDoesNotReplaceTheOpenThatAnsweredAfterIt() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        bench.store.open(channel: channelID)
        try await bench.asked("GET /v1/channels/\(channelID)/threads?limit=50").reply(.failure(.unreachable("gone")))
        await bench.until { bench.store.failed[.channel(channelID)] != nil }
        try await breakStream(bench, stream)
        try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 2))
        let again = try await bench.asked("GET /v1/channels/\(channelID)/threads?limit=50")
        bench.store.open(channel: channelID)
        try await bench.answerChannel(at: 8)
        await bench.until { bench.store.listsAt[channelID] == Cursor(8) }
        again.answer(try Wire.answer("channel-threads", seq: 2))
        try await bench.asked("GET /v1/channels/\(channelID)/members").answer(try Wire.answer("channel-members", seq: 2))
        _ = try #require(await bench.desk.opened.next())
        #expect(bench.store.listsAt[channelID] == Cursor(8))
    }

    @Test func aThreadReadAgainThatAnswersDoesNotReplaceTheOpenThatAnsweredAfterIt() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        bench.store.open(thread: threadID)
        try await bench.asked("GET /v1/threads/\(threadID)").reply(.failure(.unreachable("gone")))
        await bench.until { bench.store.failed[.thread(threadID)] != nil }
        try await breakStream(bench, stream)
        try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 2))
        let again = try await bench.asked("GET /v1/threads/\(threadID)")
        bench.store.open(thread: threadID)
        try await bench.asked("GET /v1/threads/\(threadID)").answer(try Wire.answer("thread", seq: 8))
        try await bench.asked("GET /v1/threads/\(threadID)/messages?limit=50").answer(try Wire.answer("thread-messages", seq: 8))
        await bench.until { bench.store.threadAt == Cursor(8) }
        again.answer(try Wire.answer("thread", seq: 2))
        try await bench.asked("GET /v1/threads/\(threadID)/messages?limit=50").answer(try Wire.answer("thread-messages", seq: 2))
        _ = try #require(await bench.desk.opened.next())
        #expect(bench.store.threadAt == Cursor(8))
    }

    @Test func aFailedReadOfTheOpenThreadIsSaidAndAskedAgain() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        bench.store.open(thread: threadID)
        try await bench.asked("GET /v1/threads/\(threadID)").reply(.failure(.unreachable("gone")))
        await bench.until { bench.store.failed[.thread(threadID)] != nil }
        bench.store.retry(.thread(threadID))
        try await bench.asked("GET /v1/threads/\(threadID)").answer(try Wire.answer("thread", seq: 3))
        try await bench.asked("GET /v1/threads/\(threadID)/messages?limit=50").answer(try Wire.answer("thread-messages", seq: 3))
        await bench.until { bench.store.thread != nil }
        #expect(bench.store.failed.isEmpty)
    }

    /// The person not read at launch is said, and asked again at once on Try Again, without waiting out the wait.
    @Test func aFailedReadOfThePersonIsSaidAndAskedAgainAtOnce() async throws {
        let bench = Bench()
        bench.store.start()
        try await bench.asked("GET /v1/me").reply(.failure(.unreachable("gone")))
        #expect(await bench.clock.sleeps.next() == .milliseconds(500))
        #expect(bench.store.failed == [.me: .unreachable("gone")] && bench.store.connection == .reconnecting)
        bench.store.retry(.me)
        try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 0))
        _ = try #require(await bench.desk.opened.next())
        #expect(bench.store.failed.isEmpty && bench.store.me != nil)
    }

    /// A thread on two pages, moved between their reads, is held once.
    @Test func aChannelIsReadAPageAtATimeUntilItsLast() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        bench.store.open(channel: channelID)
        try await bench.asked("GET /v1/channels/\(channelID)/threads?limit=50").answer(try Wire.answer("channel-threads-first-page", seq: 25))
        try await bench.asked("GET /v1/channels/\(channelID)/members").answer(try Wire.answer("channel-members", seq: 25))
        await bench.until { bench.store.threads[channelID] != nil }
        #expect(bench.store.channelScreen(channelID, now: .now)?.more == true)
        bench.store.more(channel: channelID)
        bench.store.more(channel: channelID)
        let first = try recordedThread("channel-threads-first-page")
        try await bench.asked("GET /v1/channels/\(channelID)/threads?before=MzE&limit=50").answer(try Wire.answer("channel-threads-next-page", seq: 25) { page in
            page["threads"] = (page["threads"] as? [[String: Any]] ?? []) + [first]
        })
        await bench.until { bench.store.threads[channelID]?.count == 2 }
        #expect(bench.store.threads[channelID]?.map(\.id) == [nextThread, threadID])
        #expect(bench.store.channelScreen(channelID, now: .now)?.more == false)
        bench.store.more(channel: channelID)
        await bench.until { bench.store.running == 1 }
        #expect(bench.desk.asked.count == 0, "a second ask while the first is out, and one after the last page, ask nothing")
    }

    /// An event heard while a page is read, older than an event a held row took, is applied to the page's row it names.
    @Test func aPageReadAfterAnEventOfItsOwnRowTakesIt() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        bench.store.open(channel: channelID)
        try await bench.asked("GET /v1/channels/\(channelID)/threads?limit=50").answer(try Wire.answer("channel-threads-first-page", seq: 25))
        try await bench.asked("GET /v1/channels/\(channelID)/members").answer(try Wire.answer("channel-members", seq: 25))
        await bench.until { bench.store.threads[channelID] != nil }
        bench.store.more(channel: channelID)
        let page = try await bench.asked("GET /v1/channels/\(channelID)/threads?before=MzE&limit=50")
        stream.write(
            try Wire.frame("thread-changed", id: 28) { rename(&$0, threadID, "Renamed", activity: 7) },
            try Wire.frame("thread-changed", id: 30) { rename(&$0, nextThread, "Moved", activity: 25) }
        )
        await bench.until { bench.store.cursor == Cursor(30) }
        page.answer(try Wire.answer("channel-threads-next-page", seq: 26))
        await bench.until { bench.store.threads[channelID]?.count == 2 }
        #expect(bench.store.threads[channelID]?.map(\.title) == ["Moved", "Renamed"])
    }

    /// The store asks what WIRE.md says a client asks, as the recorded exchanges asked it, so a drive can answer from them.
    @Test func theRequestsAskedAreTheRecordedOnes() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await bench.open(channel: channelID)
        try await bench.open(thread: threadID)
        let recorded = try ["me", "channel-threads", "channel-members", "thread", "thread-messages"].map { name in
            let exchange = try Exchange(name, in: "wire")
            return "\(exchange.method) \(exchange.path)"
        }
        #expect(bench.gets == recorded)
    }

    @Test func aReconnectNowCutsTheWait() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        #expect(await bench.clock.sleeps.next() == SessionStore.silence)
        stream.writer.finish()
        #expect(await bench.clock.sleeps.next() == .milliseconds(500))
        bench.store.reconnectNow()
        try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 2))
        _ = try #require(await bench.desk.opened.next())
        #expect(bench.clock.now == .zero)
    }

    /// The stream is live without a gap while it was heard within its silence: each frame heard keeps it so; the silence passed (a
    /// sleep, which the clock counts) it is not, at once, though the store has yet to take the stream as lost; and not while it
    /// reconnects.
    @Test func theStreamIsLiveWithoutAGapOnlyWhileItIsHeard() async throws {
        let bench = Bench()
        #expect(!bench.store.liveWithoutGap)
        let stream = try await bench.launch()
        #expect(bench.store.liveWithoutGap)
        #expect(await bench.clock.sleeps.next() == SessionStore.silence)
        bench.clock.advance(by: SessionStore.silence - .seconds(1))
        #expect(bench.store.liveWithoutGap)
        stream.write(try Wire.frame("channel-changed", id: 5))
        await bench.until { bench.store.cursor == Cursor(5) }
        bench.clock.advance(by: .seconds(2))
        #expect(bench.store.liveWithoutGap, "a frame heard did not keep the stream live")
        bench.clock.advance(by: SessionStore.silence)
        #expect(bench.store.connection == .live && !bench.store.liveWithoutGap, "a silence past the stream's own was taken as no gap")
        await bench.until { bench.store.connection == .reconnecting }
        #expect(!bench.store.liveWithoutGap)
    }

    /// The open thread whose read again after a break failed is held at no cursor and takes no event, so the store holds no current
    /// word of it though the stream went live again; another thread it never held current either.
    @Test func aThreadWhoseReadAgainFailedIsNotHeldCurrent() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await bench.open(thread: threadID)
        #expect(bench.store.holdsCurrent(thread: threadID) && !bench.store.holdsCurrent(thread: elsewhere))
        try await breakStream(bench, stream)
        try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 20))
        try await bench.asked("GET /v1/threads/\(threadID)").reply(.failure(.unreachable("gone")))
        let opened = try #require(await bench.desk.opened.next())
        opened.write(Wire.hello(), Wire.live(cursor: 20))
        await bench.until { bench.store.connection == .live }
        #expect(bench.store.liveWithoutGap && bench.store.thread != nil && !bench.store.holdsCurrent(thread: threadID))
    }

    /// A frame skipped as unreadable while the stream stays live is a gap: nothing held is current from then until the stream is
    /// live again, its reads answered.
    @Test func aFrameSkippedAsUnreadableIsAGapUntilTheStreamIsLiveAgain() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await bench.open(thread: threadID)
        stream.write(try Wire.frame("computer-changed-running", id: 5) { frame in
            (frame["thread_id"], frame["channel_id"]) = (threadID, channelID)
            frame["object"] = ["kind": 7, "state": 7]
        })
        stream.write(try Wire.frame("channel-changed", id: 6))
        await bench.until { bench.store.cursor == Cursor(6) }
        #expect(bench.store.connection == .live && !bench.store.liveWithoutGap && !bench.store.holdsCurrent(thread: threadID))
        try await breakStream(bench, stream)
        try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 20))
        try await bench.asked("GET /v1/threads/\(threadID)").answer(try Wire.answer("thread", seq: 20))
        try await bench.asked("GET /v1/threads/\(threadID)/messages?limit=50").answer(try Wire.answer("thread-messages", seq: 20))
        let opened = try #require(await bench.desk.opened.next())
        opened.write(Wire.hello(), Wire.live(cursor: 20))
        await bench.until { bench.store.connection == .live }
        #expect(bench.store.holdsCurrent(thread: threadID))
    }

    /// An agent's words, one frame every 50 ms, say they changed what was said and nothing else.
    @Test func aBurstOfWordsSaysOnlyWhatWasSaid() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await bench.open(thread: turnThread, "thread-turn-open", "thread-messages-turn")
        await bench.until { bench.store.running == 1 }
        let mark = bench.said.count
        stream.write(words(1, " one"), words(2, " two"), words(3, " three"))
        await bench.until { bench.store.spoken?.text == "done one two three" }
        #expect(Array(bench.said[mark...]) == [.spoken, .spoken, .spoken])
    }
}

func member(_ frame: inout [String: Any], id: String, name: String) {
    var member = frame["object"] as? [String: Any] ?? [:]
    member["id"] = id
    member["name"] = name
    frame["object"] = member
}

func rename(_ frame: inout [String: Any], _ id: String, _ title: String, activity: Int) {
    var thread = frame["object"] as? [String: Any] ?? [:]
    thread["id"] = id
    thread["title"] = title
    thread["activity"] = activity
    frame["object"] = thread
}

func words(_ index: Int, _ text: String) -> [UInt8] {
    Wire.sse("words", ["agent": "claude-code", "index": index, "schema_version": 1, "text": text, "thread_id": turnThread, "turn_id": "\(turnThread).1"])
}
