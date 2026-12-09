#if HAS_SQLITE
import Foundation
import SailAPI
import SailKitTestSupport
import SailLocalCopy
@testable import SailSync
import Testing

private let readPath = "/v1/threads/\(sharedThread):read"
private let channelReadPath = "/v1/channels/\(channelID):read"

@MainActor
@Suite(.timeLimit(.minutes(1))) struct OwedTests {
    private func listening(unread: Bool = true) async throws -> Rig {
        let rig = Rig()
        try rig.warm([Channel(id: channelID, name: "app", agentsPaused: false, unread: unread)], at: 5) { try $0.put(try recordedThread(last: 2, read: 0), at: Cursor(5)) }
        await rig.listen()
        return rig
    }

    @Test func aThreadReadThatNeverReachedTheServerIsSentAgainAfterTheWaitAndNotAgainOnceAnswered() async throws {
        let rig = try await listening()
        rig.sync.markRead(thread: sharedThread, through: 2)
        #expect(rig.copy.thread(sharedThread)?.value.isUnread == false)
        await rig.until { rig.clock.pending.contains(.milliseconds(500)) }
        #expect(rig.copy.owed() == [.thread(sharedThread, through: 2)])
        rig.answer("POST", readPath, try Wire.threadRead(channelUnread: false, seq: 40))
        rig.clock.advance(by: .milliseconds(500))
        await rig.quiet()
        #expect(rig.requested(readPath) == 2 && rig.copy.owed().isEmpty)
    }

    @Test func aChannelReadThatNeverReachedTheServerIsSentAgainToo() async throws {
        let rig = try await listening()
        rig.sync.markRead(channel: channelID)
        await rig.until { rig.clock.pending.contains(.milliseconds(500)) }
        #expect(rig.copy.owed() == [.channel(channelID, upTo: 5)])
        rig.answer("POST", channelReadPath, try Wire.command("channel-read", seq: 41))
        rig.clock.advance(by: .milliseconds(500))
        await rig.quiet()
        #expect(rig.requested(channelReadPath) == 2 && rig.copy.owed().isEmpty)
    }

    private func upTo(_ request: HTTPRequest) throws -> Int? {
        (try JSONSerialization.jsonObject(with: Wire.require(request.body, "body")) as? [String: Any])?["up_to"] as? Int
    }

    @Test func aChannelReadNamesTheCursorTheAppHeldAndEveryResendCarriesThatOne() async throws {
        let rig = try await listening()
        rig.sync.markRead(channel: channelID)
        await rig.until { rig.clock.pending.contains(.milliseconds(500)) }
        await rig.deliver(rig.echo(ClientID(rawValue: "theirs"), seq: 3, id: 8, text: "newer", by: bob))
        rig.clock.advance(by: .milliseconds(500))
        await rig.until { rig.clock.pending.contains(.seconds(1)) }
        let posts = rig.server.requests.filter { $0.path == channelReadPath }
        #expect(try posts.map(upTo) == [5, 5], "the cursor held when the person read, not the one held when it was sent again")
    }

    @Test func aChannelReadSentLateReadsNoMoreThanThePersonSawAndWhatCameAfterStaysUnread() async throws {
        let rig = try await listening()
        rig.sync.markRead(channel: channelID)
        await rig.until { rig.clock.pending.contains(.milliseconds(500)) }
        await rig.deliver(rig.echo(ClientID(rawValue: "theirs"), seq: 3, id: 8, text: "newer", by: bob))
        #expect(rig.copy.channel(channelID)?.value.unread == true && rig.copy.thread(sharedThread)?.value.isUnread == true)
        rig.answer("POST", channelReadPath, try Wire.answer(["id": channelID, "name": "app", "agents_paused": false, "unread": true], seq: 41))
        rig.clock.advance(by: .milliseconds(500))
        await rig.quiet()
        #expect(rig.copy.owed().isEmpty)
        #expect(rig.copy.channel(channelID)?.value.unread == true && rig.copy.thread(sharedThread)?.value.isUnread == true)
    }

    @Test func theAnswersReadUpToIsWhereTheMarkStandsAndIsReadFromItNotFromWhatWasSent() async throws {
        let rig = try await listening()
        rig.sync.markRead(channel: channelID)
        await rig.until { rig.clock.pending.contains(.milliseconds(500)) }
        await rig.deliver(rig.echo(ClientID(rawValue: "theirs"), seq: 3, id: 8, text: "newer", by: bob))
        #expect(rig.copy.thread(sharedThread)?.value.isUnread == true)
        rig.answer("POST", channelReadPath, try Wire.answer(["id": channelID, "name": "app", "agents_paused": false, "unread": true, "read_up_to": 8], seq: 41))
        rig.clock.advance(by: .milliseconds(500))
        await rig.quiet()
        #expect(rig.copy.thread(sharedThread)?.value.isUnread == false, "the mark stands at 8, which the thread's newest message was told at")
        #expect(rig.copy.channel(channelID)?.value.unread == true)
    }

    @Test func aReadThatLeavesSomethingNewerUnreadAsksForTheThreadsShownUnreadAndTheirOwnMarksSay() async throws {
        let rig = Rig()
        try rig.warm([Channel(id: channelID, name: "app", agentsPaused: false, unread: true)], at: 5) { _ = try $0.put(ThreadPage(threads: [try recordedThread(last: 2, read: 0)]), in: channelID, after: nil, at: Cursor(7)) }
        await rig.listen()
        #expect(rig.copy.thread(sharedThread)?.value.isUnread == true)
        var read = try Wire.object("thread")
        read["last_read_seq"] = 2
        var last = try Wire.require(read["last"] as? [String: Any], "last")
        last["seq"] = 2
        read["last"] = last
        rig.answer("GET", "/v1/threads/\(sharedThread)", try Wire.answer(read, seq: 41))
        rig.answer("POST", channelReadPath, try Wire.answer(["id": channelID, "name": "app", "agents_paused": false, "unread": true, "read_up_to": 5], seq: 41))
        rig.sync.markRead(channel: channelID)
        await rig.quiet()
        #expect(rig.requested("/v1/threads/\(sharedThread)") == 1)
        #expect(rig.copy.thread(sharedThread)?.value.isUnread == false, "the thread's own mark says the server read it, which the channel's mark alone could not say")
    }

    @Test func aChannelReadAnsweredWithNoReadUpToIsAnAnswerThisAppCannotReadAndIsSaid() async throws {
        let rig = try await listening()
        let told = Seen()
        rig.sync.onUnreadable = { told.fields.append($0.field) }
        rig.answer("POST", channelReadPath, try Wire.answer(["id": channelID, "name": "app", "agents_paused": false, "unread": false], seq: 41))
        rig.sync.markRead(channel: channelID)
        await rig.quiet()
        #expect(told.fields == ["read_up_to"])
    }

    @Test func aReadOwedForAThreadThatIsRemovedIsOwedNoMore() async throws {
        let rig = try await listening()
        rig.sync.markRead(thread: sharedThread, through: 2)
        await rig.until { rig.clock.pending.contains(.milliseconds(500)) }
        #expect(rig.copy.owed() == [.thread(sharedThread, through: 2)])
        var gone = try Wire.object("stream-thread-removed")
        gone["id"] = sharedThread
        await rig.deliver(Wire.change(9, "thread.removed", thread: sharedThread, object: gone))
        #expect(rig.copy.owed().isEmpty && rig.copy.thread(sharedThread) == nil)
    }

    @Test func aChannelReadOwedForALaterCursorStaysOwedWhenTheEarlierOneIsAnswered() async throws {
        let rig = try await listening()
        rig.hold { $0.path == channelReadPath }
        rig.sync.markRead(channel: channelID)
        await rig.until { rig.server.held.count == 1 }
        await rig.hear(rig.echo(ClientID(rawValue: "theirs"), seq: 3, id: 8, text: "newer", by: bob))
        rig.sync.markRead(channel: channelID)
        #expect(rig.copy.owed() == [.channel(channelID, upTo: 8)])
        rig.server.release(try Wire.command("channel-read", seq: 41))
        await rig.until { rig.server.held.count == 1 }
        #expect(rig.copy.owed() == [.channel(channelID, upTo: 8)])
    }

    @Test func aReadOwedWhenTheAppQuitIsSentAtTheNextLaunch() async throws {
        let rig = try await listening()
        rig.hold { $0.path == readPath }
        rig.sync.markRead(thread: sharedThread, through: 2)
        await rig.until { rig.server.held.count == 1 }
        rig.relaunch()
        rig.server.replies = { _ in .unreachable }
        rig.answer("POST", readPath, try Wire.threadRead(channelUnread: false, seq: 42))
        rig.server.replies = { [weak rig] request in rig?.answers["POST \(request.path)"].map { .answer($0) } ?? .unreachable }
        #expect(rig.copy.owed() == [.thread(sharedThread, through: 2)])
        rig.sync.start()
        await rig.connect()
        await rig.until { rig.copy.owed().isEmpty }
        #expect(rig.copy.owed().isEmpty)
    }

    @Test func aReadTheServerRefusesIsOwedNoMoreAndTheThreadIsReadFromTheServer() async throws {
        let rig = try await listening()
        rig.answer("POST", readPath, try Wire.exchange("refusal-not-found"))
        rig.answer("GET", "/v1/threads/\(sharedThread)", try Wire.command("thread", seq: 43))
        rig.sync.markRead(thread: sharedThread, through: 2)
        await rig.quiet()
        #expect(rig.copy.owed().isEmpty && rig.requested("/v1/threads/\(sharedThread)") == 1)
    }

    @Test func nothingTheEngineStartedOutlivesStopEvenWhenTheAnswerFailsAfterIt() async throws {
        let rig = try await listening()
        rig.hold { $0.path == readPath }
        rig.sync.markRead(thread: sharedThread, through: 2)
        await rig.until { rig.server.held.count == 1 }
        rig.sync.stop()
        rig.server.release(HTTPResponse(status: 500, body: Data()))
        await rig.settle()
        #expect(!rig.clock.pending.contains(.milliseconds(500)) && rig.requested(readPath) == 1)
    }

    @Test func aThreadStartedWhenTheEngineIsStoppedWritesNothingAndStartsNoRead() async throws {
        let rig = Rig()
        rig.hold { $0.method == .post && $0.path == "/v1/channels/\(channelID)/threads" }
        try rig.warm()
        await rig.listen()
        let starting = Task { try await rig.sync.startThread(in: channelID, text: "x") }
        await rig.untilReached { rig.server.held.count == 1 }
        rig.sync.stop()
        rig.server.release(try Wire.command("thread-created", seq: 50, status: 201))
        await #expect(throws: (any Error).self) { try await starting.value }
        await rig.settle()
        #expect(rig.copy.thread(sharedThread) == nil, "the engine was stopped: what came after is of another time")
        #expect(rig.requested("/v1/threads/\(sharedThread)") == 0 && rig.requested("/v1/threads/\(sharedThread)/messages?limit=50") == 0)
    }

    /// A screen that asks twice under one client id starts two tasks, and only the later is kept by the id: a stop still ends both.
    @Test func aStopEndsBothStartsOfAThreadAskedTwiceUnderOneClientID() async throws {
        let rig = Rig()
        rig.hold { $0.method == .post && $0.path == "/v1/channels/\(channelID)/threads" }
        try rig.warm()
        await rig.listen()
        let clientID = ClientID()
        let first = Task { try await rig.sync.startThread(in: channelID, text: "x", clientID: clientID) }
        await rig.untilReached { rig.server.held.count == 1 }
        let second = Task { try await rig.sync.startThread(in: channelID, text: "x", clientID: clientID) }
        await rig.untilReached { rig.server.held.count == 2 }
        rig.sync.stop()
        await rig.settle()
        #expect(rig.server.held.isEmpty, "every task the engine started ends at a stop: \(rig.server.held.count) still asking")
        while !rig.server.held.isEmpty { rig.server.release(HTTPResponse(status: 500, body: Data())) }
        await #expect(throws: (any Error).self) { try await first.value }
        await #expect(throws: (any Error).self) { try await second.value }
    }

    @Test func aReadOwedWhenTheEngineIsStoppedIsSentAgainWhenItIsStartedAgain() async throws {
        let rig = Rig()
        rig.hold { $0.method == .post }
        try rig.warm([Channel(id: channelID, name: "app", agentsPaused: false, unread: true)]) { try $0.put(try recordedThread(last: 3, read: 0), at: Cursor(0)) }
        await rig.listen()
        rig.sync.markRead(thread: sharedThread, through: 3)
        await rig.until { rig.server.held.count == 1 }
        rig.sync.stop()
        await rig.quiet()
        rig.sync.start()
        await rig.connect()
        await rig.quiet()
        #expect(rig.copy.owed() == [.thread(sharedThread, through: 3)])
        #expect(rig.requested(readPath) == 2, "the read owed when stop() came is sent again by start(): \(rig.requested(readPath))")
    }
}
#endif
