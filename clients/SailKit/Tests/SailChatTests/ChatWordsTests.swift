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
        #expect(ChatConversation.Notice.maybeSent("x").tone == .secondary && ChatConversation.Notice.refused("No.").tone == .error)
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
