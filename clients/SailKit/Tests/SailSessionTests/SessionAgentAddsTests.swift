import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailSession
import Testing

/// An agent added to a thread from People and agents: on its way, then the thread its answer places holds it; a refusal said in
/// the server's words; an answer that never came said so and asked again as the same request; nothing sent twice while one is on
/// its way.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SessionAgentAddsTests {
    private var line: String {
        "POST /v1/threads/\(threadID)/agents"
    }

    private func opened() async throws -> Bench {
        let bench = Bench()
        _ = try await bench.launch()
        try await bench.open(channel: channelID)
        bench.store.showAgentAdds(to: threadID)
        return bench
    }

    private func held(_ bench: Bench) -> ChannelThread? {
        bench.store.threads[channelID]?.first { $0.id == threadID }
    }

    /// The recorded thread with an agent added, as the bench's thread.
    private func added(seq: Int) throws -> HTTPResponse {
        try Wire.answer("thread-agent-added", in: "wire-next", seq: seq) { body in
            (body["id"], body["channel_id"]) = (threadID, channelID)
        }
    }

    @Test func anAddIsUnderWayThenTheThreadItsAnswerPlacesHoldsTheAgent() async throws {
        let bench = try await opened()
        #expect(held(bench)?.agents?.contains { $0.id == "claude-code" } != true)
        bench.store.addAgent("claude-code", to: threadID)
        #expect(bench.store.outcome(ofAdding: "claude-code", to: threadID) == .underWay)
        let add = try await bench.asked(line)
        #expect(try JSONSerialization.jsonObject(with: add.request.body ?? Data()) as? [String: String] == ["id": "claude-code"])
        bench.store.addAgent("claude-code", to: threadID)
        add.answer(try added(seq: 7))
        await bench.until { bench.store.agentAdds.isEmpty }
        #expect(held(bench)?.agents?.map(\.id) == ["claude-code"] && bench.store.outcome(ofAdding: "claude-code", to: threadID) == nil)
        await bench.until { bench.store.running == 1 }
        #expect(bench.desk.asked.count == 0, "pressed twice, sent once")
    }

    @Test func aRefusedAddIsSaidInTheServersWordsAndMayBeAskedAgain() async throws {
        let bench = try await opened()
        let words = "Only this thread's owner adds an agent to it. Ask them to, or start a thread of your own."
        bench.store.addAgent("codex", to: threadID)
        try await bench.asked(line).answer(try Wire.answer("refusal-template-not-admin", seq: 0) { body in
            body["error"] = ["code": "forbidden", "field_errors": [String](), "message": words]
        })
        await bench.until { bench.store.outcome(ofAdding: "codex", to: threadID) != .underWay }
        #expect(bench.store.outcome(ofAdding: "codex", to: threadID) == .refused(words))
        bench.store.addAgent("codex", to: threadID)
        _ = try await bench.asked(line)
    }

    @Test func anAddWhoseAnswerNeverCameIsSaidSoAndAskedAgainAsTheSameRequest() async throws {
        let bench = try await opened()
        bench.store.addAgent("claude-code", to: threadID)
        let first = try await bench.asked(line)
        first.reply(.failure(.unreachable("lost")))
        await bench.until { bench.store.outcome(ofAdding: "claude-code", to: threadID) != .underWay }
        guard case .unconfirmed? = bench.store.outcome(ofAdding: "claude-code", to: threadID) else { Issue.record("not unconfirmed"); return }
        bench.store.addAgent("claude-code", to: threadID)
        let again = try await bench.asked(line)
        #expect(again.request.body == first.request.body)
        again.answer(try added(seq: 7))
        await bench.until { bench.store.agentAdds.isEmpty }
    }

    /// Add tapped, the page closed, the request then fails: the failure is let go as it lands, and the page opened again starts
    /// clean, with Add, not Ask again.
    @Test func aFailureThatLandsAfterItsPageWentIsLetGoAndThePageStartsClean() async throws {
        let bench = try await opened()
        bench.store.addAgent("codex", to: threadID)
        let add = try await bench.asked(line)
        bench.store.letGoAgentAdds(to: threadID)
        #expect(bench.store.outcome(ofAdding: "codex", to: threadID) == .underWay, "one on its way is not let go with the page")
        add.reply(.failure(.unreachable("lost")))
        await bench.until { bench.store.agentAdds.isEmpty }
        bench.store.showAgentAdds(to: threadID)
        #expect(bench.store.outcome(ofAdding: "codex", to: threadID) == nil)
    }

    @Test func aPageOpenedAgainStartsCleanOfAFailureShownBefore() async throws {
        let bench = try await opened()
        bench.store.addAgent("codex", to: threadID)
        try await bench.asked(line).reply(.failure(.unreachable("lost")))
        await bench.until { bench.store.agentAdds.values.contains { $0.failed != nil } }
        bench.store.showAgentAdds(to: threadID)
        #expect(bench.store.agentAdds.isEmpty)
    }

    @Test func aFailedAddIsLetGoWithItsScreen() async throws {
        let bench = try await opened()
        bench.store.addAgent("codex", to: threadID)
        try await bench.asked(line).reply(.failure(.unreachable("lost")))
        await bench.until { bench.store.agentAdds.values.contains { $0.failed != nil } }
        bench.store.letGoAgentAdds(to: threadID)
        #expect(bench.store.agentAdds.isEmpty)
    }
}
