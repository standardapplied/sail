#if HAS_SQLITE
import Foundation
import SailAPI
import SailKitTestSupport
import SailLocalCopy
@testable import SailSync
import Testing

private let messages = "/v1/threads/\(sharedThread)/messages"

@MainActor
@Suite(.timeLimit(.minutes(1))) struct RepairTests {
    private func posting(unread: Bool = true) async throws -> (Rig, ClientID) {
        let rig = Rig()
        rig.hold { $0.path == messages }
        try rig.warm([Channel(id: channelID, name: "app", agentsPaused: false, unread: unread)]) { try $0.put(try recordedThread(last: 1, read: 1), at: Cursor(0)) }
        await rig.listen()
        let id = try rig.sync.send("Tests are green.", in: sharedThread)
        await rig.until { rig.server.held.count == 1 }
        return (rig, id)
    }

    @Test(arguments: [201, 200])
    func aPostIsPlacedWholeAtTheCursorOfItsOwnEventWhetherTheServerMadeItNowOrBeforeAndTheEchoChangesNothing(status: Int) async throws {
        let (rig, id) = try await posting()
        rig.server.release(try Wire.posted(client: id, event: 30, channelUnread: false, seq: 31, status: status))
        await rig.quiet()
        #expect(rig.copy.pending(in: sharedThread).isEmpty)
        #expect(rig.copy.thread(sharedThread)?.value.activity == 30 && rig.copy.thread(sharedThread)?.value.last.seq == 2, "at the event, not at Seq 31")
        #expect(rig.copy.channel(channelID)?.value.unread == false, "the channel as the post leaves it")
        let before = rig.copy.thread(sharedThread)
        await rig.hear(rig.echo(id, seq: 2, id: 30, text: "Tests are green."))
        #expect(rig.copy.thread(sharedThread)?.value.activity == 30 && rig.requested(messages) == 1)
        #expect(rig.copy.thread(sharedThread) == before, "the echo is the same fact: nothing changes")
    }

    @Test(arguments: [true, false])
    func theChannelAPostAnswerSaysIsTheChannelAfterItWhicheverItSays(unread: Bool) async throws {
        let (rig, id) = try await posting(unread: !unread)
        rig.server.release(try Wire.posted(client: id, event: 30, channelUnread: unread, seq: 31))
        await rig.quiet()
        #expect(rig.copy.channel(channelID)?.value.unread == unread)
    }

    @Test func theChannelThePostLeavesIsKeptAtTheAnswersSeqAndAnOlderEchoDoesNotTurnItUnreadAgain() async throws {
        let (rig, id) = try await posting()
        rig.server.release(try Wire.posted(client: id, event: 30, channelUnread: false, seq: 33))
        await rig.quiet()
        await rig.hear(rig.echo(id, seq: 2, id: 30, text: "Tests are green.", by: ada))
        #expect(rig.copy.channel(channelID)?.value.unread == false)
    }

    @Test func aMessageNotYetSentIsLookedForOnTheServerWhenAResetDropsWhatWasHeld() async throws {
        let rig = Rig()
        try rig.warm { try $0.put(try recordedThread(last: 1, read: 1), at: Cursor(0)) }
        await rig.listen()
        _ = try rig.sync.send("Tests are green.", in: sharedThread)
        await rig.until { rig.clock.pending.contains(.milliseconds(500)) }
        #expect(rig.requested("/v1/threads/\(sharedThread)") == 0)
        await rig.deliver(Wire.reset(cursor: 9))
        await rig.until { rig.requested("/v1/threads/\(sharedThread)") == 1 }
    }

    @Test func aPageCarriesTheMarkAndAChannelReadInEitherOrderLeavesTheThreadRead() async throws {
        for pageFirst in [true, false] {
            let rig = Rig()
            try rig.warm([Channel(id: channelID, name: "app", agentsPaused: false, unread: true)], at: 5) { try $0.put(try recordedThread(last: 2, read: 0), at: Cursor(5)) }
            rig.answer("GET", messages, try Wire.page(read: 2, seq: 29))
            await rig.listen()
            let read = Wire.change(28, "channel.changed", object: ["id": channelID, "name": "app", "agents_paused": false, "unread": false])
            if pageFirst { rig.sync.open(thread: sharedThread); await rig.quiet() }
            await rig.hear(read)
            if !pageFirst { rig.sync.open(thread: sharedThread); await rig.quiet() }
            #expect(rig.copy.thread(sharedThread)?.value.isUnread == false, "page first: \(pageFirst)")
        }
    }

    @Test func aResetOfAThreadNamesItsChannelAndLeavesTheOtherChannelsListsHeld() async throws {
        let rig = Rig()
        let other = Channel(id: "c-other", name: "other", agentsPaused: false, unread: false)
        try rig.warm([app, other]) { writer in
            _ = try writer.put(ThreadPage(threads: []), in: channelID, after: nil, at: Cursor(0))
            _ = try writer.put(ThreadPage(threads: []), in: "c-other", after: nil, at: Cursor(0))
        }
        await rig.listen()
        await rig.hear(Wire.reset(["channel_id": channelID, "thread_id": secretThread], cursor: 3))
        #expect(rig.copy.threads(in: channelID) == nil && rig.copy.threads(in: "c-other") != nil)
        await rig.hear(Wire.reset(["thread_id": secretThread], cursor: 4))
        #expect(rig.copy.threads(in: "c-other") == nil, "a thread named alone is not a scope of draft 11: read as all")
    }

    @Test(arguments: ["thread removed", "channel removed", "channel reset"])
    func aRemovalOrAResetTakesTheWordsOfWhatItTakesAway(what: String) async throws {
        let rig = Rig()
        try rig.warm { try $0.put(try recordedThread(id: spokenThread, last: 1, read: 1, turn: "\(spokenThread).1"), at: Cursor(0)) }
        await rig.listen()
        await rig.hear(try Wire.recorded("words"))
        #expect(rig.sync.spoken(in: spokenThread).count == 1)
        let channel: [String: Any] = ["id": channelID, "name": "app", "agents_paused": false, "unread": false]
        switch what {
        case "thread removed":
            var removed = try Wire.object("stream-thread-removed")
            removed["id"] = spokenThread
            await rig.hear(Wire.change(9, "thread.removed", thread: spokenThread, object: removed))
        case "channel removed": await rig.hear(Wire.change(9, "channel.removed", object: channel))
        default: await rig.hear(Wire.reset(["channel_id": channelID], cursor: 9))
        }
        #expect(rig.sync.spoken(in: spokenThread).isEmpty, "\(what)")
    }

    @Test func aFileReopenedMidChunkIsTakenUpFromTheFilesCursorAndNothingOfTheRestOfTheChunkSetsItAgain() async throws {
        let rig = Rig()
        try rig.warm()
        await rig.listen()
        rig.server.write(try Wire.recorded("channel-removed") + Wire.recorded("channel-added"))
        rig.copy.onChange(.reopened)
        await rig.opens(2)
        #expect(rig.statuses.contains(.catchingUp), "it says it is catching up again at once")
        #expect(rig.server.opened.last?.path == "/v1/stream?after=\(rig.copy.earliestCursor()?.value ?? -1)")
    }

    @Test func aWhateverAnswersInPlaceOfTheStreamEndsTheEngineAsNotAStream() async throws {
        let rig = Rig()
        try rig.warm()
        rig.server.openings = { _ in .status(200, headers: ["content-type": "text/html"]) }
        rig.sync.start()
        await rig.until { rig.sync.status == .notAStream }
        #expect(rig.clock.pending.isEmpty && rig.server.opened.count == 1)
    }

    @Test func theStatusSpeaksOfTheReplayAndNotOfAReadOfTheEnginesOwn() async throws {
        let rig = Rig(serving: ["channel-members"])
        try rig.warm()
        rig.hold { $0.path == rig.threadsPath }
        await rig.listen()
        rig.sync.open(channel: channelID)
        await rig.until { rig.server.held.count == 1 }
        #expect(rig.sync.status == .live)
    }

    @Test func anOpenChannelRemovedAndAddedAgainIsReadAgainWithItsOpenThreads() async throws {
        let rig = Rig(serving: ["channel-members", "thread", "thread-messages"])
        try rig.warm()
        var thread = try Wire.object("thread")
        thread["activity"] = 7
        rig.answer("GET", rig.threadsPath, try rig.page([thread], seq: 5))
        await rig.listen()
        rig.sync.open(channel: channelID)
        rig.sync.open(thread: sharedThread)
        await rig.quiet()
        #expect(rig.copy.threads(in: channelID) != nil && rig.copy.thread(sharedThread) != nil)
        let lists = rig.requested(rig.threadsPath)
        await rig.hear(try Wire.recorded("channel-removed"))
        #expect(rig.copy.threads(in: channelID) == nil)
        rig.answer("GET", rig.threadsPath, try rig.page([thread], seq: 20))
        rig.answer("GET", "/v1/threads/\(sharedThread)", HTTPResponse(status: 200, headers: ["seq": "20"], body: try Wire.exchange("thread").body))
        rig.answer("GET", "/v1/threads/\(sharedThread)/messages", try Wire.page(read: 2, seq: 20))
        await rig.hear(Wire.change(12, "channel.added", object: ["id": channelID, "name": "app", "agents_paused": false, "unread": false]))
        await rig.quiet()
        #expect(rig.requested(rig.threadsPath) == lists + 1, "the open channel added again is read: lists \(rig.requested(rig.threadsPath)) of \(lists)")
        #expect(rig.copy.thread(sharedThread) != nil && rig.copy.threads(in: channelID) != nil)
    }

    @Test func anOpenThreadTheListOfTheChannelAddedAgainDoesNotBringIsReadToo() async throws {
        let rig = Rig(serving: ["channel-members", "thread", "thread-messages"])
        try rig.warm()
        rig.answer("GET", rig.threadsPath, try rig.page([], seq: 5))
        await rig.listen()
        rig.sync.open(channel: channelID)
        rig.sync.open(thread: sharedThread)
        await rig.quiet()
        await rig.hear(try Wire.recorded("channel-removed"))
        #expect(rig.copy.thread(sharedThread) == nil)
        rig.answer("GET", rig.threadsPath, try rig.page([], seq: 20))
        rig.answer("GET", "/v1/threads/\(sharedThread)", HTTPResponse(status: 200, headers: ["seq": "20"], body: try Wire.exchange("thread").body))
        rig.answer("GET", "/v1/threads/\(sharedThread)/messages", try Wire.page(read: 2, seq: 20))
        await rig.hear(Wire.change(12, "channel.added", object: ["id": channelID, "name": "app", "agents_paused": false, "unread": false]))
        #expect(rig.copy.thread(sharedThread) != nil, "the thread a screen has open is held again though the first page does not carry it")
    }

    @Test func aChannelAddedThatNoScreenHasOpenIsNotRead() async throws {
        let rig = Rig()
        try rig.warm()
        await rig.listen()
        await rig.hear(try Wire.recorded("channel-removed"))
        let before = rig.server.requests.count
        await rig.hear(Wire.change(12, "channel.added", object: ["id": channelID, "name": "app", "agents_paused": false, "unread": false]))
        #expect(rig.server.requests.count == before)
    }

    @Test func anOpenChannelRemovedAndAddedAgainWhileItsReadIsInFlightIsReadOnceMoreWhenItEnds() async throws {
        let rig = Rig(serving: ["channel-members"])
        try rig.warm()
        rig.hold { $0.path == rig.threadsPath }
        await rig.listen()
        rig.sync.open(channel: channelID)
        await rig.until { rig.server.held.count == 1 }
        await rig.hear(try Wire.recorded("channel-removed"))
        await rig.hear(Wire.change(12, "channel.added", object: ["id": channelID, "name": "app", "agents_paused": false, "unread": false]))
        rig.server.release(try rig.page([], seq: 5))
        await rig.until { rig.server.held.count == 1 }
        #expect(rig.requested(rig.threadsPath) == 2, "the read in flight was of the channel as it was before it went: it is read once more")
        rig.server.release(try rig.page([], seq: 12))
        await rig.quiet()
        #expect(rig.copy.threads(in: channelID) != nil)
    }
}

#endif
