import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailSession
import Testing

/// The Agents page: the agents' list and the company's routines read as it shows and again as the stream says they changed, let go
/// as it goes; one agent's runs read with as many as its page asks; a pause, a resume or a run under way until the agents' list read
/// after its answer lands, a refusal said in the server's words; an admin's hold of every agent placed as the server answers it.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SessionAgentsPageTests {
    private let deal = "00000000-0000-7000-8000-000000000130"
    private let agentsLine = "GET /v1/company/agents", routinesLine = "GET /v1/routines"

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
        #expect(bench.store.routines == nil && bench.store.companyAgents == nil)
    }

    @Test func aRoutineChangingReadsTheAgentsAndRoutinesAgain() async throws {
        let (bench, stream) = try await shown()
        stream.write(try Wire.frame("foundations-changed", id: 5) { $0["object"] = ["kind": "routine", "id": "r"] })
        let again = try await bench.asked(together: [agentsLine, routinesLine])
        again[routinesLine]?.answer(try Wire.answer("routines-with-triggers-and-spend", seq: 5) { $0["routines"] = [[String: Any]]() })
        await bench.until { bench.store.routines?.value?.isEmpty == true }
        again[agentsLine]?.answer(try Wire.answer("company-agents-harness-auth", seq: 5))
    }

    @Test func theRunsOfOneAgentAreReadWithAsManyAsAskedAndMoreReadsThemAgain() async throws {
        let (bench, _) = try await shown()
        bench.store.showRuns(of: deal, limit: 20)
        let first = try await bench.asked("GET /v1/routines/\(deal)/runs?limit=20")
        first.answer(try Wire.answer("routine-runs-quiet", seq: 0))
        await bench.until { bench.store.routineRuns?.read.value != nil }
        #expect(bench.store.routineRuns?.read.value?.map(\.status) == [.known(.skippedPrecheck), .known(.noop)])
        bench.store.showRuns(of: deal, limit: 40)
        #expect(bench.store.routineRuns?.read.value?.count == 2, "the runs held stay shown while more are read")
        _ = try await bench.asked("GET /v1/routines/\(deal)/runs?limit=40")
        bench.store.hideRuns(of: deal)
        #expect(bench.store.routineRuns == nil)
    }

    @Test func aPauseIsUnderWayUntilTheAgentsReadAfterItsAnswerLands() async throws {
        let (bench, _) = try await shown()
        bench.store.pause(agent: deal)
        let pause = try await bench.asked("PUT /v1/routines/\(deal)")
        #expect(try JSONSerialization.jsonObject(with: pause.request.body ?? Data()) as? [String: Bool] == ["enabled": false])
        #expect(bench.store.outcome(ofAgent: deal)?.outcome == .underWay)
        // Its answer, the routine, is not read: only that it was taken.
        pause.answer(HTTPResponse(status: 200, headers: ["seq": "6"], body: Data(#"{"schema_version":1}"#.utf8)))
        let read = try await bench.asked(agentsLine)
        #expect(bench.store.outcome(ofAgent: deal)?.outcome == .underWay, "answered, it waits for what the list says")
        read.answer(try Wire.answer("company-agents-harness-auth", seq: 6))
        await bench.until { bench.store.outcome(ofAgent: deal) == nil }
    }

    @Test func aRefusedRunIsSaidInTheServersWordsUntilLetGo() async throws {
        let (bench, _) = try await shown()
        bench.store.runNow(agent: deal)
        try await bench.asked("POST /v1/routines/\(deal):run").answer(try Wire.answer("refusal-template-not-admin", seq: 0) { body in
            body["error"] = ["code": "conflict", "field_errors": [String](), "message": "Routine already has an active run."]
        })
        await bench.until { bench.store.outcome(ofAgent: deal)?.outcome != .underWay }
        #expect(bench.store.outcome(ofAgent: deal)?.kind == .run)
        #expect(bench.store.outcome(ofAgent: deal)?.outcome == .refused("Routine already has an active run."))
        bench.store.letGoAgentWrite(deal)
        #expect(bench.store.outcome(ofAgent: deal) == nil)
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
}
