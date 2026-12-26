import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailPanels
import Testing

private let since = "00000000-0000-7000-8000-000000000177"
private let point = "cp_00000000-0000-7000-8000-000000000179"
private let route = "/v1/threads/\(since)/documents?base=\(point)"

/// What changed since a kept point (WIRE.md 4zt Y1), over a server the test plays with the recorded wire: one read a point, held;
/// read again quietly when the checkpoints change, once more for a change told meanwhile; a failure in the server's words; a point
/// let go dropping its answer.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct CheckpointChangesTests {
    private func read() -> (CheckpointChangesRead, StreamDesk) {
        let desk = StreamDesk()
        let client = SailClient(transport: desk, token: "tok")
        return (CheckpointChangesRead(thread: since, reach: { client }), desk)
    }

    private func next(_ desk: StreamDesk) async throws -> StreamDesk.Asked {
        let asked = try #require(await desk.asked.next())
        #expect(asked.line == "GET \(route)")
        return asked
    }

    private func count(_ changes: CheckpointChangesRead) -> Int? {
        if case let .read(read)? = changes.points[point] { read.count } else { nil }
    }

    @Test func aPointsChangesAreReadOnceAndHeld() async throws {
        let (changes, desk) = read()
        changes.read(point)
        changes.read(point)
        #expect(changes.points[point] == .reading)
        try await next(desk).answer(try Wire.answer("thread-documents-base-checkpoint", seq: 18))
        #expect(await eventually { count(changes) == 3 })
        changes.read(point)
        #expect(desk.requests.withLock { $0.count } == 1)
    }

    @Test func aChangeToldReadsEveryPointHeldAgainQuietlyAndOnceMoreForOneToldMeanwhile() async throws {
        let (changes, desk) = read()
        changes.read(point)
        try await next(desk).answer(try Wire.answer("thread-documents-base-checkpoint", seq: 18))
        #expect(await eventually { count(changes) == 3 })
        changes.refresh()
        let again = try await next(desk)
        changes.refresh()
        changes.refresh()
        #expect(count(changes) == 3 && desk.requests.withLock { $0.count } == 2, "what was read stands, one read on its way")
        again.answer(try Wire.answer("thread-documents-base-checkpoint", seq: 19))
        try await next(desk).answer(try Wire.answer("thread-documents-base-checkpoint", seq: 20) { (body: inout [String: Any]) in
            body["changed_count"] = 0
            body["documents"] = []
        })
        #expect(await eventually { count(changes) == 0 })
        #expect(desk.requests.withLock { $0.count } == 3, "two changes told meanwhile were one read")
    }

    @Test func aFailureIsSaidInTheServersWordsAndReadAgainOnAsking() async throws {
        let (changes, desk) = read()
        changes.read(point)
        try await next(desk).answer(try Wire.answer("refusal-checkpoint-not-found", seq: 0))
        #expect(await eventually { changes.points[point] == .failed("Checkpoint not found.") })
        changes.readAgain(point)
        #expect(changes.points[point] == .reading)
        try await next(desk).answer(try Wire.answer("thread-documents-base-checkpoint", seq: 18))
        #expect(await eventually { count(changes) == 3 })
    }

    @Test func aQuietReadThatFailsLeavesWhatWasReadStanding() async throws {
        let (changes, desk) = read()
        changes.read(point)
        try await next(desk).answer(try Wire.answer("thread-documents-base-checkpoint", seq: 18))
        #expect(await eventually { count(changes) == 3 })
        changes.refresh()
        try #require(await desk.asked.next()).reply(.failure(.unreachable("The server did not answer.")))
        #expect(await eventually { changes.heard == 2 })
        #expect(count(changes) == 3)
    }

    /// A point read again that the server no longer has (deleted elsewhere: `not_found`) is gone, and later changes read it no more.
    @Test func aPointTheServerNoLongerHasIsGoneAndNotReadAgain() async throws {
        let (changes, desk) = read()
        changes.read(point)
        try await next(desk).answer(try Wire.answer("thread-documents-base-checkpoint", seq: 18))
        #expect(await eventually { count(changes) == 3 })
        changes.refresh()
        try await next(desk).answer(try Wire.answer("refusal-checkpoint-not-found", seq: 0))
        #expect(await eventually { changes.heard == 2 })
        #expect(count(changes) == nil, "a point that is gone still shows what changed since it")
        #expect(changes.points[point] == .gone)
        changes.refresh()
        changes.read(point)
        #expect(!changes.asking(point) && desk.requests.withLock { $0.count } == 2, "a point gone was read again")
    }

    @Test func aPointLetGoDropsItsAnswerAndAClosedReadTakesNothing() async throws {
        let (changes, desk) = read()
        changes.read(point)
        let pending = try await next(desk)
        changes.letGo(point)
        #expect(changes.points[point] == nil && !changes.asking(point))
        pending.answer(try Wire.answer("thread-documents-base-checkpoint", seq: 18))
        #expect(await eventually { changes.heard == 1 })
        #expect(changes.points.isEmpty)
        changes.read(point)
        let later = try await next(desk)
        changes.close()
        later.answer(try Wire.answer("thread-documents-base-checkpoint", seq: 18))
        #expect(await eventually { changes.heard == 2 })
        #expect(changes.points[point] == .reading)
    }
}
