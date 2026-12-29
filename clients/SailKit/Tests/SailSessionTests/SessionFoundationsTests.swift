import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailSession
import Testing

/// The company's machines, skills (and the person's own) and connectors as Configure's pages hold them: each kind read once as a page first shows it,
/// read again as the stream says it changed (no closer than the floor) only while a page shows it, kept for the next page after the
/// last goes; a failure said only where nothing of it is held; Try again reading every kind shown once.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SessionFoundationsTests {
    private let runnersLine = "GET /v1/runners", skillsLine = "GET /v1/skills"
    private let mineLine = "GET /v1/me/skills", connectorsLine = "GET /v1/connectors", myConnectorsLine = "GET /v1/me/connectors"

    private func count(_ bench: Bench, _ line: String) -> Int {
        bench.desk.requests.withLock { $0.filter { $0 == line }.count }
    }

    /// The store launched and Configure shown with every kind read: the bench, the stream and the page's token.
    private func shown() async throws -> (Bench, StreamDesk.Opened, Int?) {
        let bench = Bench()
        let stream = try await bench.launch()
        let token = bench.store.showFoundations(Set(Foundation.allCases))
        #expect(bench.store.foundations.runners == .reading && bench.store.foundations.skills == .reading)
        let reads = try await bench.asked(together: [runnersLine, skillsLine, mineLine, connectorsLine, myConnectorsLine])
        reads[runnersLine]?.answer(try Wire.answer("runners", seq: 1))
        reads[skillsLine]?.answer(try Wire.answer("skills", seq: 1))
        reads[mineLine]?.answer(try Wire.answer("me-skills", seq: 1))
        reads[connectorsLine]?.answer(try Wire.answer("connectors-list", seq: 1))
        reads[myConnectorsLine]?.answer(try Wire.answer("me-connectors", seq: 1))
        await bench.until {
            let held = bench.store.foundations
            let connectors = held.connectors?.value != nil && held.personalConnectors?.value != nil
            return held.runners?.value != nil && held.skills?.value != nil && held.personalSkills?.value != nil && connectors
        }
        return (bench, stream, token)
    }

    /// Waits until `count` reads wait out the floor.
    private func floorsWaited(_ bench: Bench, _ count: Int) async -> Bool {
        var seen = 0
        while seen < count, let length = await bench.clock.sleeps.next() {
            if length == SessionStore.agentsFloor { seen += 1 }
        }
        return seen == count
    }

    @Test func eachKindIsReadOnceAsAPageShowsItAndKeptAfterTheLastGoes() async throws {
        let (bench, _, configure) = try await shown()
        #expect(bench.store.foundations.runners?.value?.map(\.name) == ["cloud-eu-1", "ada-macbook"])
        #expect(bench.store.foundations.skills?.value?.map(\.name) == ["Release Notes"])
        #expect(bench.store.foundations.personalSkills?.value?.map(\.name) == ["PR Checklist"], "the person's own, beside the company's")
        #expect(bench.store.foundations.connectors?.value?.map(\.name) == ["Ops Linear", "Company Stripe"])
        #expect(bench.store.foundations.personalConnectors?.value?.map(\.name) == ["Bob GitHub"], "the person's own, beside the company's")
        let skills = bench.store.showFoundations([.skills])
        bench.store.hideFoundations(configure)
        bench.store.hideFoundations(configure)
        await bench.until { bench.store.running == 1 }
        #expect(bench.desk.asked.count == 0, "a kind another page shows is read nothing twice")
        bench.store.hideFoundations(skills)
        #expect(bench.store.foundations.skills?.value?.count == 1, "what was read is kept for the next page")
        let again = bench.store.showFoundations([.skills])
        #expect(bench.store.foundations.skills?.value?.count == 1, "a page shown again paints what is held at once")
        #expect(await floorsWaited(bench, 1), "and reads it again behind it, no closer than the floor")
        bench.clock.advance(by: SessionStore.agentsFloor)
        try await bench.asked(skillsLine).answer(try Wire.answer("skills-empty", seq: 2))
        await bench.until { bench.store.foundations.skills?.value?.isEmpty == true }
        bench.store.hideFoundations(again)
    }

    @Test func aPageShownBeforeTheStoreAsksHoldsNothing() async throws {
        let bench = Bench()
        #expect(bench.store.showFoundations([.runners]) == nil)
        #expect(bench.store.foundations == Foundations())
    }

    @Test func anEventReadsItsKindAgainAfterTheFloorOnlyWhileShown() async throws {
        let (bench, stream, token) = try await shown()
        stream.write(try Wire.frame("runner-changed", id: 20))
        for event in 0 ..< 5 { stream.write(try Wire.frame("foundations-changed", id: 21 + event)) }
        await bench.until { bench.store.cursor == Cursor(25) }
        #expect(await floorsWaited(bench, 3), "each kind waits out the floor")
        #expect(bench.desk.asked.count == 0, "nothing is read before the floor")
        bench.clock.advance(by: SessionStore.agentsFloor)
        let reads = try await bench.asked(together: [runnersLine, skillsLine, mineLine])
        reads[runnersLine]?.answer(try Wire.answer("runners-empty", seq: 30))
        reads[skillsLine]?.answer(try Wire.answer("skills", seq: 30))
        reads[mineLine]?.answer(try Wire.answer("me-skills-empty", seq: 30))
        await bench.until { bench.store.foundations.runners?.value?.isEmpty == true && bench.store.running == 1 }
        #expect(count(bench, skillsLine) == 2 && count(bench, mineLine) == 2, "five events of a skill, whose the event does not say: one read of each")
        #expect(count(bench, connectorsLine) == 1, "connectors untold")
        bench.store.hideFoundations(token)
        stream.write(try Wire.frame("runner-changed", id: 40))
        await bench.until { bench.store.cursor == Cursor(40) }
        bench.clock.advance(by: SessionStore.agentsFloor)
        await bench.until { bench.store.running == 1 }
        #expect(count(bench, runnersLine) == 2, "gone, nothing is read for it")
    }

    /// A pull reads every kind shown again and returns once none is being read: as each lands, as one fails (what is held kept), and
    /// as the page goes with its read unanswered. With no page showing it asks nothing.
    @Test func aPullEndsOnceNoKindShownIsBeingRead() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        await bench.store.refreshFoundations()
        #expect(bench.desk.asked.count == 0, "no page shows any: nothing asked, nothing waited for")
        let token = bench.store.showFoundations([.runners])
        try await bench.asked(runnersLine).answer(try Wire.answer("runners", seq: 1))
        await bench.until { bench.store.foundations.runners?.value != nil && bench.store.running == 1 }
        bench.clock.advance(by: SessionStore.agentsFloor)
        let landing = Task { await bench.store.refreshFoundations() }
        try await bench.asked(runnersLine).answer(try Wire.answer("runners-empty", seq: 2))
        await landing.value
        #expect(bench.store.foundations.runners?.value?.isEmpty == true)
        bench.clock.advance(by: SessionStore.agentsFloor)
        let failing = Task { await bench.store.refreshFoundations() }
        try await bench.asked(runnersLine).answer(try Wire.answer("refusal-template-not-admin", seq: 0))
        await failing.value
        #expect(bench.store.foundations.runners?.value?.isEmpty == true, "a list held stays as it was read")
        bench.clock.advance(by: SessionStore.agentsFloor)
        let left = Task { await bench.store.refreshFoundations() }
        let unanswered = try await bench.asked(runnersLine)
        bench.store.hideFoundations(token)
        await left.value
        unanswered.answer(try Wire.answer("runners", seq: 3))
        #expect(bench.store.pulls.isEmpty && count(bench, runnersLine) == 4)
    }

    @Test func aFailureIsSaidOnlyWhereNothingIsHeldAndTryAgainReadsItOnce() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        let token = bench.store.showFoundations([.runners, .skills])
        let first = try await bench.asked(together: [runnersLine, skillsLine])
        first[runnersLine]?.answer(try Wire.answer("runners", seq: 1))
        first[skillsLine]?.answer(try Wire.answer("refusal-template-not-admin", seq: 0))
        await bench.until { bench.store.foundations.skills?.failure != nil && bench.store.foundations.runners?.value != nil }
        bench.clock.advance(by: SessionStore.agentsFloor)
        bench.store.readFoundationsAgain()
        bench.store.readFoundationsAgain()
        #expect(bench.store.foundations.skills == .reading, "one that failed is said read again")
        let again = try await bench.asked(together: [runnersLine, skillsLine])
        again[runnersLine]?.answer(try Wire.answer("refusal-template-not-admin", seq: 0))
        again[skillsLine]?.answer(try Wire.answer("skills", seq: 2))
        await bench.until { bench.store.foundations.skills?.value != nil && bench.store.running == 1 }
        #expect(bench.store.foundations.runners?.value?.count == 2, "a list held stays as it was read")
        #expect(count(bench, runnersLine) == 2 && count(bench, skillsLine) == 2, "two asks, one read of each")
        bench.store.hideFoundations(token)
    }

    /// The stream back after a break may have missed a change: every kind shown is read again behind the person's read, kept shown.
    @Test func afterABreakEveryKindShownIsReadAgain() async throws {
        let (bench, stream, token) = try await shown()
        bench.store.hideFoundations(bench.store.showFoundations([.connectors]))
        stream.writer.finish()
        await bench.until { bench.store.connection == .reconnecting }
        bench.store.reconnectNow()
        try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 9))
        bench.clock.advance(by: SessionStore.agentsFloor)
        let again = try await bench.asked(together: [runnersLine, skillsLine, mineLine, connectorsLine, myConnectorsLine])
        #expect(bench.store.foundations.runners?.value?.count == 2, "shown meanwhile as it was")
        again[runnersLine]?.answer(try Wire.answer("runners-empty", seq: 9))
        await bench.until { bench.store.foundations.runners?.value?.isEmpty == true }
        bench.store.hideFoundations(token)
    }

    /// W1: a connector's `foundations.changed` reads the connectors again (it does not say whose, so the person's own too), and
    /// nothing else, while a page shows them.
    @Test func aConnectorChangedReadsTheConnectorsAgain() async throws {
        let (bench, stream, token) = try await shown()
        stream.write(try Wire.frame("foundations-changed-connector", id: 50))
        await bench.until { bench.store.cursor == Cursor(50) }
        #expect(await floorsWaited(bench, 2))
        bench.clock.advance(by: SessionStore.agentsFloor)
        let reads = try await bench.asked(together: [connectorsLine, myConnectorsLine])
        reads[connectorsLine]?.answer(try Wire.answer("connectors-list", seq: 51) { $0["connectors"] = [] })
        reads[myConnectorsLine]?.answer(try Wire.answer("me-connectors", seq: 51))
        await bench.until { bench.store.foundations.connectors?.value?.isEmpty == true && bench.store.running == 1 }
        #expect(count(bench, connectorsLine) == 2 && count(bench, myConnectorsLine) == 2 && count(bench, skillsLine) == 1 && count(bench, runnersLine) == 1)
        bench.store.hideFoundations(token)
    }

    /// A legacy integration's `foundations.changed` reads nothing: it is a kind neither app knows (Connectors replaced it), so every
    /// kind shown stays as it was read.
    @Test func anIntegrationChangedReadsNothing() async throws {
        let (bench, stream, token) = try await shown()
        stream.write(try Wire.frame("foundations-changed-connector", id: 50) { (data: inout [String: Any]) in data["object"] = ["id": "00000000-0000-7000-8000-000000000163", "kind": "integration"] })
        stream.write(try Wire.frame("foundations-changed-connector", id: 51))
        await bench.until { bench.store.cursor == Cursor(51) }
        #expect(await floorsWaited(bench, 2), "the connector's change alone waits out the floor, for both lists of connectors")
        bench.clock.advance(by: SessionStore.agentsFloor)
        let reads = try await bench.asked(together: [connectorsLine, myConnectorsLine])
        reads[connectorsLine]?.answer(try Wire.answer("connectors-list", seq: 52))
        reads[myConnectorsLine]?.answer(try Wire.answer("me-connectors", seq: 52))
        await bench.until { bench.store.running == 1 }
        #expect(bench.desk.requests.withLock { $0.filter { $0.hasSuffix("integrations") } }.isEmpty, "no app reads /v1/integrations")
        #expect(count(bench, connectorsLine) == 2 && count(bench, skillsLine) == 1 && count(bench, runnersLine) == 1 && count(bench, mineLine) == 1)
        bench.store.hideFoundations(token)
    }

    @Test func anAnswerLandingAfterItsLastPageWentIsNotHeld() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        let token = bench.store.showFoundations([.connectors])
        let read = try await bench.asked(connectorsLine)
        bench.store.hideFoundations(token)
        read.answer(try Wire.answer("connectors-list", seq: 1))
        await bench.until { bench.store.running == 1 }
        #expect(bench.store.foundations.connectors == .reading)
    }
}
