import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailSession
import Testing

/// Opens the board of every channel and answers its first page at `cursor` with `cards`, the last page unless `next` names one after.
@MainActor
private func openTasks(_ bench: Bench, at cursor: Int = 9, cards: [[String: Any]], next: String? = nil) async throws {
    bench.store.open(board: .everyChannel)
    try await bench.asked("GET /v1/tasks?limit=50").answer(try boardPage(cards, next: next, seq: cursor))
    await bench.until { bench.store.board?.isRead == true }
}

/// The board of every channel the person is in (the Tasks destination): read a page at a time from `GET /v1/tasks`, which answers
/// the shape a channel's board does and names the people its cards name (WIRE.md 4n), held in the board's order whatever each card's
/// channel, kept true by the task events of every channel, its cards of a channel the person leaves let go, read again when they join
/// one, and read again after a break.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SessionTasksTests {
    @Test func theTasksOfEveryChannelAreReadAPageAtATimeInTheBoardsOrder() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await openTasks(bench, cards: [try card(higher, in: channelID) { $0["stage_at"] = minute(3) }, try card(lower)], next: "past")
        #expect(ids(bench) == [higher, lower] && bench.store.board?.scope == .everyChannel && bench.store.board?.more == true)
        bench.store.moreCards()
        let done = try card(shipping, in: channelID) { ($0["stage"], $0["stage_at"]) = ("done", minute(1)) }
        try await bench.asked("GET /v1/tasks?before=past&limit=50").answer(try boardPage([done], seq: 9))
        await bench.until { ids(bench).count == 3 }
        #expect(ids(bench) == [higher, lower, shipping] && bench.store.board?.more == false)
        bench.store.open(board: .channel(boardChannel))
        #expect(bench.store.board?.scope == .channel(boardChannel) && ids(bench).isEmpty, "one board is held at a time")
    }

    /// A task of any channel is placed by its own change, and one within the pages read that is not held is read alone and joins.
    @Test func aTaskChangeOfAnyChannelMovesItsCardOrReadsItAlone() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await openTasks(bench, cards: [try card(higher, in: channelID) { $0["stage_at"] = minute(3) }, try card(lower)])
        stream.write(try taskChanged(lower, at: 10) { ($0["stage_at"], $0["stage"]) = (minute(4), "in_review") })
        stream.write(try taskChanged(higher, in: channelID, at: 11) { ($0["stage_at"], $0["stage"]) = (minute(5), "in_review") })
        await bench.until { ids(bench) == [higher, lower] && bench.store.board?.cards.first?.thread.task?.stage == .known(.inReview) }
        stream.write(try taskChanged(sideTask, at: 12) { $0["stage_at"] = minute(6) })
        try await bench.asked("GET /v1/threads/\(sideTask)").answer(try boardThread(sideTask, seq: 12) { $0["stage_at"] = minute(6) })
        await bench.until { ids(bench) == [sideTask, higher, lower] }
    }

    /// Everyone a card names is named by the page that lists it or by the `task.changed` that names them, whatever channel it is
    /// of: a name once told stays, as the server names one who left too.
    @Test func everyoneTheCardsNameIsNamedByTheirPageOrTheirEvent() async throws {
        let (shipAPI, ada, dee) = ("00000000-0000-7000-8000-000000000051", "fde_00000000000000000000000000000001", "fde_00000000000000000000000000000009")
        let bench = Bench()
        let stream = try await bench.launch()
        bench.store.open(board: .everyChannel)
        try await bench.asked("GET /v1/tasks?limit=50").answer(try Wire.answer("tasks", seq: 18) { page in
            (page["next"], page["people"]) = ("past", [["id": "fde_00000000000000000000000000000003", "name": "Carol"]])
        })
        await bench.until { bench.store.board?.isRead == true }
        #expect(bench.store.board?.name(of: "fde_00000000000000000000000000000003") == "Carol" && bench.store.board?.name(of: ada) == nil)
        bench.store.moreCards()
        try await bench.asked("GET /v1/tasks?before=past&limit=50").answer(try Wire.answer("tasks-next-page", seq: 18))
        await bench.until { bench.store.board?.name(of: ada) == "Ada Lovelace" }
        #expect(bench.store.board?.name(of: dee) == nil)
        stream.write(try taskChanged(shipAPI, in: "00000000-0000-7000-8000-000000000050", at: 19) { task in
            (task["accountable"], task["people"]) = (dee, [["id": dee, "name": "Dee"]])
        })
        await bench.until { bench.store.board?.name(of: dee) == "Dee" }
        #expect(bench.store.board?.cards.first { $0.thread.id == shipAPI }?.thread.task?.accountable == dee && bench.store.board?.name(of: ada) == "Ada Lovelace")
    }

    /// A card read alone names the people its task and its open ask name, as the thread's read now carries them (WIRE.md 4n): the
    /// person an agent's ask waits on is named on the card though no page named them.
    @Test func aCardReadAloneNamesWhomItsAskWaitsOn() async throws {
        let asked = "fde_00000000000000000000000000000001"
        let bench = Bench()
        let stream = try await bench.launch()
        try await openTasks(bench, cards: [try card(higher, in: channelID) { $0["stage_at"] = minute(3) }])
        #expect(bench.store.board?.name(of: asked) == nil)
        stream.write(try taskChanged(sideTask, at: 12) { ($0["stage_at"], $0["people"]) = (minute(6), nil) })
        let task = try card(sideTask) { $0["stage_at"] = minute(6) }["thread"] as? [String: Any]
        try await bench.asked("GET /v1/threads/\(sideTask)").answer(try Wire.answer("thread-ask-open", seq: 12) { thread in
            (thread["id"], thread["channel_id"], thread["task"]) = (sideTask, boardChannel, task?["task"])
            thread["people"] = [["id": asked, "name": "Ada Lovelace"]]
        })
        await bench.until { ids(bench) == [sideTask, higher] }
        #expect(bench.store.board?.name(of: asked) == "Ada Lovelace" && bench.store.board?.cards.first?.thread.ask?.to == asked)
    }

    /// A channel the person leaves takes its cards off the board of every channel, and one they join has it read again, for the
    /// tasks no event told of.
    @Test func aChannelLeftTakesItsCardsAndOneJoinedReadsTheBoardAgain() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await openTasks(bench, cards: [try card(higher, in: channelID), try card(lower)])
        stream.write(try Wire.frame("channel-removed", id: 10) { $0["channel_id"] = channelID })
        await bench.until { ids(bench) == [lower] }
        stream.write(try Wire.frame("channel-added", id: 11) { frame in
            var channel = frame["object"] as? [String: Any] ?? [:]
            channel["id"] = otherBoard
            (frame["object"], frame["channel_id"]) = (channel, otherBoard)
        })
        try await bench.asked("GET /v1/tasks?limit=50").answer(try boardPage([try card(sideTask, in: otherBoard), try card(lower)], seq: 11))
        await bench.until { ids(bench) == [sideTask, lower] }
        #expect(bench.store.board?.at == Cursor(11) && bench.desk.asked.count == 0)
    }

    /// A channel joined while the first read is on its way, which answers from below the join, has the board read again; a read
    /// again that fails is said, and Try again reads it.
    @Test func aJoinAboveTheReadOnItsWayReadsAgainAndAFailureIsAskedAgain() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        bench.store.open(board: .everyChannel)
        let first = try await bench.asked("GET /v1/tasks?limit=50")
        stream.write(try Wire.frame("channel-added", id: 11) { frame in
            var channel = frame["object"] as? [String: Any] ?? [:]
            channel["id"] = otherBoard
            (frame["object"], frame["channel_id"]) = (channel, otherBoard)
        })
        await bench.until { bench.store.cursor == Cursor(11) }
        first.answer(try boardPage([try card(lower)], seq: 9))
        try await bench.asked("GET /v1/tasks?limit=50").reply(.failure(.unreachable("gone")))
        await bench.until { bench.store.failed[.board(.everyChannel)] != nil }
        #expect(ids(bench) == [lower])
        bench.store.retry(.board(.everyChannel))
        try await bench.asked("GET /v1/tasks?limit=50").answer(try boardPage([try card(sideTask, in: otherBoard), try card(lower)], seq: 12))
        await bench.until { ids(bench) == [sideTask, lower] && bench.store.failed.isEmpty }
    }

    /// A channel's board, unlike the board of every channel, is let go whole when its channel is left.
    @Test func aChannelLeftLetsGoOfItsOwnBoard() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await openBoard(bench, of: channelID, cards: [try card(threadID, in: channelID)])
        stream.write(try Wire.frame("channel-removed", id: 10) { $0["channel_id"] = channelID })
        await bench.until { bench.store.board == nil }
    }

    /// After a break the board of every channel is read again from `GET /v1/tasks`, and a read that fails is said under its scope.
    @Test func theBoardOfEveryChannelIsReadAgainAfterABreak() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await openTasks(bench, cards: [try card(lower)])
        try await breakStream(bench, stream)
        try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 20))
        try await bench.asked("GET /v1/tasks?limit=50").reply(.failure(.unreachable("gone")))
        await bench.until { bench.store.failed[.board(.everyChannel)] != nil }
        #expect(ids(bench) == [lower] && bench.store.board?.isRead == false)
        bench.store.retry(.board(.everyChannel))
        try await bench.asked("GET /v1/tasks?limit=50").answer(try boardPage([try card(shipping)], seq: 21))
        await bench.until { ids(bench) == [shipping] && bench.store.failed.isEmpty }
    }
}
