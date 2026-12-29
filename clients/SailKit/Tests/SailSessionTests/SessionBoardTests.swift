import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailSession
import Testing

let boardChannel = "00000000-0000-7000-8000-000000000022"
/// The recorded board's two tasks: "Ship board", and "Wire tests", which waits for it.
let shipping = "00000000-0000-7000-8000-000000000021", testing = "00000000-0000-7000-8000-000000000020"
let lower = "00000000-0000-7000-8000-000000000010", higher = "00000000-0000-7000-8000-000000000030"
let sideTask = "00000000-0000-7000-8000-000000000031", otherBoard = "00000000-0000-7000-8000-000000000032"

/// The instant `minutes` after the recorded one, as the server writes it.
func minute(_ minutes: Int) -> String {
    "2026-11-11T\(String(format: "%02d", 9 + minutes / 60)):\(String(format: "%02d", minutes % 60)):00.656Z"
}

/// The recorded card of `id`, ready since the recorded instant unless `change` says otherwise, waiting for `blockedBy`.
func card(_ id: String, in channel: String = boardChannel, blockedBy: [String] = [], _ change: (inout [String: Any]) -> Void = { _ in }) throws -> [String: Any] {
    let recorded = try Goldens.object("wire/board.json")["response"] as? [String: Any]
    var thread = ((recorded?["body"] as? [String: Any])?["cards"] as? [[String: Any]])?.first?["thread"] as? [String: Any] ?? [:]
    thread["id"] = id
    thread["channel_id"] = channel
    var task = thread["task"] as? [String: Any] ?? [:]
    task["waits_for"] = blockedBy
    change(&task)
    thread["task"] = task
    return ["thread": thread, "blocked_by": blockedBy]
}

/// A recorded `task.changed` of thread `id`, ready since the recorded instant unless `change` says otherwise.
func taskChanged(_ id: String, in channel: String = boardChannel, at event: Int, _ change: (inout [String: Any]) -> Void = { _ in }) throws -> [UInt8] {
    try Wire.frame("task-changed", id: event) { frame in
        frame["thread_id"] = id
        frame["channel_id"] = channel
        var task = frame["object"] as? [String: Any] ?? [:]
        task["limit"] = nil
        change(&task)
        frame["object"] = task
    }
}

/// Opens the board and answers its first page at `cursor` with `cards`, the last page unless `next` names one after.
@MainActor
func openBoard(_ bench: Bench, of channel: String = boardChannel, at cursor: Int = 9, cards: [[String: Any]], next: String? = nil) async throws {
    bench.store.open(board: .channel(channel))
    try await bench.asked("GET /v1/channels/\(channel)/board?limit=50").answer(try boardPage(cards, next: next, seq: cursor))
    await bench.until { bench.store.board?.isRead == true }
}

/// The recorded first page of the board, true at `seq`, holding `cards`, the last page unless `next` names one after.
func boardPage(_ cards: [[String: Any]], next: String? = nil, seq: Int) throws -> HTTPResponse {
    try Wire.answer("board", seq: seq) { page in
        page["cards"] = cards
        page["next"] = next
    }
}

/// The recorded thread `id` of the board's channel, read alone, ready since the recorded instant unless `change` says otherwise.
func boardThread(_ id: String, seq: Int, _ change: (inout [String: Any]) -> Void = { _ in }) throws -> HTTPResponse {
    let task = try card(id, change)["thread"] as? [String: Any]
    return try Wire.answer("thread", seq: seq) { thread in
        (thread["id"], thread["channel_id"], thread["task"]) = (id, boardChannel, task?["task"])
    }
}

@MainActor
func ids(_ bench: Bench) -> [String] {
    bench.store.board?.cards.map(\.thread.id) ?? []
}

/// The open board: read a page at a time in the server's order and held at its cursor, kept true by `task.changed` and
/// `task.removed` alone, each card in its task's place and held only where the pages read reach, each card's blockers kept as the
/// tasks it waits for change, grouped by stage with what waits on the person apart, and read again after a break unless it was
/// opened again meanwhile.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SessionBoardTests {
    @Test func aBoardIsReadAPageAtATimeAndHeldWhileItShows() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        bench.store.open(board: .channel(boardChannel))
        #expect(bench.store.board?.isRead == false)
        try await bench.asked("GET /v1/channels/\(boardChannel)/board?limit=50").answer(try Wire.answer("board", seq: 9))
        await bench.until { bench.store.board?.isRead == true }
        #expect(ids(bench) == [testing] && bench.store.board?.cards.first?.blockedBy == [shipping] && bench.store.board?.more == true)
        bench.store.open(board: .channel(boardChannel))
        bench.store.moreCards()
        let next = try #require(bench.store.board?.next)
        try await bench.asked("GET /v1/channels/\(boardChannel)/board?before=\(next)&limit=50").answer(try Wire.answer("board-next-page", seq: 9))
        await bench.until { ids(bench).count == 2 }
        #expect(ids(bench) == [shipping, testing], "two ready since the same instant, the greater thread id first (the recorded ids are made after)")
        #expect(bench.store.board?.more == false && bench.desk.asked.count == 0, "held while it shows: opening it again asks nothing")
        bench.store.closeBoard()
        #expect(bench.store.board == nil && bench.store.boardColumns() == nil)
    }

    /// Pulled, a board held is read again from its first page, the cards it holds standing until the page answers in their place;
    /// asked while a read is on its way, or of a board not held at a cursor, it asks nothing more. The next page's token is told, so
    /// a screen asks for a page each time it moves on.
    @Test func aBoardHeldIsReadAgainFromItsFirstPageWhenThePersonAsks() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await openBoard(bench, cards: [try card(shipping)], next: "page-2")
        #expect(bench.store.board?.nextPage == "page-2")
        bench.store.readBoardAgain()
        #expect(ids(bench) == [shipping], "the cards stand while the page is read")
        bench.store.readBoardAgain()
        try await bench.asked("GET /v1/channels/\(boardChannel)/board?limit=50").answer(try boardPage([try card(testing)], seq: 12))
        await bench.until { ids(bench) == [testing] }
        #expect(bench.store.board?.nextPage == nil && bench.desk.asked.count == 0, "asked once")
    }

    /// A pull reads the board's first page with its cards standing at their cursor, and returns as the page lands in their place or
    /// fails; with no board open it asks nothing.
    @Test func aPullOfTheBoardEndsAsItsPageLandsOrFails() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        await bench.store.refreshBoard()
        #expect(bench.desk.asked.count == 0, "no board open: nothing asked, nothing waited for")
        try await openBoard(bench, cards: [try card(shipping)], next: "page-2")
        let landing = Task { await bench.store.refreshBoard() }
        let asked = try await bench.asked("GET /v1/channels/\(boardChannel)/board?limit=50")
        #expect(ids(bench) == [shipping] && bench.store.board?.at == Cursor(9), "the cards stand at their cursor while the page is read")
        asked.answer(try boardPage([try card(testing)], seq: 12))
        await landing.value
        #expect(ids(bench) == [testing] && bench.store.board?.at == Cursor(12) && bench.store.board?.nextPage == nil)
        let failing = Task { await bench.store.refreshBoard() }
        try await bench.asked("GET /v1/channels/\(boardChannel)/board?limit=50").reply(.failure(.unreachable("gone")))
        await failing.value
        #expect(ids(bench) == [testing] && bench.store.failed[.board(.channel(boardChannel))] == nil, "a board held stays, its pull's failure unsaid")
    }

    /// The connection breaks while a pull's page is on its way: the pull returns as everything is read again, the board with it,
    /// and the page's late answer is held by nothing.
    @Test func aPullOfTheBoardEndsWhenTheConnectionBreaksUnderIt() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await openBoard(bench, cards: [try card(shipping)])
        let pull = Task { await bench.store.refreshBoard() }
        let unanswered = try await bench.asked("GET /v1/channels/\(boardChannel)/board?limit=50")
        stream.writer.finish()
        await bench.until { bench.store.connection == .reconnecting }
        bench.store.reconnectNow()
        let me = try await bench.asked("GET /v1/me")
        await pull.value
        unanswered.answer(try boardPage([try card(testing)], seq: 3))
        me.answer(try Wire.answer("me", seq: 20))
        try await bench.asked("GET /v1/channels/\(boardChannel)/board?limit=50").answer(try boardPage([try card(shipping), try card(testing)], seq: 20))
        await bench.until { bench.store.board?.at == Cursor(20) }
        #expect(Set(ids(bench)) == [shipping, testing] && bench.store.pulls.isEmpty, "the read after the break holds the board, the pull's page nothing")
    }

    @Test func aBoardReadThatFailedIsSaidAndAskedAgain() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        bench.store.open(board: .channel(boardChannel))
        try await bench.asked("GET /v1/channels/\(boardChannel)/board?limit=50").reply(.failure(.unreachable("gone")))
        await bench.until { bench.store.failed[.board(.channel(boardChannel))] != nil }
        bench.store.retry(.board(.channel(boardChannel)))
        #expect(bench.store.failed[.board(.channel(boardChannel))] == nil)
        try await bench.asked("GET /v1/channels/\(boardChannel)/board?limit=50").answer(try Wire.answer("board", seq: 9))
        await bench.until { bench.store.board?.isRead == true }
        #expect(ids(bench) == [testing])
    }

    /// The next page is asked apart from the first: a board shut and opened again while its next page is on its way reads its first
    /// page, and the next page's answer, for a board no longer held at a cursor, is not placed.
    @Test func aBoardOpenedAgainWhileItsNextPageIsOnItsWayReadsItsFirstPage() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await openBoard(bench, cards: [try card(higher)], next: "past")
        bench.store.moreCards()
        let more = try await bench.asked("GET /v1/channels/\(boardChannel)/board?before=past&limit=50")
        bench.store.closeBoard()
        bench.store.open(board: .channel(boardChannel))
        let first = try await bench.asked("GET /v1/channels/\(boardChannel)/board?limit=50")
        more.answer(try boardPage([try card(lower)], seq: 10))
        first.answer(try boardPage([try card(shipping)], seq: 11))
        await bench.until { bench.store.board?.isRead == true }
        #expect(ids(bench) == [shipping] && bench.store.failed.isEmpty)
    }

    /// A board's first page, answered after another board was opened, is not placed on it; the first board opened again is read.
    @Test func aPageOfABoardLetGoIsNotPlacedOnTheBoardOpenedSince() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        bench.store.open(board: .channel(boardChannel))
        let first = try await bench.asked("GET /v1/channels/\(boardChannel)/board?limit=50")
        try await openBoard(bench, of: otherBoard, cards: [try card(lower, in: otherBoard)])
        first.answer(try boardPage([try card(higher)], seq: 10))
        await bench.until { bench.store.running == 1 }
        #expect(bench.store.board?.scope == .channel(otherBoard) && ids(bench) == [lower])
        bench.store.open(board: .channel(boardChannel))
        try await bench.asked("GET /v1/channels/\(boardChannel)/board?limit=50").answer(try boardPage([try card(higher)], seq: 12))
        await bench.until { ids(bench) == [higher] }
    }

    /// A task change comes as `task.changed` alone: the card, the list's row and the open thread take it, and a change at or below
    /// what each was read at is not applied again.
    @Test func aTaskChangeIsAppliedToItsCardItsRowAndTheOpenThreadOnceEach() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await bench.open(channel: channelID, at: 9)
        try await bench.open(thread: threadID, at: 9)
        try await openBoard(bench, of: channelID, cards: [try card(threadID, in: channelID)])
        stream.write(try taskChanged(threadID, in: channelID, at: 9) { $0["stage"] = "done" })
        stream.write(try taskChanged(threadID, in: channelID, at: 10) { ($0["stage"], $0["stage_at"]) = ("in_review", minute(5)) })
        await bench.until { bench.store.cursor == Cursor(10) }
        let review = try #require(bench.store.board?.cards.first?.thread.task)
        #expect(review.stage == .known(.inReview) && bench.store.thread?.task == review)
        #expect(bench.store.threads[channelID]?.first { $0.id == threadID }?.task == review)
        stream.write(try Wire.frame("task-removed", id: 11) { ($0["thread_id"], $0["channel_id"]) = (threadID, channelID) })
        await bench.until { bench.store.cursor == Cursor(11) }
        #expect(ids(bench).isEmpty && bench.store.thread?.task == nil && bench.store.threads[channelID]?.first { $0.id == threadID }?.task == nil)
        #expect(bench.desk.asked.count == 0, "a task change asks nothing of a thread held")
    }

    /// Each card stands where its own task puts it: a card whose stage changes goes to the top of its new column at once, and one
    /// dropped leaves the board.
    @Test func aCardMovesToTheTopOfItsNewColumnAtOnceAndADroppedOneLeaves() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        let review = try card(sideTask) { ($0["stage"], $0["stage_at"]) = ("in_review", minute(2)) }
        try await openBoard(bench, cards: [try card(higher) { $0["stage_at"] = minute(3) }, try card(lower), review])
        #expect(ids(bench) == [higher, lower, sideTask])
        stream.write(try taskChanged(lower, at: 10) { ($0["stage"], $0["stage_at"]) = ("in_review", minute(4)) })
        await bench.until { ids(bench) == [higher, lower, sideTask] && bench.store.cursor == Cursor(10) }
        stream.write(try taskChanged(sideTask, at: 11) { ($0["stage"], $0["stage_at"]) = ("in_progress", minute(5)) })
        await bench.until { ids(bench) == [higher, sideTask, lower] }
        stream.write(try taskChanged(higher, at: 12) { ($0["stage"], $0["stage_at"]) = ("dropped", minute(6)) })
        await bench.until { ids(bench) == [sideTask, lower] }
        #expect(bench.desk.asked.count == 0)
    }

    /// While a page is left, the board holds the cards at or before the last card read and none after it: one that moves past it is
    /// let go, one that moves above it is read alone and held, one put on the board by an answer past it is not held, and the page
    /// after holds the rest, none twice and none lost.
    @Test func aCardCrossingThePagesBoundaryIsLetGoOrReadAndHeld() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await openBoard(bench, cards: [try card(higher) { $0["stage_at"] = minute(5) }, try card(shipping) { $0["stage_at"] = minute(4) }], next: "past")
        stream.write(try taskChanged(higher, at: 10) { ($0["stage"], $0["stage_at"]) = ("done", minute(6)) })
        await bench.until { ids(bench) == [shipping] }
        stream.write(try taskChanged(lower, at: 11) { $0["stage_at"] = minute(7) })
        try await bench.asked("GET /v1/threads/\(lower)").answer(try boardThread(lower, seq: 11) { $0["stage_at"] = minute(7) })
        await bench.until { ids(bench) == [lower, shipping] }
        bench.store.change(task: sideTask, TaskChange())
        try await bench.asked("PUT /v1/threads/\(sideTask)/task").answer(try boardThread(sideTask, seq: 12) { $0["stage_at"] = minute(1) })
        await bench.until { bench.store.taskWrites.isEmpty }
        #expect(ids(bench) == [lower, shipping], "a card the pages read do not reach is not held")
        bench.store.moreCards()
        let rest = [try card(sideTask) { $0["stage_at"] = minute(1) }, try card(higher) { ($0["stage"], $0["stage_at"]) = ("done", minute(6)) }]
        try await bench.asked("GET /v1/channels/\(boardChannel)/board?before=past&limit=50").answer(try boardPage(rest, seq: 12))
        await bench.until { ids(bench).count == 4 }
        #expect(ids(bench) == [lower, shipping, sideTask, higher] && bench.store.board?.more == false)
    }

    /// A page whose last card is of a stage this app does not know ends where the last card it can place stands: no card past the
    /// pages read is taken in.
    @Test func aPageEndingInAStageThisAppDoesNotKnowKeepsItsBoundary() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        let unknown = try card(sideTask) { ($0["stage"], $0["stage_at"]) = ("parked", minute(9)) }
        try await openBoard(bench, cards: [try card(higher) { $0["stage_at"] = minute(5) }, try card(shipping) { $0["stage_at"] = minute(4) }, unknown], next: "past")
        #expect(ids(bench) == [higher, shipping])
        stream.write(try taskChanged(lower, at: 10) { ($0["stage"], $0["stage_at"]) = ("done", minute(7)) })
        await bench.until { bench.store.cursor == Cursor(10) }
        #expect(ids(bench) == [higher, shipping] && !bench.store.asking.contains(.init(scope: .card(lower))), "a card past the last placed is not read or held")
    }

    /// The Done column pages behind the active ones: a card done while the board reads its next page joins Done at its top, and the
    /// next page, read before that, is mended by the change heard after it.
    @Test func theDoneColumnPagesWhileActiveCardsChange() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        let done = try card(shipping) { ($0["stage"], $0["stage_at"]) = ("done", minute(2)) }
        try await openBoard(bench, cards: [try card(higher), done], next: "done-page")
        bench.store.moreCards()
        let more = try await bench.asked("GET /v1/channels/\(boardChannel)/board?before=done-page&limit=50")
        stream.write(try taskChanged(higher, at: 10) { ($0["stage"], $0["stage_at"]) = ("done", minute(9)) })
        stream.write(try taskChanged(lower, at: 11) { ($0["stage"], $0["stage_at"]) = ("in_review", minute(8)) })
        let row = try await bench.asked("GET /v1/threads/\(lower)")
        #expect(ids(bench) == [higher, shipping], "a card moved above the last read is read alone")
        more.answer(try boardPage([try card(lower) { ($0["stage"], $0["stage_at"]) = ("done", minute(1)) }], seq: 10))
        await bench.until { ids(bench).count == 3 }
        #expect(ids(bench) == [lower, higher, shipping], "the page read at 10 is mended by the change heard at 11")
        row.answer(try boardThread(lower, seq: 11) { ($0["stage"], $0["stage_at"]) = ("in_review", minute(8)) })
        await bench.until { bench.store.running == 1 }
        #expect(ids(bench) == [lower, higher, shipping] && bench.store.board?.cards.first?.thread.task?.stage == .known(.inReview))
    }

    /// Whether a card is blocked follows the tasks it waits for as they change, held or not: the read says it of each, and a
    /// `task.changed` of any task of the channel says it of that one.
    @Test func aCardIsBlockedByEachTaskItWaitsForUntilThatTaskIsDone() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await openBoard(bench, cards: [try card(higher, blockedBy: [lower])], next: "past")
        #expect(bench.store.board?.cards.first?.blockedBy == [lower])
        stream.write(try taskChanged(lower, at: 10) { $0["stage"] = "done" })
        await bench.until { bench.store.board?.cards.first?.blockedBy == [] }
        stream.write(try taskChanged(lower, at: 11))
        await bench.until { bench.store.board?.cards.first?.blockedBy == [lower] }
        #expect(ids(bench) == [higher] && bench.desk.asked.count == 0, "a task past the pages read joins no card and is read for nothing")
    }

    /// A task newly waited for that nothing has told of is read alone, once, for whether it is done; one whose read keeps failing is
    /// asked no more than three times until the board is read again.
    @Test func aTaskNewlyWaitedForThatNothingToldOfIsReadAloneForWhetherItIsDone() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await openBoard(bench, cards: [try card(testing)], next: "past")
        stream.write(try taskChanged(testing, at: 10) { $0["waits_for"] = [lower] })
        try await bench.asked("GET /v1/threads/\(lower)").answer(try boardThread(lower, seq: 12) { $0["stage"] = "done" })
        await bench.until { bench.store.board?.cards.first?.blockedBy == [] }
        #expect(ids(bench) == [testing], "past the pages read, it joins no card")
        for event in 13 ... 15 {
            stream.write(try taskChanged(testing, at: event) { $0["waits_for"] = [lower, sideTask] })
            try await bench.asked("GET /v1/threads/\(sideTask)").reply(.failure(.unreachable("gone")))
            await bench.until { bench.store.board?.failedReads[sideTask] == event - 12 }
        }
        stream.write(try taskChanged(testing, at: 16) { $0["waits_for"] = [lower, sideTask] })
        await bench.until { bench.store.cursor == Cursor(16) }
        #expect(bench.desk.asked.count == 0 && bench.store.board?.cards.first?.blockedBy == [sideTask])
    }

    /// What was told of a task before a break is not trusted after it: a task done while the stream was down, which the board read
    /// again does not reach, is read alone when a card comes to wait for it.
    @Test func whatWasToldOfATaskBeforeABreakIsAskedAgainAfterIt() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await openBoard(bench, cards: [try card(higher, blockedBy: [lower]), try card(testing)], next: "past")
        try await breakStream(bench, stream)
        try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 20))
        try await bench.asked("GET /v1/channels/\(boardChannel)/board?limit=50").answer(try boardPage([try card(testing)], next: "past", seq: 20))
        let again = try #require(await bench.desk.opened.next())
        again.write(Wire.hello(), Wire.live(cursor: 20), try taskChanged(testing, at: 21) { $0["waits_for"] = [lower] })
        try await bench.asked("GET /v1/threads/\(lower)").answer(try boardThread(lower, seq: 21) { $0["stage"] = "done" })
        await bench.until { bench.store.board?.cards.first?.blockedBy == [] }
    }

    /// Needs you is a field, not a stage: a task that waits on the person is shown under it alone, with its stage.
    @Test func whatWaitsOnThePersonIsShownUnderNeedsYouAlone() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        let mine = try card(higher) { ($0["needs"], $0["stage"]) = (bob, "in_progress") }
        let theirs = try card(shipping) { ($0["needs"], $0["stage"]) = (ada, "in_progress") }
        try await openBoard(bench, cards: [try card(testing), mine, theirs])
        let columns = try #require(bench.store.boardColumns())
        #expect(columns.needsYou.map(\.thread.id) == [higher] && columns.needsYou.first?.thread.task?.stage == .known(.inProgress))
        #expect(columns.stages.map(\.stage) == [.ready, .inProgress, .inReview, .done])
        #expect(columns.stages.map { $0.cards.map(\.thread.id) } == [[testing], [shipping], [], []])
    }

    /// A thread taken away takes its card with it.
    @Test func aThreadTakenAwayTakesItsCard() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await openBoard(bench, of: channelID, cards: [try card(threadID, in: channelID)])
        stream.write(try Wire.frame("thread-removed", id: 10) { frame in
            var thread = frame["object"] as? [String: Any] ?? [:]
            thread["id"] = threadID
            (frame["object"], frame["thread_id"]) = (thread, threadID)
        })
        await bench.until { ids(bench).isEmpty }
    }

    /// After a break the board is read again and held in place of what was; a read again whose board was opened again meanwhile is
    /// not placed over the newer read.
    @Test func aBoardIsReadAgainAfterABreakUnlessItWasOpenedAgainMeanwhile() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await openBoard(bench, cards: [try card(testing)])
        try await breakStream(bench, stream)
        try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 20))
        let again = try await bench.asked("GET /v1/channels/\(boardChannel)/board?limit=50")
        bench.store.closeBoard()
        bench.store.open(board: .channel(boardChannel))
        try await bench.asked("GET /v1/channels/\(boardChannel)/board?limit=50").answer(try boardPage([try card(shipping)], seq: 21))
        await bench.until { ids(bench) == [shipping] }
        again.answer(try boardPage([try card(testing)], seq: 20))
        _ = try #require(await bench.desk.opened.next())
        #expect(ids(bench) == [shipping] && bench.store.board?.at == Cursor(21))
    }

    /// A board read again on its second page's break: the first page is read again in place of both, and its next page asked anew.
    @Test func aBoardReadAgainAfterABreakIsReadFromItsFirstPageAndAFailureLeavesItAtNoCursor() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await openBoard(bench, cards: [try card(testing)], next: "past")
        bench.store.moreCards()
        try await bench.asked("GET /v1/channels/\(boardChannel)/board?before=past&limit=50").answer(try boardPage([try card(lower)], seq: 9))
        await bench.until { ids(bench).count == 2 }
        try await breakStream(bench, stream)
        try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 20))
        try await bench.asked("GET /v1/channels/\(boardChannel)/board?limit=50").answer(try boardPage([try card(shipping)], next: "later", seq: 20))
        let opened = try #require(await bench.desk.opened.next())
        #expect(ids(bench) == [shipping] && bench.store.board?.at == Cursor(20) && bench.store.board?.next == "later")
        try await breakStream(bench, opened)
        try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 30))
        try await bench.asked("GET /v1/channels/\(boardChannel)/board?limit=50").reply(.failure(.unreachable("gone")))
        await bench.until { bench.store.failed[.board(.channel(boardChannel))] != nil }
        #expect(ids(bench) == [shipping] && bench.store.board?.isRead == false)
    }
}
