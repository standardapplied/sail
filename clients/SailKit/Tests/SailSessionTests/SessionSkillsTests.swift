import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailSession
import Testing

/// The company's skills a composer's `@` list offers (WIRE.md 4p, 4zg), held through the foundations while the list is open: read as
/// it first opens and kept after it closes, painted at once as it opens again, read again after a failure, and read again as the
/// stream says a skill changed only while a list holds them.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SessionSkillsTests {
    private let skillsLine = "GET /v1/skills"

    private func reads(_ bench: Bench) -> Int {
        bench.gets.filter { $0 == skillsLine }.count
    }

    /// Waits until a read waits out the floor, then lets the floor pass.
    private func floorPassed(_ bench: Bench) async {
        while let length = await bench.clock.sleeps.next(), length != SessionStore.agentsFloor {}
        bench.clock.advance(by: SessionStore.agentsFloor)
    }

    @Test func theSkillsAreReadOnceAndKeptForTheNextListThatOpens() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        let list = bench.store.showFoundations([.skills])
        #expect(bench.store.foundations.skills == .reading)
        try await bench.asked(skillsLine).answer(try Wire.answer("skills", seq: 1))
        await bench.until { bench.store.foundations.skills?.value != nil }
        let other = bench.store.showFoundations([.skills])
        await bench.until { bench.store.running == 1 }
        #expect(reads(bench) == 1, "a second list open at once reads nothing more")
        bench.store.hideFoundations(other)
        bench.store.hideFoundations(list)
        #expect(bench.store.foundations.skills?.value?.map(\.slug) == ["release-notes"], "kept after the list closes")
        let again = bench.store.showFoundations([.skills])
        #expect(bench.store.foundations.skills?.value?.map(\.slug) == ["release-notes"], "the next list paints them at once")
        bench.store.hideFoundations(again)
    }

    @Test func aFailedReadIsSaidAndReadAgainWhenAListOpensAgain() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        let list = bench.store.showFoundations([.skills])
        try await bench.asked(skillsLine).reply(.failure(.unreachable("gone")))
        await bench.until { bench.store.foundations.skills?.failure != nil }
        bench.store.hideFoundations(list)
        let again = bench.store.showFoundations([.skills])
        #expect(bench.store.foundations.skills == .reading)
        await floorPassed(bench)
        try await bench.asked(skillsLine).answer(try Wire.answer("skills-empty", seq: 1))
        await bench.until { bench.store.foundations.skills?.value != nil }
        #expect(bench.store.foundations.skills == .read([]))
        bench.store.hideFoundations(again)
    }

    @Test func aSkillChangedIsReadAgainOnlyWhileAListHoldsTheSkills() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        stream.write(try Wire.frame("foundations-changed", id: 3))
        await bench.until { bench.store.cursor == Cursor(3) }
        #expect(reads(bench) == 0, "no list held them: nothing is read")
        let list = bench.store.showFoundations([.skills])
        try await bench.asked(skillsLine).answer(try Wire.answer("skills-empty", seq: 3))
        await bench.until { bench.store.foundations.skills?.value != nil }
        stream.write(try Wire.frame("foundations-changed", id: 4))
        await floorPassed(bench)
        try await bench.asked(skillsLine).answer(try Wire.answer("skills", seq: 4))
        await bench.until { bench.store.foundations.skills?.value?.isEmpty == false }
        #expect(bench.store.foundations.skills?.value?.map(\.slug) == ["release-notes"])
        bench.store.hideFoundations(list)
    }
}
