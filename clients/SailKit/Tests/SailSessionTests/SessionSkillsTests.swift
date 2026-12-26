import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailSession
import Testing

/// The company's skills a composer's `@` list offers (WIRE.md 4p, 4zg): read the first time a list asks and kept, read again after a
/// failure and as the stream says a skill changed, never once more for a list that opens again.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SessionSkillsTests {
    @Test func theSkillsAreReadOnceAndKeptForEveryListThatAsksAgain() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        bench.store.wantSkills()
        #expect(bench.store.skills == .reading)
        try await bench.asked("GET /v1/skills").answer(try Wire.answer("skills", seq: 1))
        await bench.until { bench.store.skills?.value != nil }
        #expect(bench.store.skills?.value?.map(\.slug) == ["release-notes"])
        bench.store.wantSkills()
        #expect(bench.gets.filter { $0 == "GET /v1/skills" }.count == 1)
    }

    @Test func aFailedReadIsSaidAndReadAgainWhenAListAsks() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        bench.store.wantSkills()
        try await bench.asked("GET /v1/skills").reply(.failure(.unreachable("gone")))
        await bench.until { bench.store.skills?.failure != nil }
        bench.store.wantSkills()
        #expect(bench.store.skills == .reading)
        try await bench.asked("GET /v1/skills").answer(try Wire.answer("skills-empty", seq: 1))
        await bench.until { bench.store.skills?.value != nil }
        #expect(bench.store.skills == .read([]))
    }

    @Test func aSkillChangedIsReadAgainOnlyWhileTheSkillsAreHeld() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        stream.write(try Wire.frame("foundations-changed", id: 3))
        await bench.until { bench.store.cursor == Cursor(3) }
        #expect(!bench.gets.contains("GET /v1/skills"))
        bench.store.wantSkills()
        try await bench.asked("GET /v1/skills").answer(try Wire.answer("skills-empty", seq: 3))
        await bench.until { bench.store.skills?.value != nil }
        stream.write(try Wire.frame("foundations-changed", id: 4))
        try await bench.asked("GET /v1/skills").answer(try Wire.answer("skills", seq: 4))
        await bench.until { bench.store.skills?.value?.isEmpty == false }
        #expect(bench.store.skills?.value?.map(\.slug) == ["release-notes"])
    }
}
