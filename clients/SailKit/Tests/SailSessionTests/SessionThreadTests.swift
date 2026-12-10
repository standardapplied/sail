import Foundation
import SailAPI
import SailDesign
import SailKitTestSupport
@testable import SailSession
import Testing

/// What the open thread's pane reads of the store: older pages, where the new messages start, a thread seen before shown at once, an
/// agent's words giving way to its text, and the screen derived from all of it.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SessionThreadTests {
    @Test func olderPagesJoinInOrderWithNoDuplicateUntilTheFirstMessageIsHeld() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await openLatest(bench, at: 5)
        #expect(bench.store.threadScreen(now: .now)?.older == true)
        bench.store.older()
        try await bench.asked("GET /v1/threads/\(threadID)/messages?before_seq=2&limit=50").answer(try Wire.answer("thread-messages", seq: 5))
        await bench.until { bench.store.messages.count == 2 }
        #expect(bench.store.messages.map(\.seq) == [1, 2] && bench.store.threadScreen(now: .now)?.older == false)
        bench.store.older()
        #expect(bench.store.running == 1 && bench.desk.asked.count == 0)
    }

    /// The page is true at its own cursor, older than events already applied to the thread: those after it are applied again, so a
    /// change to an older message heard while the page was read is not lost.
    @Test func anOlderPageIsHeldAtTheOlderCursorSoAChangeHeardWhileItWasReadIsApplied() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await openLatest(bench, at: 8)
        bench.store.older()
        let page = try await bench.asked("GET /v1/threads/\(threadID)/messages?before_seq=2&limit=50")
        stream.write(try Wire.frame("message-added", id: 9) { frame in
            frame["type"] = "message.changed"
            var message = frame["object"] as? [String: Any] ?? [:]
            message["text"] = "Changed."
            frame["object"] = message
        })
        stream.write(try Wire.frame("message-added", id: 10) { frame in
            var message = frame["object"] as? [String: Any] ?? [:]
            message["seq"] = 3
            message["id"] = "\(threadID).3"
            frame["object"] = message
        })
        await bench.until { bench.store.messages.count == 2 }
        page.answer(try Wire.answer("thread-messages", seq: 8))
        await bench.until { bench.store.messages.count == 3 }
        #expect(bench.store.messages.map(\.text) == ["Changed.", "Tests are green.", "Ready to ship."])
    }

    @Test(arguments: [(0, 1), (1, 2), (2, nil)] as [(Int, Int?)])
    func theNewDividerStandsBeforeTheFirstMessageUnreadWhenTheThreadWasOpened(_ read: Int, _ first: Int?) async throws {
        let bench = Bench()
        _ = try await bench.launch()
        bench.store.open(thread: threadID)
        try await answerThread(bench, read: read)
        #expect(bench.store.unreadFrom == first)
        let rows = try #require(bench.store.threadScreen(now: .now)?.rows)
        #expect(rows.firstIndex(of: .new) == first.map { $0 - 1 })
    }

    /// The divider says what was new when the thread was opened: a read, a new message and a read again after a break leave it.
    @Test func theNewDividerDoesNotMoveWhileTheThreadStaysOpen() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        bench.store.open(thread: threadID)
        try await answerThread(bench, read: 0)
        bench.store.read(thread: threadID, through: 2)
        try await bench.asked("POST /v1/threads/\(threadID):read").answer(try Wire.answer("thread-read", seq: 8))
        stream.write(try Wire.frame("message-added", id: 9) { frame in
            var message = frame["object"] as? [String: Any] ?? [:]
            message["seq"] = 3
            message["id"] = "\(threadID).3"
            frame["object"] = message
        })
        await bench.until { bench.store.messages.count == 3 }
        #expect(await bench.clock.sleeps.next() == SessionStore.silence)
        stream.writer.finish()
        bench.clock.advance(by: try #require(await bench.clock.sleeps.next()))
        try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 30))
        try await answerThread(bench, read: 2, at: 30)
        _ = try #require(await bench.desk.opened.next())
        #expect(bench.store.unreadFrom == 1)
    }

    /// MODEL.md's bar: a thread already seen opens at once, no request asked before it shows; then exactly its read replaces it.
    @Test func aThreadSeenThisLaunchShowsBeforeAnyRequestAndThenItsReadReplacesIt() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await bench.open(thread: threadID)
        try await bench.open(thread: turnThread, "thread-turn-open", "thread-messages-turn")
        let before = bench.desk.requests.withLock { $0.count }
        bench.store.open(thread: threadID)
        #expect(bench.desk.requests.withLock { $0.count } == before)
        #expect(bench.store.thread?.title == "Launch checklist" && bench.store.messages.map(\.seq) == [1, 2])
        #expect(bench.store.threadScreen(now: .now)?.head?.title == "Launch checklist" && bench.store.unreadFrom == nil)
        try await bench.asked("GET /v1/threads/\(threadID)").answer(try Wire.answer("thread", seq: 3) { $0["title"] = "Again" })
        try await bench.asked("GET /v1/threads/\(threadID)/messages?limit=50").answer(try Wire.answer("thread-messages", seq: 3) { $0["messages"] = [] })
        await bench.until { bench.store.thread?.title == "Again" }
        #expect(bench.store.messages.isEmpty && bench.desk.requests.withLock { $0.count } == before + 2)
    }

    /// Twenty threads are remembered, the one opened longest ago let go first; a break in the stream lets them all go.
    @Test func theTwentyThreadsLastOpenedAreRememberedUntilABreak() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        let ids = (0 ... 21).map { "thread-\($0)" }
        for id in ids { try await open(bench, id) }
        bench.store.open(thread: ids[1])
        #expect(bench.store.thread?.id == ids[1])
        try await answer(bench, ids[1])
        bench.store.open(thread: ids[0])
        #expect(bench.store.thread == nil)
        try await answer(bench, ids[0])
        #expect(await bench.clock.sleeps.next() == SessionStore.silence)
        stream.writer.finish()
        bench.clock.advance(by: try #require(await bench.clock.sleeps.next()))
        try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 30))
        try await answer(bench, ids[0])
        _ = try #require(await bench.desk.opened.next())
        bench.store.open(thread: ids[21])
        #expect(bench.store.thread == nil, "the thread opened last before the break is let go with the rest")
    }

    /// WIRE.md 4b: the turn's last words, then its text, then its end. Its text takes the words' place in the one change that brings
    /// it, so no screen shows both; the words cost no request.
    @Test func anAgentsWordsGiveWayToItsTextWithNoScreenShowingBoth() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await bench.open(thread: turnThread, "thread-turn-open", "thread-messages-turn")
        let requests = bench.desk.requests.withLock { $0.count }
        var screens: [[ThreadRow]] = []
        let told = bench.store.onChange
        bench.store.onChange = { [store = bench.store] changed in
            screens.append(store.threadScreen(now: .now)?.rows ?? [])
            told(changed)
        }
        stream.write(words(1, " and more"))
        await bench.until { bench.store.spoken?.text == "done and more" }
        stream.write(try Wire.frame("message-added-agent-text", id: 20) { frame in
            var message = frame["object"] as? [String: Any] ?? [:]
            message["seq"] = 6
            message["id"] = "\(turnThread).6"
            message["text"] = "done and more"
            frame["object"] = message
        }, try Wire.frame("thread-changed-turn-closed", id: 21))
        await bench.until { bench.store.thread?.turn == nil }
        let speaking = ThreadRow.speaking(agent: SessionStore.someone, text: "done and more")
        let said = { (rows: [ThreadRow]) in rows.contains { if case .said(_, _, _, "done and more", _) = $0 { true } else { false } } }
        #expect(screens.contains { $0.contains(speaking) } && screens.last.map(said) == true)
        #expect(!screens.contains { $0.contains(speaking) && said($0) })
        #expect(bench.desk.requests.withLock { $0.count } == requests)
    }

    @Test func theScreenSaysTheThreadItsRowsAndWhatThePersonMayDo() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await bench.open(channel: channelID)
        bench.store.open(thread: threadID)
        try await answerThread(bench, read: 1)
        bench.store.post("Ready.")
        let now = ScreensTests.now
        let ago = Ago.said(now.timeIntervalSince(try #require(bench.store.messages.first?.at)))
        let screen = try #require(bench.store.threadScreen(now: now))
        #expect(screen.head == ThreadHead(title: "Launch checklist", state: .quiet, restricted: false, parts: [.conversation]))
        #expect(screen.rows == [
            .said(id: "\(threadID).1", author: "Ada Lovelace", agent: false, text: "Ready to ship.", time: ago), .new,
            .said(id: "\(threadID).2", author: "Ada Lovelace", agent: false, text: "Tests are green.", time: ago),
            .mine(try #require(bench.store.pending.first?.clientID), text: "Ready.", failed: nil),
        ])
        #expect(screen.composer == ThreadComposer(canPost: true, sendOrQueue: false, canInterrupt: false, refused: nil) && !screen.older)
    }

    @Test func theOwnerGetsEveryPartAndARestrictedThreadSaysSo() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        bench.store.open(thread: threadID)
        try await answerThread(bench, read: 0) { thread in
            thread["owner"] = bob
            thread["visibility"] = "restricted"
        }
        let head = try #require(bench.store.threadScreen(now: .now)?.head)
        #expect(head.parts == [.conversation, .terminal, .files] && head.restricted)
    }

    /// Send or Queue and the stop are offered while the agent works, to whoever may direct it: its owner, or anyone when the owner
    /// let participants direct it.
    @Test(arguments: [(bob, "owner", true), (ada, "owner", false), (ada, "participants", true)])
    func sendQueueAndStopAreOfferedWhileTheAgentWorksToWhoeverDirectsIt(_ owner: String, _ direct: String, _ offered: Bool) async throws {
        let bench = Bench()
        _ = try await bench.launch()
        bench.store.open(thread: turnThread)
        try await bench.asked("GET /v1/threads/\(turnThread)").answer(try Wire.answer("thread-turn-open", seq: 0) { thread in
            thread["owner"] = owner
            thread["agent"] = ["id": "claude-code", "for_person": owner, "direct": direct, "direct_effective": direct]
        })
        try await bench.asked("GET /v1/threads/\(turnThread)/messages?limit=50").answer(try Wire.answer("thread-messages-turn", seq: 0))
        await bench.until { bench.store.thread != nil }
        let screen = try #require(bench.store.threadScreen(now: .now))
        #expect(screen.head?.state == .working)
        #expect(screen.composer == ThreadComposer(canPost: true, sendOrQueue: offered, canInterrupt: offered, refused: nil))
        #expect(screen.rows.contains(.steps(id: "\(turnThread).3", count: 1, seconds: 0)))
        #expect(screen.rows.contains { if case .note(id: "\(turnThread).5", _) = $0 { true } else { false } })
    }

    @Test func anAskIsAnsweredOrWithdrawnAsTheThreadSaysAndAnOpenOneWaitsOnWhomItAsks() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        bench.store.open(thread: askingThread)
        try await bench.asked("GET /v1/threads/\(askingThread)").answer(try Wire.answer("thread", seq: 28) { $0["id"] = askingThread })
        try await bench.asked("GET /v1/threads/\(askingThread)/messages?limit=50").answer(try Wire.answer("thread-messages-ask", seq: 28))
        await bench.until { bench.store.thread != nil }
        let asks = bench.store.threadScreen(now: .now)?.rows.compactMap { if case let .ask(ask) = $0 { ask.state } else { nil } }
        #expect(asks == [
            .answered(by: SessionStore.someone, decision: .known(.allow), message: nil, answers: nil), .withdrawn("Claude Code no longer waits for this answer."),
        ])
        let answers = bench.store.threadScreen(now: .now)?.rows.filter { if case .answer(id: "\(askingThread).3", _, .known(.allow), _) = $0 { true } else { false } }
        #expect(answers?.count == 1)
        try await openAsk(bench)
        #expect(bench.store.threadScreen(now: .now)?.head?.state == .waiting(on: SessionStore.someone) && askState(bench) == .open)
    }
}

/// Opens the recorded thread holding only its newest message, at `cursor`.
@MainActor
private func openLatest(_ bench: Bench, at cursor: Int) async throws {
    bench.store.open(thread: threadID)
    try await bench.asked("GET /v1/threads/\(threadID)").answer(try Wire.answer("thread", seq: cursor))
    try await bench.asked("GET /v1/threads/\(threadID)/messages?limit=50").answer(try Wire.answer("thread-messages", seq: cursor) { page in
        page["messages"] = (page["messages"] as? [[String: Any]])?.filter { $0["seq"] as? Int == 2 }
    })
    await bench.until { bench.store.thread != nil }
}

/// Answers the reads of the recorded thread, the person having read up to `read`, the thread as `change` leaves it.
@MainActor
private func answerThread(_ bench: Bench, read: Int, at cursor: Int = 0, _ change: (inout [String: Any]) -> Void = { _ in }) async throws {
    try await bench.asked("GET /v1/threads/\(threadID)").answer(try Wire.answer("thread", seq: cursor, change))
    try await bench.asked("GET /v1/threads/\(threadID)/messages?limit=50").answer(try Wire.answer("thread-messages", seq: cursor) { $0["last_read_seq"] = read })
    await bench.until { bench.store.thread != nil && bench.store.running == 1 }
}

@MainActor
private func open(_ bench: Bench, _ id: String) async throws {
    bench.store.open(thread: id)
    try await answer(bench, id)
}

/// Answers the reads of thread `id`, a copy of the recorded one.
@MainActor
private func answer(_ bench: Bench, _ id: String) async throws {
    try await bench.asked("GET /v1/threads/\(id)").answer(try Wire.answer("thread", seq: 0) { $0["id"] = id })
    try await bench.asked("GET /v1/threads/\(id)/messages?limit=50").answer(try Wire.answer("thread-messages", seq: 0))
    await bench.until { bench.store.thread?.id == id && bench.store.running == 1 }
}
