import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailSession
import Synchronization
import Testing

/// The Agents page: the agents' list and the company's routines read as it shows, under its own hold, and again as the stream says
/// they changed, no closer than the floor, let go as it goes; each agent page's runs held apart, read again only for an event of
/// their own routine; a pause, a resume or a run under way until the agents' list read after its answer lands, a refusal said in the
/// server's words until it no longer holds; an admin's hold of every agent placed as the server answers it.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SessionAgentsPageTests {
    private let deal = "00000000-0000-7000-8000-000000000130", chief = "00000000-0000-7000-8000-000000000128"
    private let agentsLine = "GET /v1/company/agents", routinesLine = "GET /v1/routines"
    /// How many times `line` was asked so far.
    private func count(_ bench: Bench, _ line: String) -> Int {
        bench.desk.requests.withLock { $0.filter { $0 == line }.count }
    }

    private func runsLine(_ routine: String, _ limit: Int = 20) -> String {
        "GET /v1/routines/\(routine)/runs?limit=\(limit)"
    }

    /// The store launched, the Agents page shown and its reads answered: the bench, the stream, and the page's token.
    private func page() async throws -> (Bench, StreamDesk.Opened, Int?) {
        let bench = Bench()
        let stream = try await bench.launch()
        let token = bench.store.showAgents()
        let reads = try await bench.asked(together: [agentsLine, routinesLine])
        reads[agentsLine]?.answer(try Wire.answer("company-agents-harness-auth", seq: 1))
        reads[routinesLine]?.answer(try Wire.answer("routines-with-triggers-and-spend", seq: 1))
        await bench.until { bench.store.companyAgents?.list != nil && bench.store.routines?.value != nil }
        return (bench, stream, token)
    }

    private func shown() async throws -> (Bench, StreamDesk.Opened) {
        let (bench, stream, _) = try await page()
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
        let (bench, _, first) = try await page()
        #expect(bench.store.routines?.value?.first?.triggers?.count == 2)
        #expect(bench.store.routines?.value?.first?.dailySpentCents == 342)
        let second = bench.store.showAgents()
        await bench.until { bench.store.running == 1 }
        #expect(bench.desk.asked.count == 0, "a second page reads nothing twice")
        bench.store.hideAgents(first)
        bench.store.hideAgents(first)
        #expect(bench.store.routines != nil, "held while the other page shows; a token given back twice gives back nothing more")
        bench.store.hideAgents(second)
        #expect(bench.store.routines == nil && bench.store.companyAgents == nil && bench.store.agentHolders.isEmpty)
    }

    /// A page shown before the store asks holds nothing and is given no token, so its going gives back nothing of a page shown since.
    @Test func aPageShownBeforeTheStoreAsksGivesBackNothingOfAnothersHold() async throws {
        let bench = Bench()
        let early = bench.store.showAgents()
        let earlyRuns = bench.store.showRuns(of: deal, limit: 20)
        #expect(early == nil && earlyRuns == nil)
        _ = try await bench.launch()
        let later = bench.store.showAgents()
        _ = try await bench.asked(together: [agentsLine, routinesLine])
        let laterRuns = bench.store.showRuns(of: deal, limit: 20)
        _ = try await bench.asked(runsLine(deal))
        bench.store.hideAgents(early)
        bench.store.hideRuns(of: deal, token: earlyRuns)
        #expect(bench.store.routines != nil && !bench.store.agentHolders.isEmpty && bench.store.routineRuns[deal] != nil)
        bench.store.hideRuns(of: deal, token: laterRuns)
        bench.store.hideAgents(later)
        #expect(bench.store.routines == nil && bench.store.agentHolders.isEmpty && bench.store.routineRuns.isEmpty)
    }

    /// Try again, a pull or the stream back after a break reads through the page's own hold, once: left, the page holds nothing and
    /// an event reads nothing.
    @Test func aRefreshReadsOnceThroughThePagesHoldAndLeavesNoHoldBehind() async throws {
        let (bench, stream, token) = try await page()
        bench.clock.advance(by: SessionStore.agentsFloor)
        bench.store.readAgentsAgain()
        bench.store.readAgentsAgain()
        let again = try await bench.asked(together: [agentsLine, routinesLine])
        again[agentsLine]?.answer(try Wire.answer("company-agents-harness-auth", seq: 2))
        again[routinesLine]?.answer(try Wire.answer("routines-with-triggers-and-spend", seq: 2))
        await bench.until { bench.store.running == 1 }
        #expect(count(bench, agentsLine) == 2 && count(bench, routinesLine) == 2, "two asks, one read of each")
        bench.store.hideAgents(token)
        #expect(bench.store.agentHolders.isEmpty && bench.store.companyAgents == nil)
        stream.write(try changed(deal, at: 9))
        stream.write(try Wire.frame("agent-auth-changed", in: "wire-next", id: 10) { $0["object"] = ["harness": "codex", "signed_in": true] })
        await bench.until { bench.store.cursor == Cursor(10) }
        bench.clock.advance(by: SessionStore.agentsFloor)
        await bench.until { bench.store.running == 1 }
        #expect(count(bench, agentsLine) == 2 && bench.desk.asked.count == 0, "gone, nothing is read for it")
    }

    /// A pull waits for the agents' read that goes after it, through the page's own hold, and leaves none behind.
    @Test func aPullEndsWhenItsReadLandsAndLeavesNoHold() async throws {
        let (bench, _, token) = try await page()
        let pull = Task { await bench.store.refreshAgents() }
        #expect(await floorsWaited(bench, 2), "a pull is bounded by the floor")
        bench.clock.advance(by: SessionStore.agentsFloor)
        let again = try await bench.asked(together: [agentsLine, routinesLine])
        again[routinesLine]?.answer(try Wire.answer("routines-with-triggers-and-spend", seq: 3))
        again[agentsLine]?.answer(try Wire.answer("company-agents-harness-auth", seq: 3))
        await pull.value
        bench.store.hideAgents(token)
        #expect(bench.store.agentHolders.isEmpty && bench.store.companyAgents == nil)
        let late = Task { await bench.store.refreshAgents() }
        await late.value
        #expect(bench.desk.asked.count == 0, "a pull with no page reads nothing and waits for nothing")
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
        bench.clock.advance(by: SessionStore.agentsFloor)
        await bench.until { bench.store.running == 1 }
        #expect(count(bench, agentsLine) == 2 && count(bench, routinesLine) == 2 && count(bench, runsLine(deal)) == 1, "ten events, one read of each list past a further floor, none of the runs")
        stream.write(try changed(deal, at: 40))
        _ = try await bench.asked(together: [agentsLine, routinesLine, runsLine(deal)])
    }

    /// Each agent page holds its own runs: one opened over another and gone leaves the one under it its runs.
    @Test func anAgentPageOverAnotherLeavesItsRunsAndARunHeardMidReadIsReadAgain() async throws {
        let (bench, stream) = try await shown()
        bench.store.showRuns(of: deal, limit: 20)
        try await runs(bench, deal)
        let chiefs = bench.store.showRuns(of: chief, limit: 20)
        let chiefRead = try await bench.asked(runsLine(chief))
        stream.write(try changed(chief, at: 30))
        await bench.until { bench.store.cursor == Cursor(30) }
        chiefRead.answer(try Wire.answer("routine-runs-quiet", seq: 0))
        #expect(await floorsWaited(bench, 3), "heard while on its way: read again after the floor")
        bench.store.hideRuns(of: chief, token: chiefs)
        #expect(bench.store.routineRuns[deal]?.read.value?.count == 2, "the page under it keeps its runs")
        #expect(bench.store.routineRuns[chief] == nil)
        let again = bench.store.showRuns(of: deal, limit: 20)
        bench.store.hideRuns(of: deal, token: again)
        #expect(bench.store.routineRuns[deal] != nil, "held by the page still there")
    }

    /// An agent's page gone and shown again while its runs' read is on its way: the late answer is not taken for the new holding's, which
    /// reads its own.
    @Test func aRunsReadOfAPageGoneIsNotTakenForThePageShownAgain() async throws {
        let (bench, _) = try await shown()
        let first = bench.store.showRuns(of: deal, limit: 20)
        let late = try await bench.asked(runsLine(deal))
        bench.store.hideRuns(of: deal, token: first)
        bench.store.showRuns(of: deal, limit: 20)
        let own = try await bench.asked(runsLine(deal))
        own.answer(try Wire.answer("routine-runs-quiet", seq: 0) { $0["runs"] = [[String: Any]]() })
        await bench.until { bench.store.routineRuns[deal]?.read == .read([]) }
        late.answer(try Wire.answer("routine-runs-quiet", seq: 0))
        await bench.until { bench.store.running == 1 }
        #expect(bench.store.routineRuns[deal]?.read == .read([]), "the gone page's answer is not this page's")
    }

    /// A write answered while an agents' read waits out the floor reads the list at once, overtaking that read, and is settled by it.
    @Test func aWriteAnsweredWhileAReadWaitsOutTheFloorReadsAtOnceAndIsSettled() async throws {
        let (bench, stream) = try await shown()
        bench.store.pause(agent: deal)
        let pause = try await bench.asked("PUT /v1/routines/\(deal)")
        stream.write(try changed(deal, at: 60))
        #expect(await floorsWaited(bench, 2), "the event's reads wait out the floor")
        pause.answer(HTTPResponse(status: 200, headers: ["seq": "61"], body: Data(#"{"schema_version":1}"#.utf8)))
        try await bench.asked(agentsLine).answer(try Wire.answer("company-agents-harness-auth", seq: 61))
        await bench.until { bench.store.outcome(ofAgent: deal) == nil }
        bench.clock.advance(by: SessionStore.agentsFloor)
        try await bench.asked(routinesLine).answer(try Wire.answer("routines-with-triggers-and-spend", seq: 61))
        await bench.until { bench.store.running == 1 }
        #expect(count(bench, agentsLine) == 2, "the read it overtook does not go as well")
    }

    /// Pause, then Resume at once: each answer reads the list at once and is settled by it, and nothing is left under way.
    @Test func aPauseThenAResumeAtOnceAreBothSettled() async throws {
        let (bench, _) = try await shown()
        bench.store.pause(agent: deal)
        try await bench.asked("PUT /v1/routines/\(deal)").answer(HTTPResponse(status: 200, headers: ["seq": "6"], body: Data(#"{"schema_version":1}"#.utf8)))
        try await bench.asked(agentsLine).answer(try Wire.answer("company-agents-harness-auth", seq: 6))
        await bench.until { bench.store.outcome(ofAgent: deal) == nil }
        bench.store.resume(agent: deal, in: "00000000-0000-7000-8000-000000000126")
        try await bench.asked("POST /v1/routines/\(deal):resume").answer(HTTPResponse(status: 200, headers: ["seq": "7"], body: Data(#"{"schema_version":1}"#.utf8)))
        try await bench.asked(agentsLine).answer(try Wire.answer("company-agents-harness-auth", seq: 7))
        await bench.until { bench.store.outcome(ofAgent: deal) == nil }
        bench.store.runNow(agent: deal)
        _ = try await bench.asked("POST /v1/routines/\(deal):run")
    }

    /// The person's own sign-in changing reads the list at once, whoever holds it: a read waiting out the floor is overtaken.
    @Test func aSignInChangeWhileAReadWaitsOutTheFloorReadsAtOnce() async throws {
        let (bench, stream) = try await shown()
        stream.write(try changed("other", at: 70))
        #expect(await floorsWaited(bench, 2), "the event's reads wait out the floor")
        stream.write(try Wire.frame("agent-auth-changed", in: "wire-next", id: 71) { $0["object"] = ["harness": "codex", "signed_in": true] })
        _ = try await bench.asked(agentsLine)
    }

    /// The person's own sign-in changing while a read is on its way asks one more, at once, not after the floor.
    @Test func aSignInChangeWhileAReadIsOnItsWayAsksOneMoreAtOnce() async throws {
        let (bench, stream) = try await shown()
        bench.clock.advance(by: SessionStore.agentsFloor)
        stream.write(try changed("other", at: 80))
        let first = try await bench.asked(together: [agentsLine, routinesLine])
        stream.write(try Wire.frame("agent-auth-changed", in: "wire-next", id: 81) { $0["object"] = ["harness": "codex", "signed_in": true] })
        await bench.until { bench.store.cursor == Cursor(81) }
        first[agentsLine]?.answer(try Wire.answer("company-agents-harness-auth", seq: 80))
        _ = try await bench.asked(agentsLine)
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
