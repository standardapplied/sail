#if HAS_SQLITE
import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailLocalCopy
@testable import SailSync
import Testing

private let readPath = "/v1/threads/\(sharedThread):read"
private let channelReadPath = "/v1/channels/\(channelID):read"
private let messagesPath = "/v1/threads/\(sharedThread)/messages"

private func refusal(_ status: Int, _ code: String) throws -> HTTPResponse {
    try Wire.answer(["error": ["code": code, "message": "Said by the server.", "field_errors": [Any]()]], status: status)
}

@MainActor
@Suite(.timeLimit(.minutes(1))) struct RulesTests {
    private func listening(unread: Bool = true) async throws -> Rig {
        let rig = Rig()
        try rig.warm([Channel(id: channelID, name: "app", agentsPaused: false, unread: unread)], at: 5) { try $0.put(try recordedThread(last: 3, read: 0), at: Cursor(5)) }
        await rig.listen()
        return rig
    }

    @Test(arguments: [429, 500, 502, 503])
    func aReadAnsweredBusyOrFailedWithNoWordsOfItsOwnIsKeptOwedAndSentAgainAfterTheWait(status: Int) async throws {
        let rig = try await listening()
        rig.answer("POST", readPath, HTTPResponse(status: status, body: Data("<html>".utf8)))
        rig.sync.markRead(thread: sharedThread, through: 3)
        await rig.until { rig.clock.pending.contains(.milliseconds(500)) }
        #expect(rig.copy.owed() == [.thread(sharedThread, through: 3)], "\(status)")
        rig.answer("POST", readPath, try Wire.threadRead(channelUnread: false, seq: 40))
        rig.clock.advance(by: .milliseconds(500))
        await rig.quiet()
        #expect(rig.requested(readPath) == 2 && rig.copy.owed().isEmpty)
    }

    @Test(arguments: [(404, "not_found"), (403, "forbidden"), (422, "invalid_request")])
    func aReadTheServerRefusesForGoodIsOwedNoMore(status: Int, code: String) async throws {
        let rig = try await listening()
        rig.answer("POST", readPath, try refusal(status, code))
        rig.answer("GET", "/v1/threads/\(sharedThread)", try Wire.command("thread", seq: 43))
        rig.sync.markRead(thread: sharedThread, through: 3)
        await rig.quiet()
        #expect(rig.copy.owed().isEmpty && rig.requested(readPath) == 1, "\(status)")
    }

    @Test func aPostAnsweredBusyIsSentAgainAndNotMarkedNotSent() async throws {
        let rig = try await listening()
        rig.answer("POST", messagesPath, try refusal(429, "rate_limited"))
        _ = try rig.sync.send("hi", in: sharedThread)
        await rig.until { rig.clock.pending.contains(.milliseconds(500)) }
        #expect(rig.copy.pending(in: sharedThread).first?.notSent == nil)
        rig.answer("POST", messagesPath, try Wire.posted(client: ClientID(rawValue: "msg-2"), event: 30, channelUnread: true, seq: 30, status: 200))
        rig.clock.advance(by: .milliseconds(500))
        await rig.quiet()
        #expect(rig.requested(messagesPath) == 2)
    }

    @Test func aBusyAnswerThatSaysHowLongToWaitIsWaitedForThatLongNotTheBackoff() async throws {
        let rig = try await listening()
        var busy = try refusal(429, "rate_limited")
        busy.headers["retry-after"] = "7"
        rig.answer("GET", messagesPath, busy)
        rig.sync.open(thread: sharedThread)
        await rig.until { rig.clock.pending.contains(.seconds(7)) }
        #expect(rig.requested("/v1/threads/\(sharedThread)/messages?limit=50") == 1)
    }

    @Test func theServersOwnFailureInWordsIsRetriedLikeABusyAnswerForAnOwedThreadReadAnOwedChannelReadAndAPost() async throws {
        let rig = try await listening()
        let internalFailure = try refusal(500, "internal")
        rig.answer("POST", readPath, internalFailure)
        rig.answer("POST", channelReadPath, internalFailure)
        rig.answer("POST", messagesPath, internalFailure)
        rig.sync.markRead(thread: sharedThread, through: 3)
        rig.sync.markRead(channel: channelID)
        let id = try rig.sync.send("hi", in: sharedThread)
        await rig.until { rig.clock.pending.filter { $0 == .milliseconds(500) }.count == 3 }
        #expect(rig.copy.owed().count == 2 && rig.copy.pending(in: sharedThread).first?.notSent == nil)
        rig.answer("POST", readPath, try Wire.threadRead(channelUnread: false, seq: 40))
        rig.answer("POST", channelReadPath, try Wire.command("channel-read", seq: 41))
        rig.answer("POST", messagesPath, try Wire.posted(client: id, event: 42, channelUnread: false, seq: 43))
        rig.clock.advance(by: .milliseconds(500))
        await rig.quiet()
        #expect(rig.copy.owed().isEmpty && rig.copy.pending(in: sharedThread).isEmpty)
    }

    @Test func aRefusalThatHappensToUseA5xxStatusStaysARefusal() async throws {
        let rig = try await listening()
        rig.answer("POST", messagesPath, try refusal(503, "passkey_not_configured"))
        _ = try rig.sync.send("hi", in: sharedThread)
        await rig.quiet()
        #expect(rig.copy.pending(in: sharedThread).first?.notSent == "Said by the server.")
        #expect(rig.requested(messagesPath) == 1)
    }

    @Test func aBusyAnswerToAnOwedReadAndToAPostSaysHowLongToWaitAndIsWaitedForThatLong() async throws {
        let rig = try await listening()
        var busy = try refusal(429, "rate_limited")
        busy.headers["retry-after"] = "9"
        rig.answer("POST", readPath, busy)
        rig.answer("POST", messagesPath, busy)
        rig.sync.markRead(thread: sharedThread, through: 3)
        _ = try rig.sync.send("hi", in: sharedThread)
        await rig.until { rig.clock.pending.filter { $0 == .seconds(9) }.count == 2 }
        #expect(!rig.clock.pending.contains(.milliseconds(500)))
    }

    @Test func stoppingSaysSoAndStartingAgainSaysCatchingUp() async throws {
        let rig = try await listening()
        rig.sync.stop()
        #expect(rig.sync.status == .stopped)
        rig.sync.start()
        #expect(rig.sync.status == .catchingUp)
    }

    @Test func aBusyAnswerThatSaysNothingOfTheWaitIsWaitedForTheBackoff() async throws {
        let rig = try await listening()
        rig.answer("POST", messagesPath, try refusal(429, "rate_limited"))
        _ = try rig.sync.send("hi", in: sharedThread)
        await rig.until { rig.clock.pending.contains(.milliseconds(500)) }
    }

    @Test func aReadOfTheEnginesOwnAnsweredFailedIsAskedAgainAfterTheWait() async throws {
        let rig = try await listening()
        rig.answer("GET", "/v1/threads/\(sharedThread)", HTTPResponse(status: 500, body: Data("<html>Bad gateway</html>".utf8)))
        rig.sync.open(thread: sharedThread)
        await rig.until { rig.clock.pending.contains(.milliseconds(500)) }
        rig.answer("GET", "/v1/threads/\(sharedThread)", try Wire.command("thread", seq: 41))
        rig.answer("GET", messagesPath, try Wire.page(read: 1, seq: 41))
        rig.clock.advance(by: .milliseconds(500))
        await rig.quiet()
        #expect(rig.copy.thread(sharedThread) != nil)
    }

    @Test func aThreadReadRaisedWhileTheFirstIsInFlightIsSentAgainWithTheHigherMark() async throws {
        let rig = try await listening()
        rig.hold { $0.path == readPath }
        rig.sync.markRead(thread: sharedThread, through: 1)
        await rig.until { rig.server.held.count == 1 }
        rig.sync.markRead(thread: sharedThread, through: 3)
        rig.server.release(try Wire.threadRead(channelUnread: true, seq: 40))
        await rig.until { rig.server.held.count == 1 }
        let marks = rig.server.requests.filter { $0.path == readPath }.compactMap { $0.body }.compactMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Int] }
        #expect(marks == [["seq": 1], ["seq": 3]])
        rig.server.release(try Wire.threadRead(channelUnread: false, seq: 41))
        await rig.quiet()
        #expect(rig.copy.owed().isEmpty)
    }

    @Test func aChannelReadMadeAgainWhileTheFirstIsInFlightIsSentAgain() async throws {
        let rig = try await listening()
        rig.hold { $0.path == channelReadPath }
        rig.sync.markRead(channel: channelID)
        await rig.until { rig.server.held.count == 1 }
        await rig.hear(rig.echo(ClientID(rawValue: "other"), seq: 4, id: 9, text: "more", by: bob))
        #expect(rig.copy.channel(channelID)?.value.unread == true)
        rig.sync.markRead(channel: channelID)
        rig.server.release(try Wire.command("channel-read", seq: 31))
        await rig.until { rig.server.held.count == 1 }
        #expect(rig.requested(channelReadPath) == 2)
        rig.server.release(try Wire.command("channel-read", seq: 32))
        await rig.quiet()
        #expect(rig.copy.owed().isEmpty)
    }

    @Test func aReadAnswerThatCannotBeKeptGoesThroughTheBackoffNotAHotLoop() async throws {
        let rig = try await listening()
        rig.hold { $0.path == readPath }
        rig.sync.markRead(thread: sharedThread, through: 3)
        await rig.until { rig.server.held.count == 1 }
        rig.copy.database.close()
        rig.server.release(try Wire.threadRead(channelUnread: false, seq: 40))
        await rig.until { rig.clock.pending.contains(.milliseconds(500)) }
        #expect(rig.requested(readPath) == 1)
    }

    @Test func aReadAnswerWithoutTheCallersMarkIsRefusedAsUnreadableLikeEveryOtherPersonalAnswer() async throws {
        let rig = try await listening()
        var body = try Wire.object("thread-read")
        body["last_read_seq"] = nil
        body["channel"] = ["id": channelID, "unread": false]
        rig.answer("POST", readPath, try Wire.answer(body, seq: 40))
        rig.answer("GET", "/v1/threads/\(sharedThread)", try Wire.command("thread", seq: 41))
        rig.sync.markRead(thread: sharedThread, through: 3)
        await rig.quiet()
        #expect(rig.copy.owed().isEmpty && rig.requested("/v1/threads/\(sharedThread)") == 1)
    }

    @Test func aThreadReadAnswerSaysWhatItsChannelsUnreadIsAndAPersonalThreadReadAndRemovalDoToo() async throws {
        let rig = try await listening()
        rig.answer("POST", readPath, try Wire.threadRead(channelUnread: false, seq: 40))
        rig.sync.markRead(thread: sharedThread, through: 3)
        await rig.quiet()
        #expect(rig.copy.channel(channelID)?.value.unread == false, "the answer says the channel is read though no channel read was made")
        var thread = try Wire.object("thread-read")
        thread["channel"] = ["id": channelID, "unread": true]
        await rig.hear(Wire.change(50, "thread.read", thread: sharedThread, object: thread))
        #expect(rig.copy.channel(channelID)?.value.unread == true)
        thread["channel"] = ["id": channelID, "unread": false]
        await rig.hear(Wire.change(51, "thread.removed", thread: sharedThread, object: thread))
        #expect(rig.copy.channel(channelID)?.value.unread == false && rig.copy.thread(sharedThread) == nil)
    }

    @Test func aPersonalThreadReadOrRemovalWithNoChannelIsAFrameThisAppCannotReadAndIsSaidSo() async throws {
        let rig = try await listening()
        let told = Seen()
        rig.sync.onUnreadable = { told.fields.append($0.field) }
        var thread = try Wire.object("thread-read")
        thread["channel"] = nil
        await rig.hear(Wire.change(50, "thread.read", thread: sharedThread, object: thread))
        #expect(told.fields.count == 1)
    }

    @Test(arguments: ["hello", "live", "reset"])
    func aFrameOfAKnownKindThisAppCannotReadEndsTheConnectionAndStartsAgainFromNothing(kind: String) async throws {
        let rig = Rig()
        try rig.warm { try $0.put(try recordedThread(), at: Cursor(0)) }
        await rig.listen()
        rig.server.write(Wire.sse(kind, ["schema_version": 1, "nonsense": true]))
        await rig.until { rig.sync.status == .reconnecting(.closed) }
        #expect(rig.copy.thread(sharedThread) == nil, "\(kind)")
    }
}
#endif
