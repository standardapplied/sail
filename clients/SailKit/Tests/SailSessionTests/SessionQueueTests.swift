import Foundation
import SailAPI
import SailDesign
import SailKitTestSupport
@testable import SailSession
import Testing


/// The shared room as the store holds it and its screen says it (WIRE.md section 4s): the agents that wait behind a thread's open
/// turn and what a person may ask of each, a comment, the members' states, and a mention's name wherever a message's words show.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SessionQueueTests {
    /// The recorded thread with Claude Code working and `waiting` behind it, each answering Ada's message, owned by `owner`,
    /// its agents' direction in force `direct`.
    private static func queued(_ thread: inout [String: Any], owner: String = bob, direct: String = "owner", waiting: [String] = ["codex"], text: String = "<@codex> review when ready") {
        let agents = (["claude-code"] + waiting).map { ["id": $0, "for_person": owner, "direct": direct, "direct_effective": direct] }
        thread["owner"] = owner
        thread["agent"] = agents[0]
        thread["agents"] = agents
        thread["turn"] = ["turn_id": "\(threadID).1", "agent": "claude-code", "since": "2026-11-11T09:00:00.656Z"]
        thread["queue"] = waiting.map { ["agent": $0, "message": "\(threadID).2", "author": ada, "text_preview": text, "at": "2026-11-11T09:00:00.656Z"] }
    }

    /// The store launched as Bob, its channel read with Claude Code, Codex and Antigravity among its members, and the thread
    /// open as `change` leaves it.
    private static func opened(at cursor: Int = 0, _ change: @escaping (inout [String: Any]) -> Void) async throws -> (Bench, StreamDesk.Opened) {
        let bench = Bench()
        let stream = try await bench.launch()
        bench.store.open(channel: channelID)
        try await bench.asked("GET /v1/channels/\(channelID)/threads?limit=50").answer(try Wire.answer("channel-threads", seq: cursor))
        try await bench.asked("GET /v1/channels/\(channelID)/members").answer(try Wire.answer("channel-members", seq: cursor) { list in
            let agents = [("claude-code", "Claude Code"), ("codex", "Codex"), ("antigravity", "Antigravity")].map { id, name in
                ["id": id, "name": name, "kind": "agent", "handle": id, "harness": id, "asks_first": id != "codex", "left": false, "channel_id": channelID] as [String: Any]
            }
            list["members"] = (list["members"] as? [[String: Any]] ?? []) + agents
        })
        await bench.until { bench.store.members[channelID] != nil }
        bench.store.open(thread: threadID)
        try await bench.asked("GET /v1/threads/\(threadID)").answer(try Wire.answer("thread", seq: cursor, change))
        try await bench.asked("GET /v1/threads/\(threadID)/messages?limit=50").answer(try Wire.answer("thread-messages", seq: cursor))
        await bench.until { bench.store.thread != nil }
        return (bench, stream)
    }

    private static func screen(_ bench: Bench) throws -> ThreadScreen {
        try #require(bench.store.threadScreen(now: ScreensTests.now))
    }

    /// How many requests were sent about a queue.
    private static func asks(_ bench: Bench) -> Int {
        bench.desk.requests.withLock { $0.filter { $0.contains("/queue/") }.count }
    }

    private static let codexNext = "Codex is next: “@Codex review when ready”"

    @Test func eachQueuedAgentIsARowInTheServersOrderAndItsOwnerIsOfferedBoth() async throws {
        let (bench, _) = try await Self.opened { Self.queued(&$0, waiting: ["codex", "antigravity"]) }
        #expect(try Self.screen(bench).queue == [
            ThreadQueueRow(agent: "codex", words: Self.codexNext, offers: [.runNow, .remove]),
            ThreadQueueRow(agent: "antigravity", words: "Then Antigravity: “@Codex review when ready”", offers: [.runNow, .remove]),
        ])
        #expect(try Self.screen(bench).members?.agents == [
            .init(id: "claude-code", name: "Claude Code", state: .working), .init(id: "codex", name: "Codex", state: .next),
            .init(id: "antigravity", name: "Antigravity", state: .queued),
        ])
        #expect(try Self.screen(bench).members?.agents.map(\.said) == [ThreadWords.working, ThreadWords.next, ThreadWords.queued])
        let held = try #require(bench.store.thread)
        #expect(try bench.store.members(of: held) == Self.screen(bench).members, "who is in it, read without laying out its lines")
    }

    @Test func aThreadWithNoQueueHasNoRowAndItsIdleAgentSaysNothing() async throws {
        let (bench, _) = try await Self.opened { thread in
            Self.queued(&thread, waiting: [])
            (thread["turn"], thread["queue"]) = (nil, nil)
        }
        #expect(try Self.screen(bench).queue.isEmpty)
        #expect(try Self.screen(bench).members?.agents == [.init(id: "claude-code", name: "Claude Code")] && Self.screen(bench).members?.agents.first?.said == nil)
    }

    /// Who is offered what follows who directs each agent, the composer's own rule: someone who directs none is offered nothing,
    /// and where the thread's people direct its agents, everyone is offered both.
    @Test func someoneWhoMayNotDirectAnAgentSeesItsRowAndIsOfferedNothing() async throws {
        let (bench, stream) = try await Self.opened { Self.queued(&$0, owner: ada) }
        #expect(try Self.screen(bench).queue == [ThreadQueueRow(agent: "codex", words: Self.codexNext)])
        #expect(try Self.screen(bench).composer.commentsOnly)
        bench.store.queue(.runNow, agent: "codex")
        stream.write(try Wire.frame("thread-changed", id: 9) { data in
            var thread = data["object"] as? [String: Any] ?? [:]
            Self.queued(&thread, owner: ada, direct: "participants")
            data["object"] = thread
        })
        await bench.until { bench.store.cursor == Cursor(9) }
        #expect(try Self.screen(bench).queue.map(\.offers) == [[.runNow, .remove]], "the row did not follow thread.changed")
    }

    /// A run now stops the open turn, which only someone who directs its agent may: one who directs the queued agent alone is
    /// offered its removal.
    @Test func runNowIsOfferedOnlyToSomeoneWhoAlsoDirectsTheAgentThatIsWorking() async throws {
        let (bench, _) = try await Self.opened { thread in
            Self.queued(&thread, owner: ada)
            var agents = thread["agents"] as? [[String: Any]] ?? []
            agents[1]["direct_effective"] = "participants"
            thread["agents"] = agents
        }
        #expect(try Self.screen(bench).queue.map(\.offers) == [[.remove]])
    }

    @Test func runNowIsSentAsRecordedSaidUnderWayAndTheRowFollowsItsAnswer() async throws {
        let (bench, _) = try await Self.opened(at: 5) { Self.queued(&$0) }
        bench.store.queue(.runNow, agent: "codex")
        #expect(try Self.screen(bench).queue == [ThreadQueueRow(agent: "codex", words: Self.codexNext, offers: [.runNow, .remove], underWay: .runNow)])
        bench.store.queue(.remove, agent: "codex")
        let run = try await bench.asked("POST /v1/threads/\(threadID)/queue/codex:run-now")
        let clientID = try #require(bench.store.queueWrites.values.first?.clientID.rawValue)
        #expect(try JSONSerialization.jsonObject(with: run.request.body ?? Data()) as? [String: String] == ["client_id": clientID])
        run.answer(try Wire.answer("thread", seq: 8) { thread in
            Self.queued(&thread, waiting: [])
            thread["turn"] = ["turn_id": "\(threadID).2", "agent": "codex", "since": "2026-11-11T09:00:00.656Z"]
            thread["agent"] = ["id": "codex", "for_person": bob, "direct": "owner", "direct_effective": "owner"]
            thread["queue"] = nil
        })
        await bench.until { bench.store.thread?.turn?.agent == "codex" }
        #expect(try Self.screen(bench).queue.isEmpty && bench.store.queueWrites.isEmpty)
        #expect(Self.asks(bench) == 1, "the removal pressed while the run now was on its way was sent")
    }

    @Test func removeIsSentAsRecordedAndTheRowGoesWithItsAnswer() async throws {
        let (bench, _) = try await Self.opened(at: 5) { Self.queued(&$0, waiting: ["codex", "antigravity"]) }
        bench.store.queue(.remove, agent: "codex")
        #expect(try Self.screen(bench).queue.map(\.underWay) == [.remove, nil])
        let clientID = try #require(bench.store.queueWrites.values.first?.clientID.rawValue)
        let remove = try await bench.asked("DELETE /v1/threads/\(threadID)/queue/codex?client_id=\(clientID)")
        #expect(remove.request.body == nil)
        remove.answer(try Wire.answer("thread", seq: 8) { Self.queued(&$0, waiting: ["antigravity"]) })
        await bench.until { bench.store.thread?.queue?.count == 1 }
        #expect(try Self.screen(bench).queue == [ThreadQueueRow(agent: "antigravity", words: "Antigravity is next: “@Codex review when ready”", offers: [.runNow, .remove])])
        #expect(try Self.screen(bench).members?.agents.map(\.state) == [.working, .next])
    }

    /// The server's refusal is said under the row in its words; the same ask pressed again is sent under the same client id, and
    /// another ask of the agent under a new one.
    @Test func aRefusedRunNowIsSaidInTheServersWordsAndAskedAgainUnderItsClientID() async throws {
        let (bench, _) = try await Self.opened { Self.queued(&$0) }
        let refusal = "Only this thread’s owner directs its agent. Ask them to stop it, or start a thread of your own."
        bench.store.queue(.runNow, agent: "codex")
        let first = try await bench.asked("POST /v1/threads/\(threadID)/queue/codex:run-now")
        first.answer(HTTPResponse(status: 403, body: try JSONSerialization.data(withJSONObject: ["schema_version": 1, "error": ["code": "forbidden", "message": refusal]])))
        await bench.until { bench.store.queueWrites.values.first?.failed != nil }
        #expect(try Self.screen(bench).queue == [ThreadQueueRow(agent: "codex", words: Self.codexNext, offers: [.runNow, .remove], failed: refusal)])
        bench.store.queue(.runNow, agent: "codex")
        #expect(try Self.screen(bench).queue.map(\.failed) == [nil] && Self.screen(bench).queue.map(\.underWay) == [.runNow])
        let again = try await bench.asked("POST /v1/threads/\(threadID)/queue/codex:run-now")
        #expect(again.request.body == first.request.body)
        again.reply(.failure(.unreachable("gone")))
        await bench.until { bench.store.queueWrites.values.first?.failed != nil }
        #expect(try Self.screen(bench).queue.map(\.failed) == [ThreadWords.notKnown(.runNow, "Codex")])
        bench.store.queue(.remove, agent: "codex")
        let clientID = try #require(bench.store.queueWrites.values.first?.clientID.rawValue)
        let remove = try await bench.asked("DELETE /v1/threads/\(threadID)/queue/codex?client_id=\(clientID)")
        #expect(try JSONSerialization.jsonObject(with: first.request.body ?? Data()) as? [String: String] != ["client_id": clientID], "another ask went under the first one's client id")
        remove.reply(.failure(.unreachable("gone")))
        await bench.until { bench.store.queueWrites.values.first?.failed != nil }
        #expect(try Self.screen(bench).queue.map(\.failed) == [ThreadWords.notKnown(.remove, "Codex")])
    }

    /// What failed of an agent is let go once the thread no longer queues it: nothing says it on a later row of that agent.
    @Test func whatFailedOfAnAgentGoesWhenItNoLongerWaits() async throws {
        let (bench, stream) = try await Self.opened { Self.queued(&$0) }
        bench.store.queue(.runNow, agent: "codex")
        try await bench.asked("POST /v1/threads/\(threadID)/queue/codex:run-now").reply(.failure(.unreachable("gone")))
        await bench.until { bench.store.queueWrites.values.first?.failed != nil }
        stream.write(try Wire.frame("thread-changed", id: 9) { data in
            var thread = data["object"] as? [String: Any] ?? [:]
            Self.queued(&thread, waiting: [])
            thread["queue"] = nil
            data["object"] = thread
        })
        await bench.until { bench.store.cursor == Cursor(9) }
        #expect(try Self.screen(bench).queue.isEmpty && bench.store.queueWrites.isEmpty)
    }

    @Test func nothingIsAskedOfTheQueueWhileTheThreadTakesNoWrites() async throws {
        let (bench, _) = try await Self.opened { Self.queued(&$0) }
        bench.store.stop()
        bench.store.queue(.runNow, agent: "codex")
        #expect(bench.store.queueWrites.isEmpty && Self.asks(bench) == 0)
        #expect(try Self.screen(bench).queue.map(\.free) == [false])
    }

    // MARK: Comments

    /// A comment is tagged, and stands apart from what its author wrote that the agents were given: neither groups under the other.
    @Test func aCommentIsSaidOnItsLineAndGroupsOnlyWithItsAuthorsComments() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        bench.store.open(thread: threadID)
        try await bench.asked("GET /v1/threads/\(threadID)").answer(try Wire.answer("thread", seq: 0))
        try await bench.asked("GET /v1/threads/\(threadID)/messages?limit=50").answer(try Wire.answer("thread-messages", seq: 0) { page in
            let recorded = (page["messages"] as? [[String: Any]] ?? []).first { $0["seq"] as? Int == 1 } ?? [:]
            page["messages"] = [(1, ada, nil), (2, ada, false), (3, ada, false), (4, ada, nil), (5, bob, false)].map { seq, author, directed -> [String: Any] in
                var message = recorded
                (message["seq"], message["id"], message["author"], message["client_id"], message["directed"]) = (seq, "\(threadID).\(seq)", author, "m-\(seq)", directed as Bool?)
                return message
            }
            page["last_read_seq"] = 5
        })
        await bench.until { bench.store.thread != nil }
        let lines = try Self.screen(bench).lines
        #expect(lines.map(\.comment) == [false, true, true, false, true])
        #expect(lines.map(\.facts).map { if case let .message(facts) = $0 { facts.grouped } else { false } } == [false, false, true, false, false])
    }

    // MARK: Mentions

    /// A line carries the name of each member its words name by id, as the channel has it now; an id that is no member's has none.
    @Test func aLineNamesTheMembersItsWordsMentionById() async throws {
        let (bench, stream) = try await Self.opened { _ in }
        stream.write(try Wire.frame("message-added", id: 9) { data in
            var message = data["object"] as? [String: Any] ?? [:]
            (message["seq"], message["id"], message["event"], message["client_id"]) = (3, "\(threadID).3", 9, "m-3")
            (message["text"], message["mentions"]) = ("<@codex> and <@\(bob)> and <@nobody>, not \\<@antigravity>", ["codex", bob])
            data["object"] = message
        })
        await bench.until { bench.store.messages.count == 3 }
        let line = try #require(try Self.screen(bench).lines.last)
        #expect(line.names == ["codex": "Codex", bob: "Bob"] && !line.comment)
        #expect(try Self.screen(bench).lines.first?.names == [:])
        let posted = try #require(bench.store.post("thanks <@\(ada)>", mentions: [ada]))
        #expect(try Self.screen(bench).lines.last == ThreadLine(
            key: .mine(posted), facts: .message(.mine(by: "Bob", at: "just now", text: "thanks <@\(ada)>", sending: .pending, grouped: false)), names: [ada: "Ada Lovelace"]
        ))
        _ = try await bench.asked("POST /v1/threads/\(threadID)/messages")
    }

    /// Every preview of a message's words says a mention by its member's name: a thread's row, a new thread's row and a queued
    /// agent's row, each through the store's one function.
    @Test func aPreviewNamesTheMembersItsWordsMention() async throws {
        let (bench, stream) = try await Self.opened { Self.queued(&$0, text: "<@codex> review\nwith <@\(ada)> and <@nobody>") }
        #expect(bench.store.preview("<@codex>, <@\(ada)> and <@nobody>", in: channelID) == "@Codex, @Ada Lovelace and <@nobody>")
        #expect(bench.store.preview("<@codex>", in: elsewhere) == "<@codex>", "a channel whose members are not held names no one")
        #expect(try Self.screen(bench).queue.map(\.words) == ["Codex is next: “@Codex review with @Ada Lovelace and <@nobody>”"])
        stream.write(try Wire.frame("message-added", id: 9) { data in
            var message = data["object"] as? [String: Any] ?? [:]
            (message["seq"], message["id"], message["event"], message["client_id"], message["text"]) = (3, "\(threadID).3", 9, "m-3", "<@codex> ship it")
            data["object"] = message
        })
        await bench.until { bench.store.threads[channelID]?.first?.last.seq == 3 }
        let rows = try #require(bench.store.channelScreen(channelID, now: ScreensTests.now)?.rows)
        #expect(rows.map(\.row.detail) == ["Ada Lovelace: @Codex ship it"])
        let started = try #require(bench.store.startThread(in: channelID, text: "<@codex> look at this", mentions: ["codex"]))
        let starting = try #require(bench.store.channelScreen(channelID, now: ScreensTests.now)?.rows?.first)
        #expect(starting.key == .starting(started) && starting.row.title == "@Codex look at this")
        _ = try await bench.asked("POST /v1/channels/\(channelID)/threads")
    }
}
