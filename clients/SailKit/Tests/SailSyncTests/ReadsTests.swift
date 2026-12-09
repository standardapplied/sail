#if HAS_SQLITE
import Foundation
import SailAPI
import SailKitTestSupport
import SailLocalCopy
@testable import SailSync
import Testing

extension Rig {
    /// Requests for which `holds` is true wait for the test; the rest are answered as served.
    func hold(_ holds: @escaping (HTTPRequest) -> Bool) {
        let served = server.replies
        server.replies = { holds($0) ? .hold() : served($0) }
    }

    var threadsPath: String {
        "/v1/channels/\(channelID)/threads?limit=50"
    }

    func page(_ threads: [[String: Any]], seq: Int) throws -> HTTPResponse {
        try Wire.answer(["threads": threads], seq: seq)
    }
}

@MainActor
@Suite(.timeLimit(.minutes(1))) struct ReadsTests {
    @Test func aListThatBringsAnOpenThreadWhoseMessagesAreNotHeldReadsItsMessagesAtOnce() async throws {
        let rig = Rig()
        try rig.warm()
        let thread = try thread04()
        let id = try Wire.require(thread["id"] as? String, "id")
        rig.answer("GET", rig.threadsPath, try rig.page([thread], seq: 10))
        rig.answer("GET", "/v1/threads/\(id)", try Wire.exchange("refusal-not-found"))
        await rig.listen()
        rig.sync.open(thread: id)
        await rig.quiet()
        #expect(rig.requested("/v1/threads/\(id)/messages?limit=50") == 0, "the thread itself is not held: it was refused")
        rig.sync.open(channel: channelID)
        await rig.quiet()
        #expect(rig.requested("/v1/threads/\(id)/messages?limit=50") == 1, "the list held the thread: its messages are read now, not at a retry")
    }

    private func thread04() throws -> [String: Any] {
        let page = try Wire.object("channel-threads-first-page")
        return try Wire.require((page["threads"] as? [[String: Any]])?.first, "first page")
    }

    @Test func aReadAskedTwiceWhileInFlightIsOneRequestAndItsAnswerIsStoredWithItsCursor() async throws {
        let rig = Rig(serving: ["channel-members"])
        try rig.warm()
        rig.hold { $0.path == "/v1/channels/\(channelID)/threads?limit=50" }
        await rig.listen()
        rig.sync.open(channel: channelID)
        rig.sync.open(channel: channelID)
        await rig.until { rig.server.held.count == 1 }
        await rig.quiet()
        #expect(rig.requested(rig.threadsPath) == 1)
        rig.server.release(try rig.page([try thread04()], seq: 10))
        await rig.quiet()
        #expect(rig.copy.threads(in: channelID)?.cursor == Cursor(10))
    }

    @Test func aTransportErrorIsAskedAgainAfterTheWaitWithTheSameRequest() async throws {
        let rig = Rig(serving: ["channel-members"])
        try rig.warm()
        await rig.listen()
        rig.sync.open(channel: channelID)
        await rig.until { rig.clock.pending.contains(.milliseconds(500)) }
        rig.answer("GET", rig.threadsPath, try rig.page([try thread04()], seq: 10))
        rig.clock.advance(by: .milliseconds(500))
        await rig.quiet()
        #expect(rig.requested(rig.threadsPath) == 2)
        #expect(rig.copy.threads(in: channelID)?.threads.map(\.id) == [otherThread])
    }

    @Test func aRefusedReadIsNotAskedAgain() async throws {
        let rig = Rig()
        try rig.warm()
        rig.answer("GET", "/v1/threads/\(sharedThread)", try Wire.exchange("refusal-not-found"))
        await rig.listen()
        rig.sync.open(thread: sharedThread)
        await rig.quiet()
        #expect(rig.requested("/v1/threads/\(sharedThread)") == 1)
        #expect(rig.clock.pending == [SailSync.silence])
    }

    @Test func aResetCancelsTheReadsInFlightAndAsksThemAgainSoTheirOldAnswersAreNotWaitedFor() async throws {
        let rig = Rig(serving: ["channel-members"])
        try rig.warm()
        rig.hold { $0.path == "/v1/channels/\(channelID)/threads?limit=50" }
        await rig.listen()
        rig.sync.open(channel: channelID)
        await rig.until { rig.server.held.count == 1 }
        await rig.hear(Wire.reset(["channel_id": channelID], cursor: 20))
        await rig.until { rig.requested(rig.threadsPath) == 2 && rig.server.held.count == 1 }
        rig.server.release(try rig.page([try thread04()], seq: 21))
        await rig.quiet()
        #expect(rig.copy.threads(in: channelID)?.cursor == Cursor(21))
    }

    @Test func aResetOfAThreadReadsItAgainWhenAScreenHasItOpen() async throws {
        let rig = Rig(serving: ["thread", "thread-messages"])
        try rig.warm()
        rig.answer("GET", "/v1/threads/\(sharedThread)/messages", try Wire.page(read: 2, seq: 30))
        rig.answer("GET", "/v1/threads/\(sharedThread)", HTTPResponse(status: 200, headers: ["seq": "30"], body: try Wire.exchange("thread").body))
        await rig.listen()
        rig.sync.open(thread: sharedThread)
        await rig.quiet()
        await rig.hear(Wire.reset(["channel_id": channelID, "thread_id": sharedThread], cursor: 25))
        #expect(rig.requested("/v1/threads/\(sharedThread)") == 2)
    }

    @Test(arguments: [["team_id": "x"], ["thread_id": sharedThread]])
    func aResetOfAShapeDraft12DoesNotHaveIsNotSkippedButEndsTheConnectionAndDropsEverything(scope: [String: String]) async throws {
        let rig = Rig()
        try rig.warm { try $0.put(try recordedThread(), at: Cursor(0)) }
        await rig.listen()
        await rig.hear(Wire.reset(scope, cursor: 26))
        await rig.until { rig.sync.status == .reconnecting(.closed) }
        #expect(rig.copy.thread(sharedThread) == nil && rig.copy.me() == nil)
    }

    @Test func aPageOlderThanARemovalDoesNotBringTheThreadBack() async throws {
        let rig = Rig(serving: ["channel-members"])
        try rig.warm()
        rig.hold { $0.path == "/v1/channels/\(channelID)/threads?limit=50" }
        await rig.listen()
        rig.sync.open(channel: channelID)
        await rig.until { rig.server.held.count == 1 }
        var shared = try thread04()
        shared["last_read_seq"] = nil
        await rig.hear(Wire.change(11, "thread.removed", thread: otherThread, object: shared))
        rig.server.release(try rig.page([try thread04()], seq: 10))
        await rig.quiet()
        #expect(rig.copy.thread(otherThread) == nil)
    }

    @Test func aChangeAtOrBelowTheCursorOfAReadAlreadyHeldDoesNotUndoIt() async throws {
        let rig = Rig(serving: ["channel-members"])
        try rig.warm()
        var renamed = try thread04()
        renamed["title"] = "New"
        rig.answer("GET", rig.threadsPath, try rig.page([renamed], seq: 10))
        await rig.listen()
        rig.sync.open(channel: channelID)
        await rig.quiet()
        var old = try thread04()
        old.removeValue(forKey: "last_read_seq")
        old["title"] = "Old"
        await rig.hear(Wire.change(8, "thread.changed", thread: otherThread, object: old), Wire.change(10, "thread.changed", thread: otherThread, object: old))
        #expect(rig.copy.thread(otherThread)?.value.title == "New")
        await rig.hear(Wire.change(12, "thread.changed", thread: otherThread, object: old))
        #expect(rig.copy.thread(otherThread)?.value.title == "Old")
    }

    @Test func olderMessagesAreAskedBeforeTheOldestHeldAndNothingIsAskedOnceTheStartIsHeld() async throws {
        let rig = Rig()
        let held = (3 ... 4).reversed().map { seq in ["id": "\(sharedThread).\(seq)", "thread_id": sharedThread, "seq": seq, "author": bob, "at": "2026-11-11T09:00:00.656Z", "kind": "text", "text": "m\(seq)", "event": seq] as [String: Any] }
        try rig.warm { writer in
            try writer.put(try recordedThread(last: 4, read: 4), at: Cursor(0))
            try writer.put(try Wire.decode(MessagePage.self, ["messages": held, "last_read_seq": 4]), in: sharedThread, at: Cursor(0))
        }
        let older = (1 ... 2).reversed().map { seq in ["id": "\(sharedThread).\(seq)", "thread_id": sharedThread, "seq": seq, "author": bob, "at": "2026-11-11T09:00:00.656Z", "kind": "text", "text": "m\(seq)", "event": seq] as [String: Any] }
        rig.answer("GET", "/v1/threads/\(sharedThread)/messages?before_seq=3", try Wire.answer(["messages": older, "last_read_seq": 4], seq: 5))
        await rig.listen()
        rig.sync.olderMessages(in: sharedThread)
        await rig.quiet()
        #expect(rig.requested("/v1/threads/\(sharedThread)/messages?before_seq=3&limit=50") == 1)
        #expect(rig.copy.messages(in: sharedThread).map(\.seq) == [1, 2, 3, 4])
        rig.sync.olderMessages(in: sharedThread)
        #expect(rig.requested("/v1/threads/\(sharedThread)/messages?before_seq=3&limit=50") == 1)
    }

    @Test func anAnswerWithoutTheMarkOfThePersonIsRefusedAsUnreadable() async throws {
        let rig = Rig()
        try rig.warm()
        var shared = try Wire.object("thread")
        shared["last_read_seq"] = nil
        rig.answer("GET", "/v1/threads/\(sharedThread)", try Wire.answer(shared, seq: 8))
        let told = Seen()
        rig.sync.onUnreadable = { told.fields.append($0.field) }
        await rig.listen()
        rig.sync.open(thread: sharedThread)
        await rig.quiet()
        #expect(told.fields == ["last_read_seq"] && rig.copy.thread(sharedThread) == nil)
    }

    @Test func aThreadShownWithNoMarkOfThePersonIsReadOnce() async throws {
        let rig = Rig(serving: ["thread"])
        try rig.warm()
        await rig.listen()
        await rig.hear(try Wire.recorded("thread-added"))
        rig.sync.show(thread: sharedThread)
        rig.sync.show(thread: sharedThread)
        await rig.quiet()
        #expect(rig.requested("/v1/threads/\(sharedThread)") == 1)
        #expect(rig.copy.readIsKnown(thread: sharedThread))
        rig.sync.show(thread: sharedThread)
        #expect(rig.requested("/v1/threads/\(sharedThread)") == 1)
    }

    @Test func aListEndedWhoseTransportAnswersAnywayWritesNothing() async throws {
        let rig = Rig()
        try rig.warm()
        rig.server.ignoresCancellation = true
        rig.hold { $0.path == rig.threadsPath }
        await rig.listen()
        rig.sync.open(channel: channelID)
        await rig.until { rig.server.held.count == 1 }
        rig.sync.stop()
        var thread = try Wire.object("thread")
        thread["activity"] = 7
        rig.server.release(try rig.page([thread], seq: 50))
        await rig.untilReached { rig.server.held.isEmpty }
        for _ in 0 ..< 50 { await Task.yield() }
        #expect(rig.copy.threads(in: channelID) == nil && rig.copy.thread(sharedThread) == nil, "a list told to end writes nothing though its answer came")
    }

    @Test func aPageOfMessagesEndedWhoseTransportAnswersAnywayWritesNothing() async throws {
        let rig = Rig()
        let path = "/v1/threads/\(sharedThread)/messages?limit=50"
        rig.server.ignoresCancellation = true
        rig.hold { $0.path == path }
        try await rig.listenWithThread()
        rig.sync.open(thread: sharedThread)
        await rig.until { rig.server.held.count == 1 }
        rig.sync.stop()
        rig.server.release(try Wire.page(read: 1, seq: 50))
        await rig.untilReached { rig.server.held.isEmpty }
        for _ in 0 ..< 50 { await Task.yield() }
        #expect(rig.copy.held(in: sharedThread) == nil, "a page told to end writes nothing though its answer came")
    }

    @Test func aSharedChangeOfAThreadTheListInFlightDoesNotBringCostsNoRead() async throws {
        let rig = Rig()
        try rig.warm()
        rig.hold { $0.path == rig.threadsPath }
        await rig.listen()
        rig.sync.open(channel: channelID)
        await rig.until { rig.server.held.count == 1 }
        let other = "00000000-0000-7000-8000-0000000000aa"
        await rig.hear(try Wire.recorded("thread-changed") { data in
            data["thread_id"] = other
            data["object"] = (data["object"] as? [String: Any] ?? [:]).merging(["id": other]) { $1 }
        })
        #expect(rig.sync.status == .live)
        rig.server.release(try rig.page([], seq: 5))
        await rig.quiet()
        #expect(rig.requested("/v1/threads/\(other)") == 0)
    }

    @Test func aSharedChangeOfAThreadTheListInFlightBringsReadsItOnceMoreWhenTheListIsIn() async throws {
        let rig = Rig(serving: ["thread"])
        try rig.warm()
        rig.hold { $0.path == rig.threadsPath }
        await rig.listen()
        rig.sync.open(channel: channelID)
        await rig.until { rig.server.held.count == 1 }
        await rig.hear(Wire.change(12, "thread.changed", thread: sharedThread, object: try Wire.object("stream-thread-changed")))
        #expect(rig.requested("/v1/threads/\(sharedThread)") == 0, "the list may still bring it: nothing is read before")
        var brought = try Wire.object("thread")
        brought["activity"] = 7
        rig.server.release(try rig.page([brought], seq: 5))
        await rig.quiet()
        #expect(rig.requested("/v1/threads/\(sharedThread)") == 1)
    }

    @Test func aSharedChangeOfAThreadWhoseReadIsInFlightReadsItOnceMoreWhenTheOlderAnswerLands() async throws {
        let rig = Rig(serving: ["thread"])
        try rig.warm()
        let path = "/v1/threads/\(sharedThread)"
        rig.hold { $0.path == path }
        await rig.listen()
        rig.sync.read(.thread(sharedThread))
        await rig.until { rig.server.held.count == 1 }
        await rig.hear(Wire.change(12, "thread.changed", thread: sharedThread, object: try Wire.object("stream-thread-changed")))
        rig.server.release(HTTPResponse(status: 200, headers: ["seq": "5"], body: try Wire.exchange("thread").body))
        await rig.until { rig.requested(path) == 2 }
        rig.server.release(HTTPResponse(status: 200, headers: ["seq": "12"], body: try Wire.exchange("thread").body))
        await rig.quiet()
        #expect(rig.requested(path) == 2 && rig.copy.thread(sharedThread) != nil)
    }

    @Test func theAnswerOfAnotherServerAsksForThePersonOnceAndNoMoreThanOnce() async throws {
        let rig = Rig()
        try rig.warm([app]) { try $0.put(try recordedThread(), at: Cursor(0)) }
        await rig.listen()
        let other = "11111111111111111111111111111111"
        rig.answer("GET", "/v1/me", try Wire.me(server: other, channels: [], seq: 30))
        let before = rig.requested("/v1/me")
        rig.sync.read(.me)
        await rig.opens(2)
        await rig.quiet()
        #expect(rig.requested("/v1/me") - before == 1, "the answer says the server is another: the copy is dropped and the person is not asked again")
        #expect(rig.copy.me()?.value.server.id == other && rig.copy.thread(sharedThread) == nil)
    }

    @Test func aReadOfThePersonInFlightWhenAnUnsaidUnreadComesIsAskedOnceMoreWhenItEnds() async throws {
        let rig = Rig()
        try rig.warm([Channel(id: channelID, name: "app", agentsPaused: false, unread: true)]) { try $0.put(try recordedThread(last: 3, read: 1), at: Cursor(0)) }
        rig.hold { $0.path == "/v1/me" }
        await rig.listen()
        rig.sync.read(.me)
        await rig.until { rig.server.held.count == 1 }
        await rig.hear(try Wire.recorded("thread-removed") { data in
            data["channel_id"] = channelID
            data["thread_id"] = sharedThread
        })
        rig.server.release(try Wire.me(channels: [["id": channelID, "name": "app", "agents_paused": false, "unread": true]], seq: 5))
        await rig.until { rig.requested("/v1/me") == 2 }
        rig.server.release(try Wire.me(channels: [Wire.app], seq: 20))
        await rig.quiet()
        #expect(rig.requested("/v1/me") == 2 && rig.copy.channel(channelID)?.value.unread == false)
    }

    @Test func aSharedChangeOfAThreadBeingOpenedIsReadAtOnceForTheAnswerInFlightMayBeOlder() async throws {
        let rig = Rig(serving: ["thread", "thread-messages"])
        try rig.warm()
        let path = "/v1/threads/\(sharedThread)"
        rig.hold { $0.path == path }
        await rig.listen()
        rig.sync.open(thread: sharedThread)
        await rig.until { rig.server.held.count == 1 }
        await rig.hear(Wire.change(12, "thread.changed", thread: sharedThread, object: try Wire.object("stream-thread-changed")))
        await rig.until { rig.server.held.count == 2 }
        #expect(rig.requested(path) == 2, "the answer in flight is older than the change: the thread is asked for as it is now")
        rig.server.release(HTTPResponse(status: 200, headers: ["seq": "5"], body: try Wire.exchange("thread").body))
        rig.server.release(HTTPResponse(status: 200, headers: ["seq": "12"], body: try Wire.exchange("thread").body))
        await rig.quiet()
        #expect(rig.copy.thread(sharedThread) != nil)
    }

    @Test func theChangesRememberedForAListAreForgottenWhenTheLastListOfTheChannelEnds() async throws {
        let rig = Rig()
        try rig.warm()
        rig.hold { $0.path == rig.threadsPath }
        await rig.listen()
        let other = "00000000-0000-7000-8000-0000000000aa"
        rig.sync.read(.threads(channel: channelID, before: nil))
        await rig.until { rig.server.held.count == 1 }
        await rig.hear(try Wire.recorded("thread-changed") { data in
            data["thread_id"] = other
            data["object"] = (data["object"] as? [String: Any] ?? [:]).merging(["id": other]) { $1 }
        })
        rig.server.release(try rig.page([], seq: 5))
        await rig.quiet()
        rig.sync.read(.threads(channel: channelID, before: nil))
        await rig.until { rig.server.held.count == 1 }
        var brought = try Wire.object("thread")
        brought["id"] = other
        brought["activity"] = 7
        rig.server.release(try rig.page([brought], seq: 20))
        await rig.quiet()
        #expect(rig.copy.thread(other) != nil)
        #expect(rig.requested("/v1/threads/\(other)") == 0, "what the first list lacked is not what the second brings: the change was told before it")
    }
}
#endif
