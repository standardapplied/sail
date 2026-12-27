import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailSession
import Testing

@MainActor
@Suite(.timeLimit(.minutes(1))) struct SessionStoreTests {
    @Test func aLaunchReadsThePersonAndOpensTheStreamAfterTheCursorTheyWereReadAt() async throws {
        let bench = Bench()
        let opened = try await bench.launch(at: 7)
        #expect(opened.request.path == "/v1/stream?after=7")
        #expect(bench.store.me?.person.name == "Bob" && bench.store.connection == .live)
    }

    @Test func aChannelAndAThreadAreReadWhenOpenedAndHeld() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await bench.open(channel: channelID)
        try await bench.open(thread: threadID)
        #expect(bench.store.threads[channelID]?.map(\.id) == [threadID])
        #expect(bench.store.thread?.id == threadID && bench.store.messages.map(\.seq) == [1, 2])
    }

    /// Every recorded frame of the stream is applied to what it names, or is one the store leaves alone by design.
    @Test(arguments: try Goldens.names(in: "wire").filter { $0.hasPrefix(Goldens.streamFramePrefix) })
    func everyRecordedFrameIsAppliedOrLeftAloneByDesign(_ name: String) async throws {
        try await Self.play(name)
    }

    private static func play(_ name: String) async throws {
        let frame = try Goldens.object("wire/\(name).json")
        let data = frame["data"] as? [String: Any] ?? [:]
        let object = data["object"] as? [String: Any] ?? [:]
        let channel = (data["channel_id"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? object["channel_id"] as? String ?? channelID
        let thread = data["thread_id"] as? String ?? object["thread_id"] as? String
        let bench = Bench()
        bench.store.start()
        try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 0) { me in
            me["channels"] = name == "stream-channel-added" ? [] : [["id": channel, "name": "old", "agents_paused": false, "unread": false]]
        })
        let opened = try #require(await bench.desk.opened.next())
        opened.write(Wire.hello(), Wire.live(cursor: 0))
        await bench.until { bench.store.connection == .live }
        bench.store.open(channel: channel)
        await bench.desk.asked.next()?.answer(try Wire.answer("channel-threads", seq: 0) { $0["threads"] = [] })
        await bench.desk.asked.next()?.answer(try Wire.answer("channel-members", seq: 0) { $0["members"] = [] })
        await bench.until { bench.store.threads[channel] != nil }
        if let thread {
            bench.store.open(thread: thread)
            await bench.desk.asked.next()?.answer(try Wire.answer("thread", seq: 0) { held in
                (held["id"], held["channel_id"]) = (thread, channel)
                if data["type"] as? String == "task.removed" { held["task"] = object }
                if data["type"] as? String == "computer.changed" { held["computer"] = ["kind": "workspace", "state": "stopped"] }
            })
            await bench.desk.asked.next()?.answer(try Wire.answer("thread-messages", seq: 0) { page in
                page["messages"] = data["type"] as? String == "message.changed" ? [asked(object)] : []
            })
            await bench.until { bench.store.thread != nil }
        }
        if data["type"] as? String == "environment.changed" {
            bench.store.open(environment: channel)
            await bench.desk.asked.next()?.answer(try Wire.answer("environment", seq: 0) { $0["tag"] = "read" })
            await bench.until { bench.store.environment?.isRead == true }
        }
        let before = Seen(bench.store)
        let ignored: Set<String> = [
            "stream-hello", "stream-live", "stream-words", "stream-terminal-sessions-changed", "stream-foundations-changed", "stream-runner-changed",
            "stream-person-changed", "stream-foundations-changed-connector",
        ]
        opened.write(try Wire.frame(String(name.dropFirst(Goldens.streamFramePrefix.count))))
        if name == "stream-reset" {
            await bench.until { bench.store.connection == .reconnecting }
        } else if ignored.contains(name) {
            opened.write(try Wire.frame("channel-changed", id: 99) { channel in
                channel["object"] = ["id": channel["channel_id"] ?? channelID, "name": "marker", "agents_paused": false]
            })
            await bench.until { bench.store.cursor == Cursor(99) }
            let after = Seen(bench.store)
            #expect(after.threads == before.threads && after.members == before.members && after.thread == before.thread && after.messages == before.messages && after.spoken == before.spoken, "\(name) is left alone")
        } else {
            await bench.until { Seen(bench.store) != before }
        }
    }

    /// An event is applied to what is held only when it is newer than what that was answered at.
    @Test func anEventAtOrBelowTheCursorOfWhatIsHeldIsNotAppliedAgain() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await bench.open(thread: threadID, at: 5)
        stream.write(try Wire.frame("message-added", id: 5) { message(&$0, text: "old") })
        await bench.until { bench.store.cursor == Cursor(5) }
        #expect(bench.store.messages.first { $0.seq == 1 }?.text != "old")
    }

    @Test func aMessageOfAnotherJoinsTheOpenThreadMovesItsRowAndMarksTheChannelUnread() async throws {
        let bench = Bench()
        let stream = try await bench.launch(unread: false)
        try await bench.open(channel: channelID)
        try await bench.open(thread: threadID)
        stream.write(try Wire.frame("message-added", id: 9) { message(&$0, seq: 3, text: "Shipped.") })
        await bench.until { bench.store.messages.count == 3 }
        #expect(bench.store.thread?.last.text == "Shipped." && bench.store.threads[channelID]?.first?.last.seq == 3)
        #expect(bench.store.me?.channels.first?.unread == true)
    }

    @Test func aThreadReadOnAnotherDeviceSaysTheChannelIsRead() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        stream.write(try Wire.frame("thread-read") { read in
            var thread = read["object"] as? [String: Any] ?? [:]
            thread["channel"] = ["id": channelID, "unread": false]
            read["object"] = thread
        })
        await bench.until { bench.store.me?.channels.first?.unread == false }
    }

    @Test func wordsJoinTheOpenTurnInOrderAndGoWhenItsTextComes() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await bench.open(thread: turnThread, "thread-turn-open", "thread-messages-turn")
        #expect(bench.store.spoken?.text == "done")
        stream.write(words(0, "again"), words(1, " and more"), words(2, " still"))
        await bench.until { bench.store.spoken?.text == "done and more still" }
        #expect(bench.desk.asked.count == 0, "a frame already in what was said asks for nothing")
        stream.write(try Wire.frame("message-added-agent-text", id: 20))
        await bench.until { bench.store.spoken == nil }
    }

    @Test func aWordPastTheNextReadsTheThreadAgainForWhatWasMissed() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await bench.open(thread: turnThread, "thread-turn-open", "thread-messages-turn")
        stream.write(words(3, "late"))
        try await bench.asked("GET /v1/threads/\(turnThread)").answer(try Wire.answer("thread-turn-open", seq: 12) { thread in
            thread["turn"] = ["agent": "claude-code", "since": "2026-11-27T09:00:00.000Z", "turn_id": "\(turnThread).1", "words": "done all of it", "next_index": 4]
        })
        await bench.until { bench.store.spoken?.text == "done all of it" }
    }

    @Test func aTurnThatClosesTakesItsWordsWithIt() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await bench.open(thread: turnThread, "thread-turn-open", "thread-messages-turn")
        stream.write(try Wire.frame("thread-changed-turn-closed", id: 20))
        await bench.until { bench.store.spoken == nil }
    }

    @Test func aPostShowsAtOnceAndIsReplacedByTheServersMessage() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await bench.open(thread: threadID)
        let id = try #require(bench.store.post("Ready."))
        #expect(bench.store.outgoing.map(\.text) == ["Ready."])
        try await bench.asked("POST /v1/threads/\(threadID)/messages").answer(try Wire.answer("message-posted", seq: 9) { posted in
            posted["client_id"] = id.rawValue
            posted["seq"] = 3
            posted["id"] = "\(threadID).3"
            posted["event"] = 9
            posted["author"] = "fde_00000000000000000000000000000002"
        })
        await bench.until { bench.store.outgoing.isEmpty }
        #expect(bench.store.messages.last?.clientID == id && bench.store.me?.channels.first?.unread == false)
    }

    @Test func aPostTheServerDidNotTakeSaysSoAndIsSentAgainAsItWas() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await bench.open(thread: threadID)
        let id = try #require(bench.store.post("Ready."))
        let first = try await bench.asked("POST /v1/threads/\(threadID)/messages")
        first.reply(.failure(.unreachable("gone")))
        await bench.until { bench.store.outgoing.first?.failed != nil }
        bench.store.retry(id)
        let again = try await bench.asked("POST /v1/threads/\(threadID)/messages")
        #expect(again.request.body == first.request.body)
    }

    @Test(arguments: Ending.allCases)
    func anyEndOfTheStreamReadsAgainWhatIsOpenAndHoldsOnlyTheAnswers(_ ending: Ending) async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await bench.open(channel: elsewhere)
        try await bench.open(channel: channelID)
        try await bench.open(thread: threadID)
        #expect(await bench.clock.sleeps.next() == SessionStore.silence)
        switch ending {
        case .drop: stream.writer.finish(throwing: SailError.unreachable("dropped"))
        case .reset: stream.write(try Wire.frame("reset"))
        case .unreadable: stream.write(Wire.sse("live", ["schema_version": 1]))
        case .silence: bench.clock.advance(by: SessionStore.silence)
        case .anotherServer: stream.write(Wire.hello(server: "another"))
        }
        let wait = try #require(await bench.clock.sleeps.next())
        bench.clock.advance(by: wait)
        try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 30))
        try await bench.answerChannel(at: 31) { $0["threads"] = [] }
        try await bench.asked("GET /v1/threads/\(threadID)").answer(try Wire.answer("thread", seq: 31) { $0["title"] = "Again" })
        try await bench.asked("GET /v1/threads/\(threadID)/messages?limit=50").answer(try Wire.answer("thread-messages", seq: 31) { $0["messages"] = [] })
        let again = try #require(await bench.desk.opened.next())
        #expect(again.request.path == "/v1/stream?after=30")
        #expect(bench.store.threads[channelID]?.isEmpty == true && bench.store.thread?.title == "Again" && bench.store.messages.isEmpty)
        #expect(bench.store.threads[elsewhere] == nil && bench.store.members[elsewhere] == nil, "a list no screen has open is let go, not kept stale")
    }

    @Test func aStopEndsEveryTaskAndAnAnswerAfterItIsNotUsed() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        bench.desk.deaf.withLock { $0 = true }
        bench.store.open(channel: channelID)
        let list = try await bench.asked("GET /v1/channels/\(channelID)/threads?limit=50")
        bench.store.stop()
        list.answer(try Wire.answer("channel-threads", seq: 3))
        await bench.until { bench.store.running == 0 }
        #expect(bench.store.threads[channelID] == nil && bench.desk.asked.count == 0)
    }

    @Test func anAnswerForAThreadNoLongerOpenIsNotUsed() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        bench.store.open(thread: threadID)
        let late = try await bench.asked("GET /v1/threads/\(threadID)")
        try await bench.open(thread: turnThread, "thread-turn-open", "thread-messages-turn")
        late.answer(try Wire.answer("thread", seq: 3))
        await bench.until { bench.store.running == 1 }
        #expect(bench.store.thread?.id == turnThread)
    }

    /// An event heard while a list is read is applied to its answer when it is newer than it.
    @Test func anEventHeardWhileAListIsReadIsAppliedToItsAnswer() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        bench.store.open(channel: channelID)
        let list = try await bench.asked("GET /v1/channels/\(channelID)/threads?limit=50")
        stream.write(try Wire.frame("thread-changed", id: 8) { thread(&$0, title: "Renamed") })
        await bench.until { bench.store.cursor == Cursor(8) }
        list.answer(try Wire.answer("channel-threads", seq: 7))
        try await bench.asked("GET /v1/channels/\(channelID)/members").answer(try Wire.answer("channel-members", seq: 7))
        await bench.until { bench.store.threads[channelID] != nil }
        #expect(bench.store.threads[channelID]?.first?.title == "Renamed")
    }

    enum Ending: CaseIterable, Sendable {
        case drop, reset, unreadable, silence, anotherServer
    }

    /// Silence is counted from the last byte heard, not from the connection's start.
    @Test func aStreamThatSpokeLatelyIsNotTakenAsSilent() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        #expect(await bench.clock.sleeps.next() == SessionStore.silence)
        bench.clock.advance(by: .seconds(30))
        stream.write(try Wire.frame("channel-changed", id: 50))
        await bench.until { bench.store.cursor == Cursor(50) }
        bench.clock.advance(by: .seconds(15))
        #expect(await bench.clock.sleeps.next() == .seconds(30))
        #expect(bench.store.connection == .live)
    }

    /// A thread gone while the stream was down is let go on the read again, not asked for again and again.
    @Test func anOpenThreadTheServerNoLongerHasIsLetGoOnTheReadAgain() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await bench.open(thread: threadID)
        #expect(await bench.clock.sleeps.next() == SessionStore.silence)
        stream.writer.finish()
        bench.clock.advance(by: try #require(await bench.clock.sleeps.next()))
        try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 30))
        let gone = try Exchange("refusal-not-found", in: "wire")
        try await bench.asked("GET /v1/threads/\(threadID)").answer(HTTPResponse(status: gone.status, body: gone.body))
        let again = try #require(await bench.desk.opened.next())
        #expect(again.request.path == "/v1/stream?after=30" && bench.store.openThread == nil && bench.store.thread == nil)
    }

    @Test func aStreamTheServerIsTooBusyForIsAskedAgainAfterTheWaitItAsks() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        #expect(await bench.clock.sleeps.next() == SessionStore.silence)
        bench.desk.busy.withLock { $0 = true }
        stream.writer.finish()
        bench.clock.advance(by: try #require(await bench.clock.sleeps.next()))
        try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 2))
        #expect(await bench.clock.sleeps.next() == .seconds(3))
    }

    @Test func aConnectionThatWentLiveWaitsTheShortestAfterItsEnd() async throws {
        let bench = Bench()
        var stream = try await bench.launch()
        for _ in 0 ..< 2 {
            #expect(await bench.clock.sleeps.next() == SessionStore.silence)
            stream.writer.finish()
            let wait = try #require(await bench.clock.sleeps.next())
            #expect(wait == .milliseconds(500))
            bench.clock.advance(by: wait)
            try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 2))
            stream = try #require(await bench.desk.opened.next())
            stream.write(Wire.hello(), Wire.live(cursor: 2))
            await bench.until { bench.store.connection == .live }
        }
    }

    /// A change told to everyone of a message not held, or of a thread not held below the pages held, makes no row of it and asks
    /// nothing.
    @Test func aChangeOfWhatIsNotHeldMakesNoRow() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        bench.store.open(channel: channelID)
        try await bench.answerChannel { $0["threads"] = ($0["threads"] as? [[String: Any]] ?? []).map { $0.merging(["id": nextThread]) { $1 } } }
        bench.store.open(thread: "\(turnThread)")
        try await bench.asked("GET /v1/threads/\(turnThread)").answer(try Wire.answer("thread-turn-open", seq: 0))
        try await bench.asked("GET /v1/threads/\(turnThread)/messages?limit=50").answer(try Wire.answer("thread-messages-turn", seq: 0) { $0["messages"] = [] })
        await bench.until { bench.store.thread != nil }
        stream.write(try Wire.frame("thread-changed"), try Wire.frame("message-changed-answered") { message in
            var object = message["object"] as? [String: Any] ?? [:]
            object["thread_id"] = turnThread
            message["object"] = object
        })
        let answered = try #require(try Goldens.object("wire/stream-message-changed-answered.json")["id"] as? Int)
        await bench.until { bench.store.cursor == Cursor(answered) }
        #expect(bench.store.threads[channelID]?.map(\.id) == [nextThread] && bench.store.messages.isEmpty && bench.desk.asked.count == 0)
    }

    /// A thread taken away by a change told to everyone does not say the channel's `unread`: the person is read again.
    @Test func aThreadRemovedForEveryoneFromAChannelShownUnreadReadsThePersonAgain() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        stream.write(try Wire.frame("thread-removed") { removed in
            var object = removed["object"] as? [String: Any] ?? [:]
            object["channel"] = nil
            removed["object"] = object
        })
        try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 30) { $0["channels"] = [] })
        await bench.until { bench.store.me?.channels.isEmpty == true }
    }

    @Test func thePersonsReadsAreHeldAsTheServerAnswersThem() async throws {
        let bench = Bench()
        _ = try await bench.launch(unread: false)
        try await bench.open(thread: threadID)
        bench.store.read(thread: threadID, through: 2)
        try await bench.asked("POST /v1/threads/\(threadID):read").answer(try Wire.answer("thread-read", seq: 8))
        await bench.until { bench.store.me?.channels.first?.unread == true }
        #expect(bench.store.thread?.lastReadSeq == 1)
        bench.store.read(channel: channelID, upTo: Cursor(8))
        let read = try await bench.asked("POST /v1/channels/\(channelID):read")
        #expect(read.request.body.map { String(decoding: $0, as: UTF8.self) } == #"{"up_to":8}"#)
        read.answer(try Wire.answer("channel-read", seq: 9))
        await bench.until { bench.store.me?.channels.first?.unread == false }
    }
}

/// What a screen can see of the store, to tell whether a frame changed it.
struct Seen: Equatable {
    let me: Me?
    let threads: [String: [ChannelThread]]
    let members: [String: [Member]]
    let thread: ChannelThread?
    let messages: [ChannelMessage]
    let spoken: SessionStore.Spoken?
    let environment: HeldEnvironment?
    /// How many times each thread's checkpoints were told changed: what a `checkpoints.changed` moves.
    let checkpointsTold: CheckpointsTold
    /// What the stream told of knowledge files: what a `knowledge.changed` moves.
    let knowledgeTold: KnowledgeTold

    @MainActor
    init(_ store: SessionStore) {
        me = store.me
        threads = store.threads
        members = store.members
        thread = store.thread
        messages = store.messages
        spoken = store.spoken
        environment = store.environment
        checkpointsTold = store.checkpointsTold
        knowledgeTold = store.knowledgeTold
    }
}

private func message(_ frame: inout [String: Any], seq: Int = 1, text: String) {
    var message = frame["object"] as? [String: Any] ?? [:]
    message["text"] = text
    message["seq"] = seq
    message["id"] = "\(threadID).\(seq)"
    frame["object"] = message
}

/// The ask a `message.changed` answers or withdraws, as it was before.
private func asked(_ message: [String: Any]) -> [String: Any] {
    var message = message
    var ask = message["ask"] as? [String: Any] ?? [:]
    ask["answered"] = nil
    ask["withdrawn"] = nil
    message["ask"] = ask
    return message
}

private func thread(_ frame: inout [String: Any], title: String) {
    var thread = frame["object"] as? [String: Any] ?? [:]
    thread["title"] = title
    frame["object"] = thread
}
