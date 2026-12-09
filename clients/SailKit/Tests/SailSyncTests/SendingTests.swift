#if HAS_SQLITE
import Foundation
import SailAPI
import SailKitTestSupport
import SailLocalCopy
@testable import SailSync
import Testing

private let messages = "/v1/threads/\(sharedThread)/messages"

extension Rig {
    var posts: [HTTPRequest] {
        server.requests.filter { $0.method == .post && $0.path == messages }
    }

    func body(_ request: HTTPRequest) throws -> [String: String] {
        let object = try JSONSerialization.jsonObject(with: Wire.require(request.body, "body")) as? [String: Any] ?? [:]
        return object.compactMapValues { $0 as? String }
    }

    /// The message of the thread as the server sends it on the stream, from the POST that made it.
    func echo(_ clientID: ClientID, seq: Int, id: Int, text: String, thread: String = sharedThread, turn: String? = nil, by author: String? = nil) -> [UInt8] {
        var object: [String: Any] = [
            "id": "\(thread).\(seq)", "client_id": clientID.rawValue, "thread_id": thread, "seq": seq, "author": author ?? person,
            "at": "2026-11-11T09:00:00.656Z", "kind": "text", "text": text, "event": id,
        ]
        object["turn_id"] = turn
        return Wire.change(id, "message.added", thread: thread, object: object)
    }

    func listenWithThread(last: Int = 1) async throws {
        try warm { try $0.put(try recordedThread(last: last, read: last), at: Cursor(0)) }
        await listen()
    }
}

@MainActor
@Suite(.timeLimit(.minutes(1))) struct SendingTests {
    @Test func aMessageIsShownAtOnceAndSentWithItsClientIDAndHowItWaits() async throws {
        let rig = Rig()
        rig.hold { $0.path == messages }
        try await rig.listenWithThread()
        let id = try rig.sync.send("Tests are green.", in: sharedThread, when: .afterThisStep)
        #expect(rig.copy.pending(in: sharedThread).map(\.text) == ["Tests are green."])
        await rig.until { rig.server.held.count == 1 }
        let body = try rig.body(try #require(rig.posts.first))
        #expect(body == ["client_id": id.rawValue, "text": "Tests are green.", "when": "after_this_step"])
    }

    @Test func aThreadsMessagesAreSentOneAtATimeInTheOrderTheyWereWritten() async throws {
        let rig = Rig()
        rig.hold { $0.path == messages }
        try await rig.listenWithThread()
        let first = try rig.sync.send("one", in: sharedThread)
        let second = try rig.sync.send("two", in: sharedThread)
        let third = try rig.sync.send("three", in: sharedThread)
        await rig.settle()
        #expect(rig.server.held.count == 1, "the second is not sent before the first is answered")
        var sentIDs: [String] = []
        for (position, id) in [first, second, third].enumerated() {
            let request = try #require(rig.server.held.first?.request)
            sentIDs.append(try rig.body(request)["client_id"] ?? "")
            rig.server.release(try Wire.posted(client: id, event: 20 + position, channelUnread: false, seq: 30 + position))
            await rig.settle()
        }
        #expect(sentIDs == [first, second, third].map(\.rawValue))
        #expect(rig.requested(messages) == 3)
    }

    @Test func theMessageTheStreamEchoesBeforeTheAnswerComesConfirmsItAndTheAnswerChangesNothing() async throws {
        let rig = Rig()
        rig.hold { $0.path == messages }
        try await rig.listenWithThread()
        let id = try rig.sync.send("hi", in: sharedThread)
        await rig.until { rig.server.held.count == 1 }
        await rig.hear(rig.echo(id, seq: 2, id: 9, text: "hi"))
        #expect(rig.copy.pending(in: sharedThread).isEmpty)
        rig.server.release(try Wire.posted(client: id, event: 9, channelUnread: true, seq: 30))
        await rig.quiet()
        #expect(rig.copy.thread(sharedThread)?.value.last.seq == 2 && rig.copy.pending(in: sharedThread).isEmpty)
    }

    @Test func aMessageTheServerHadMadeAlreadyIsPlacedByItsAnswerAtItsOwnEventLikeAnyOther() async throws {
        let rig = Rig()
        rig.hold { $0.path == messages }
        try await rig.listenWithThread()
        let id = try rig.sync.send("hi", in: sharedThread)
        await rig.until { rig.server.held.count == 1 }
        rig.server.release(try Wire.posted("message-posted-again", client: id, event: 12, channelUnread: false, seq: 30, status: 200))
        await rig.quiet()
        #expect(rig.copy.pending(in: sharedThread).isEmpty && rig.copy.thread(sharedThread)?.value.last.seq == 2)
        await rig.hear(rig.echo(id, seq: 2, id: 12, text: "hi"))
        #expect(rig.requested(messages) == 1)
    }

    @Test func aRefusedMessageStaysMarkedNotSentWithTheServersWordsAndIsNotSentAgain() async throws {
        let rig = Rig()
        let refusal = try Exchange("refusal-client-id-reused", in: "wire")
        rig.answer("POST", messages, HTTPResponse(status: refusal.status, headers: [:], body: refusal.body))
        try await rig.listenWithThread()
        _ = try rig.sync.send("Different body.", in: sharedThread)
        await rig.quiet()
        #expect(rig.copy.pending(in: sharedThread).first?.notSent == "Client id 'msg-2' was already used for another message.")
        #expect(rig.posts.count == 1 && rig.clock.pending == [SailSync.silence])
    }

    @Test func aTransportErrorSendsTheSameMessageAgainUnderTheSameClientIDAfterTheWait() async throws {
        let rig = Rig()
        try await rig.listenWithThread()
        let id = try rig.sync.send("hi", in: sharedThread)
        await rig.until { rig.clock.pending.contains(.milliseconds(500)) }
        rig.answer("POST", messages, try Wire.posted(client: ClientID(rawValue: "msg-2"), event: 30, channelUnread: true, seq: 30))
        rig.clock.advance(by: .milliseconds(500))
        await rig.quiet()
        #expect(rig.requested(messages) == 2)
        #expect(try rig.body(rig.posts[0]) == rig.body(rig.posts[1]))
        #expect(try rig.body(rig.posts[1])["client_id"] == id.rawValue)
    }

    @Test func aMessageNotReachedForAMinuteIsMarkedNotSentAndSentAgainWhenThePersonSaysSo() async throws {
        let rig = Rig()
        try await rig.listenWithThread()
        let id = try rig.sync.send("hi", in: sharedThread)
        for length in [500, 1000, 2000, 4000, 8000, 8000, 8000, 8000, 8000, 8000, 8000] as [Int] {
            await rig.wait(.milliseconds(length))
        }
        await rig.until { rig.copy.pending(in: sharedThread).first?.notSent != nil }
        let count = rig.posts.count
        rig.answer("POST", messages, try Wire.posted(client: ClientID(rawValue: "msg-2"), event: 30, channelUnread: true, seq: 30))
        try rig.sync.retry(id, in: sharedThread)
        await rig.quiet()
        #expect(rig.posts.count == count + 1 && rig.copy.pending(in: sharedThread).first?.notSent == nil)
        #expect(try rig.body(rig.posts[count])["client_id"] == id.rawValue)
    }

    @Test func aMessageGivenUpIsNotSentAgain() async throws {
        let rig = Rig()
        try await rig.listenWithThread()
        let id = try rig.sync.send("hi", in: sharedThread)
        await rig.until { rig.clock.pending.contains(.milliseconds(500)) }
        try rig.sync.discard(id, in: sharedThread)
        await rig.quiet()
        #expect(rig.copy.pending(in: sharedThread).isEmpty && rig.posts.count == 1)
    }

    @Test func aMessageLeftUnsentByAnEarlierSessionIsSentWhenTheStreamHellos() async throws {
        let rig = Rig()
        rig.hold { $0.path == messages }
        try await rig.listenWithThread()
        let id = try rig.sync.send("hi", in: sharedThread)
        await rig.until { rig.server.held.count == 1 }
        rig.relaunch()
        rig.server.replies = { _ in .unreachable }
        rig.sync.start()
        await rig.connect()
        await rig.until { rig.posts.count == 2 }
        #expect(try rig.body(rig.posts[1])["client_id"] == id.rawValue)
    }

    @Test func aThreadReadIsHeldAtOnceSentOnceAndNotSentWhenAlreadyRead() async throws {
        let rig = Rig()
        rig.hold { $0.path.hasSuffix(":read") }
        try rig.warm { try $0.put(try recordedThread(last: 2, read: 0), at: Cursor(0)) }
        await rig.listen()
        rig.sync.markRead(thread: sharedThread, through: 2)
        #expect(rig.copy.thread(sharedThread)?.value.isUnread == false)
        await rig.until { rig.server.held.count == 1 }
        #expect(try rig.body(try #require(rig.server.held.first?.request)).isEmpty)
        let sent = try JSONSerialization.jsonObject(with: Wire.require(rig.server.held.first?.request.body, "body")) as? [String: Int]
        #expect(sent == ["seq": 2])
        rig.sync.markRead(thread: sharedThread, through: 2)
        #expect(rig.server.held.count == 1)
    }

    @Test func aThreadReadTheServerRefusesIsReadAgainFromTheServer() async throws {
        let rig = Rig(serving: ["thread"])
        let refusal = try Wire.exchange("refusal-not-found")
        rig.answer("POST", "/v1/threads/\(sharedThread):read", refusal)
        try rig.warm { try $0.put(try recordedThread(last: 2, read: 0), at: Cursor(0)) }
        await rig.listen()
        rig.sync.markRead(thread: sharedThread, through: 2)
        await rig.quiet()
        #expect(rig.requested("/v1/threads/\(sharedThread)") == 1)
    }

    @Test func aChannelReadIsHeldAtOnceAndSentOnceAndNotSentWhenNothingIsUnread() async throws {
        let rig = Rig()
        rig.answer("POST", "/v1/channels/\(channelID):read", try Wire.command("channel-read", seq: 31))
        try rig.warm([Channel(id: channelID, name: "app", agentsPaused: false, unread: true)], at: 5)
        await rig.listen()
        rig.sync.markRead(channel: channelID)
        #expect(rig.copy.channel(channelID)?.value.unread == false)
        await rig.quiet()
        rig.sync.markRead(channel: channelID)
        await rig.quiet()
        #expect(rig.requested("/v1/channels/\(channelID):read") == 1)
    }

    @Test func aStartedThreadAnswersItsIdIsHeldFromTheAnswerAndItsMessagesAreRead() async throws {
        let rig = Rig(serving: ["thread"])
        rig.answer("GET", "/v1/threads/\(sharedThread)/messages", try Wire.page(read: 1, seq: 33))
        rig.answer("POST", "/v1/channels/\(channelID)/threads", try Wire.command("thread-created", seq: 32, status: 201))
        try rig.warm()
        await rig.listen()
        let id = try await rig.sync.startThread(in: channelID, title: "Launch checklist", text: "Ready to ship.", visibility: .channel)
        #expect(id == sharedThread)
        await rig.until { rig.copy.thread(sharedThread) != nil }
        await rig.quiet()
        #expect(rig.requested("/v1/threads/\(sharedThread)") == 0, "the answer already holds the thread")
        #expect(rig.requested("/v1/threads/\(sharedThread)/messages?limit=50") == 1)
    }

    @Test func aThreadReadAnsweredWithItsSeqIsPlacedAtThatCursor() async throws {
        let rig = Rig()
        rig.answer("POST", "/v1/threads/\(sharedThread):read", try Wire.threadRead(channelUnread: false, seq: 40))
        try rig.warm { try $0.put(try recordedThread(last: 2, read: 0), at: Cursor(0)) }
        await rig.listen()
        rig.sync.markRead(thread: sharedThread, through: 1)
        await rig.quiet()
        #expect(rig.copy.thread(sharedThread)?.cursor == Cursor(40))
    }

    @Test func aStartedThreadAnsweredWithItsSeqIsHeldAtOnceAtThatCursor() async throws {
        let rig = Rig()
        let answer = try Wire.exchange("thread-created")
        rig.answer("POST", "/v1/channels/\(channelID)/threads", HTTPResponse(status: 201, headers: ["seq": "41"], body: answer.body))
        try rig.warm()
        await rig.listen()
        rig.hold { $0.method == .get && $0.path.hasPrefix("/v1/threads/") }
        _ = try await rig.sync.startThread(in: channelID, title: "Launch checklist", text: "Ready to ship.")
        #expect(rig.copy.thread(sharedThread)?.cursor == Cursor(41))
    }

    @Test func aStartedThreadTheServerRefusesThrowsTheRefusal() async throws {
        let rig = Rig()
        rig.answer("POST", "/v1/channels/\(channelID)/threads", try Wire.exchange("refusal-not-found"))
        try rig.warm()
        await rig.listen()
        await #expect(throws: SailError.self) { _ = try await rig.sync.startThread(in: channelID, text: "x") }
    }

    @Test func aMessageInFlightWhenTheEngineIsStoppedIsSentAgainWhenItIsStartedAgain() async throws {
        let rig = Rig()
        rig.hold { $0.method == .post }
        try await rig.listenWithThread()
        _ = try rig.sync.send("hi", in: sharedThread)
        await rig.until { rig.server.held.count == 1 }
        rig.sync.stop()
        await rig.quiet()
        rig.sync.start()
        await rig.connect()
        await rig.quiet()
        #expect(rig.copy.pending(in: sharedThread).map(\.notSent) == [nil])
        #expect(rig.posts.count == 2, "the message stop() left sending is sent again by start(): posts \(rig.posts.count)")
    }
}
#endif
