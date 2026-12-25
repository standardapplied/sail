import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailSession
import Testing

/// People and agents: the agents' list (what each company agent is doing, whether the person is signed in to each harness) is read once
/// each time it shows and held only while it does; a read that failed says why and is asked again; an answer after it closed is not
/// held.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SessionCompanyAgentsTests {
    @Test func theAgentsAreReadOnceEachTimeTheyShowAndHeldOnlyWhileTheyDo() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        #expect(bench.store.companyAgents == nil)
        bench.store.readCompanyAgents()
        #expect(bench.store.companyAgents == .reading)
        let read = try await bench.asked("GET /v1/company/agents")
        bench.store.readCompanyAgents()
        read.answer(try Wire.answer("company-agents", seq: 1))
        await bench.until { bench.store.companyAgents != .reading }
        #expect(bench.store.companyAgents?.list?.companyAgents?.map(\.name) == ["Chief of Staff"])
        bench.store.readCompanyAgents()
        await bench.until { bench.store.running == 1 }
        #expect(bench.desk.asked.count == 0, "held while it shows: showing asks once")

        bench.store.closeCompanyAgents()
        #expect(bench.store.companyAgents == nil)
        bench.store.readCompanyAgents()
        _ = try await bench.asked("GET /v1/company/agents")
    }

    @Test func aReadThatFailedSaysWhyAndIsAskedAgain() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        bench.store.readCompanyAgents()
        try await bench.asked("GET /v1/company/agents").reply(.failure(.unreachable("gone")))
        await bench.until { bench.store.companyAgents != .reading }
        #expect(bench.store.companyAgents == .failed(.unreachable("gone")) && bench.store.companyAgents?.list == nil)
        bench.store.readCompanyAgents()
        #expect(bench.store.companyAgents == .reading)
        try await bench.asked("GET /v1/company/agents").answer(try Wire.answer("company-agents", seq: 1))
        await bench.until { bench.store.companyAgents != .reading }
        #expect(bench.store.companyAgents?.list?.agents.map(\.id) == ["claude-code", "codex"])
    }

    /// Waits until a read again waits out the floor (the stream's own waits sleep on the clock too).
    private func floorWaited(_ bench: Bench) async {
        while let length = await bench.clock.sleeps.next(), length != SessionStore.agentsFloor {}
    }

    /// Every holder's read again waits out the floor after the last read went: a burst read the moment the floor passes, once.
    @Test func aReadAgainOfAnyHolderWaitsOutTheFloor() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        bench.store.readCompanyAgents()
        try await bench.asked("GET /v1/company/agents").answer(try Wire.answer("company-agents", seq: 1))
        await bench.until { bench.store.companyAgents != .reading }
        stream.write(try changed("agent", at: 11), try changed("routine", at: 12))
        await bench.until { bench.store.cursor == Cursor(12) }
        await floorWaited(bench)
        #expect(bench.desk.asked.count == 0, "nothing goes before the floor")
        bench.clock.advance(by: SessionStore.agentsFloor)
        try await bench.asked("GET /v1/company/agents").answer(try Wire.answer("company-agents", seq: 12))
        bench.clock.advance(by: SessionStore.agentsFloor)
        await bench.until { bench.store.running == 1 }
        #expect(bench.desk.asked.count == 0, "two events heard while it waited: one read")
    }

    /// A thread screen's watch (a signed-out note offering Sign in, on the Mac and the phone): the person's own sign-in changing reads
    /// the list at once, even just after another read went, and even while a read waits out the floor, so the sign-in's sheet closes
    /// with no wait.
    @Test func thePersonsSignInChangingReadsTheListAtOnceForAThreadsWatch() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        _ = bench.store.watchCompanyAgents()
        try await bench.asked("GET /v1/company/agents").answer(try Wire.answer("company-agents", seq: 1))
        await bench.until { bench.store.companyAgents?.list != nil }
        stream.write(try Wire.frame("agent-auth-changed", in: "wire-next", id: 2) { $0["object"] = ["harness": "codex", "signed_in": true] })
        try await bench.asked("GET /v1/company/agents").answer(try Wire.answer("company-agents", seq: 2))
        stream.write(try changed("routine", at: 3))
        await floorWaited(bench)
        stream.write(try Wire.frame("agent-auth-changed", in: "wire-next", id: 4) { $0["object"] = ["harness": "codex", "signed_in": false] })
        _ = try await bench.asked("GET /v1/company/agents")
    }

    /// A recorded `foundations.changed` of `kind` at `event`.
    private func changed(_ kind: String, at event: Int) throws -> [UInt8] {
        try Wire.frame("foundations-changed", id: event) { $0["object"] = ["kind": kind, "id": "f\(event)"] }
    }

    /// While the list shows, an event that says the agents or the company's routines changed reads it again, the list shown as it
    /// was meanwhile: one read at a time, a burst heard during it asking one more after it, never one an event; none while it is
    /// not shown.
    @Test func anEventThatSaysTheAgentsChangedReadsTheShownListAgainOnceABurst() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        stream.write(try changed("agent", at: 10))
        await bench.until { bench.store.cursor == Cursor(10) }
        bench.store.readCompanyAgents()
        try await bench.asked("GET /v1/company/agents").answer(try Wire.answer("company-agents", seq: 10))
        await bench.until { bench.store.companyAgents != .reading }
        #expect(bench.desk.asked.count == 0, "not shown, the list is not read")
        bench.clock.advance(by: SessionStore.agentsFloor)
        stream.write(try changed("agent", at: 11))
        stream.write(try changed("routine", at: 12))
        stream.write(try changed("agent", at: 13))
        stream.write(try changed("skill", at: 14))
        await bench.until { bench.store.cursor == Cursor(14) }
        let again = try await bench.asked("GET /v1/company/agents")
        #expect(bench.store.companyAgents?.list?.companyAgents?.map(\.name) == ["Chief of Staff"], "shown as it was while read again")
        #expect(bench.desk.asked.count == 0, "one read at a time")
        again.answer(try Wire.answer("company-agents", seq: 13) { $0["company_agents"] = nil })
        await bench.until { bench.store.companyAgents?.list?.companyAgents == nil }
        await floorWaited(bench)
        bench.clock.advance(by: SessionStore.agentsFloor)
        let last = try await bench.asked("GET /v1/company/agents")
        #expect(bench.store.companyAgents?.list?.companyAgents == nil)
        last.answer(try Wire.answer("company-agents", seq: 14))
        await bench.until { bench.store.companyAgents?.list?.companyAgents != nil }
        await bench.until { bench.store.running == 1 }
        #expect(bench.desk.asked.count == 0, "the burst asked one more read, no more")
        bench.store.closeCompanyAgents()
        bench.clock.advance(by: SessionStore.agentsFloor)
        stream.write(try changed("agent", at: 15))
        await bench.until { bench.store.cursor == Cursor(15) }
        #expect(bench.desk.asked.count == 0)
    }

    /// The person's sign-in of a harness came or went (`agent_auth.changed`, WIRE.md 4u, K2b): the list shown is read again, so a row
    /// that said Signed out loses it once the server says so, and the event's own `channel_id: ""` moves no channel.
    @Test func thePersonsSignInChangingReadsTheShownListAgain() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        bench.store.readCompanyAgents()
        try await bench.asked("GET /v1/company/agents").answer(try Wire.answer("company-agents-signed-in", in: "wire-next", seq: 1))
        await bench.until { bench.store.companyAgents != .reading }
        #expect(bench.store.companyAgents?.list?.agents.first { $0.harness == "antigravity" }?.signedIn == false)
        bench.clock.advance(by: SessionStore.agentsFloor)
        stream.write(try Wire.frame("agent-auth-changed", in: "wire-next", id: 11) { $0["object"] = ["harness": "antigravity", "signed_in": true, "auth_source": "subscription"] })
        try await bench.asked("GET /v1/company/agents").answer(try Wire.answer("company-agents-signed-in", in: "wire-next", seq: 11) { body in
            body["agents"] = (body["agents"] as? [[String: Any]] ?? []).map { agent in
                var agent = agent
                if agent["harness"] as? String == "antigravity" { (agent["signed_in"], agent["auth_source"]) = (true, "subscription") }
                return agent
            }
        })
        await bench.until { bench.store.companyAgents?.list?.agents.first { $0.harness == "antigravity" }?.signedIn == true }
        bench.clock.advance(by: SessionStore.agentsFloor)
        stream.write(try Wire.frame("agent-auth-changed-signed-out", in: "wire-next", id: 12))
        _ = try await bench.asked("GET /v1/company/agents")
        #expect(bench.store.cursor == Cursor(12))
    }

    /// A thread screen's watch holds the list past People and agents going, and the list goes once the last holder lets go; two
    /// holders read it once.
    @Test func aThreadsWatchHoldsTheListUntilTheLastHolderLetsGo() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        let token = bench.store.watchCompanyAgents()
        try await bench.asked("GET /v1/company/agents").answer(try Wire.answer("company-agents", seq: 1))
        await bench.until { bench.store.companyAgents?.list != nil }
        bench.store.readCompanyAgents()
        await bench.until { bench.store.running == 1 }
        #expect(bench.desk.asked.count == 0, "held already: not read twice")
        bench.store.closeCompanyAgents()
        #expect(bench.store.companyAgents?.list != nil, "the thread still shows it")
        bench.store.unwatchCompanyAgents(token)
        #expect(bench.store.companyAgents == nil)
    }

    /// A read again that fails keeps the list shown.
    @Test func aReadAgainThatFailsKeepsTheListShown() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        bench.store.readCompanyAgents()
        try await bench.asked("GET /v1/company/agents").answer(try Wire.answer("company-agents", seq: 1))
        await bench.until { bench.store.companyAgents != .reading }
        bench.clock.advance(by: SessionStore.agentsFloor)
        stream.write(try changed("agent", at: 11))
        try await bench.asked("GET /v1/company/agents").reply(.failure(.unreachable("gone")))
        await bench.until { bench.store.running == 1 }
        #expect(bench.store.companyAgents?.list?.agents.map(\.id) == ["claude-code", "codex"])
    }

    @Test func anAnswerAfterItClosedIsNotHeld() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        bench.store.readCompanyAgents()
        let read = try await bench.asked("GET /v1/company/agents")
        bench.store.closeCompanyAgents()
        read.answer(try Wire.answer("company-agents", seq: 1))
        await bench.until { bench.store.running == 1 }
        #expect(bench.store.companyAgents == nil)
    }
}
