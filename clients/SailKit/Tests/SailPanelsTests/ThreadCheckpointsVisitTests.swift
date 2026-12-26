import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailPanels
import Testing

private let kept = "00000000-0000-7000-8000-000000000164"
private let point = "cp_00000000-0000-7000-8000-000000000165"
private let route = "/v1/threads/\(kept)/computer/checkpoints"

/// How many times a visit told its owner a restore was done.
@MainActor private final class Restores {
    var count = 0
}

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

    @Test func aRestoreDoneTellsTheVisitsOwnerAndARefusedOneDoesNot() async throws {
        let desk = StreamDesk()
        let client = SailClient(transport: desk, token: "tok")
        let told = Restores()
        let visit = ThreadCheckpointsVisit(thread: kept, reach: { client }, restored: { told.count += 1 })
        visit.start()
        try await next(desk, "GET \(route)").answer(try Wire.answer("thread-checkpoints", seq: 13))
        #expect(await eventually { listed(visit) == [point] })
        visit.restore(point)
        try await next(desk, "POST \(route)/\(point):restore").answer(try Wire.answer("refusal-checkpoint-turn-open", seq: 0))
        #expect(await eventually { visit.outcome(.restore(point)) == .turnOpen("An agent turn is currently running in this thread.") })
        #expect(told.count == 0, "refused, nothing was put back")
        visit.restore(point, interrupt: true)
        try await next(desk, "POST \(route)/\(point):restore").answer(try Wire.answer("thread-checkpoint-restored-interrupt", seq: 17))
        #expect(await eventually { visit.outcome(.restore(point)) == .done })
        #expect(told.count == 1)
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

    /// Told the checkpoints changed (WIRE.md 4zt Y2), the list is read again with what it holds shown until the answer; told again
    /// while that read is on its way, it is read once more after it, never two at once.
    @Test func aChangeToldIsReadAgainQuietlyAndChangesToldMeanwhileOnceMore() async throws {
        let (visit, desk) = visit()
        visit.start()
        try await next(desk, "GET \(route)").answer(try Wire.answer("thread-checkpoints", seq: 13) { $0["checkpoints"] = [] })
        #expect(await eventually { listed(visit) == [] })
        visit.refresh()
        let again = try await next(desk, "GET \(route)")
        visit.refresh()
        visit.refresh()
        #expect(listed(visit) == [] && desk.requests.withLock { $0.count } == 2, "what was listed stands, one read on its way")
        again.answer(try Wire.answer("thread-checkpoints", seq: 14) { $0["checkpoints"] = [] })
        try await next(desk, "GET \(route)").answer(try Wire.answer("thread-checkpoints", seq: 15))
        #expect(await eventually { listed(visit) == [point] })
        #expect(await eventually { visit.heard == 3 })
        #expect(desk.requests.withLock { $0.count } == 3, "two changes told meanwhile were one read")
    }

    /// A read asked before the person's own act is overtaken by it: its answer, which may not hold what the act placed, is not taken
    /// (the list stands as the act left it, so a sheet of the point kept is not closed) but read again (WIRE.md 4zt Y2).
    @Test func aReadAskedBeforeTheirKeepIsNotTakenSoThePointKeptStands() async throws {
        let (visit, desk) = visit()
        visit.start()
        try await next(desk, "GET \(route)").answer(try Wire.answer("thread-checkpoints", seq: 13) { $0["checkpoints"] = [] })
        #expect(await eventually { listed(visit) == [] })
        visit.refresh()
        let stale = try await next(desk, "GET \(route)")
        visit.keep(label: "Before widget refactor")
        try await next(desk, "POST \(route)").answer(try Wire.answer("thread-checkpoint-created", seq: 14))
        #expect(await eventually { listed(visit) == [point] })
        stale.answer(try Wire.answer("thread-checkpoints", seq: 13) { $0["checkpoints"] = [] })
        #expect(await eventually { visit.heard == 3 })
        #expect(listed(visit) == [point], "the overtaken answer was taken: the point kept left the list")
        try await next(desk, "GET \(route)").answer(try Wire.answer("thread-checkpoints", seq: 15))
        #expect(await eventually { visit.heard == 4 })
        #expect(listed(visit) == [point])
    }

    /// The same of a delete: a point the person deleted does not come back from a read asked before it.
    @Test func aReadAskedBeforeTheirDeleteIsNotTakenSoThePointDoesNotComeBack() async throws {
        let (visit, desk) = visit()
        visit.start()
        try await next(desk, "GET \(route)").answer(try Wire.answer("thread-checkpoints", seq: 13))
        #expect(await eventually { listed(visit) == [point] })
        visit.refresh()
        let stale = try await next(desk, "GET \(route)")
        visit.delete(point)
        try await next(desk, "DELETE \(route)/\(point)").answer(try Wire.answer("thread-checkpoint-deleted", seq: 17))
        #expect(await eventually { listed(visit) == [] })
        stale.answer(try Wire.answer("thread-checkpoints", seq: 13))
        #expect(await eventually { visit.heard == 3 })
        #expect(listed(visit) == [], "the deleted point came back")
        try await next(desk, "GET \(route)").answer(try Wire.answer("thread-checkpoints", seq: 18) { $0["checkpoints"] = [] })
        #expect(await eventually { visit.heard == 4 })
        #expect(listed(visit) == [])
    }

    /// Changes told while a read is on its way never keep its answer from being taken: they are one more read after it.
    @Test func changesToldOverAndOverDoNotKeepTheAnswerFromBeingTaken() async throws {
        let (visit, desk) = visit()
        visit.start()
        let first = try await next(desk, "GET \(route)")
        visit.refresh()
        first.answer(try Wire.answer("thread-checkpoints", seq: 13))
        #expect(await eventually { listed(visit) == [point] }, "the answer was taken though a change was told meanwhile")
        let second = try await next(desk, "GET \(route)")
        visit.refresh()
        second.answer(try Wire.answer("thread-checkpoints", seq: 14) { $0["checkpoints"] = [] })
        #expect(await eventually { listed(visit) == [] })
    }

    /// A Mac's own computer keeps no points (WIRE.md 4zt Y4): the server's words, with nothing to try again or read again.
    @Test func aComputerTheServerKeepsNoPointsOfIsSaidSoWithNothingToTryAgain() async throws {
        let (visit, desk) = visit()
        visit.start()
        try await next(desk, "GET \(route)").answer(try Wire.answer("refusal-checkpoints-personal-mac", seq: 0))
        #expect(await eventually { visit.list == .unkept("ZFS checkpoints require a Cloud Incus computer.") })
        visit.tryAgain()
        visit.refresh()
        #expect(visit.list == .unkept("ZFS checkpoints require a Cloud Incus computer.") && desk.requests.withLock { $0.count } == 1)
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

    /// The recorded diff with its lines' words changed by `edit`.
    private func edited(_ edit: @escaping (String) -> String) throws -> HTTPResponse {
        try Wire.answer("thread-document-diff", seq: 15) { (body: inout [String: Any]) in
            var hunks = body["hunks"] as? [[String: Any]] ?? []
            var lines = hunks[0]["lines"] as? [[String: Any]] ?? []
            for index in lines.indices { lines[index]["text"] = edit(lines[index]["text"] as? String ?? "") }
            hunks[0]["lines"] = lines
            body["hunks"] = hunks
        }
    }

    @Test func aDiffShownAgainIsReadAgainWhatItHeldStandingUntilAnAnswerThatDiffers() async throws {
        let (diffs, desk) = read()
        diffs.refresh("src/App.swift")
        try #require(await desk.asked.next()).answer(try Wire.answer("thread-document-diff", seq: 14))
        #expect(await eventually { diffs.files["src/App.swift"]?.step == .hunks })
        let first = try #require(diffs.files["src/App.swift"])
        diffs.refresh("src/App.swift")
        diffs.refresh("src/App.swift")
        let again = try #require(await desk.asked.next())
        #expect(again.line == "GET /v1/threads/\(kept)/documents/diff?path=src/App.swift")
        #expect(diffs.files["src/App.swift"] == first, "no skeleton while it is read again")
        again.answer(try Wire.answer("thread-document-diff", seq: 15))
        #expect(await eventually { diffs.heard == 2 })
        #expect(diffs.files["src/App.swift"] == first && diffs.built == 1, "the same answer changes nothing and builds nothing")
        diffs.refresh("src/App.swift")
        try #require(await desk.asked.next()).answer(try edited { $0 + " // edited" })
        #expect(await eventually { diffs.heard == 3 })
        guard case let .hunks(hunks)? = diffs.files["src/App.swift"]?.facts?.body else {
            Issue.record("no hunks")
            return
        }
        #expect(hunks.flatMap(\.lines).map(\.text).first == "import Foundation // edited" && diffs.built == 2)
        #expect(desk.requests.withLock { $0.count } == 3, "one read each time the page showed, none while one was under way")
    }

    @Test func aRestoreLetsEveryDiffGoAndTheNextShowingReadsItWhole() async throws {
        let (diffs, desk) = read()
        diffs.read("src/App.swift")
        try #require(await desk.asked.next()).answer(try Wire.answer("thread-document-diff", seq: 14))
        #expect(await eventually { diffs.files["src/App.swift"]?.step == .hunks })
        diffs.read("data/huge.txt")
        let pending = try #require(await desk.asked.next())
        diffs.letGoAll()
        #expect(diffs.files.isEmpty)
        pending.answer(try Wire.answer("refusal-document-diff-too-large", seq: 0))
        #expect(await eventually { diffs.heard == 2 })
        #expect(diffs.files.isEmpty, "an answer to a file let go is dropped")
        diffs.refresh("src/App.swift")
        #expect(diffs.files["src/App.swift"]?.step == .reading)
    }

    /// A long diff's facts are built once an answer, not once a redraw: read whole, they are what was built, its widest line and
    /// numbers' room found in the same pass.
    @Test func aLongDiffsFactsAreBuiltOnceAnAnswer() async throws {
        let (diffs, desk) = read()
        diffs.read("src/Long.swift")
        let long = try Wire.answer("thread-document-diff", seq: 14) { (body: inout [String: Any]) in
            let lines = (1 ... 5000).map { (number: Int) -> [String: Any] in
                ["op": "add", "new_line": number, "text": number == 4321 ? "let widest = \"" + String(repeating: "x", count: 300) + "\"" : "let line\(number) = \(number)"]
            }
            body["path"] = "src/Long.swift"
            body["additions"] = 5000
            body["hunks"] = [["old_start": 0, "old_count": 0, "new_start": 1, "new_count": 5000, "lines": lines]]
        }
        try #require(await desk.asked.next()).answer(long)
        #expect(await eventually { diffs.files["src/Long.swift"]?.step == .hunks })
        for _ in 0 ..< 50 { _ = diffs.files["src/Long.swift"]?.facts?.body }
        #expect(diffs.built == 1)
        guard case let .hunks(hunks)? = diffs.files["src/Long.swift"]?.facts?.body else {
            Issue.record("no hunks")
            return
        }
        let hunk = try #require(hunks.first)
        #expect(hunk.lines.count == 5000 && hunk.digits == 4 && hunk.widest?.new == 4321 && hunk.head == "Lines 1–5000")
    }
}
