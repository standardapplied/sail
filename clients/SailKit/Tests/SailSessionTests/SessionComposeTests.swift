import Foundation
import SailAPI
import SailDesign
import SailKitTestSupport
@testable import SailSession
import Testing

let askingThread = "00000000-0000-7000-8000-000000000014"
let theAsk = "\(askingThread).2"

/// What the person writes from a thread or a channel: posts, new threads, answers to an agent's ask and a stop of its turn.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SessionComposeTests {
    @Test(arguments: [true, false])
    func aPostShowsAtOnceAndIsReplacedOnceWhicheverOfItsAnswerAndItsEventComesFirst(_ answerFirst: Bool) async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await bench.open(thread: threadID)
        let id = try #require(bench.store.post("Ready."))
        #expect(bench.store.outgoing.map(\.text) == ["Ready."] && bench.store.messages.count == 2)
        let post = try await bench.asked("POST /v1/threads/\(threadID)/messages")
        let event = try Wire.frame("message-added", id: 9) { $0["object"] = posted(id, $0["object"]) }
        if answerFirst {
            post.answer(try Wire.answer("message-posted", seq: 9) { $0 = posted(id, $0) })
            await bench.until { bench.store.outgoing.isEmpty }
            stream.write(event)
        } else {
            stream.write(event)
            await bench.until { bench.store.outgoing.isEmpty }
            post.answer(try Wire.answer("message-posted", seq: 9) { $0 = posted(id, $0) })
        }
        await bench.until { bench.store.cursor == Cursor(9) && bench.store.running == 1 }
        #expect(bench.store.messages.map(\.seq) == [1, 2, 3] && bench.store.messages.last?.clientID == id)
        #expect(bench.store.pending.isEmpty && bench.desk.requests.withLock { $0.filter { $0.hasPrefix("POST") } }.count == 1)
    }

    @Test(arguments: Delivery.allCases)
    func aPostSaysWhenItReachesTheAgentsTurnAsWIRENamesIt(_ when: Delivery) async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await bench.open(thread: threadID)
        let id = try #require(bench.store.post("Tests are green.", when: when))
        let post = try await bench.asked("POST /v1/threads/\(threadID)/messages")
        let recorded = try #require(try Exchange("message-posted", in: "wire").requestBody)
        var expected = try object(recorded)
        expected["client_id"] = id.rawValue
        expected["when"] = when == .now ? "now" : "after_this_step"
        #expect(try object(post.request.body) == expected)
    }

    /// A post the server did not take stays with its thread while another is open, and its retry, under the same client id, stores
    /// one message: the server answers the first post's.
    @Test func aFailedPostOutlivesASwitchOfThreadsAndItsRetryStoresOneMessage() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await bench.open(thread: threadID)
        let id = try #require(bench.store.post("Tests are green."))
        let first = try await bench.asked("POST /v1/threads/\(threadID)/messages")
        first.reply(.failure(.unreachable("gone")))
        await bench.until { bench.store.outgoing.first?.failed != nil }
        try await bench.open(thread: turnThread, "thread-turn-open", "thread-messages-turn")
        #expect(bench.store.outgoing.isEmpty && bench.store.pending.count == 1)
        try await bench.open(thread: threadID)
        #expect(bench.store.outgoing.map(\.clientID) == [id] && bench.store.outgoing.first?.failed == .unreachable("gone"))
        bench.store.retry(id)
        let again = try await bench.asked("POST /v1/threads/\(threadID)/messages")
        #expect(again.request.body == first.request.body)
        again.answer(try Wire.answer("message-posted-again", seq: 9) { $0["client_id"] = id.rawValue })
        await bench.until { bench.store.pending.isEmpty }
        #expect(bench.store.messages.filter { $0.clientID == id }.count == 1 && bench.store.messages.map(\.seq) == [1, 2])
        #expect(bench.desk.requests.withLock { $0.filter { $0.hasPrefix("POST") } }.count == 2)
    }

    @Test func aClientIDUsedForAnotherMessageIsRefusedInTheServersWordsAndTheRowCanBeLetGo() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await bench.open(thread: threadID)
        let id = try #require(bench.store.post("Different body."))
        try await bench.asked("POST /v1/threads/\(threadID)/messages").answer(try Wire.answer("refusal-client-id-reused", seq: 9))
        await bench.until { bench.store.outgoing.first?.failed != nil }
        guard case let .refused(refusal) = bench.store.outgoing.first?.failed else { Issue.record("not refused"); return }
        #expect(refusal.message == "Client id 'msg-2' was already used for another message." && refusal.code == .known(.conflict))
        bench.store.discard(id)
        #expect(bench.store.pending.isEmpty && bench.store.messages.count == 2)
    }

    @Test func onlyARowTheServerDidNotTakeIsSentAgainOrLetGo() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await bench.open(thread: threadID)
        let id = try #require(bench.store.post("Ready."))
        _ = try await bench.asked("POST /v1/threads/\(threadID)/messages")
        bench.store.retry(id)
        bench.store.discard(id)
        #expect(bench.store.pending.count == 1 && bench.desk.asked.count == 0)
    }

    /// A new thread shows at the top of its channel at once, and the server's thread takes its place once, whether the answer or the
    /// `thread.added` comes first.
    @Test(arguments: [true, false])
    func aStartedThreadIsReplacedOnceByTheServersWhicheverComesFirst(_ answerFirst: Bool) async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await bench.open(channel: channelID)
        let id = try #require(bench.store.startThread(in: channelID, text: "Ready to ship.", title: "Launch checklist"))
        #expect(bench.store.starting(in: channelID).map(\.text) == ["Ready to ship."] && bench.store.starting(in: elsewhere).isEmpty)
        let start = try await bench.asked("POST /v1/channels/\(channelID)/threads")
        var expected = try object(try #require(try Exchange("thread-created", in: "wire").requestBody))
        expected["client_id"] = id.rawValue
        expected["visibility"] = nil
        #expect(try object(start.request.body) == expected)
        let added = try Wire.frame("thread-added") { $0["object"] = started(id, $0["object"]) }
        if answerFirst {
            start.answer(try Wire.answer("thread-created", seq: 5) { $0 = started(id, $0) })
            await bench.until { bench.store.starting(in: channelID).isEmpty }
            stream.write(added)
        } else {
            stream.write(added)
            await bench.until { bench.store.starting(in: channelID).isEmpty }
            start.answer(try Wire.answer("thread-created", seq: 5) { $0 = started(id, $0) })
        }
        await bench.until { bench.store.cursor == Cursor(4) && bench.store.running == 1 }
        #expect(bench.store.threads[channelID]?.map(\.id) == [nextThread, threadID])
        #expect(bench.store.threads[channelID]?.first?.clientID == id && bench.store.pending.isEmpty)
    }

    @Test func aThreadTheServerDidNotStartSaysSoAndIsSentAgainUnderItsClientID() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await bench.open(channel: channelID)
        let id = try #require(bench.store.startThread(in: channelID, text: "Ready to ship."))
        let first = try await bench.asked("POST /v1/channels/\(channelID)/threads")
        first.reply(.failure(.unreachable("gone")))
        await bench.until { bench.store.starting(in: channelID).first?.failed != nil }
        bench.store.retry(id)
        #expect(bench.store.starting(in: channelID).first?.failed == nil)
        let again = try await bench.asked("POST /v1/channels/\(channelID)/threads")
        #expect(again.request.body == first.request.body)
        again.answer(try Wire.answer("thread-created", seq: 5) { $0 = started(id, $0) })
        await bench.until { bench.store.starting(in: channelID).isEmpty }
        #expect(bench.store.threads[channelID]?.first?.id == nextThread)
    }

    /// The card holds the decision while its answer is on its way; the answer message then says the ask is answered before the ask's
    /// own change is heard.
    @Test func anAnswerHoldsItsDecisionWhileOnItsWayAndThenTheAskIsAnswered() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await openAsk(bench)
        bench.store.answer(ask: theAsk, with: .allow)
        bench.store.answer(ask: theAsk, with: .deny(nil))
        #expect(bench.store.answering == [theAsk: .allow] && askState(bench) == .sending(.allow))
        let recorded = try Exchange("ask-answered", in: "wire-next")
        let answer = try await answered(bench, as: recorded)
        var expected = try object(try #require(recorded.requestBody))
        let id = try #require(try object(answer.request.body)["client_id"] as? String)
        expected["client_id"] = id
        #expect(try object(answer.request.body) == expected)
        answer.answer(try Wire.answer("ask-answered", in: "wire-next", seq: 25) { $0["client_id"] = id })
        await bench.until { bench.store.answering.isEmpty }
        #expect(bench.store.messages.map(\.seq) == [1, 2, 3] && askState(bench) == .answered("Someone allowed it."))
        #expect(bench.desk.asked.count == 0)
        stream.write(try Wire.frame("message-changed-answered"))
        await bench.until { bench.store.messages.first { $0.id == theAsk }?.ask?.answered != nil }
    }

    @Test(arguments: [("refusal-answer-already", ErrorCode.conflict, "Sam answered this already."), ("refusal-answer-not-owner", .forbidden, "Only Sam answers this.")])
    func aRefusedAnswerIsTheAsksWordsUntilTheAskChanges(_ name: String, _ code: ErrorCode, _ words: String) async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await openAsk(bench)
        var told: [AskState?] = []
        let tell = bench.store.onChange
        bench.store.onChange = { changed in
            if bench.store.refusals[theAsk] != nil { told.append(askState(bench)) }
            tell(changed)
        }
        bench.store.answer(ask: theAsk, with: .allow)
        try await answered(bench, as: try Exchange(name, in: "wire-next")).answer(try Wire.answer(name, in: "wire-next", seq: 25))
        await bench.until { bench.store.refusals[theAsk] != nil }
        #expect(!told.isEmpty && told.allSatisfy { $0 == .open }, "a screen told of the refusal still held the answer: \(told)")
        #expect(bench.store.refusals[theAsk] == .refused(Refusal(code: .known(code), message: words)) && bench.store.answering.isEmpty)
        let ask = try #require(bench.store.threadScreen(now: .now)?.lines.compactMap { if case let .ask(ask) = $0.facts { ask } else { nil } }.first)
        #expect(ask.state == .open && ask.refused == words)
        stream.write(try Wire.frame("message-changed-answered"))
        await bench.until { bench.store.refusals.isEmpty }
    }

    @Test func aStopOfTheTurnHoldsTheThreadItAnswers() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await bench.open(thread: turnThread, "thread-turn-open", "thread-messages-turn", at: 9)
        bench.store.interrupt()
        let stop = try await bench.asked("POST /v1/threads/\(turnThread):interrupt")
        #expect(stop.request.body == nil)
        stop.answer(try Wire.answer("thread-interrupted", in: "wire-next", seq: 10) { $0["title"] = "Stopping" })
        await bench.until { bench.store.thread?.title == "Stopping" }
        #expect(bench.store.thread?.turn != nil && bench.store.refusals.isEmpty)
    }

    @Test func aRefusedStopIsTheThreadsWordsUntilTheThreadChanges() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await bench.open(thread: turnThread, "thread-turn-open", "thread-messages-turn")
        bench.store.interrupt()
        try await bench.asked("POST /v1/threads/\(turnThread):interrupt").answer(try Wire.answer("refusal-interrupt-not-director", in: "wire-next", seq: 10))
        await bench.until { bench.store.refusals[turnThread] != nil }
        let words = "Only this thread's owner directs its agent. Ask them to stop it, or start a thread of your own."
        #expect(bench.store.threadScreen(now: .now)?.composer.refused == .refused(Refusal(code: .known(.forbidden), message: words)))
        stream.write(try Wire.frame("thread-changed-turn-closed"))
        await bench.until { bench.store.refusals.isEmpty }
    }
}

/// Opens the recorded thread whose agent asks, its first ask still open.
@MainActor
func openAsk(_ bench: Bench, to: String = ada) async throws {
    bench.store.open(thread: askingThread)
    try await bench.asked("GET /v1/threads/\(askingThread)").answer(try Wire.answer("thread", seq: 21) { thread in
        thread["id"] = askingThread
        thread["channel_id"] = elsewhere
        thread["ask"] = ["message": theAsk, "to": ada]
    })
    try await bench.asked("GET /v1/threads/\(askingThread)/messages?limit=50").answer(try Wire.answer("thread-messages-ask", seq: 21) { page in
        let messages = page["messages"] as? [[String: Any]] ?? []
        page["messages"] = messages.filter { ($0["seq"] as? Int ?? 0) <= 2 }.map { message in
            var message = message
            var ask = message["ask"] as? [String: Any]
            ask?["answered"] = nil
            if ask != nil { ask?["to"] = to }
            message["ask"] = ask
            return message
        }
    })
    await bench.until { bench.store.thread?.id == askingThread && bench.store.messages.count == 2 && bench.store.running == 1 }
}

/// The answer asked, to the recorded path: the kit escapes the dot of the ask's id, which the server reads as a dot.
@MainActor
private func answered(_ bench: Bench, as recorded: Exchange) async throws -> StreamDesk.Asked {
    let asked = try #require(await bench.desk.asked.next())
    #expect(asked.request.method.rawValue == recorded.method && asked.request.path.removingPercentEncoding == recorded.path)
    #expect(asked.request.path == "/v1/threads/\(askingThread)/messages/\(askingThread)%2E2:answer")
    return asked
}

@MainActor
func askState(_ bench: Bench) -> AskState? {
    bench.store.threadScreen(now: .now)?.lines.compactMap { if case let .ask(ask) = $0.facts, $0.key == .message(theAsk) { ask.state } else { nil } }.first
}

func object(_ data: Data?) throws -> [String: AnyHashable] {
    try JSONSerialization.jsonObject(with: data ?? Data()) as? [String: AnyHashable] ?? [:]
}

/// The recorded post as the person's own `id` made it: message 3 of the thread, its event 9.
func posted(_ id: ClientID, _ recorded: Any?) -> [String: Any] {
    var message = recorded as? [String: Any] ?? [:]
    message["client_id"] = id.rawValue
    message["seq"] = 3
    message["id"] = "\(threadID).3"
    message["event"] = 9
    message["text"] = "Ready."
    return message
}

/// The recorded new thread as the person's own `id` started it.
func started(_ id: ClientID, _ recorded: Any?) -> [String: Any] {
    var thread = recorded as? [String: Any] ?? [:]
    thread["client_id"] = id.rawValue
    thread["id"] = nextThread
    thread["activity"] = 99
    return thread
}
