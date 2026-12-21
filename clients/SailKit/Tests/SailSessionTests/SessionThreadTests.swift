import Foundation
import SailAPI
import SailChat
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

    /// A thread let go while its read is asked is not read further when that answers: the messages are not asked, and nothing is
    /// placed or said failed for it.
    @Test func aThreadLetGoWhileItsReadIsAskedIsNotReadFurther() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        bench.store.open(thread: threadID)
        let thread = try await bench.asked("GET /v1/threads/\(threadID)")
        bench.store.closeThread()
        thread.answer(try Wire.answer("thread", seq: 0))
        bench.store.open(channel: channelID)
        try await bench.answerChannel()
        await bench.until { bench.store.reading == 0 }
        #expect(bench.gets.last == "GET /v1/channels/\(channelID)/members" && !bench.gets.contains { $0.hasSuffix("/messages?limit=50") })
        #expect(bench.store.thread == nil && bench.store.messages.isEmpty && bench.store.failed.isEmpty)
    }

    @Test(arguments: [(0, 1), (1, 2), (2, nil)] as [(Int, Int?)])
    func theNewDividerStandsBeforeTheFirstMessageUnreadWhenTheThreadWasOpened(_ read: Int, _ first: Int?) async throws {
        let bench = Bench()
        _ = try await bench.launch()
        bench.store.open(thread: threadID)
        try await answerThread(bench, read: read)
        #expect(bench.store.unreadFrom == first)
        let lines = try #require(bench.store.threadScreen(now: .now)?.lines)
        #expect(lines.firstIndex { $0.key == .new } == first.map { $0 - 1 })
        let messages = lines.filter { $0.key != .new }
        #expect(messages.first?.day != nil && messages.dropFirst().allSatisfy { $0.day == nil } && lines.first { $0.key == .new }?.day == nil)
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

    /// Who is in a thread, for its header's members button: its participants, the person reading said to be them, each said to
    /// direct or to comment only while an agent takes part; its agents, the one whose turn is open working.
    @Test func aThreadsMembersAreItsParticipantsAndItsAgents() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await bench.open(thread: threadID)
        let plain = try #require(bench.store.threadScreen(now: .now)?.members), thread = try #require(bench.store.thread)
        #expect(plain.agents.isEmpty == (thread.agent == nil) && plain.people.count == thread.participants.count && plain.people.filter(\.you).count == 1)
        #expect(thread.agent != nil || plain.people.allSatisfy { $0.directs == nil && $0.said == nil })
        try await bench.open(thread: turnThread, "thread-turn-open", "thread-messages-turn")
        let working = try #require(bench.store.threadScreen(now: .now)?.members)
        #expect(working.people.map(\.directs) == [true] && working.people.map(\.said) == [ThreadWords.directs], "its owner, its one participant, directs")
        #expect(working.agents.map(\.state) == [.working] && working.agents.map(\.said) == [ThreadWords.working] && working.count == 2)
    }

    /// WIRE.md 4b: the turn's last words, then its text, then its end. Its text takes the words' place in the one change that brings
    /// it, so no screen shows both; the words cost no request.
    @Test func anAgentsWordsGiveWayToItsTextWithNoScreenShowingBoth() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await bench.open(thread: turnThread, "thread-turn-open", "thread-messages-turn")
        let requests = bench.desk.requests.withLock { $0.count }
        var screens: [[ThreadLine]] = []
        let told = bench.store.onChange
        bench.store.onChange = { [store = bench.store] changed in
            screens.append(store.threadScreen(now: .now)?.lines ?? [])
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
        let speaking = ThreadLine(key: .speaking, facts: .message(.speaking(by: SessionStore.someone, text: "done and more", grouped: false)))
        let said = { (lines: [ThreadLine]) in lines.contains { if case .message(.said(_, _, "done and more", _)) = $0.facts { true } else { false } } }
        // Where it stands on a new day, the line also carries that day's start.
        let speaks = { (lines: [ThreadLine]) in lines.contains { $0.key == speaking.key && $0.facts == speaking.facts } }
        #expect(screens.contains(where: speaks) && screens.last.map(said) == true)
        #expect(!screens.contains { speaks($0) && said($0) })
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
        #expect(screen.head == ThreadHeaderFacts(title: "Launch checklist", restricted: false, parts: [.conversation]) && screen.state == .quiet && screen.newest == 2)
        let ada = MessageFacts.Author("Ada Lovelace")
        #expect(screen.lines == [
            ThreadLine(key: .message("\(threadID).1"), facts: .message(.said(by: ada, at: ago, text: "Ready to ship.", grouped: false)), day: Calendar.current.startOfDay(for: try #require(bench.store.messages.first?.at))), ThreadLine(key: .new, facts: .message(.new)),
            ThreadLine(key: .message("\(threadID).2"), facts: .message(.said(by: ada, at: ago, text: "Tests are green.", grouped: false))),
            ThreadLine(key: .mine(try #require(bench.store.pending.first?.clientID)), facts: .message(.mine(by: "Bob", at: "just now", text: "Ready.", sending: .pending, grouped: false))),
        ])
        #expect(screen.composer == ThreadComposer(canPost: true, sendOrQueue: false, canInterrupt: false, refused: nil, commentsOnly: false) && !screen.older)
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

    /// The owner's screen says the thread's computer as the thread's read says it and as a shared `thread.changed` moves it, none
    /// while the thread has none; no one else's screen says it.
    @Test func theOwnersScreenSaysTheThreadsComputerAsItsReadAndItsChangesSayIt() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        bench.store.open(thread: turnThread)
        try await bench.asked("GET /v1/threads/\(turnThread)").answer(try Wire.answer("thread-turn-open", seq: 0) { $0["owner"] = bob })
        try await bench.asked("GET /v1/threads/\(turnThread)/messages?limit=50").answer(try Wire.answer("thread-messages-turn", seq: 0))
        await bench.until { bench.store.thread != nil }
        #expect(bench.store.thread?.computer.kind == .known(.workspace) && bench.store.thread?.computer.state == .known(.running))
        #expect(bench.store.threadScreen(now: .now)?.computer == ThreadComputerFacts(state: .running))
        let changed = { (id: Int, owner: String, computer: [String: Any]) throws -> [UInt8] in
            try Wire.frame("thread-changed-turn-open", id: id) { frame in
                var thread = frame["object"] as? [String: Any] ?? [:]
                thread["owner"] = owner
                thread["computer"] = computer
                frame["object"] = thread
            }
        }
        stream.write(try changed(31, ada, ["kind": "workspace", "state": "running"]))
        await bench.until { bench.store.thread?.owner == ada }
        let others = try #require(bench.store.threadScreen(now: .now))
        #expect(others.computer == nil)
        stream.write(try changed(32, bob, ["kind": "none", "state": "none"]))
        await bench.until { bench.store.thread?.owner == bob }
        #expect(bench.store.threadScreen(now: .now)?.computer == ThreadComputerFacts(state: .none))
    }

    /// Send or Queue and the stop are offered while the agent works, to whoever may direct it: its owner, or anyone when the owner
    /// let participants direct it. Anyone else may still reply, and the composer says theirs is a comment.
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
        #expect(screen.state == .working)
        #expect(screen.composer == ThreadComposer(canPost: true, sendOrQueue: offered, canInterrupt: offered, refused: nil, commentsOnly: !offered))
        #expect(screen.lines.contains(ThreadLine(key: .message("\(turnThread).3"), facts: .message(.steps(MessageFacts.Steps(count: 1, worked: 0))))))
        #expect(screen.lines.contains { if $0.key == .message("\(turnThread).5"), case .message(.line) = $0.facts { true } else { false } })
    }

    @Test func anAskIsAnsweredOrWithdrawnAsTheThreadSaysAndAnOpenOneWaitsOnWhomItAsks() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        bench.store.open(thread: askingThread)
        try await bench.asked("GET /v1/threads/\(askingThread)").answer(try Wire.answer("thread", seq: 28) { $0["id"] = askingThread })
        try await bench.asked("GET /v1/threads/\(askingThread)/messages?limit=50").answer(try Wire.answer("thread-messages-ask", seq: 28))
        await bench.until { bench.store.thread != nil }
        let lines = bench.store.threadScreen(now: .now)?.lines ?? []
        let asks = lines.compactMap { line -> AskState? in if case let .ask(ask) = line.facts { ask.state } else { nil } }
        #expect(asks == [.answered("Someone allowed it."), .withdrawn("Claude Code no longer waits for this answer.")])
        #expect(!lines.contains { $0.key == .message("\(askingThread).3") }, "an answer to an ask the thread holds is said on its card alone")
        try await openAsk(bench)
        #expect(bench.store.threadScreen(now: .now)?.state == .waiting(on: SessionStore.someone) && askState(bench) == .open)
    }

    /// The thread opened again while a page of its older messages is on its way is read: the page is let go with the thread it was
    /// asked of, and the thread is not left unread waiting on it.
    @Test func aThreadOpenedAgainWhileAnOlderPageIsOnItsWayIsRead() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        bench.store.open(thread: threadID)
        try await bench.asked("GET /v1/threads/\(threadID)").answer(try Wire.answer("thread", seq: 5))
        try await bench.asked("GET /v1/threads/\(threadID)/messages?limit=50").answer(try Wire.answer("thread-messages", seq: 5) { page in
            page["messages"] = (page["messages"] as? [[String: Any]])?.filter { $0["seq"] as? Int == 2 }
        })
        await bench.until { bench.store.threadAt != nil }
        bench.store.older()
        let page = try await bench.asked("GET /v1/threads/\(threadID)/messages?before_seq=2&limit=50")
        bench.store.open(thread: threadID)
        try #require(bench.store.reading == 2, "the thread opened again was not read")
        try await bench.asked("GET /v1/threads/\(threadID)").answer(try Wire.answer("thread", seq: 6))
        try await bench.asked("GET /v1/threads/\(threadID)/messages?limit=50").answer(try Wire.answer("thread-messages", seq: 6))
        page.reply(.failure(.unreachable("gone")))
        await bench.until { bench.store.reading == 0 }
        #expect(bench.store.threadAt == Cursor(6) && bench.store.failed[.thread(threadID)] == nil)
    }
}

extension SessionThreadTests {
    /// The folded work opens to its steps, read each time it opens and let go when it shuts; a detail no longer kept says why in
    /// its one failed line.
    @Test func foldedWorkOpensToItsStepsAndShuts() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await bench.open(thread: turnThread, "thread-turn-open", "thread-messages-turn")
        let steps = "\(turnThread).3", route = "GET /v1/threads/\(turnThread)/steps/\(turnThread)%2E3"
        bench.store.toggle(steps: steps)
        #expect(Self.folded(bench) == MessageFacts.Steps(count: 1, worked: 0, open: true))
        try await bench.asked(route).answer(try Wire.answer("thread-steps", in: "wire-next", seq: 13))
        await bench.until { bench.store.steps[steps] != .reading }
        #expect(Self.folded(bench) == MessageFacts.Steps(count: 1, worked: 0, open: true, lines: [MessageFacts.Step("Print probe-ok", target: "echo probe-ok")]))
        bench.store.toggle(steps: steps)
        #expect(Self.folded(bench) == MessageFacts.Steps(count: 1, worked: 0) && bench.desk.asked.count == 0)
        bench.store.toggle(steps: steps)
        try await bench.asked(route).answer(try Wire.answer("refusal-steps-not-kept", in: "wire-next", seq: 13))
        await bench.until { bench.store.steps[steps] != .reading }
        let failed = try #require(Self.folded(bench)?.lines.first)
        #expect(Self.folded(bench)?.lines.count == 1 && failed.failed && failed.words == "The detail of these steps is no longer kept.")
        bench.store.toggle(steps: steps)
        bench.store.toggle(steps: steps)
        let refused = Refusal(code: .known(.notFound), message: "The detail of these steps is no longer kept.", action: "Open the thread again.")
        try await bench.asked(route).reply(.failure(.refused(refused)))
        await bench.until { bench.store.steps[steps] != .reading }
        #expect(Self.folded(bench)?.lines == [MessageFacts.Step("The detail of these steps is no longer kept. Open the thread again.", failed: true)], "said as a reply's refusal is")
    }

    /// A detail shut and opened again while its first read is asked: that read's failure does not land on the second's.
    @Test func aStepsReadAskedBeforeItWasShutAndOpenedAgainIsNotPlaced() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await bench.open(thread: turnThread, "thread-turn-open", "thread-messages-turn")
        let steps = "\(turnThread).3", route = "GET /v1/threads/\(turnThread)/steps/\(turnThread)%2E3"
        bench.store.toggle(steps: steps)
        let first = try await bench.asked(route)
        bench.store.toggle(steps: steps)
        bench.store.toggle(steps: steps)
        let second = try await bench.asked(route)
        first.reply(.failure(.unreachable("gone")))
        await bench.until { bench.store.running == 2 }
        #expect(bench.store.steps[steps] == .reading)
        second.answer(try Wire.answer("thread-steps", in: "wire-next", seq: 13))
        await bench.until { bench.store.steps[steps] != .reading }
        #expect(Self.folded(bench)?.lines == [MessageFacts.Step("Print probe-ok", target: "echo probe-ok")])
    }

    static func folded(_ bench: Bench) -> MessageFacts.Steps? {
        bench.store.threadScreen(now: .now)?.lines.lazy.compactMap { if $0.key == .message("\(turnThread).3"), case let .message(.steps(steps)) = $0.facts { steps } else { nil } }.first
    }

    /// Only whom an ask asks is offered its buttons; everyone else reads it open, with none. Its eyebrow says who asks for whom and
    /// what for.
    @Test(arguments: [(bob, true), (ada, false)])
    func onlyWhomAnAskAsksIsOfferedItsButtons(_ to: String, _ offered: Bool) async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await openAsk(bench, to: to)
        let ask = try #require(bench.store.threadScreen(now: .now)?.lines.lazy.compactMap { if case let .ask(ask) = $0.facts { ask } else { nil } }.first)
        #expect(ask.state == .open && ask.buttons == (offered ? CardButton.offered(.permission, always: false) : []))
        #expect(ask.about == "Someone, for Someone · wants to run a command" && ask.body == .words("Write current date into stamp.txt"))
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

@Suite("Days in a thread")
struct ThreadDaysTests {
    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    private static func line(_ id: String) -> ThreadLine {
        ThreadLine(key: .message(id), facts: .message(.line(id)))
    }

    private static let noon = Date(timeIntervalSince1970: 1_766_232_000) // 2025-12-20 12:00 UTC

    @Test func theFirstLineOfEachDayCarriesItsStart() {
        let lines = [Self.line("a"), Self.line("b"), ThreadLine(key: .new, facts: .message(.new)), Self.line("c"), Self.line("d")]
        let days: [Date?] = [Self.noon - 90_000, Self.noon - 89_000, nil, Self.noon, Self.noon + 60]
        let marked = ThreadLine.marked(lines, days: days, calendar: Self.calendar)
        #expect(marked.map { $0.day != nil } == [true, false, false, true, false])
        #expect(marked[3].day == Self.calendar.startOfDay(for: Self.noon))
        #expect(marked.map(\.key) == lines.map(\.key))
    }

    /// The Mac diffs a thread's lines: a screen with the unread divider and one without must agree on every other line.
    @Test func theDividerIsNeverMarkedAndChangesNoOtherLinesMark() {
        let notes = [Self.line("a"), Self.line("b"), Self.line("c")]
        let days: [Date?] = [Self.noon - 90_000, Self.noon - 89_000, Self.noon]
        let divider = ThreadLine(key: .new, facts: .message(.new))
        let without = ThreadLine.marked(notes, days: days, calendar: Self.calendar)
        let with = ThreadLine.marked([notes[0], divider, notes[1], notes[2]], days: [days[0], nil, days[1], days[2]], calendar: Self.calendar)
        #expect(with.filter { $0.key != .new } == without)
        #expect(with[1].day == nil)
        let first = ThreadLine.marked([divider] + notes, days: [nil] + days, calendar: Self.calendar)
        #expect(first.filter { $0.key != .new } == without)
    }

    /// The agent's open turn is `speakingLine()` alone and equal to it, whatever stands after it.
    @Test func theSpeakingLineIsNeverMarkedEvenBeforeALaterDay() {
        let speaking = ThreadLine(key: .speaking, facts: .message(.speaking(by: "A", text: "x", grouped: false)))
        let post = ThreadLine(key: .mine(ClientID(rawValue: "c1")), facts: .message(.line("p")))
        let marked = ThreadLine.marked([Self.line("a"), speaking, post], days: [Self.noon - 90_000, nil, Self.noon], calendar: Self.calendar)
        #expect(marked[1] == speaking && marked[1].day == nil)
        #expect(marked[2].day != nil)
    }

    @Test func aRunOfLinesInOneDayIsMarkedAtItsFirstLineOnly() {
        let lines = (0 ..< 50).map { Self.line("\($0)") }
        let marked = ThreadLine.marked(lines, days: (0 ..< 50).map { Self.noon + Double($0) }, calendar: Self.calendar)
        #expect(marked.filter { $0.day != nil }.count == 1 && marked[0].day != nil)
    }

    @Test func aDayIsNamed() {
        let calendar = Self.calendar, today = calendar.startOfDay(for: Self.noon)
        #expect(ThreadWords.day(today, now: Self.noon, calendar: calendar) == "Today")
        #expect(ThreadWords.day(today - 86_400, now: Self.noon, calendar: calendar) == "Yesterday")
        let earlier = ThreadWords.day(today - 3 * 86_400, now: Self.noon, calendar: calendar)
        #expect(!earlier.isEmpty && earlier != "Today" && !earlier.contains("2025"))
        #expect(ThreadWords.day(today - 400 * 86_400, now: Self.noon, calendar: calendar).contains("2024"))
    }
}
