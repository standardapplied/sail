import Foundation
import SailAPI
@testable import SailChat
import SailKitTestSupport
import Testing

/// What a chat says, of every item the server writes.
@Suite struct ChatWordsTests {
    static func model() throws -> ChatModel {
        var model = ChatModel()
        model.take(try written().items, ended: false)
        return model
    }

    @Test func eachNoteSaysItselfInOneLine() throws {
        let notes = try Self.model().rows.compactMap { row -> String? in
            guard case let .note(note) = row.kind else { return nil }
            return ChatWords.note(note)
        }
        #expect(notes == [
            "Sail restarted, so the turn stopped.", "Busy, retrying in 1 s (attempt 1 of 10)", "Earlier messages summarised to make room", "Stopped",
            "That mode is not one this chat has.", "Too large to show",
        ])
    }

    @Test func aRequestSaysWhatItAsksAndHowItClosed() throws {
        func requests(_ model: ChatModel) -> [(words: String, open: Bool)] {
            model.rows.compactMap { row in
                guard case let .request(request) = row.kind else { return nil }
                return ChatWords.request(request)
            }
        }
        var asking = ChatModel()
        asking.take(try written().items.filter { $0.seq <= 18 }, ended: false)
        let open = requests(asking)
        #expect(open.map(\.open) == [true, true] && open[1].words.hasPrefix("Which"))
        let closed = requests(try Self.model())
        #expect(closed.map(\.open) == [false, false, false])
        #expect(closed[0].words == open[0].words + " · not answered" && closed[2].words == "A plan to approve · withdrawn")
    }

    /// The rows of items of `types` written to a chat in order, each with its fields, as read.
    static func read(_ items: [(type: String, fields: [String: any Sendable])]) async throws -> ChatModel {
        let desk = try ChatDesk()
        for item in items {
            _ = try desk.append(item.type, to: "c", item.fields)
        }
        var model = ChatModel()
        try await model.read("c", from: desk)
        return model
    }

    static func requests(_ model: ChatModel) -> [(words: String, open: Bool)] {
        model.rows.compactMap { row in
            guard case let .request(request) = row.kind else { return nil }
            return ChatWords.request(request)
        }
    }

    /// Each answer closes its request in its own word; an answer the server refused as answered
    /// already was answered elsewhere; a request this app cannot read, or a question without words,
    /// still says what it is.
    @Test func eachWayARequestClosesIsSaid() async throws {
        var said: [String] = []
        for decision in ["allow", "allow_always", "deny", "answer"] {
            said += Self.requests(try await Self.read([("permission", [:]), ("answered", ["request": "req-2", "decision": decision])])).map(\.words)
        }
        #expect(said == ["Run the tests · allowed", "Run the tests · always allowed", "Run the tests · denied", "Run the tests · answered"])
        var model = try await Self.read([("permission", [:])])
        model.answer("req-2", with: .allow)
        model.notAnswered("req-2", try refusal(.answer("req-2", chat: six, with: .allow), "refusal-chat-request-answered"))
        #expect(Self.requests(model).map(\.words) == ["Run the tests · answered elsewhere"])
        let unread = Self.requests(try await Self.read([("permission", ["words": 5]), ("question", ["questions": [[String: String]]()])]))
        #expect(unread.map(\.words) == ["A request this app cannot read", "A question"] && unread.allSatisfy(\.open))
    }

    /// An item this app cannot read, of a type it knows or of a size it cannot show, is one line.
    @Test func anItemThatCannotBeReadSaysSo() async throws {
        let notes = try await Self.read([("compacted", ["tokens_before": "many"]), ("unreadable", ["too_large": false])]).rows.compactMap { row -> String? in
            guard case let .note(note) = row.kind else { return nil }
            return ChatWords.note(note)
        }
        #expect(notes == ["This item could not be read", "This item could not be read"])
    }

    /// A call whose detail names nothing, or that this app cannot read, says no target; one file
    /// changed is named alone; a sub-agent's call counts the steps it took; an agent and an unknown kind draw their symbols.
    @Test func aCallWithoutATargetOrWithStepsSaysSo() async throws {
        let bare: [[String: any Sendable]] = [
            ["type": "command", "background": false], ["type": "edit", "changes": [[String: String]]()],
            ["type": "edit", "changes": [["kind": "change", "path": "a.txt", "everywhere": false, "clipped": false] as [String: any Sendable]]], ["type": "read"], ["type": "search", "what": "TODO"], ["type": "search", "where": "src"],
            ["type": "fetch"], ["type": "teleport"],
        ]
        let model = try await Self.read(bare.enumerated().map { ("tool", ["id": "t\($0.offset)", "detail": $0.element.merging(["clipped": false]) { $1 }]) })
        let tools = model.rows.compactMap { row -> ChatModel.Tool? in
            guard case let .tool(tool) = row.kind else { return nil }
            return tool
        }
        #expect(tools.map { ChatWords.target($0.call.detail) } == ["", "", "a.txt", "", "“TODO”", "in src", "", ""])
        let agents = try await Self.read([
            ("tool", ["id": "a1", "kind": "agent"]), ("tool", ["id": "s1", "under": "a1"]),
            ("tool", ["id": "a2", "kind": "teleport"]), ("tool", ["id": "s2", "under": "a2"]), ("tool", ["id": "s3", "under": "a2"]),
        ]).rows.compactMap { row -> ChatModel.Tool? in
            guard case let .tool(tool) = row.kind else { return nil }
            return tool
        }
        #expect(agents.map(ChatWords.outcome) == ["1 step", "2 steps"])
        #expect(agents.map { ChatWords.symbol($0.call.kind) } == ["person.2", "wrench.adjustable"])
    }

    @Test func aCallSaysWhatItActedOnAndHowItWent() throws {
        let tools = try Self.model().rows.compactMap { row -> ChatModel.Tool? in
            guard case let .tool(tool) = row.kind else { return nil }
            return tool
        }
        #expect(tools.map { ChatWords.target($0.call.detail) } == ["./gradlew test", "a.txt and 3 more", "README.md", "“TODO” in src", "https://example.com/docs", "tracker_lookup"])
        #expect(tools.map { ChatWords.symbol($0.call.kind) } == ["terminal", "pencil", "doc.text", "magnifyingglass", "globe", "puzzlepiece"])
        #expect(tools.map(ChatWords.outcome) == Array(repeating: "", count: tools.count))
    }

    /// The server's items with each of `type` given `fields` too, read into a model.
    static func model(_ type: String, _ fields: [String: Any]) throws -> ChatModel {
        var log = try JSONSerialization.jsonObject(with: Data(Goldens.bytes("chat/items.json"))) as? [String: Any] ?? [:]
        log["items"] = (log["items"] as? [[String: Any]] ?? []).map { item in
            item["type"] as? String == type ? item.merging(fields) { $1 } : item
        }
        var model = ChatModel()
        model.take(try page(Exchange(method: "GET", path: "/", status: 200, body: JSONSerialization.data(withJSONObject: log))).items, ended: false)
        return model
    }

    @Test func aRetryRoundsItsWaitUpToTheSecond() throws {
        let notes = try Self.model("retrying", ["delay_ms": 1500]).rows.compactMap { row -> String? in
            guard case let .note(.retrying(retrying)) = row.kind else { return nil }
            return ChatWords.note(.retrying(retrying))
        }
        #expect(notes == ["Busy, retrying in 2 s (attempt 1 of 10)"])
    }

    @Test func aFailedCallSaysSo() throws {
        let model = try Self.model("tool_done", ["failed": true])
        let failed = model.rows.compactMap { row -> String? in
            guard case let .tool(tool) = row.kind, tool.state == .failed else { return nil }
            return ChatWords.outcome(tool)
        }
        #expect(failed == ["failed"])
    }

    @Test func elapsedTimeIsMinutesThenHours() {
        let start = Date(timeIntervalSince1970: 0)
        #expect(ChatWords.elapsed(since: start, now: start.addingTimeInterval(42)) == "0:42")
        #expect(ChatWords.elapsed(since: start, now: start.addingTimeInterval(3723)) == "1:02:03")
        #expect(ChatWords.elapsed(since: start, now: start.addingTimeInterval(-5)) == "0:00")
    }

    @Test func eachNoticeSaysItsLineInItsInk() {
        let unsent = ChatConversation.Notice.notSent(text: "Fix the berths at pier four before the tide turns tonight\nand more", reason: "The chat ended.")
        #expect(unsent.words == "Not sent: “Fix the berths at pier four before the…”. The chat ended." && unsent.tone == .error)
        #expect(unsent.tip == "Fix the berths at pier four before the tide turns tonight\nand more")
        #expect(ChatConversation.Notice.maybeSent("The network went away.").words == "May have been sent: The network went away.")
        #expect(ChatConversation.Notice.maybeSent("x").tone == .secondary && ChatConversation.Notice.maybeSent("x").tip == nil)
        let refused = ChatConversation.Notice.refused("The chat ended.")
        #expect(refused.words == "The chat ended." && refused.tip == nil && refused.tone == .error)
        #expect(ChatWords.short("Fix the berths\nand the piers") == "Fix the berths" && ChatWords.short("") == "")
        let reconnecting = ChatConversation.Notice.reconnecting("the server restarted")
        #expect(reconnecting.words == "Reconnecting" && reconnecting.tip == "the server restarted" && reconnecting.tone == .tertiary)
    }

    @Test func theHeaderSaysWhereAndSinceWhen() {
        #expect(ChatWords.opening(workspace: "dock", project: "harbor", harness: "Claude Code") == "in dock · harbor · Claude Code")
        let at = Date(timeIntervalSince1970: 1_700_000_000)
        let started = at.formatted(Date.FormatStyle(date: .omitted, time: .shortened))
        #expect(ChatWords.place(harness: "Claude Code", workspace: "dock", project: "harbor", started: at) == "Claude Code · dock · harbor · started \(started)")
        #expect(ChatWords.place(harness: "Claude Code", workspace: "dock", project: "harbor", started: nil) == "Claude Code · dock · harbor")
    }
}
