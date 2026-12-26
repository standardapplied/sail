import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailPanels
import Testing

private let kept = "00000000-0000-7000-8000-000000000164"
private let point = "cp_00000000-0000-7000-8000-000000000165"
private let route = "/v1/threads/\(kept)/computer/checkpoints"

/// A visit to a thread's checkpoints over a server the test plays, answering with the recorded wire (WIRE.md 4q, 4zr W6): the list
/// read once; each act under way, done and placed in the list, refused in the server's words, refused for an open turn and asked
/// again with `interrupt`, or not known; stale answers dropped.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct ThreadCheckpointsVisitTests {
    private func visit() -> (ThreadCheckpointsVisit, StreamDesk) {
        let desk = StreamDesk()
        let client = SailClient(transport: desk, token: "tok")
        return (ThreadCheckpointsVisit(thread: kept, reach: { client }), desk)
    }

    private func next(_ desk: StreamDesk, _ line: String) async throws -> StreamDesk.Asked {
        let asked = try #require(await desk.asked.next())
        #expect(asked.line == line)
        return asked
    }

    private func listed(_ visit: ThreadCheckpointsVisit) -> [String]? {
        if case let .listed(points) = visit.list { points.map(\.id) } else { nil }
    }

    @Test func theListIsReadOnceForTheVisit() async throws {
        let (visit, desk) = visit()
        visit.start()
        visit.start()
        #expect(visit.list == .reading)
        try await next(desk, "GET \(route)").answer(try Wire.answer("thread-checkpoints", seq: 13))
        #expect(await eventually { listed(visit) == [point] })
        visit.start()
        #expect(desk.requests.withLock { $0.count } == 1)
    }

    @Test func aRefusedReadIsSaidInTheServersWordsAndTryAgainReadsAgain() async throws {
        let (visit, desk) = visit()
        visit.start()
        try await next(desk, "GET \(route)").answer(try Wire.answer("refusal-checkpoint-not-owner", seq: 0))
        #expect(await eventually { visit.list == .failed("Only this thread's owner may manage its checkpoints.") })
        visit.tryAgain()
        #expect(visit.list == .reading)
        try await next(desk, "GET \(route)").answer(try Wire.answer("thread-checkpoints", seq: 13))
        #expect(await eventually { listed(visit) == [point] })
    }

    @Test func aKeptPointIsUnderWayThenPlacedFirstAndNotAskedTwiceMeanwhile() async throws {
        let (visit, desk) = visit()
        visit.start()
        try await next(desk, "GET \(route)").answer(try Wire.answer("thread-checkpoints", seq: 13) { $0["checkpoints"] = [] })
        #expect(await eventually { listed(visit) == [] })
        visit.keep(label: "  Before widget refactor ")
        visit.keep(label: "again")
        #expect(visit.outcome(.keep) == .underWay && visit.busy)
        let keep = try await next(desk, "POST \(route)")
        #expect(try JSONSerialization.jsonObject(with: try #require(keep.request.body)) as? [String: String] == ["label": "Before widget refactor"])
        keep.answer(try Wire.answer("thread-checkpoint-created", seq: 14))
        #expect(await eventually { visit.outcome(.keep) == .done })
        #expect(listed(visit) == [point] && !visit.busy)
        visit.dismiss(.keep)
        #expect(visit.outcome(.keep) == nil && desk.requests.withLock { $0.count } == 2)
    }

    @Test func aBlankNameKeepsAnUnnamedPointAndARefusalIsSaidInPlace() async throws {
        let (visit, desk) = visit()
        visit.keep(label: "   ")
        let keep = try await next(desk, "POST \(route)")
        #expect(try JSONSerialization.jsonObject(with: try #require(keep.request.body)) as? [String: String] == [:])
        keep.answer(try Wire.answer("refusal-checkpoint-not-running", seq: 0))
        #expect(await eventually { visit.outcome(.keep) == .refused("This thread's computer is not running.") })
    }

    @Test func aRestoreRefusedForAnOpenTurnIsAskedAgainWithInterruptAndPlacesTheServersSafetyPoint() async throws {
        let (visit, desk) = visit()
        visit.start()
        try await next(desk, "GET \(route)").answer(try Wire.answer("thread-checkpoints", seq: 13))
        #expect(await eventually { listed(visit) == [point] })
        visit.restore(point)
        let first = try await next(desk, "POST \(route)/\(point):restore")
        #expect(try JSONSerialization.jsonObject(with: try #require(first.request.body)) as? [String: Bool] == [:])
        first.answer(try Wire.answer("refusal-checkpoint-turn-open", seq: 0))
        #expect(await eventually { visit.outcome(.restore(point)) == .turnOpen("An agent turn is currently running in this thread.") })
        visit.restore(point, interrupt: true)
        let again = try await next(desk, "POST \(route)/\(point):restore")
        #expect(try JSONSerialization.jsonObject(with: try #require(again.request.body)) as? [String: Bool] == ["interrupt": true])
        again.answer(try Wire.answer("thread-checkpoint-restored-interrupt", seq: 17))
        #expect(await eventually { visit.outcome(.restore(point)) == .done })
        #expect(listed(visit) == ["cp_00000000-0000-7000-8000-000000000167", point])
    }

    @Test func aDeletedPointLeavesTheListAndOneTheServerHasNotIsGoneToo() async throws {
        let (visit, desk) = visit()
        visit.start()
        try await next(desk, "GET \(route)").answer(try Wire.answer("thread-checkpoints", seq: 13))
        #expect(await eventually { listed(visit) == [point] })
        visit.delete(point)
        try await next(desk, "DELETE \(route)/\(point)").answer(try Wire.answer("thread-checkpoint-deleted", seq: 17))
        #expect(await eventually { visit.outcome(.delete(point)) == .done })
        #expect(listed(visit) == [])

        visit.delete("cp_missing")
        try await next(desk, "DELETE \(route)/cp_missing").answer(try Wire.answer("refusal-checkpoint-not-found", seq: 0))
        #expect(await eventually { visit.outcome(.delete("cp_missing")) == .done }, "deleted already is what was asked")
    }

    @Test func anActWhoseAnswerNeverCameIsNotKnownAndTheListIsReadOnceMore() async throws {
        let (visit, desk) = visit()
        visit.start()
        try await next(desk, "GET \(route)").answer(try Wire.answer("thread-checkpoints", seq: 13) { $0["checkpoints"] = [] })
        #expect(await eventually { listed(visit) == [] })
        visit.keep()
        try #require(await desk.asked.next()).reply(.failure(.unreachable("The server did not answer.")))
        #expect(await eventually { if case .unconfirmed = visit.outcome(.keep) { true } else { false } })
        try await next(desk, "GET \(route)").answer(try Wire.answer("thread-checkpoints", seq: 14))
        #expect(await eventually { listed(visit) == [point] })
    }

    @Test func aListReadThatAnActOvertookIsReadAgain() async throws {
        let (visit, desk) = visit()
        visit.start()
        let read = try await next(desk, "GET \(route)")
        visit.keep()
        try await next(desk, "POST \(route)").answer(try Wire.answer("thread-checkpoint-created", seq: 14))
        #expect(await eventually { visit.outcome(.keep) == .done })
        read.answer(try Wire.answer("thread-checkpoints", seq: 13) { $0["checkpoints"] = [] })
        try await next(desk, "GET \(route)").answer(try Wire.answer("thread-checkpoints", seq: 14))
        #expect(await eventually { listed(visit) == [point] })
    }

    @Test func nothingIsTakenOnceTheVisitClosed() async throws {
        let (visit, desk) = visit()
        visit.start()
        let read = try await next(desk, "GET \(route)")
        visit.close()
        read.answer(try Wire.answer("thread-checkpoints", seq: 13))
        #expect(await eventually { visit.heard == 1 })
        #expect(visit.list == .reading)
        visit.keep()
        #expect(visit.outcome(.keep) == nil)
    }
}

/// A file's diff read (WIRE.md 4q): one read a file, its answer as recorded; over the server's size said in its words; an earlier
/// base's answer dropped once another is asked.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct DocumentDiffReadTests {
    private func read() -> (DocumentDiffRead, StreamDesk) {
        let desk = StreamDesk()
        let client = SailClient(transport: desk, token: "tok")
        return (DocumentDiffRead(thread: kept, reach: { client }), desk)
    }

    @Test func aFilesDiffIsReadOnceAndHeld() async throws {
        let (diffs, desk) = read()
        diffs.read("src/App.swift")
        diffs.read("src/App.swift")
        let asked = try #require(await desk.asked.next())
        #expect(asked.line == "GET /v1/threads/\(kept)/documents/diff?path=src/App.swift")
        asked.answer(try Wire.answer("thread-document-diff", seq: 14))
        #expect(await eventually { if case .read = diffs.files["src/App.swift"]?.state { true } else { false } })
        guard case let .read(diff)? = diffs.files["src/App.swift"]?.state else { return }
        #expect(diff.additions == 2 && diff.deletions == 1 && diff.hunks.map(\.lines.count) == [5])
        #expect(desk.requests.withLock { $0.count } == 1)
    }

    @Test func aFileOverTheSizeForADiffIsSaidInTheServersWords() async throws {
        let (diffs, desk) = read()
        diffs.read("data/huge.txt")
        try #require(await desk.asked.next()).answer(try Wire.answer("refusal-document-diff-too-large", seq: 0))
        #expect(await eventually { diffs.files["data/huge.txt"]?.state == .tooLarge("Document exceeds the 2 MiB diff size limit.") })
    }

    @Test func anotherBaseAskedDropsTheEarlierAnswer() async throws {
        let (diffs, desk) = read()
        diffs.read("src/App.swift")
        let head = try #require(await desk.asked.next())
        diffs.read("src/App.swift", base: point)
        let since = try #require(await desk.asked.next())
        #expect(since.line == "GET /v1/threads/\(kept)/documents/diff?path=src/App.swift&base=\(point)")
        head.answer(try Wire.answer("thread-document-diff", seq: 14))
        #expect(await eventually { diffs.heard == 1 })
        #expect(diffs.files["src/App.swift"] == DocumentDiffRead.Held(base: point, state: .reading))
        since.answer(try Wire.answer("refusal-checkpoint-not-found", seq: 0))
        #expect(await eventually { diffs.files["src/App.swift"]?.state == .failed("Checkpoint not found.") })
        diffs.letGo("src/App.swift")
        #expect(diffs.files["src/App.swift"] == nil)
    }
}
