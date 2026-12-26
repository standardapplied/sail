import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailSession
import Testing

/// The company's computers, skills and integrations as Configure's pages hold them: each kind read once as a page first shows it,
/// read again as the stream says it changed (no closer than the floor) only while a page shows it, kept for the next page after the
/// last goes; a failure said only where nothing of it is held; Try again reading every kind shown once.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SessionFoundationsTests {
    private let runnersLine = "GET /v1/runners", skillsLine = "GET /v1/skills", integrationsLine = "GET /v1/integrations"

    private func count(_ bench: Bench, _ line: String) -> Int {
        bench.desk.requests.withLock { $0.filter { $0 == line }.count }
    }

    /// The store launched and Configure shown with every kind read: the bench, the stream and the page's token.
    private func shown() async throws -> (Bench, StreamDesk.Opened, Int?) {
        let bench = Bench()
        let stream = try await bench.launch()
        let token = bench.store.showFoundations(Set(Foundation.allCases))
        #expect(bench.store.foundations.runners == .reading && bench.store.foundations.skills == .reading)
        let reads = try await bench.asked(together: [runnersLine, skillsLine, integrationsLine])
        reads[runnersLine]?.answer(try Wire.answer("runners", seq: 1))
        reads[skillsLine]?.answer(try Wire.answer("skills", seq: 1))
        reads[integrationsLine]?.answer(try Wire.answer("integrations", seq: 1))
        await bench.until {
            bench.store.foundations.runners?.value != nil && bench.store.foundations.skills?.value != nil && bench.store.foundations.integrations?.value != nil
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
        #expect(await floorsWaited(bench, 2), "each kind waits out the floor")
        #expect(bench.desk.asked.count == 0, "nothing is read before the floor")
        bench.clock.advance(by: SessionStore.agentsFloor)
        let reads = try await bench.asked(together: [runnersLine, skillsLine])
        reads[runnersLine]?.answer(try Wire.answer("runners-empty", seq: 30))
        reads[skillsLine]?.answer(try Wire.answer("skills", seq: 30))
        await bench.until { bench.store.foundations.runners?.value?.isEmpty == true && bench.store.running == 1 }
        #expect(count(bench, skillsLine) == 2 && count(bench, integrationsLine) == 1, "five events of skills, one read; integrations untold")
        bench.store.hideFoundations(token)
        stream.write(try Wire.frame("runner-changed", id: 40))
        await bench.until { bench.store.cursor == Cursor(40) }
        bench.clock.advance(by: SessionStore.agentsFloor)
        await bench.until { bench.store.running == 1 }
        #expect(count(bench, runnersLine) == 2, "gone, nothing is read for it")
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
        bench.store.hideFoundations(bench.store.showFoundations([.integrations]))
        stream.writer.finish()
        await bench.until { bench.store.connection == .reconnecting }
        bench.store.reconnectNow()
        try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 9))
        bench.clock.advance(by: SessionStore.agentsFloor)
        let again = try await bench.asked(together: [runnersLine, skillsLine, integrationsLine])
        #expect(bench.store.foundations.runners?.value?.count == 2, "shown meanwhile as it was")
        again[runnersLine]?.answer(try Wire.answer("runners-empty", seq: 9))
        await bench.until { bench.store.foundations.runners?.value?.isEmpty == true }
        bench.store.hideFoundations(token)
    }

    @Test func anAnswerLandingAfterItsLastPageWentIsNotHeld() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        let token = bench.store.showFoundations([.integrations])
        let read = try await bench.asked(integrationsLine)
        bench.store.hideFoundations(token)
        read.answer(try Wire.answer("integrations", seq: 1))
        await bench.until { bench.store.running == 1 }
        #expect(bench.store.foundations.integrations == .reading)
    }
}
