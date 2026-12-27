import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailSession
import Testing

/// The person's writes to tasks: each answered write places the thread it answers in every piece that holds it, as a command's answer
/// does, once whichever of the answer and its own event comes first; no claim token is held or sent, as a person's claim is theirs by
/// who they are; a refusal is said in the server's words; and a write whose answer never came is not known, and is sent again, as it
/// was and a claim under its client id, only when the person asks.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SessionTaskWritesTests {
    /// Bob's board, "Ship board" ready on it, and the stream.
    private func ready() async throws -> (Bench, StreamDesk.Opened) {
        let bench = Bench()
        let stream = try await bench.launch()
        try await openBoard(bench, cards: [try card(shipping)])
        return (bench, stream)
    }

    private func claimed(_ bench: Bench) async throws -> StreamDesk.Asked {
        bench.store.claim(task: shipping)
        return try await bench.asked("POST /v1/threads/\(shipping)/task:claim")
    }

    @Test func aClaimMovesItsCardAndTheClaimantsLaterWritesCarryNoToken() async throws {
        let (bench, _) = try await ready()
        let claim = try await claimed(bench)
        #expect(try object(claim.request.body).keys.sorted() == ["client_id"])
        claim.answer(try Wire.answer("task-claimed", seq: 10))
        await bench.until { bench.store.taskWrites.isEmpty && bench.store.board?.cards.first?.thread.task?.claimant == bob }
        #expect(bench.store.outcome(ofTask: shipping) == nil && bench.store.boardColumns()?.stages[1].cards.map(\.thread.id) == [shipping])

        bench.store.change(task: shipping, TaskChange(stage: .inReview))
        let move = try await bench.asked("PUT /v1/threads/\(shipping)/task")
        #expect(try object(move.request.body) == ["stage": "in_review"])
        move.answer(try boardThread(shipping, seq: 13) { ($0["stage"], $0["stage_at"]) = ("in_review", minute(1)) })
        await bench.until { bench.store.board?.cards.first?.thread.task?.stage == .known(.inReview) }
    }

    /// What a person chose of a task (``TaskOffer``) is sent as its own write: a move as the change of its stage, a claim, a release
    /// and taking it off as theirs.
    @Test func eachOfferIsSentAsItsWrite() async throws {
        let (bench, _) = try await ready()
        bench.store.act(.moveToReview, on: shipping)
        let move = try await bench.asked("PUT /v1/threads/\(shipping)/task")
        #expect(try object(move.request.body) == ["stage": "in_review"])
        move.answer(try boardThread(shipping, seq: 13) { ($0["stage"], $0["stage_at"]) = ("in_review", minute(1)) })
        await bench.until { bench.store.taskWrites.isEmpty }
        bench.store.act(.takeOff, on: shipping)
        let off = try await bench.asked("DELETE /v1/threads/\(shipping)/task")
        off.answer(try Wire.answer("task-removed", seq: 14))
        await bench.until { bench.store.taskWrites.isEmpty }
        bench.store.act(.claim, on: shipping)
        _ = try await bench.asked("POST /v1/threads/\(shipping)/task:claim")
    }

    @Test func aReleaseSendsNoTokenAndTheTaskIsReadyAgain() async throws {
        let (bench, _) = try await ready()
        try await claimed(bench).answer(try Wire.answer("task-claimed", seq: 10))
        await bench.until { bench.store.taskWrites.isEmpty }
        bench.store.release(task: shipping)
        let release = try await bench.asked("POST /v1/threads/\(shipping)/task:release")
        #expect(try object(release.request.body).isEmpty)
        release.answer(try Wire.answer("task-released", seq: 11))
        await bench.until { bench.store.taskWrites.isEmpty && bench.store.board?.cards.first?.thread.task?.claimant == nil }
    }

    @Test func aRefusedWriteIsSaidInTheServersWordsMadeNothingAndIsLetGoByThePerson() async throws {
        let (bench, _) = try await ready()
        try await claimed(bench).answer(try Wire.answer("refusal-task-claimed", seq: 10))
        await bench.until { bench.store.outcome(ofTask: shipping) != .underWay }
        #expect(bench.store.outcome(ofTask: shipping) == .refused("Bob holds this task."))
        bench.store.discard(task: shipping)
        #expect(bench.store.outcome(ofTask: shipping) == nil)
    }

    /// A claim whose answer never came may be the server's: it says so, is sent again only when the person asks, under the same
    /// client id, whether they ask it again or claim again, and the server answers it with the claim the first made.
    @Test(arguments: [true, false])
    func aClaimWhoseAnswerNeverCameIsSentAgainUnderItsClientIDOnlyWhenThePersonAsks(_ retried: Bool) async throws {
        let (bench, _) = try await ready()
        let first = try await claimed(bench)
        first.reply(.failure(.unreachable("cut")))
        await bench.until { bench.store.outcome(ofTask: shipping) != .underWay }
        let unconfirmed = if case .unconfirmed? = bench.store.outcome(ofTask: shipping) { true } else { false }
        #expect(unconfirmed && bench.desk.asked.count == 0, "not known, and never sent again by the store")
        if retried { bench.store.retry(task: shipping) } else { bench.store.takeOver(task: shipping) }
        let again = try await bench.asked("POST /v1/threads/\(shipping)/task:claim")
        #expect(try object(again.request.body)["client_id"] == object(first.request.body)["client_id"])
        again.answer(try Wire.answer("task-claim-retried", seq: 10))
        await bench.until { bench.store.taskWrites.isEmpty && bench.store.board?.cards.first?.thread.task?.claimant == bob }
    }

    /// A refusal of a write sent again says only that that send made nothing, but for a claim's conflict: the server answers its
    /// own claim under the same client id, so a conflict says no claim of the person's is held under it.
    @Test(arguments: [true, false])
    func aRefusalOfAWriteSentAgainSettlesOnlyAClaim(_ claiming: Bool) async throws {
        let (bench, _) = try await ready()
        let route = claiming ? "POST /v1/threads/\(shipping)/task:claim" : "PUT /v1/threads/\(shipping)/task"
        if claiming { bench.store.claim(task: shipping) } else { bench.store.change(task: shipping, TaskChange(stage: .inReview)) }
        try await bench.asked(route).reply(.failure(.unreachable("cut")))
        await bench.until { bench.store.taskWrites[shipping]?.failed != nil }
        bench.store.retry(task: shipping)
        try await bench.asked(route).answer(try Wire.answer(claiming ? "refusal-task-claimed" : "refusal-task-move", seq: 12))
        await bench.until { bench.store.taskWrites[shipping]?.failed != nil }
        #expect(bench.store.taskWrites[shipping]?.mayBeTaken == !claiming)
    }

    @Test func aSecondWriteOfATaskWaitsUntilTheFirstIsAnswered() async throws {
        let (bench, _) = try await ready()
        bench.store.change(task: shipping, TaskChange(accountable: ada))
        let first = try await bench.asked("PUT /v1/threads/\(shipping)/task")
        bench.store.takeOff(task: shipping)
        #expect(bench.store.taskWrites[shipping]?.kind == .change(TaskChange(accountable: ada)))
        first.answer(try boardThread(shipping, seq: 10))
        await bench.until { bench.store.taskWrites.isEmpty }
        #expect(bench.desk.asked.count == 0)
    }

    /// A write's answer and its own event, at the same cursor, place it once, whichever comes first.
    @Test(arguments: [true, false])
    func aWritesAnswerAndItsOwnEventPlaceItOnceInEitherOrder(_ answerFirst: Bool) async throws {
        let (bench, stream) = try await ready()
        bench.store.change(task: shipping, TaskChange(stage: .done))
        let move = try await bench.asked("PUT /v1/threads/\(shipping)/task")
        let event = try taskChanged(shipping, at: 12) { ($0["stage"], $0["stage_at"]) = ("done", minute(3)) }
        if answerFirst {
            move.answer(try boardThread(shipping, seq: 12) { ($0["stage"], $0["stage_at"]) = ("done", minute(3)) })
            await bench.until { bench.store.taskWrites.isEmpty }
            stream.write(event)
        } else {
            stream.write(event)
            await bench.until { bench.store.cursor == Cursor(12) }
            move.answer(try boardThread(shipping, seq: 12) { ($0["stage"], $0["stage_at"]) = ("done", minute(3)) })
            await bench.until { bench.store.taskWrites.isEmpty }
        }
        await bench.until { bench.store.cursor == Cursor(12) }
        #expect(ids(bench) == [shipping] && bench.store.board?.cards.first?.thread.task?.stage == .known(.done))
    }

    /// A thread put on the board joins it by the answer, in its place, and an event at or below the answer, heard after it, does not
    /// take it back; one taken off goes, and the `task.changed` of a done task that waited for it follows.
    @Test func aWritesAnswerPlacesItsCardAndAnOlderEventDoesNotUndoIt() async throws {
        let (bench, stream) = try await ready()
        bench.store.change(task: higher, TaskChange())
        try await bench.asked("PUT /v1/threads/\(higher)/task").answer(try boardThread(higher, seq: 12) { $0["stage_at"] = minute(2) })
        await bench.until { ids(bench) == [higher, shipping] }
        stream.write(try Wire.frame("task-removed", id: 11) { ($0["thread_id"], $0["channel_id"]) = (higher, boardChannel) })
        await bench.until { bench.store.cursor == Cursor(11) }
        #expect(ids(bench) == [higher, shipping])
        bench.store.takeOff(task: higher)
        try await bench.asked("DELETE /v1/threads/\(higher)/task").answer(try Wire.answer("task-removed", seq: 14) { $0["id"] = higher; $0["channel_id"] = boardChannel })
        await bench.until { ids(bench) == [shipping] }
        stream.write(try taskChanged(higher, at: 13))
        stream.write(try taskChanged(shipping, at: 15) { ($0["stage"], $0["stage_at"], $0["waits_for"]) = ("done", minute(4), [Any]()) })
        await bench.until { bench.store.cursor == Cursor(15) }
        #expect(ids(bench) == [shipping] && bench.store.board?.cards.first?.thread.task?.stage == .known(.done) && bench.desk.asked.count == 0)
    }

    @Test func aTakeOverIsAClaimAsTheAccountablePerson() async throws {
        let (bench, _) = try await ready()
        bench.store.takeOver(task: shipping)
        let take = try await bench.asked("POST /v1/threads/\(shipping)/task:claim")
        #expect(try object(take.request.body)["take_over"] as? Bool == true)
        take.answer(try Wire.answer("task-claimed", seq: 10))
        await bench.until { bench.store.taskWrites.isEmpty }
    }

    /// A stopped store holds no board and no write of a task: nothing would answer or keep them true.
    @Test func aStopLetsGoOfTheBoardAndTheWritesOfTasks() async throws {
        let (bench, _) = try await ready()
        bench.store.claim(task: shipping)
        _ = try await bench.asked("POST /v1/threads/\(shipping)/task:claim")
        bench.store.stop()
        #expect(bench.store.board == nil && bench.store.taskWrites.isEmpty)
    }
}
