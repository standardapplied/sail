import AppKit
import Foundation
import SailAPI
import SailControls
import SailDesign
import SailKitTestSupport
import SailLook
import SailSession
@testable import SailShell
import Testing

/// A channel's board in the Channels section over the store, the store over recorded answers a test gives through the real path and
/// a clock it holds, in a window never ordered in: the switch that shows it, what its columns and cards say, what a card offers and
/// what its writes ask, the next page, a change heard live, a card opening its thread, and the thread's task chip.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct BoardPaneTests {
    typealias Bench = ChannelsViewTests.Bench
    static let ada = ThreadPaneTests.ada, bob = ThreadPaneTests.bob
    static let board = "GET /v1/channels/\(Wire.channel)/board?limit=50"
    static let wireTests = "00000000-0000-7000-8000-000000000019", shipBoard = "00000000-0000-7000-8000-000000000020"

    /// A card of the recorded board on the channel: thread `id` titled `title`, its task in `stage`, `accountable` accountable and
    /// `claimant` holding it, waiting on `needs`, for `waitsFor`, those of them not done in `blockedBy`.
    static func card(
        _ id: String, _ title: String, _ stage: String, accountable: String = ada, claimant: String? = nil, needs: String = "nobody", waitsFor: [String] = [],
        blockedBy: [String] = []
    ) throws -> [String: Any] {
        let page = try Goldens.object("wire/board.json")
        let body = (page["response"] as? [String: Any])?["body"] as? [String: Any]
        var card = try #require((body?["cards"] as? [[String: Any]])?.first)
        var thread = card["thread"] as? [String: Any] ?? [:]
        thread["id"] = id
        thread["title"] = title
        thread["channel_id"] = Wire.channel
        thread["task"] = task(stage, accountable: accountable, claimant: claimant, needs: needs, waitsFor: waitsFor)
        card["thread"] = thread
        card["blocked_by"] = blockedBy
        return card
    }

    static func task(_ stage: String, accountable: String = ada, claimant: String? = nil, needs: String = "nobody", waitsFor: [String] = [], at: String = "2026-11-11T09:00:00.656Z") -> [String: Any] {
        var task: [String: Any] = ["stage": stage, "stage_at": at, "accountable": accountable, "needs": needs, "waits_for": waitsFor]
        if let claimant {
            task["claimant"] = claimant
            task["claimed_at"] = at
        }
        return task
    }

    /// The recorded thread `name` answered as thread `id` of the channel titled `title`, its task `task` (none: off the board).
    static func thread(_ name: String, _ id: String, _ title: String, task: [String: Any]?, seq: Int) throws -> HTTPResponse {
        try Wire.answer(name, seq: seq) { body in
            body["id"] = id
            body["title"] = title
            body["channel_id"] = Wire.channel
            body["task"] = task
            body["claim_token"] = nil
        }
    }

    /// The section launched as Bob, Board chosen on the header's switch, and its first page answered with `cards` at `cursor`,
    /// `next` the token of a page after.
    @discardableResult
    static func onTheBoard(_ bench: Bench, _ cards: [[String: Any]], next: String? = nil, at cursor: Int = 5) async throws -> StreamDesk.Opened {
        let opened = try await ThreadPaneTests.launch(bench, as: bob)
        #expect(bench.view.pick(.board))
        try await bench.asked(board).answer(try Wire.answer("board", seq: cursor) { body in
            body["cards"] = cards
            body["next"] = next
        })
        await bench.until { bench.view.board.board.said != ["reading"] }
        bench.view.layoutSubtreeIfNeeded()
        return opened
    }

    static func said(_ bench: Bench) -> [String] {
        bench.view.board.board.said
    }

    static func tile(_ bench: Bench, _ id: String) throws -> BoardTile {
        try #require(bench.view.board.board.tile(id), "no card of \(id): \(said(bench))")
    }

    /// The item of `title` chosen in the menu of `id`'s card.
    static func choose(_ title: String, on id: String, _ bench: Bench) throws {
        let menu = try #require(try tile(bench, id).card.menu, "\(id)'s card offers nothing")
        let index = try #require(menu.items.firstIndex { $0.title == title }, "\(id)'s card offers \(menu.items.map(\.title)), not \(title)")
        menu.performActionForItem(at: index)
    }

    /// Board shows the channel's board in place of its threads and the thread, which the store holds open only while it shows: its
    /// heads over skeleton cards until its first page answers, Threads letting it go, Board reading it again.
    @Test func theSwitchShowsTheBoardAndLeavingItLetsItGo() async throws {
        let bench = try Bench()
        try await ThreadPaneTests.launch(bench, as: Self.bob)
        let view = bench.view
        #expect(view.part == .threads && view.header?.parts?.chosen == .threads && view.board.isHidden && bench.store.board == nil)
        #expect(view.pick(.board))
        #expect(view.header?.parts?.chosen == .board && view.threads.isHidden && view.pane.isHidden && !view.board.isHidden && Self.said(bench) == ["reading"])
        #expect(view.board.shows == .reading([Status(.ready), Status(.inProgress), Status(.inReview), Status(.done)]), "the heads read lead with their stages' glyphs")
        view.layoutSubtreeIfNeeded()
        #expect(view.board.frame.minX == view.threads.frame.minX && view.board.frame.maxX == view.pane.frame.maxX && view.board.frame.minY == ChannelHeaderMeasure.height)
        try await bench.asked(Self.board).answer(try Wire.answer("board", seq: 5) { body in
            body["cards"] = []
            body["next"] = nil
        })
        await bench.until { Self.said(bench) == [BoardWords.empty] }
        #expect(view.pick(.threads))
        #expect(bench.store.board == nil && !view.threads.isHidden && view.board.isHidden)
        #expect(view.pick(.board))
        let cards = [try Self.card(Self.wireTests, "Wire tests", "ready")]
        try await bench.asked(Self.board).answer(try Wire.answer("board", seq: 6) { body in
            body["cards"] = cards
            body["next"] = nil
        })
        await bench.until { Self.said(bench) == ["Ready 1: Wire tests · Unclaimed", "In progress 0", "In review 0", "Done 0"] }
        #expect(bench.view.board.board.columns.map { $0.head?.glyph } == [.ready, .inProgress, .inReview, .done], "each column's head leads with its stage's glyph")
    }

    /// Each channel shows the view chosen for it last this launch, its threads at first: the board of one is let go as another's
    /// threads show, and read again when it shows again.
    @Test func eachChannelKeepsItsViewThisLaunch() async throws {
        let bench = try Bench()
        let web: [String: Any] = ["id": "00000000-0000-7000-8000-000000000010", "name": "web", "agents_paused": false, "unread": false]
        try await bench.launch(channels: [ChannelsViewTests.app, web])
        try await bench.answerChannel()
        #expect(bench.view.pick(.board))
        try await bench.asked(Self.board).answer(try Wire.answer("board", seq: 5) { body in
            body["cards"] = []
            body["next"] = nil
        })
        await bench.until { Self.said(bench) == [BoardWords.empty] }
        bench.view.channelsPanel.onChoose("00000000-0000-7000-8000-000000000010")
        #expect(bench.view.part == .threads && bench.store.board == nil && bench.view.header?.parts?.chosen == .threads)
        _ = try await bench.asked("GET /v1/channels/00000000-0000-7000-8000-000000000010/threads?limit=50")
        bench.view.channelsPanel.onChoose(Wire.channel)
        #expect(bench.view.part == .board && bench.store.board?.channel == Wire.channel && bench.view.header?.parts?.chosen == .board)
        _ = try await bench.asked(Self.board)
    }

    /// The columns in order, Needs you first while a task waits on the person, its card saying its stage where a card says its
    /// claim; a ready card waiting for a task not done says how many; each card offers what the server takes from Bob.
    @Test func whatTheColumnsAndCardsSay() async throws {
        let bench = try Bench()
        try await Self.onTheBoard(bench, [
            try Self.card(Self.wireTests, "Wire tests", "ready", accountable: Self.bob, waitsFor: [Self.shipBoard], blockedBy: [Self.shipBoard]),
            try Self.card("00000000-0000-7000-8000-000000000030", "Ask Bob", "in_progress", claimant: Self.ada, needs: Self.bob),
            try Self.card(Self.shipBoard, "Ship board", "in_progress", accountable: Self.bob, claimant: Self.ada),
        ])
        #expect(Self.said(bench) == [
            "Needs you 1: Ask Bob · In progress · Ada Lovelace", "Ready 1: Wire tests · Waits for 1 task", "In progress 1: Ship board · Ada Lovelace", "In review 0", "Done 0",
        ])
        #expect(try Self.tile(bench, Self.wireTests).card.menu?.items.map(\.title) == ["Move to Done", "", "Drop", "Take off the Board"], "blocked, not claimed")
        #expect(try Self.tile(bench, Self.shipBoard).card.menu?.items.map(\.title) == ["Move to In review", "Move to Done", "", "Take over", "Send back to Ready"], "waited for: kept")
        #expect(try Self.tile(bench, "00000000-0000-7000-8000-000000000030").card.menu == nil, "Ada's task held by Ada offers Bob nothing")
        #expect(try Self.tile(bench, "00000000-0000-7000-8000-000000000030").card.facts.state == .needsYou)
    }

    /// Claim asks the server under a client id, the card dimmed and offering nothing while it is under way; the answer places the
    /// card in progress under Bob.
    @Test func aClaimIsDimmedWhileUnderWayAndPlacedWhenAnswered() async throws {
        let bench = try Bench()
        try await Self.onTheBoard(bench, [try Self.card(Self.wireTests, "Wire tests", "ready")])
        #expect(try Self.tile(bench, Self.wireTests).card.menu?.items.map(\.title) == ["Claim"])
        try Self.choose("Claim", on: Self.wireTests, bench)
        let asked = try await bench.asked("POST /v1/threads/\(Self.wireTests)/task:claim")
        #expect((try JSONSerialization.jsonObject(with: asked.request.body ?? Data()) as? [String: Any])?["client_id"] != nil)
        await bench.until { Self.said(bench).first == "Ready 1: Wire tests · Unclaimed, pending" }
        #expect(try !Self.tile(bench, Self.wireTests).card.isEnabled && Self.tile(bench, Self.wireTests).card.menu == nil)
        asked.answer(try Self.thread("task-claimed", Self.wireTests, "Wire tests", task: Self.task("in_progress", claimant: Self.bob), seq: 6))
        await bench.until { Self.said(bench) == ["Ready 0", "In progress 1: Wire tests · Bob", "In review 0", "Done 0"] }
        #expect(try Self.tile(bench, Self.wireTests).card.isEnabled && Self.tile(bench, Self.wireTests).card.menu?.items.map(\.title) == ["Move to In review", "Move to Done", "", "Release"])
    }

    /// A refusal is said under the card in the server's words, Discard letting it go; a write whose answer never came is not
    /// confirmed, and Ask Again sends it again as it was.
    @Test func whatBecameOfAWriteIsSaidUnderItsCard() async throws {
        let bench = try Bench()
        try await Self.onTheBoard(bench, [try Self.card(Self.wireTests, "Wire tests", "ready", accountable: Self.bob)])
        try Self.choose("Claim", on: Self.wireTests, bench)
        try await bench.asked("POST /v1/threads/\(Self.wireTests)/task:claim").answer(try Wire.answer("refusal-task-claimed", seq: 6) { body in
            body["error"] = ["code": "conflict", "field_errors": [], "message": "Ada Lovelace holds this task."]
        })
        await bench.until { Self.said(bench).first == "Ready 1: Wire tests · Unclaimed, says Ada Lovelace holds this task." }
        bench.view.layoutSubtreeIfNeeded()
        let refused = try #require(try Self.tile(bench, Self.wireTests).note)
        #expect(refused.tone == .error && refused.action?.title == ThreadWords.discard)
        refused.action?.performClick(nil)
        await bench.until { bench.store.taskWrites.isEmpty }
        #expect(try Self.tile(bench, Self.wireTests).note == nil)
        try Self.choose("Move to Done", on: Self.wireTests, bench)
        let move = try await bench.asked("PUT /v1/threads/\(Self.wireTests)/task")
        move.reply(.failure(.unreachable("The server could not be reached.")))
        await bench.until { Self.said(bench).first == "Ready 1: Wire tests · Unclaimed, not confirmed" }
        bench.view.layoutSubtreeIfNeeded()
        let unknown = try #require(try Self.tile(bench, Self.wireTests).note)
        #expect(unknown.tone == .warning && unknown.action?.title == ThreadWords.askAgain)
        unknown.action?.performClick(nil)
        let again = try await bench.asked("PUT /v1/threads/\(Self.wireTests)/task")
        #expect(again.request.body == move.request.body)
        again.answer(try Self.thread("task-changed", Self.wireTests, "Wire tests", task: Self.task("done", accountable: Self.bob), seq: 7))
        await bench.until { Self.said(bench) == ["Ready 0", "In progress 0", "In review 0", "Done 1: Wire tests · Unclaimed"] }
    }

    /// Another person's change is heard live: the card moves to the top of its new column; taken off the board, it goes.
    @Test func anotherPersonsChangeMovesACardLive() async throws {
        let bench = try Bench()
        let stream = try await Self.onTheBoard(bench, [
            try Self.card(Self.wireTests, "Wire tests", "ready"), try Self.card(Self.shipBoard, "Ship board", "done"),
        ])
        stream.write(try Wire.frame("task-changed", id: 8) { data in
            data["channel_id"] = Wire.channel
            data["thread_id"] = Self.shipBoard
            data["object"] = Self.task("ready", at: "2026-11-11T11:00:00.656Z")
        })
        await bench.until { Self.said(bench) == ["Ready 2: Ship board · Unclaimed; Wire tests · Unclaimed", "In progress 0", "In review 0", "Done 0"] }
        stream.write(try Wire.frame("task-removed", id: 9) { data in
            data["channel_id"] = Wire.channel
            data["thread_id"] = Self.wireTests
            data["object"] = Self.task("ready")
        })
        await bench.until { Self.said(bench) == ["Ready 1: Ship board · Unclaimed", "In progress 0", "In review 0", "Done 0"] }
    }

    /// While pages are left, the columns the pages read may not reach whole say no count, those they do not reach that they are not
    /// loaded yet, and the one they end in Show More; nothing asks for the next page by itself, Show More does; its failure is said over
    /// the columns and not asked again until Try Again.
    @Test func theNextPageIsAskedByShowMore() async throws {
        let bench = try Bench()
        try await Self.onTheBoard(bench, [try Self.card(Self.wireTests, "Wire tests", "ready")], next: "MjU")
        let page = "GET /v1/channels/\(Wire.channel)/board?before=MjU&limit=50"
        bench.view.layoutSubtreeIfNeeded()
        #expect(Self.said(bench) == ["Ready: Wire tests · Unclaimed; Show more", "In progress: Not loaded yet", "In review: Not loaded yet", "Done: Not loaded yet"])
        #expect(bench.desk.asked.count == 0, "nothing asks for the next page by itself")
        try #require(bench.view.board.board.columns.first).more.performClick(nil)
        try await bench.asked(page).reply(.failure(.unreachable("The server could not be reached.")))
        await bench.until { bench.view.board.board.banner != nil }
        bench.view.board.show()
        #expect(bench.desk.asked.count == 0, "a failed page is not asked again by itself")
        try #require(bench.view.board.board.banner?.action).performClick(nil)
        let cards = [try Self.card(Self.shipBoard, "Ship board", "done")]
        try await bench.asked(page).answer(try Wire.answer("board-next-page", seq: 5) { $0["cards"] = cards })
        await bench.until { Self.said(bench) == ["Ready 1: Wire tests · Unclaimed", "In progress 0", "In review 0", "Done 1: Ship board · Unclaimed"] }
        #expect(bench.view.board.board.banner == nil)
    }

    /// A failed page is forgotten with the board: shown again, it is read again from its first page, saying no failure of before;
    /// Needs you says no count while pages are left, and asks for none.
    @Test func aBoardShownAgainSaysOnlyItsOwnReads() async throws {
        let bench = try Bench()
        try await Self.onTheBoard(bench, [try Self.card(Self.wireTests, "Wire tests", "ready", needs: Self.bob)], next: "MjU")
        #expect(Self.said(bench) == ["Needs you: Wire tests · Ready", "Ready: Show more", "In progress: Not loaded yet", "In review: Not loaded yet", "Done: Not loaded yet"])
        #expect(bench.view.board.board.columns.first?.head?.glyph == .waitsOnYou, "Needs you's head leads with a wait on the person")
        #expect(bench.view.board.board.tile(Self.wireTests)?.card.glyph.status == Status(.needsYou, said: "Needs you"), "its card carries its agent's needs you")
        try #require(bench.view.board.board.columns.dropFirst().first).more.performClick(nil)
        try await bench.asked("GET /v1/channels/\(Wire.channel)/board?before=MjU&limit=50").reply(.failure(.unreachable("The server could not be reached.")))
        await bench.until { bench.view.board.board.banner != nil }
        #expect(bench.view.pick(.threads) && bench.view.pick(.board))
        #expect(bench.store.failed.isEmpty && Self.said(bench) == ["reading"])
        _ = try await bench.asked(Self.board)
    }

    /// A card clicked opens its thread in the threads, the board let go, where Board goes back to it; the thread's header line says
    /// its task, its glyph the task's stage, and the band's ⋯ offers what its task allows.
    @Test func aCardOpensItsThreadInTheThreads() async throws {
        let bench = try Bench()
        try await Self.onTheBoard(bench, [try Self.card(Wire.thread, "Launch checklist", "ready")])
        try Self.tile(bench, Wire.thread).card.performClick(nil)
        #expect(bench.view.part == .threads && bench.store.board == nil && bench.view.header?.parts?.chosen == .threads && bench.store.openThread == Wire.thread)
        try await bench.asked("GET /v1/threads/\(Wire.thread)").answer(try Wire.answer("thread", seq: 7) { $0["task"] = Self.task("ready") })
        try await bench.asked("GET /v1/threads/\(Wire.thread)/messages?limit=50").answer(try Wire.answer("thread-messages", seq: 7))
        await bench.until { bench.view.pane.actions.task != nil }
        #expect(bench.view.pane.actions.task == ThreadTask(said: "Ready", offers: [.claim]) && bench.view.pane.header?.words.stringValue == "Ready")
        #expect(bench.view.pane.header?.status == Status(.ready, said: "Ready"))
        #expect(bench.view.pick(.board))
        _ = try await bench.asked(Self.board)
    }

    /// The keys held by the threads' list are given up as the board shows (its cards take none), and a card clicked gives them to
    /// the threads, where its thread opens; while the board shows, a key reaching the hidden list chooses nothing.
    @Test func theKeysLeaveTheThreadsForTheBoardAndComeBackWithACard() async throws {
        let bench = try Bench()
        try await ThreadPaneTests.launch(bench, as: Self.bob)
        let view = bench.view, window = bench.window
        window.makeFirstResponder(view.threads.list)
        #expect(view.pick(.board))
        #expect(window.firstResponder !== view.threads.list)
        try await bench.asked(Self.board).answer(try Wire.answer("board", seq: 5) { body in
            body["cards"] = [try? Self.card(Self.shipBoard, "Ship board", "ready")].compactMap(\.self)
            body["next"] = nil
        })
        await bench.until { Self.said(bench) != ["reading"] }
        bench.view.layoutSubtreeIfNeeded()
        try Self.tile(bench, Self.shipBoard).card.performClick(nil)
        #expect(view.part == .threads && window.firstResponder === view.threads.list)
    }

    /// Off the board, the band's ⋯ offers Add to Board, which puts it there as ready and accountable to the person; the thread's
    /// header line then says it in words and its glyph, a write of it in flight on ⋯ and said on the line, and a refusal said under
    /// the line in the server's words.
    @Test func theThreadsMenuPutsItOnTheBoardAndSaysItsWrites() async throws {
        let bench = try Bench()
        try await ThreadPaneTests.launch(bench, as: Self.bob)
        try await ThreadPaneTests.open(bench)
        let header = try #require(bench.view.pane.header), actions = bench.view.pane.actions, more = actions.more
        #expect(actions.task == ThreadTask(said: nil, offers: [.addToBoard]) && header.said.isEmpty && header.status == nil)
        let add = try #require(more.menu)
        #expect(add.items.map(\.title) == ["Add to Board"])
        add.performActionForItem(at: 0)
        let put = try await bench.asked("PUT /v1/threads/\(Wire.thread)/task")
        #expect((try JSONSerialization.jsonObject(with: put.request.body ?? Data()) as? [String: Any])?.isEmpty == true)
        await bench.until { actions.task?.busy == TaskOffer.addToBoard.busy }
        #expect(more.busyWord == TaskOffer.addToBoard.busy && more.menu == nil && header.said == TaskOffer.addToBoard.busy)
        put.answer(try Self.thread("task-put", Wire.thread, "Launch checklist", task: Self.task("ready", accountable: Self.bob, waitsFor: [Self.shipBoard]), seq: 8))
        await bench.until { actions.task?.said == "Ready" }
        #expect(actions.task == ThreadTask(said: "Ready", offers: [.claim, .moveToDone, .drop, .takeOff]), "what its own fields allow: whether what it waits for is done, the server says")
        #expect(header.said == "Ready")
        #expect(header.status == Status(.ready, said: "Ready"))
        let menu = try #require(more.menu)
        menu.performActionForItem(at: try #require(menu.items.firstIndex { $0.title == "Move to Done" }))
        await bench.until { actions.task?.busy != nil }
        #expect(more.menu == nil, "a write under way offers nothing more")
        try await bench.asked("PUT /v1/threads/\(Wire.thread)/task").answer(try Wire.answer("refusal-read-only-credential", in: "http", seq: 9) { body in
            body["error"] = ["code": "read_only_credential", "field_errors": [], "message": "This credential is read-only."]
        })
        await bench.until { bench.view.pane.taskNote != nil }
        bench.view.layoutSubtreeIfNeeded()
        let note = try #require(bench.view.pane.taskNote)
        #expect(note.tone == .error && note.action?.title == ThreadWords.discard && note.frame.minY >= ThreadHeaderMeasure.height)
        note.action?.performClick(nil)
        await bench.until { bench.view.pane.taskNote == nil }
    }

    /// A board the server refuses on its read again after a break is let go by the store; shown, it is opened again, and its read
    /// refused again says why in place of the columns, never skeletons for good.
    @Test func aBoardRefusedOnItsReadAgainSaysWhy() async throws {
        let bench = try Bench()
        let stream = try await Self.onTheBoard(bench, [try Self.card(Self.wireTests, "Wire tests", "ready")])
        stream.writer.finish()
        await bench.until { bench.store.connection == .reconnecting }
        bench.store.reconnectNow()
        try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 9) { me in
            me["person"] = ["id": Self.bob, "name": "Bob"]
            me["channels"] = [["id": Wire.channel, "name": "app", "agents_paused": false, "unread": false]]
        })
        try await bench.asked(ChannelsViewTests.threads).answer(try Wire.answer("channel-threads", seq: 9))
        try await bench.asked(ChannelsViewTests.members).answer(try Wire.answer("channel-members", seq: 9))
        try await bench.asked(Self.board).answer(try Wire.answer("refusal-not-found", seq: 9))
        try await bench.asked(Self.board).answer(try Wire.answer("refusal-not-found", seq: 9))
        await bench.until { Self.said(bench) == [BoardWords.failed] }
        #expect(bench.store.board?.channel == Wire.channel && bench.view.part == .board)
    }

    /// Clicking a card while another thread is open lets that thread go before the threads show: it is not marked read on the way,
    /// though messages came in it while the board showed.
    @Test func aCardOpenedMarksNoOtherThreadRead() async throws {
        let bench = try Bench()
        let stream = try await ThreadPaneTests.launch(bench, as: Self.bob)
        try await ThreadPaneTests.open(bench)
        bench.view.pane.seen = { _ in true }
        let marks = { bench.desk.requests.withLock { $0 }.filter { $0.hasSuffix(":read") }.count }
        let before = marks()
        #expect(bench.view.pick(.board))
        stream.write(try Wire.frame("message-added", id: 9) { frame in
            var message = frame["object"] as? [String: Any] ?? [:]
            message["seq"] = 3
            message["id"] = "\(Wire.thread).3"
            frame["object"] = message
        })
        await bench.until { bench.store.messages.count == 3 }
        try await bench.asked(Self.board).answer(try Wire.answer("board", seq: 8) { body in
            body["cards"] = [try? Self.card(Self.shipBoard, "Ship board", "ready")].compactMap(\.self)
            body["next"] = nil
        })
        await bench.until { Self.said(bench) != ["reading"] }
        try Self.tile(bench, Self.shipBoard).card.performClick(nil)
        #expect(bench.store.openThread == Self.shipBoard && bench.view.part == .threads)
        for _ in 0 ..< 50 { await Task.yield() }
        #expect(marks() == before, "the thread let go was marked read: \(bench.desk.requests.withLock { $0 })")
    }
}
