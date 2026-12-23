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
