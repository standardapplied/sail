import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailSession
import Testing

/// One rule decides whether the store asks the server (``SessionStore/asks``): once it is stopped, signed out or speaks a newer wire,
/// nothing a screen calls asks anything, changes what is held or tells of a change. A failed older page is asked again only by Try
/// Again; a read mark is sent once the thread's read has answered, one at a time, and again when the last one failed. A launched
/// store runs one task of its own, the stream's, beside what it asks.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SessionEndedTests {
    enum End: CaseIterable {
        case stopped, signedOut, needsUpdate
    }

    /// Everything a screen can change of the store, to tell that a call changed none of it.
    struct Held: Equatable {
        let seen: Seen
        let pending: [SessionStore.Outgoing]
        let steps: [String: StepsDetail]
        let answering: [String: ChatDecision]
        let refusals: [String: SailError]
        let failed: [SessionStore.Scope: SailError]
        let open: [String?]
        let connection: SessionStore.Connection
        let marked: [String: Int]

        @MainActor
        init(_ store: SessionStore) {
            seen = Seen(store)
            (pending, steps, answering, refusals, failed) = (store.pending, store.steps, store.answering, store.refusals, store.failed)
            (open, connection, marked) = ([store.openChannel, store.openThread], store.connection, store.marked)
        }
    }

    @Test(arguments: End.allCases)
    func nothingIsAskedChangedOrToldOnceTheStoreNoLongerAsks(_ end: End) async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await bench.open(channel: channelID)
        bench.store.open(thread: threadID)
        try await bench.asked("GET /v1/threads/\(threadID)").answer(try Wire.answer("thread", seq: 0))
        try await bench.asked("GET /v1/threads/\(threadID)/messages?limit=50").answer(try Wire.answer("thread-messages", seq: 0) { page in
            page["messages"] = (page["messages"] as? [[String: Any]] ?? []).filter { $0["seq"] as? Int == 2 }
        })
        await bench.until { bench.store.thread != nil }
        let post = try #require(bench.store.post("Ready."))
        try await bench.asked("POST /v1/threads/\(threadID)/messages").reply(.failure(.unreachable("gone")))
        await bench.until { bench.store.pending.first?.failed != nil }
        try await Self.end(bench, end)
        #expect(!bench.store.asks && !bench.store.writable)
        let held = Held(bench.store), told = bench.said.count, asked = bench.desk.requests.withLock { $0 }
        let calls: [(String, @MainActor () -> Void)] = [
            ("startThread", { _ = bench.store.startThread(in: channelID, text: "Again?") }), ("retry(post)", { bench.store.retry(post) }),
            ("read(thread:)", { bench.store.read(thread: threadID, through: 2) }), ("read(channel:)", { bench.store.read(channel: channelID, upTo: Cursor(9)) }),
            ("toggle(steps:)", { bench.store.toggle(steps: "\(threadID).2") }), ("older", { bench.store.older() }), ("more", { bench.store.more(channel: channelID) }),
            ("open(channel:)", { bench.store.open(channel: elsewhere) }), ("open(thread:)", { bench.store.open(thread: turnThread) }),
            ("post", { _ = bench.store.post("Still there?") }), ("answer", { bench.store.answer(ask: "\(threadID).2", with: .allow) }),
            ("interrupt", { bench.store.interrupt() }), ("retry(.thread)", { bench.store.retry(.thread(threadID)) }),
            ("retry(.channel)", { bench.store.retry(.channel(channelID)) }), ("retry(.me)", { bench.store.retry(.me) }), ("reconnectNow", { bench.store.reconnectNow() }),
            ("createChannel", { _ = bench.store.createChannel(named: "design") }),
        ]
        for (name, call) in calls {
            call()
            #expect(bench.store.running == 0 && Held(bench.store) == held && bench.said.count == told, "\(name) after \(end) did something")
        }
        #expect(bench.desk.requests.withLock { $0 } == asked)
    }

    /// The store ended as `end` says, and every task of its own over.
    static func end(_ bench: Bench, _ end: End) async throws {
        switch end {
        case .stopped: bench.store.stop()
        case .signedOut, .needsUpdate:
            bench.store.open(channel: elsewhere)
            let list = try await bench.asked("GET /v1/channels/\(elsewhere)/threads?limit=50")
            list.reply(.failure(end == .signedOut ? .signIn(.ended) : .newerThanThisApp(route: "GET /v1/channels", version: 99)))
        }
        await bench.until { bench.store.running == 0 && !bench.store.asks }
        #expect(bench.store.connection == [.stopped: .stopped, .signedOut: .signedOut, .needsUpdate: .needsUpdate][end])
    }

    /// Folded work being read at a stop keeps nothing of that read: the cancelled request's failure is neither stored nor told.
    @Test func aStepsReadInFlightAtAStopChangesNothingAfterIt() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await bench.open(thread: turnThread, "thread-turn-open", "thread-messages-turn")
        bench.store.toggle(steps: "\(turnThread).3")
        _ = try await bench.asked("GET /v1/threads/\(turnThread)/steps/\(turnThread)%2E3")
        bench.store.stop()
        let told = bench.said.count
        await bench.until { bench.store.running == 0 }
        #expect(bench.store.steps == ["\(turnThread).3": .reading] && bench.said[told...].filter { !$0.isEmpty } == [])
    }

    /// An older page that failed is not asked again by the top coming into sight again, which a screen tells on every draw and
    /// scroll there: only Try Again asks it again, once.
    @Test func aFailedOlderPageIsAskedAgainOnlyByTryAgain() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        bench.store.open(thread: threadID)
        try await bench.asked("GET /v1/threads/\(threadID)").answer(try Wire.answer("thread", seq: 0))
        try await bench.asked("GET /v1/threads/\(threadID)/messages?limit=50").answer(try Wire.answer("thread-messages", seq: 0) { page in
            page["messages"] = (page["messages"] as? [[String: Any]] ?? []).filter { $0["seq"] as? Int == 2 }
        })
        await bench.until { bench.store.thread != nil }
        bench.store.older()
        try await bench.asked("GET /v1/threads/\(threadID)/messages?before_seq=2&limit=50").reply(.failure(.unreachable("gone")))
        await bench.until { bench.store.failed[.thread(threadID)] != nil && bench.store.running == 1 }
        bench.store.older()
        bench.store.older()
        #expect(bench.store.running == 1 && bench.store.failed[.thread(threadID)] == .unreachable("gone"), "the top in sight asked the failed page again")
        bench.store.retry(.thread(threadID))
        #expect(bench.store.running == 2 && bench.store.failed.isEmpty)
        try await bench.asked("GET /v1/threads/\(threadID)/messages?before_seq=2&limit=50").answer(try Wire.answer("thread-messages", seq: 0) { page in
            page["messages"] = (page["messages"] as? [[String: Any]] ?? []).filter { $0["seq"] as? Int == 1 }
        })
        await bench.until { bench.store.messages.map(\.seq) == [1, 2] }
        #expect(bench.desk.requests.withLock { $0.filter { $0.contains("before_seq") } }.count == 2)
    }

    /// A thread shown from what was held, before its read answers, is not marked read: the mark would cover messages its page has not
    /// shown. Once it answers, the mark is sent once, however often it is asked while on its way.
    @Test func aReadMarkWaitsForTheThreadsReadAndIsSentOneAtATime() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await bench.open(thread: threadID)
        bench.store.open(thread: turnThread)
        try await bench.asked("GET /v1/threads/\(turnThread)").answer(try Wire.answer("thread-turn-open", seq: 0))
        try await bench.asked("GET /v1/threads/\(turnThread)/messages?limit=50").answer(try Wire.answer("thread-messages-turn", seq: 0))
        await bench.until { bench.store.thread?.id == turnThread }
        bench.store.open(thread: threadID)
        #expect(bench.store.thread?.id == threadID && !bench.store.writable)
        bench.store.read(thread: threadID, through: 2)
        #expect(bench.store.running == 2, "a thread at no cursor was marked read")
        try await bench.asked("GET /v1/threads/\(threadID)").answer(try Wire.answer("thread", seq: 0) { $0["last_read_seq"] = 0 })
        try await bench.asked("GET /v1/threads/\(threadID)/messages?limit=50").answer(try Wire.answer("thread-messages", seq: 0) { $0["last_read_seq"] = 0 })
        await bench.until { bench.store.writable && bench.store.running == 1 }
        bench.store.read(thread: threadID, through: 2)
        bench.store.read(thread: threadID, through: 2)
        #expect(bench.store.running == 2, "a second mark went out while the first was on its way")
        try await bench.asked("POST /v1/threads/\(threadID):read").answer(try Wire.answer("thread-read", seq: 8))
        await bench.until { bench.store.running == 1 }
        bench.store.read(thread: threadID, through: 2)
        #expect(bench.store.running == 1 && bench.store.marked == [threadID: 2], "a mark the server took was sent again")
    }

    /// A read whose answer's telling starts the same read again keeps that new read's hold: one mark asked from the telling of
    /// another's answer is not asked twice while it is on its way.
    @Test func aMarkAskedAsAnotherAnswersIsAskedOnce() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        bench.store.open(thread: threadID)
        try await bench.asked("GET /v1/threads/\(threadID)").answer(try Wire.answer("thread", seq: 0) { $0["last_read_seq"] = 0 })
        try await bench.asked("GET /v1/threads/\(threadID)/messages?limit=50").answer(try Wire.answer("thread-messages", seq: 0) { $0["last_read_seq"] = 0 })
        await bench.until { bench.store.writable && bench.store.running == 1 }
        let told = bench.store.onChange
        var again = false
        bench.store.onChange = { changed in
            told(changed)
            guard !again, bench.store.marked[threadID] == 2 else { return }
            again = true
            bench.store.read(thread: threadID, through: 3)
        }
        bench.store.read(thread: threadID, through: 2)
        try await bench.asked("POST /v1/threads/\(threadID):read").answer(try Wire.answer("thread-read", seq: 8))
        _ = try await bench.asked("POST /v1/threads/\(threadID):read")
        await bench.until { bench.store.running == 2 }
        bench.store.read(thread: threadID, through: 3)
        #expect(bench.store.running == 2, "the mark through 3 was asked a second time while on its way")
    }

    /// An older page asked as the thread's read is told keeps its hold, so the top coming into sight again does not ask it twice.
    @Test func anOlderPageAskedAsTheThreadIsToldIsAskedOnce() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        let told = bench.store.onChange
        var asked = false
        bench.store.onChange = { changed in
            told(changed)
            guard !asked, bench.store.writable else { return }
            asked = true
            bench.store.older()
        }
        bench.store.open(thread: threadID)
        try await bench.asked("GET /v1/threads/\(threadID)").answer(try Wire.answer("thread", seq: 0))
        try await bench.asked("GET /v1/threads/\(threadID)/messages?limit=50").answer(try Wire.answer("thread-messages", seq: 0) { page in
            page["messages"] = (page["messages"] as? [[String: Any]] ?? []).filter { $0["seq"] as? Int == 2 }
        })
        _ = try await bench.asked("GET /v1/threads/\(threadID)/messages?before_seq=2&limit=50")
        await bench.until { bench.store.running == 2 }
        bench.store.older()
        #expect(bench.store.running == 2, "the older page was asked a second time while on its way")
    }

    /// The thread opened at no mark, its read answered.
    static func unread(_ bench: Bench) async throws {
        bench.store.open(thread: threadID)
        try await bench.asked("GET /v1/threads/\(threadID)").answer(try Wire.answer("thread", seq: 0) { $0["last_read_seq"] = 0 })
        try await bench.asked("GET /v1/threads/\(threadID)/messages?limit=50").answer(try Wire.answer("thread-messages", seq: 0) { $0["last_read_seq"] = 0 })
        await bench.until { bench.store.writable && bench.store.running == 1 }
    }

    /// The mark through message 2 refused as `error`, its failure over.
    static func refuse(_ bench: Bench, _ error: SailError) async throws {
        bench.store.read(thread: threadID, through: 2)
        try await bench.asked("POST /v1/threads/\(threadID):read").reply(.failure(error))
        await bench.until { bench.store.running == 1 }
    }

    /// A read mark that failed is not taken as sent, and not asked again for the same message at every scroll: only a newer
    /// message to mark, or a reconnect that reads the thread again, sends it again.
    @Test(arguments: [false, true])
    func aFailedReadMarkGoesAgainForANewerMessageOrAfterAReconnect(_ newer: Bool) async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await Self.unread(bench)
        try await Self.refuse(bench, .unreachable("gone"))
        for _ in 0 ..< 3 {
            bench.store.read(thread: threadID, through: 2)
        }
        #expect(bench.store.running == 1 && bench.store.marked.isEmpty && bench.store.failed.isEmpty, "the failed mark went again at once")
        if newer {
            bench.store.read(thread: threadID, through: 3)
            try await bench.asked("POST /v1/threads/\(threadID):read").answer(try Wire.answer("thread-read", seq: 8))
            await bench.until { bench.store.marked == [threadID: 3] }
            return
        }
        try await breakStream(bench, stream)
        try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 30))
        try await bench.asked("GET /v1/threads/\(threadID)").answer(try Wire.answer("thread", seq: 30) { $0["last_read_seq"] = 0 })
        try await bench.asked("GET /v1/threads/\(threadID)/messages?limit=50").answer(try Wire.answer("thread-messages", seq: 30) { $0["last_read_seq"] = 0 })
        _ = try #require(await bench.desk.opened.next())
        bench.store.read(thread: threadID, through: 2)
        try await bench.asked("POST /v1/threads/\(threadID):read").answer(try Wire.answer("thread-read", seq: 31))
        await bench.until { bench.store.marked == [threadID: 2] }
    }

    /// A mark the server refused in words is not asked again for the same message, a reconnect and the thread opened again
    /// included: only a newer message to mark sends one.
    @Test func aRefusedReadMarkGoesAgainOnlyForANewerMessage() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await Self.unread(bench)
        try await Self.refuse(bench, .refused(Refusal(code: .known(.notFound), message: "This thread is gone.")))
        try await breakStream(bench, stream)
        try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 30))
        try await bench.asked("GET /v1/threads/\(threadID)").answer(try Wire.answer("thread", seq: 30) { $0["last_read_seq"] = 0 })
        try await bench.asked("GET /v1/threads/\(threadID)/messages?limit=50").answer(try Wire.answer("thread-messages", seq: 30) { $0["last_read_seq"] = 0 })
        _ = try #require(await bench.desk.opened.next())
        bench.store.read(thread: threadID, through: 2)
        #expect(bench.store.running == 1, "a refused mark was asked again")
        bench.store.read(thread: threadID, through: 3)
        try await bench.asked("POST /v1/threads/\(threadID):read").answer(try Wire.answer("thread-read", seq: 31))
        await bench.until { bench.store.marked == [threadID: 3] }
    }

    /// Closing the thread remembers what is held of it as opening another does, whether its read answered or failed again after a
    /// break: opened again, it shows at once.
    @Test(arguments: [true, false])
    func aClosedThreadIsRememberedAtACursorOrNot(_ cursor: Bool) async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await bench.open(thread: threadID)
        if !cursor {
            try await breakStream(bench, stream)
            try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 30))
            try await bench.asked("GET /v1/threads/\(threadID)").reply(.failure(.unreachable("gone")))
            _ = try #require(await bench.desk.opened.next())
            #expect(!bench.store.writable && bench.store.thread?.id == threadID)
        }
        bench.store.closeThread()
        #expect(bench.store.openThread == nil && bench.store.thread == nil && bench.store.messages.isEmpty)
        bench.store.open(thread: threadID)
        #expect(bench.store.thread?.id == threadID && bench.store.messages.map(\.seq) == [1, 2], "the thread closed was not remembered")
    }

    /// The speaking line groups as the conversation's own lines do: under the agent's words, but not across the New divider before an
    /// answer that draws no line of its own.
    @Test func theSpeakingLineIsNotGroupedAcrossTheNewDivider() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        bench.store.open(thread: turnThread)
        try await bench.asked("GET /v1/threads/\(turnThread)").answer(try Wire.answer("thread-turn-open", seq: 0))
        try await bench.asked("GET /v1/threads/\(turnThread)/messages?limit=50").answer(try Wire.answer("thread-messages-turn", seq: 0) { page in
            page["messages"] = (page["messages"] as? [[String: Any]] ?? []).map { message in
                var message = message
                switch message["seq"] as? Int {
                case 4: (message["author"], message["kind"]) = ("claude-code", "text")
                case 5: (message["kind"], message["text"]) = ("answer", nil)
                default: break
                }
                return message
            }
            page["last_read_seq"] = 4
        })
        await bench.until { bench.store.thread != nil }
        let lines = try #require(bench.store.threadScreen(now: Date())?.lines)
        #expect(lines.suffix(2).map(\.key) == [.new, .speaking] && bench.store.speakingLine()?.facts == .message(.speaking(by: SessionStore.someone, text: "done", grouped: false)))
    }

    /// The speaking line alone is the line the whole screen says for what the agent has said: after a note on a line of its own, and
    /// grouped under the agent's own words.
    @Test func theSpeakingLineAloneIsTheScreensOwn() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await bench.open(thread: turnThread, "thread-turn-open", "thread-messages-turn")
        let line = ThreadLine(key: .speaking, facts: .message(.speaking(by: SessionStore.someone, text: "done", grouped: false)))
        #expect(bench.store.speakingLine() == line && bench.store.threadScreen(now: Date())?.lines.last == line)
        stream.write(try Wire.frame("message-added", id: 9) { frame in
            var message = frame["object"] as? [String: Any] ?? [:]
            (message["thread_id"], message["id"], message["seq"], message["author"]) = (turnThread, "\(turnThread).6", 6, "claude-code")
            frame["object"] = message
        })
        await bench.until { bench.store.messages.count == 6 }
        let grouped = ThreadLine(key: .speaking, facts: .message(.speaking(by: SessionStore.someone, text: "done", grouped: true)))
        #expect(bench.store.speakingLine() == grouped && bench.store.threadScreen(now: Date())?.lines.last == grouped)
    }
}
