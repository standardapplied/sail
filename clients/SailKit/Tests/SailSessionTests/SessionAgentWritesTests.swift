import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailSession
import Testing

/// A company agent's edit page over the store: the agent read whole as it shows and again as the stream says that routine changed (no
/// other's), no closer than the floor, let go as it goes; each write one at a time of its object, answered as the server answers it,
/// a webhook's secret handed to the one who asked and kept nowhere.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SessionAgentWritesTests {
    private let routine = "00000000-0000-7000-8000-000000000146"
    private var lines: [String] {
        ["GET /v1/routines/\(routine)", "GET /v1/routines/\(routine)/triggers", "GET /v1/routines/\(routine)/grants"]
    }

    /// Answers the edit page's read of the agent, at `seq`.
    private func answerRead(_ bench: Bench, seq: Int, _ change: (inout [String: Any]) -> Void = { _ in }) async throws {
        try await bench.asked(lines[0]).answer(try Wire.answer("routine-get", seq: seq, change))
        try await bench.asked(lines[1]).answer(try Wire.answer("routine-triggers", seq: seq))
        try await bench.asked(lines[2]).answer(try Wire.answer("routine-grants", seq: seq))
    }

    private func changed(_ id: String, at event: Int) throws -> [UInt8] {
        try Wire.frame("foundations-changed", id: event) { $0["object"] = ["kind": "routine", "id": id] }
    }

    @Test func theAgentIsReadWholeAsItsPageShowsAndLetGoAsItGoes() async throws {
        let bench = Bench()
        #expect(bench.store.showAgentEdit(routine) == nil, "nothing is held before the store asks")
        _ = try await bench.launch()
        let first = bench.store.showAgentEdit(routine)
        #expect(bench.store.heldAgent(routine) == .reading)
        try await answerRead(bench, seq: 3)
        await bench.until { bench.store.heldAgent(routine)?.value != nil }
        let held = try #require(bench.store.heldAgent(routine)?.value)
        #expect(held.settings.name == "Ops Brief" && held.triggers.count == 4 && held.grants.map(\.channelName) == ["sales"])
        #expect(bench.store.agentReadsSent(routine) == 1 && bench.store.heldAgentRead(routine) == 1)
        let second = bench.store.showAgentEdit(routine)
        await bench.until { bench.store.running == 1 }
        #expect(bench.desk.asked.count == 0, "a second page reads nothing twice")
        bench.store.hideAgentEdit(routine, token: first)
        #expect(bench.store.heldAgent(routine) != nil)
        bench.store.hideAgentEdit(routine, token: second)
        bench.store.hideAgentEdit(routine, token: second)
        #expect(bench.store.heldAgent(routine) == nil && bench.store.heldAgentRead(routine) == 0)
    }

    @Test func theStreamsWordThatThisRoutineChangedReadsItAgainAndAnothersReadsNothing() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        _ = bench.store.showAgentEdit(routine)
        try await answerRead(bench, seq: 1)
        await bench.until { bench.store.heldAgent(routine)?.value != nil }
        stream.write(try changed("00000000-0000-7000-8000-000000000999", at: 4))
        await bench.until { bench.store.cursor == Cursor(4) }
        bench.clock.advance(by: SessionStore.agentsFloor)
        await bench.until { bench.store.running == 1 }
        #expect(bench.desk.asked.count == 0, "another agent's change reads nothing")
        stream.write(try changed(routine, at: 5))
        try await answerRead(bench, seq: 5) { $0["name"] = "Ops Brief Renamed" }
        await bench.until { bench.store.heldAgent(routine)?.value?.settings.name == "Ops Brief Renamed" }
        #expect(bench.store.heldAgentRead(routine) == 2)
    }

    @Test func aReadThatFailsIsSaidAndTryAgainReadsIt() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        _ = bench.store.showAgentEdit(routine)
        try await bench.asked(lines[0]).answer(try Wire.answer("refusal-routine-not-owner", seq: 0))
        await bench.until { bench.store.heldAgent(routine)?.failure != nil }
        bench.clock.advance(by: SessionStore.agentsFloor)
        bench.store.readAgentEditAgain(routine)
        #expect(bench.store.heldAgent(routine) == .reading)
        try await answerRead(bench, seq: 2)
        await bench.until { bench.store.heldAgent(routine)?.value != nil }
    }

    @Test func aCreateSendsTheRecordedRequestAndAnswersTheRoutine() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        var fields = RoutineFields()
        fields.slug = "morning-triage"
        fields.name = "Morning Triage"
        let made = Task { try await bench.store.createAgent(fields) }
        let asked = try await bench.asked("POST /v1/routines")
        #expect(try JSONSerialization.jsonObject(with: asked.request.body ?? Data()) as? NSDictionary == ["slug": "morning-triage", "name": "Morning Triage"])
        asked.answer(try Wire.answer("routine-created", seq: 9))
        #expect(try await made.value.slug == "morning-triage")
    }

    @Test func oneWriteOfAnObjectAtATimeAndNoneWhileTheStoreDoesNotAsk() async throws {
        let bench = Bench()
        await #expect(throws: SailError.unreachable(SessionStore.notAsking)) { try await bench.store.deleteAgent(routine) }
        _ = try await bench.launch()
        let first = Task { try await bench.store.changeAgent(routine, RoutineFields()) }
        let asked = try await bench.asked("PUT /v1/routines/\(routine)")
        await #expect(throws: SailError.unsendable(SessionStore.underWay)) { try await bench.store.deleteAgent(routine) }
        asked.answer(try Wire.answer("routine-updated", seq: 11))
        _ = try await first.value
        let again = Task { try await bench.store.deleteAgent(routine) }
        try await bench.asked("DELETE /v1/routines/\(routine)").answer(HTTPResponse(status: 204, headers: ["seq": "12"], body: Data()))
        try await again.value
    }

    @Test func aWebhooksSecretIsHandedToWhoAskedAndKeptNowhere() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        _ = bench.store.showAgentEdit(routine)
        try await answerRead(bench, seq: 1)
        let made = Task { try await bench.store.addTrigger(to: routine, TriggerFields()) }
        try await bench.asked("POST /v1/routines/\(routine)/triggers").answer(try Wire.answer("routine-trigger-webhook-created", seq: 17))
        let secret = try #require(try await made.value.secret)
        #expect(!String(reflecting: bench.store.agentEdits).contains(secret.revealed))
    }

    @Test func triggersAndGrantsAreWrittenOnTheirOwnRoutes() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        let change = Task { try await bench.store.changeTrigger("t1", of: routine, TriggerFields()) }
        try await bench.asked("PUT /v1/routines/\(routine)/triggers/t1").answer(try Wire.answer("routine-trigger-updated", seq: 21))
        #expect(try await change.value.enabled == false)
        let delete = Task { try await bench.store.deleteTrigger("t1", of: routine) }
        try await bench.asked("DELETE /v1/routines/\(routine)/triggers/t1").answer(HTTPResponse(status: 204, headers: ["seq": "23"], body: Data()))
        try await delete.value
        let grant = Task { try await bench.store.grant(.postMessage, in: "c1", to: routine) }
        try await bench.asked("POST /v1/routines/\(routine)/grants").answer(try Wire.answer("routine-grant-post-message", seq: 24))
        #expect(try await grant.value.channelName == "eng")
        let revoke = Task { try await bench.store.revokeGrant("g1", of: routine) }
        try await bench.asked("DELETE /v1/routines/\(routine)/grants/g1").answer(HTTPResponse(status: 204, headers: ["seq": "25"], body: Data()))
        try await revoke.value
    }
}
