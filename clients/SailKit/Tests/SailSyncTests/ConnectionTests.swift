#if HAS_SQLITE
import Foundation
import SailAPI
import SailEvents
import SailKitTestSupport
import SailLocalCopy
@testable import SailSync
import Testing

extension Rig {
    func opens(_ count: Int) async {
        await until { server.opened.count >= count }
    }

    /// The engine waits `length` before asking again; the clock moves that far.
    func wait(_ length: Duration) async {
        await until { clock.pending.contains(length) }
        clock.advance(by: length)
    }
}

@MainActor
@Suite(.timeLimit(.minutes(1))) struct ConnectionTests {
    @Test func withNothingHeldThePersonIsReadFirstAndTheStreamOpensAfterWhatThatReadIsTrueAt() async throws {
        let rig = Rig(serving: ["me"])
        let seen = Seen()
        rig.server.openings = { [server = rig.server] request in
            seen.at = server.requests.map(\.path)
            return .stream
        }
        rig.sync.start()
        await rig.opens(1)
        #expect(seen.at == ["/v1/me"])
        #expect(rig.server.opened.map(\.path) == ["/v1/stream?after=7"])
    }

    /// A read asked while the person is being read for a stream from nothing may be answered as of before that read, and the stream
    /// tells only what came after it: the read is asked again after the hello.
    @Test func aReadInFlightWhenTheStreamStartsFromNothingIsAskedAgainAfterTheHello() async throws {
        let rig = Rig()
        let channel: [String: Any] = ["id": channelID, "name": "app", "agents_paused": false, "unread": false]
        rig.answer("GET", "/v1/me", try Wire.me(channels: [channel], seq: 7))
        rig.answer("GET", rig.threadsPath, try rig.page([], seq: 9))
        let me = First(), list = First()
        rig.hold { ($0.path == "/v1/me" && me.take()) || ($0.path == rig.threadsPath && list.take()) }
        rig.sync.start()
        await rig.until { rig.server.held.count == 1 }
        rig.sync.open(channel: channelID)
        await rig.until { rig.server.held.count == 2 }
        rig.server.release(try Wire.me(channels: [channel], seq: 9))
        await rig.opens(1)
        rig.server.release(try rig.page([], seq: 5))
        await rig.connect(cursor: 9)
        await rig.quiet()
        #expect(rig.requested(rig.threadsPath) == 2, "the list asked before the stream's start is asked again: \(rig.paths)")
        #expect(rig.copy.threads(in: channelID)?.cursor.value == 9, "the list held is the one asked after the start")
    }

    /// The same for what is sent: its answer may be as of before the start too, so it is sent again, under the same client id.
    @Test func aSendInFlightWhenTheStreamStartsFromNothingIsSentAgain() async throws {
        let rig = Rig()
        rig.answer("GET", "/v1/me", try Wire.me(seq: 7))
        let me = First()
        rig.hold { ($0.path == "/v1/me" && me.take()) || $0.method == .post }
        rig.sync.start()
        await rig.until { rig.server.held.count == 1 }
        _ = try rig.sync.send("hi", in: sharedThread)
        await rig.until { rig.server.held.count == 2 }
        rig.server.release(try Wire.me(seq: 9))
        await rig.opens(1)
        await rig.quiet()
        let posts = rig.server.requests.filter { $0.method == .post }
        #expect(posts.count == 2 && Set(posts.map(\.body)).count == 1, "the send is asked again, the same: \(rig.paths)")
        #expect(rig.server.held.map(\.request.method) == [.post])
    }

    @Test func aDroppedConnectionIsAskedAgainAfterTheLastCursorHeardOnceTheWaitIsOver() async throws {
        let rig = Rig()
        try rig.warm()
        await rig.listen()
        await rig.hear(try Wire.recorded("channel-removed"))
        rig.server.drop()
        await rig.until { rig.sync.status == .reconnecting(.closed) && rig.clock.pending == [.milliseconds(500)] }
        await rig.wait(.milliseconds(500))
        await rig.opens(2)
        #expect(rig.server.opened.map(\.path) == ["/v1/stream?after=0", "/v1/stream?after=11"])
        await rig.connect()
        await rig.quiet()
        #expect(rig.sync.status == .live)
    }

    /// What is owed is sent again after an interruption, not after every connection: a drop asks nothing of a send still in flight.
    @Test func aDropAsksNothingMoreOfASendStillInFlight() async throws {
        let rig = Rig()
        try rig.warm()
        rig.hold { $0.method == .post }
        await rig.listen()
        _ = try rig.sync.send("hi", in: sharedThread)
        await rig.until { rig.server.held.count == 1 }
        let before = rig.server.requests.count
        rig.server.drop()
        await rig.until { rig.clock.pending == [.milliseconds(500)] }
        await rig.wait(.milliseconds(500))
        await rig.opens(2)
        await rig.connect()
        await rig.quiet()
        #expect(rig.paths.dropFirst(before) == ["/v1/me"], "after the drop only the person is read, by the hello: \(rig.paths.dropFirst(before))")
    }

    @Test func aCleanCloseIsAskedAgainToo() async throws {
        let rig = Rig()
        try rig.warm()
        await rig.listen()
        rig.server.close()
        await rig.until { rig.sync.status == .reconnecting(.closed) }
        await rig.wait(.milliseconds(500))
        await rig.opens(2)
    }

    @Test func fortyFiveSecondsWithoutAByteIsSilenceAndAHeartbeatInsideThemIsNot() async throws {
        let rig = Rig()
        try rig.warm()
        await rig.listen()
        rig.clock.advance(by: .seconds(44))
        await rig.deliver(Wire.heartbeat)
        rig.clock.advance(by: .seconds(44))
        await rig.until { rig.clock.pending == [.seconds(1)] || rig.sync.status == .reconnecting(.silent) }
        #expect(rig.clock.pending == [.seconds(1)] && rig.server.opened.count == 1 && rig.sync.status == .live, "44 seconds after a heartbeat is not silence")
        rig.clock.advance(by: .seconds(1))
        await rig.until { rig.sync.status == .reconnecting(.silent) }
        await rig.wait(.milliseconds(500))
        await rig.opens(2)
        #expect(rig.server.opened.map(\.path) == ["/v1/stream?after=0", "/v1/stream?after=0"])
    }

    @Test func theWaitsGrowToEightSecondsAndAHelloStartsThemAgain() async throws {
        let rig = Rig()
        try rig.warm()
        rig.server.openings = { _ in .unreachable }
        rig.sync.start()
        for length in [500, 1000, 2000, 4000, 8000, 8000] as [Int] {
            await rig.wait(.milliseconds(length))
        }
        rig.server.openings = { _ in .stream }
        await rig.opens(7)
        await rig.connect()
        rig.server.drop()
        await rig.until { rig.clock.pending == [.milliseconds(500)] }
    }

    @Test func aRefusalThatEndsTheSignInStopsTheEngineAndTellsTheSession() async throws {
        for (name, status) in [("refusal-invalid-bearer-token", 403), ("refusal-missing-bearer-token", 401)] {
            let rig = Rig()
            try rig.warm()
            let refusal = try Exchange(name)
            rig.server.openings = { _ in .status(status, body: refusal.body) }
            rig.sync.start()
            await rig.until { rig.sync.status == .signedOut }
            #expect(rig.signOuts.times == 1, "\(name)")
            #expect(rig.clock.pending.isEmpty && rig.server.opened.count == 1)
        }
    }

    @Test func tooManyStreamsIsWaitedOutForTheTimeTheServerAsksAndSaidSo() async throws {
        let rig = Rig()
        try rig.warm()
        rig.server.openings = { _ in .status(429, headers: ["retry-after": "7"]) }
        rig.sync.start()
        await rig.until { rig.sync.status == .reconnecting(.busy) && rig.clock.pending == [.seconds(7)] }
        rig.server.openings = { _ in .stream }
        rig.clock.advance(by: .seconds(7))
        await rig.opens(2)
    }

    @Test func aServerThatAsksForALongerWaitThanAMinuteIsWaitedForAMinute() async throws {
        let rig = Rig()
        try rig.warm()
        rig.server.openings = { _ in .status(429, headers: ["retry-after": "86400"]) }
        rig.sync.start()
        await rig.until { rig.clock.pending == [.seconds(60)] }
    }

    @Test func aHelloOfAnotherServerDropsTheCopyAndReadsEverythingAgainAfterTheNewCursor() async throws {
        let rig = Rig()
        try rig.warm([app]) { try $0.put(try recordedThread(), at: Cursor(0)) }
        await rig.listen()
        let other = "11111111111111111111111111111111"
        rig.answer("GET", "/v1/me", try Wire.me(server: other, channels: [], seq: 30))
        server(rig).write(Wire.hello(server: other, cursor: 3))
        await rig.opens(2)
        await rig.until { rig.copy.me()?.value.server.id == other }
        #expect(rig.copy.thread(sharedThread) == nil && rig.copy.channel(channelID) == nil)
        #expect(rig.server.opened.map(\.path) == ["/v1/stream?after=0", "/v1/stream?after=30"])
    }

    @Test func aHelloOfAnotherServerEndsTheSendsAndOwedReadsInFlightWithTheReadsAndSendsThemAgain() async throws {
        let rig = Rig()
        rig.hold { $0.method == .post }
        try rig.warm([Channel(id: channelID, name: "app", agentsPaused: false, unread: true)]) { try $0.put(try recordedThread(last: 2, read: 0), at: Cursor(0)) }
        await rig.listen()
        _ = try rig.sync.send("hi", in: sharedThread)
        rig.sync.markRead(thread: sharedThread, through: 2)
        await rig.until { rig.server.held.count == 2 }
        let other = "11111111111111111111111111111111"
        rig.answer("GET", "/v1/me", try Wire.me(server: other, channels: [], seq: 30))
        server(rig).write(Wire.hello(server: other, cursor: 3))
        await rig.until { rig.server.held.count == 0 }
        #expect(rig.copy.thread(sharedThread) == nil, "the copy is the other server's now, and nothing of the old server's asks is still in the air")
    }

    @Test func aPersonsOwnAnswerOfAnotherServerThanTheCopysDropsTheCopyAtOnceBeforeAnyHello() async throws {
        let rig = Rig()
        try rig.warm([app]) { try $0.put(try recordedThread(), at: Cursor(0)) }
        await rig.listen()
        #expect(rig.copy.thread(sharedThread) != nil)
        let other = "11111111111111111111111111111111"
        rig.answer("GET", "/v1/me", try Wire.me(server: other, channels: [["id": channelID, "name": "app", "agents_paused": false, "unread": false]], seq: 30))
        rig.sync.read(.me)
        await rig.until { rig.copy.me()?.value.server.id == other }
        await rig.opens(2)
        #expect(rig.copy.thread(sharedThread) == nil, "what the copy held, though the channel is in the answer too, is the other server's")
        #expect(rig.server.opened.count == 2, "the stream, which is the other server's too, is asked for again")
    }

    @Test func aReplayIsCatchingUpFromHelloUntilTheLiveFrame() async throws {
        let rig = Rig()
        try rig.warm()
        rig.sync.start()
        await rig.until { rig.server.streams.count == 1 }
        await rig.deliver(Wire.hello(cursor: 0))
        await rig.quiet()
        #expect(rig.sync.status == .catchingUp)
        await rig.hear(try Wire.recorded("channel-added"), try Wire.recorded("channel-removed"))
        #expect(rig.sync.status == .catchingUp, "events are not the end of the replay")
        await rig.hear(Wire.live(cursor: 11))
        #expect(rig.sync.status == .live)
    }

    @Test func theRecordedHelloEventsAndLiveFrameInTheOrderTheyAreRecordedEndAReplayInLive() async throws {
        let rig = Rig()
        try rig.warm([])
        rig.sync.start()
        await rig.until { rig.server.streams.count == 1 }
        await rig.deliver(try Wire.recorded("hello"))
        await rig.quiet()
        #expect(rig.sync.status == .catchingUp)
        await rig.hear(try Wire.recorded("channel-added"))
        #expect(rig.sync.status == .catchingUp)
        await rig.hear(try Wire.recorded("live"))
        #expect(rig.sync.status == .live)
        #expect(rig.copy.channel(channelID) != nil)
    }

    @Test func aReplayThatEndsInAResetOfEverythingIsLiveWithNoLiveFrameAfterIt() async throws {
        let rig = Rig()
        try rig.warm()
        rig.sync.start()
        await rig.until { rig.server.streams.count == 1 }
        await rig.deliver(try Wire.recorded("hello"))
        await rig.quiet()
        #expect(rig.sync.status == .catchingUp)
        await rig.hear(try Wire.recorded("reset"))
        #expect(rig.sync.status == .live)
    }

    @Test func aRecordedHelloIsReadAndSaysNothingOfTheReplaysEnd() throws {
        let sent = ServerSentEvent(type: "hello", data: String(decoding: try Wire.recordedData("hello"), as: UTF8.self), lastEventID: "")
        guard case let .hello(hello) = try Frame.read(sent, route: "GET /v1/stream") else { Issue.record("not a hello"); return }
        #expect(hello.serverID == serverID)
    }

    @Test func aWireNewerThanTheAppReadsStopsTheStreamAndSaysItNeedsAnUpdate() async throws {
        let rig = Rig()
        try rig.warm()
        await rig.listen()
        rig.server.write(try Wire.recorded("channel-removed") { $0["schema_version"] = 2 })
        await rig.until { rig.sync.status == .needsUpdate }
        #expect(rig.copy.channel(channelID) != nil)
        #expect(rig.clock.pending.isEmpty && rig.server.opened.count == 1)
    }

    @Test func aNewerWireInAnAnswerStopsTheEngineToo() async throws {
        let rig = Rig()
        var body = try Wire.me(channels: [])
        body = HTTPResponse(status: 200, headers: ["seq": "7"], body: try Wire.body(["schema_version": 2]))
        rig.answer("GET", "/v1/me", body)
        rig.sync.start()
        await rig.until { rig.sync.status == .needsUpdate }
        #expect(rig.server.opened.isEmpty)
    }

    @Test func anEventOfATypeOrNameThisAppDoesNotKnowIsSkippedAndTheCursorStillMoves() async throws {
        let rig = Rig()
        try rig.warm()
        await rig.listen()
        await rig.hear(
            Wire.change(8, "ferry.docked", object: ["berth": 4]), Wire.sse("tide", id: 9, ["level": 1]),
            Wire.change(10, "task.changed", thread: sharedThread, object: [:]), Wire.change(11, "inbox.added", object: [:]),
            Wire.change(12, "computer.changed", thread: sharedThread, object: [:]), Wire.change(13, "environment.changed", object: [:]),
            Wire.change(14, "inbox.changed", object: [:]), Wire.change(15, "inbox.removed", object: [:])
        )
        #expect(rig.copy.channel(channelID)?.value == app)
        rig.server.drop()
        await rig.wait(.milliseconds(500))
        await rig.opens(2)
        #expect(rig.server.opened.last?.path == "/v1/stream?after=15")
    }

    @Test func aKnownTypeWhoseObjectCannotBeReadIsToldAndSkippedAndTheStreamGoesOn() async throws {
        let rig = Rig()
        try rig.warm()
        let told = Seen()
        rig.sync.onUnreadable = { told.fields.append($0.field) }
        await rig.listen()
        await rig.hear(Wire.change(8, "channel.added", object: ["id": channelID]), try Wire.recorded("channel-removed"))
        #expect(told.fields == ["object.name"])
        #expect(rig.copy.channel(channelID) == nil)
    }

    @Test func aMessageChangedIsAppliedToTheMessageHeld() async throws {
        let rig = Rig()
        let message = try Wire.decode(ChannelMessage.self, try Wire.object("stream-message-added"))
        try rig.warm { writer in
            try writer.put(try recordedThread(last: 1, read: 1), at: Cursor(0))
            try writer.put(MessagePage(messages: [message]), in: sharedThread, at: Cursor(0))
        }
        await rig.listen()
        var object = try Wire.object("stream-message-added")
        object["text"] = "Ready to ship, edited."
        await rig.hear(Wire.change(9, "message.changed", thread: sharedThread, object: object))
        #expect(rig.copy.messages(in: sharedThread).map(\.text) == ["Ready to ship, edited."])
    }

    @Test func whatTheCopyReopenedHoldsIsWhereTheStreamIsTakenUpAgainAtOnce() async throws {
        let rig = Rig()
        try rig.warm()
        await rig.listen()
        await rig.hear(try Wire.recorded("channel-removed"))
        rig.copy.onChange(.reopened)
        await rig.opens(2)
        #expect(rig.server.opened.map(\.path) == ["/v1/stream?after=0", "/v1/stream?after=0"])
        #expect(rig.clock.pending.count == 0 || rig.clock.pending == [.seconds(45)])
    }

    @Test func aFileReopenedWhileTheEngineSleepsBetweenTwoConnectionsCutsTheWaitAndAsksAtOnce() async throws {
        let rig = Rig()
        try rig.warm()
        await rig.listen()
        rig.server.close()
        await rig.until { rig.sync.status == .reconnecting(.closed) && rig.clock.pending == [.milliseconds(500)] }
        rig.copy.onChange(.reopened)
        await rig.opens(2)
        #expect(rig.server.opened.count == 2 && rig.sync.status != .reconnecting(.closed), "no time passed")
    }

    private func server(_ rig: Rig) -> FakeServer {
        rig.server
    }

    @Test func aResetOfEverythingAtACursorBelowTheOneHeldTakesTheStreamBackToIt() async throws {
        let rig = Rig()
        try rig.warm()
        await rig.listen()
        await rig.hear(try Wire.recorded("channel-removed"))
        await rig.hear(Wire.reset(cursor: 5))
        rig.server.drop()
        await rig.until { rig.sync.status == .reconnecting(.closed) && rig.clock.pending == [.milliseconds(500)] }
        await rig.wait(.milliseconds(500))
        await rig.opens(2)
        #expect(rig.server.opened.last?.path == "/v1/stream?after=5", "a copy restored ahead of the server is told where the server is")
    }

    @Test func aResetOfAScopeNeverTakesTheStreamBack() async throws {
        let rig = Rig()
        try rig.warm()
        await rig.listen()
        await rig.hear(try Wire.recorded("channel-removed"))
        await rig.hear(Wire.reset(["channel_id": channelID], cursor: 5))
        rig.server.drop()
        await rig.until { rig.sync.status == .reconnecting(.closed) && rig.clock.pending == [.milliseconds(500)] }
        await rig.wait(.milliseconds(500))
        await rig.opens(2)
        #expect(rig.server.opened.last?.path == "/v1/stream?after=11")
    }
}

@MainActor
final class Seen {
    var at: [String] = []
    var fields: [String] = []
}
#endif
