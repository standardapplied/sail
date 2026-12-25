import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailSession
import Testing

/// The Agents page: the agents' list and the company's routines read as it shows, under its own hold, and again as the stream says
/// they changed, no closer than the floor, let go as it goes; each agent page's runs held apart, read again only for an event of
/// their own routine; a pause, a resume or a run under way until the agents' list read after its answer lands, a refusal said in the
/// server's words until it no longer holds; an admin's hold of every agent placed as the server answers it.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SessionAgentsPageTests {
    private let deal = "00000000-0000-7000-8000-000000000130", chief = "00000000-0000-7000-8000-000000000128"
    private let agentsLine = "GET /v1/company/agents", routinesLine = "GET /v1/routines"

    private func runsLine(_ routine: String, _ limit: Int = 20) -> String {
        "GET /v1/routines/\(routine)/runs?limit=\(limit)"
    }

    private func shown() async throws -> (Bench, StreamDesk.Opened) {
        let bench = Bench()
        let stream = try await bench.launch()
        bench.store.showAgents()
        let reads = try await bench.asked(together: [agentsLine, routinesLine])
        reads[agentsLine]?.answer(try Wire.answer("company-agents-harness-auth", seq: 1))
        reads[routinesLine]?.answer(try Wire.answer("routines-with-triggers-and-spend", seq: 1))
        await bench.until { bench.store.companyAgents?.list != nil && bench.store.routines?.value != nil }
        return (bench, stream)
    }

    private func changed(_ id: String, at event: Int) throws -> [UInt8] {
        try Wire.frame("foundations-changed", id: event) { $0["object"] = ["kind": "routine", "id": id] }
    }

    /// Waits until `count` reads wait out the floor (the stream's own waits sleep on the clock too).
    private func floorsWaited(_ bench: Bench, _ count: Int) async -> Bool {
        var seen = 0
        while seen < count, let length = await bench.clock.sleeps.next() {
            if length == SessionStore.agentsFloor { seen += 1 }
        }
        return seen == count
    }

    private func runs(_ bench: Bench, _ routine: String) async throws {
        try await bench.asked(runsLine(routine)).answer(try Wire.answer("routine-runs-quiet", seq: 0))
        await bench.until { bench.store.routineRuns[routine]?.read.value != nil }
    }

    @Test func theAgentsAndRoutinesAreReadAsThePageShowsAndLetGoAsItGoes() async throws {
        let (bench, _) = try await shown()
        #expect(bench.store.routines?.value?.first?.triggers?.count == 2)
        #expect(bench.store.routines?.value?.first?.dailySpentCents == 342)
        bench.store.showAgents()
        await bench.until { bench.store.running == 1 }
        #expect(bench.desk.asked.count == 0, "a second page reads nothing twice")
        bench.store.hideAgents()
        #expect(bench.store.routines != nil, "held while the other page shows")
        bench.store.hideAgents()
        #expect(bench.store.routines == nil && bench.store.companyAgents == nil && bench.store.agentHolders.isEmpty)
    }

    /// Try again, a pull or the stream back after a break reads through the page's own hold, once: left, the page holds nothing and
    /// an event reads nothing.
    @Test func aRefreshReadsOnceThroughThePagesHoldAndLeavesNoHoldBehind() async throws {
        let (bench, stream) = try await shown()
        bench.clock.advance(by: SessionStore.agentsFloor)
        bench.store.readAgentsAgain()
        let again = try await bench.asked(together: [agentsLine, routinesLine])
        await bench.until { bench.store.running == 3 }
        #expect(bench.desk.asked.count == 0, "one read of each")
        again[agentsLine]?.answer(try Wire.answer("company-agents-harness-auth", seq: 2))
        again[routinesLine]?.answer(try Wire.answer("routines-with-triggers-and-spend", seq: 2))
        await bench.until { bench.store.running == 1 }
        bench.store.hideAgents()
        #expect(bench.store.agentHolders.isEmpty && bench.store.companyAgents == nil)
        stream.write(try changed(deal, at: 9))
        stream.write(try Wire.frame("agent-auth-changed", in: "wire-next", id: 10) { $0["object"] = ["harness": "codex", "signed_in": true] })
        await bench.until { bench.store.cursor == Cursor(10) }
        await bench.until { bench.store.running == 1 }
        #expect(bench.desk.asked.count == 0, "gone, nothing is read for it")
    }

    /// Ten routines changing, none the agent's whose page shows: each list read once more after the floor, and no runs read.
    @Test func eventsOfOtherAgentsCostAReadAFloorAndNoRuns() async throws {
        let (bench, stream) = try await shown()
        bench.store.showRuns(of: deal, limit: 20)
        try await runs(bench, deal)
        for event in 0 ..< 10 { stream.write(try changed("other-\(event)", at: 20 + event)) }
        await bench.until { bench.store.cursor == Cursor(29) }
        #expect(await floorsWaited(bench, 2), "the lists wait out the floor")
        #expect(bench.desk.asked.count == 0, "nothing is read before the floor")
        bench.clock.advance(by: SessionStore.agentsFloor)
        let reads = try await bench.asked(together: [agentsLine, routinesLine])
        reads[agentsLine]?.answer(try Wire.answer("company-agents-harness-auth", seq: 29))
        reads[routinesLine]?.answer(try Wire.answer("routines-with-triggers-and-spend", seq: 29))
        await bench.until { bench.store.running == 1 }
        #expect(bench.desk.asked.count == 0, "ten events, one read of each list, none of the runs")
        stream.write(try changed(deal, at: 40))
        _ = try await bench.asked(runsLine(deal))
        #expect(await floorsWaited(bench, 2), "its own routine reads its runs again; the lists wait out the floor")
        bench.clock.advance(by: SessionStore.agentsFloor)
        _ = try await bench.asked(together: [agentsLine, routinesLine])
    }

    /// Each agent page holds its own runs: one opened over another and gone leaves the one under it its runs.
    @Test func anAgentPageOverAnotherLeavesItsRunsAndARunHeardMidReadIsReadAgain() async throws {
        let (bench, stream) = try await shown()
        bench.store.showRuns(of: deal, limit: 20)
        try await runs(bench, deal)
        bench.store.showRuns(of: chief, limit: 20)
        let chiefs = try await bench.asked(runsLine(chief))
        stream.write(try changed(chief, at: 30))
        await bench.until { bench.store.cursor == Cursor(30) }
        chiefs.answer(try Wire.answer("routine-runs-quiet", seq: 0))
        #expect(await floorsWaited(bench, 3), "heard while on its way: read again after the floor")
        bench.store.hideRuns(of: chief)
        #expect(bench.store.routineRuns[deal]?.read.value?.count == 2, "the page under it keeps its runs")
        #expect(bench.store.routineRuns[chief] == nil)
        bench.store.showRuns(of: deal, limit: 20)
        bench.store.hideRuns(of: deal)
        #expect(bench.store.routineRuns[deal] != nil, "held by the page still there")
    }

    @Test func morePagesOfRunsReadThemAgainKeepingThoseHeld() async throws {
        let (bench, _) = try await shown()
        bench.store.showRuns(of: deal, limit: 20)
        try await runs(bench, deal)
        #expect(bench.store.routineRuns[deal]?.read.value?.map(\.status) == [.known(.skippedPrecheck), .known(.noop)])
        bench.clock.advance(by: SessionStore.agentsFloor)
        bench.store.askRuns(of: deal, limit: 40)
        #expect(bench.store.routineRuns[deal]?.read.value?.count == 2, "the runs held stay shown while more are read")
        _ = try await bench.asked(runsLine(deal, 40))
    }

    @Test func aPauseIsUnderWayUntilTheAgentsReadAfterItsAnswerLands() async throws {
        let (bench, _) = try await shown()
        bench.store.pause(agent: deal)
        let pause = try await bench.asked("PUT /v1/routines/\(deal)")
        #expect(try JSONSerialization.jsonObject(with: pause.request.body ?? Data()) as? [String: Bool] == ["enabled": false])
        #expect(bench.store.outcome(ofAgent: deal)?.outcome == .underWay)
        bench.clock.advance(by: SessionStore.agentsFloor)
        pause.answer(HTTPResponse(status: 200, headers: ["seq": "6"], body: Data(#"{"schema_version":1}"#.utf8)))
        let read = try await bench.asked(agentsLine)
        #expect(bench.store.outcome(ofAgent: deal)?.outcome == .underWay, "answered, it waits for what the list says")
        read.answer(try Wire.answer("company-agents-harness-auth", seq: 6))
        await bench.until { bench.store.outcome(ofAgent: deal) == nil }
    }

    /// A refusal is said until let go, or until the agents' list says the agent stands otherwise (the run it said was open ended).
    @Test func aRefusedRunIsSaidUntilLetGoOrUntilItNoLongerHolds() async throws {
        let (bench, stream) = try await shown()
        let busy = { (body: inout [String: Any]) in
            body["error"] = ["code": "conflict", "field_errors": [String](), "message": "Routine already has an active run."]
        }
        bench.store.runNow(agent: deal)
        try await bench.asked("POST /v1/routines/\(deal):run").answer(try Wire.answer("refusal-template-not-admin", seq: 0, busy))
        await bench.until { bench.store.outcome(ofAgent: deal)?.outcome != .underWay }
        #expect(bench.store.outcome(ofAgent: deal)?.kind == .run)
        #expect(bench.store.outcome(ofAgent: deal)?.outcome == .refused("Routine already has an active run."))
        bench.store.letGoAgentWrite(deal)
        #expect(bench.store.outcome(ofAgent: deal) == nil)

        bench.store.runNow(agent: deal)
        try await bench.asked("POST /v1/routines/\(deal):run").answer(try Wire.answer("refusal-template-not-admin", seq: 0, busy))
        await bench.until { bench.store.outcome(ofAgent: deal)?.outcome != .underWay }
        bench.clock.advance(by: SessionStore.agentsFloor)
        stream.write(try changed(deal, at: 50))
        let reads = try await bench.asked(together: [agentsLine, routinesLine])
        #expect(bench.store.outcome(ofAgent: deal) != nil, "said while the agent stands as it did")
        reads[routinesLine]?.answer(try Wire.answer("routines-with-triggers-and-spend", seq: 50))
        reads[agentsLine]?.answer(try Wire.answer("company-agents-harness-auth", seq: 50) { body in
            body["company_agents"] = (body["company_agents"] as? [[String: Any]] ?? []).map { agent in
                var agent = agent
                if agent["id"] as? String == "00000000-0000-7000-8000-000000000130" { agent["status"] = "working" }
                return agent
            }
        })
        await bench.until { bench.store.outcome(ofAgent: deal) == nil }
    }

    @Test func anAdminsReleaseOfEveryAgentIsPlacedAsTheServerAnswersIt() async throws {
        let (bench, _) = try await shown()
        bench.store.holdCompanyAgents(false)
        let release = try await bench.asked("PATCH /v1/server")
        #expect(try JSONSerialization.jsonObject(with: release.request.body ?? Data()) as? [String: Bool] == ["agents_paused": false])
        #expect(bench.store.companyHold == CompanyHold(paused: false))
        release.answer(try Wire.answer("server-paused-and-spend", seq: 7) { $0["agents_paused"] = nil })
        await bench.until { bench.store.companyHold == nil }
        #expect(bench.store.me?.server.agentsPaused == nil && bench.store.me?.server.dailySpentCents == 342)
    }

    @Test func aHoldThatDidNotTakeIsKeptUntilLetGo() async throws {
        let (bench, _) = try await shown()
        bench.store.holdCompanyAgents(true)
        try await bench.asked("PATCH /v1/server").reply(.failure(.unreachable("The server is out of reach.")))
        await bench.until { bench.store.companyHold?.failed != nil }
        #expect(bench.store.me?.server.agentsPaused == nil, "nothing the server did not confirm")
        bench.store.letGoCompanyHold()
        #expect(bench.store.companyHold == nil)
    }
}
