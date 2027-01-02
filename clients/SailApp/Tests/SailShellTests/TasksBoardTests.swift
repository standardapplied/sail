import AppKit
import Foundation
import SailAPI
import SailControls
import SailDesign
import SailKitTestSupport
import SailLook
import SailSession
@testable import SailShell
import SwiftUI
import Testing

/// Tasks, the board across channels: the model alone, its columns given (where the keys walk and what Return and a click open); and
/// over the store, the store over recorded answers a test gives through the real path, in a window never ordered in: the whole card
/// taken and the board of every channel held only while it shows, each card naming its channel, a card's thread opened in its
/// channel, a change heard live, a card's menu sent as the channel's board sends it, and a read that failed, or a sign-in the server
/// ended, said in the columns' place with what mends it.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct TasksBoardTests {
    typealias Bench = ChannelsViewTests.Bench
    static let first = "GET /v1/tasks?limit=50"
    static let design = "00000000-0000-7000-8000-000000000040", fix = "00000000-0000-7000-8000-000000000019", notes = "00000000-0000-7000-8000-000000000020"
    static let channels = [ChannelsViewTests.app, ["id": design, "name": "design", "agents_paused": false, "unread": false]]

    /// A card of the recorded board of channel `channel`, as ``BoardPaneTests/card(_:_:_:accountable:claimant:needs:waitsFor:blockedBy:)`` makes one.
    static func card(_ id: String, _ title: String, _ stage: String, in channel: String = Wire.channel, claimant: String? = nil) throws -> [String: Any] {
        var card = try BoardPaneTests.card(id, title, stage, accountable: ThreadPaneTests.bob, claimant: claimant)
        var thread = card["thread"] as? [String: Any] ?? [:]
        thread["channel_id"] = channel
        card["thread"] = thread
        return card
    }

    /// Bob's two channels read, the first one's list and members answered, Tasks chosen, and its first page answered with `cards`.
    @discardableResult
    static func inTasks(_ bench: Bench, _ cards: [[String: Any]], people: [[String: Any]]? = nil, at cursor: Int = 5) async throws -> StreamDesk.Opened {
        let opened = try await bench.launch(channels: channels)
        try await bench.answerChannel()
        bench.view.show(.tasks)
        try await bench.asked(first).answer(try Wire.answer("tasks", seq: cursor) { body in
            body["cards"] = cards
            body["next"] = nil
            body["people"] = people
        })
        await bench.until { bench.view.tasks.said != [BoardWords.reading] }
        return opened
    }

    /// The tiles of each column shown, by their threads' ids.
    static func tiles(_ bench: Bench) -> [[String]] {
        bench.view.tasks.columns.map { $0.tiles.map(\.id) }
    }

    /// The board's first read stands its one loader, the first column's, which is gone once the board is read: the skeleton never
    /// stays beside the cards.
    @Test func theFirstReadStandsOneLoaderUntilTheBoardIsRead() async throws {
        let bench = try Bench()
        _ = try await bench.launch(channels: Self.channels)
        try await bench.answerChannel()
        bench.view.show(.tasks)
        let asked = try await bench.asked(Self.first)
        #expect(bench.view.tasks.said == [BoardWords.reading])
        #expect(await Support.until(10) { LoaderLog.shared.standing[ShellIDs.tasksLoader] != nil }, "no loader stands while the board is first read")
        let cards = [try Self.card(Self.fix, "Fix the build", "ready")]
        asked.answer(try Wire.answer("tasks", seq: 5) { body in
            body["cards"] = cards
            body["next"] = nil
        })
        #expect(await Support.until(10) { LoaderLog.shared.standing[ShellIDs.tasksLoader] == nil }, "the loader stayed once the board was read")
        #expect(bench.view.tasks.said != [BoardWords.reading])
    }

    final class Opens {
        var asked: [String] = []
    }

    static func tile(_ id: String, in channel: String = "c", pending: Bool = false) -> BoardTileFacts {
        BoardTileFacts(
            id: id, card: BoardCardFacts(title: id, claimant: nil, state: .quiet), offers: [], pending: pending, channel: BoardTileFacts.Channel(id: channel, name: channel)
        )
    }

    /// The keys stand on no card until an arrow moves them to the first; ↑ and ↓ walk a column and stop at its ends; the columns
    /// before and after are reached at the same place, or the last card there, passing a column with none, and stopping at the
    /// board's edges. Return and a click open the card's thread in its channel; a card whose write is under way opens nothing.
    @Test func theKeysWalkTheColumnsAndReturnOpens() {
        let model = TasksModel(), opens = Opens()
        model.onOpen = { channel, thread in opens.asked.append("\(channel)/\(thread)") }
        model.show(.columns([
            BoardColumnFacts(id: "needs", title: "", tiles: [Self.tile("a")]), BoardColumnFacts(id: "ready", title: "", tiles: [Self.tile("b"), Self.tile("c", in: "d")]),
            BoardColumnFacts(id: "progress", title: "", tiles: []), BoardColumnFacts(id: "review", title: "", tiles: [Self.tile("e", pending: true)]),
        ], failed: nil))
        #expect(model.keyed == nil)
        model.walk(.after)
        #expect(model.keyed == "a")
        model.walk(.up)
        model.walk(.before)
        #expect(model.keyed == "a", "the edges hold")
        model.walk(.after)
        model.walk(.down)
        model.walk(.down)
        #expect(model.keyed == "c")
        model.walk(.after)
        #expect(model.keyed == "e", "the empty column passed, the last card where the column is shorter")
        model.walk(.after)
        model.openKeyed()
        #expect(model.keyed == "e" && opens.asked.isEmpty, "a card under way opens nothing")
        model.walk(.before)
        model.walk(.down)
        model.openKeyed()
        #expect(opens.asked == ["d/c"])
        model.choose("a")
        #expect(opens.asked == ["d/c", "c/a"] && model.keyed == "a")
    }

    /// The ring is for the keys: arriving and clicking draw none, a key marks the card walked to, a click takes the mark away and
    /// leaves the keys where they stood, Tab reaching a card marks it, and coming back to the board draws none until a key does.
    @Test func theRingIsDrawnForTheKeysAloneAndAClickTakesItAway() {
        let model = TasksModel(), opens = Opens()
        model.onOpen = { channel, thread in opens.asked.append("\(channel)/\(thread)") }
        model.show(.columns([BoardColumnFacts(id: "ready", title: "", tiles: [Self.tile("a"), Self.tile("b"), Self.tile("c")])], failed: nil))
        model.takeKeys()
        #expect(model.ringed == nil)
        model.choose("b")
        model.takeKeys()
        #expect(model.keyed == "b" && model.ringed == nil, "a card clicked carries no ring on the way back")
        model.openKeyed()
        #expect(opens.asked == ["c/b"], "Return opens nothing while no card is marked")
        model.walk(.down)
        #expect(model.ringed == "b", "the first key marks the card last chosen and moves nowhere")
        model.walk(.down)
        #expect(model.ringed == "c")
        model.pointed()
        #expect(model.keyed == "c" && model.ringed == nil)
        model.walk(.up)
        #expect(model.ringed == "c", "after a click the first key marks again")
        model.walk(.up)
        #expect(model.ringed == "b")
        model.openKeyed()
        #expect(opens.asked == ["c/b", "c/b"] && model.ringed == "b", "Return is a key: it opens and takes nothing away")
        model.takeKeys()
        #expect(model.ringed == nil)
        model.stand(on: "a")
        #expect(model.ringed == "a" && model.keyed == "a")
        model.choose("a")
        #expect(model.ringed == nil)
    }

    /// The ring stands outside its card, and a lane's scroll view cuts off nothing of it: whole on every side round the first card
    /// of the first lane, round a card of the last, and round the last of a lane taller than the board, walked to.
    @Test(arguments: [(0, 1), (3, 1), (0, 12)])
    func theRingIsWholeWhereverItsCardStands(lane: Int, cards: Int) async throws {
        let model = TasksModel()
        let lanes = (0 ..< 4).map { index in
            BoardColumnFacts(id: "\(index)", title: "", tiles: index == lane ? (1 ... cards).map { Self.tile("\($0)") } : [])
        }
        model.show(.columns(lanes, failed: nil))
        let host = NSHostingView(rootView: TasksBoard(model: model).environment(\.look, .light))
        host.frame = NSRect(x: 0, y: 0, width: 1100, height: 420)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = host
        // Where the ring's sides and its middle stand across the board, in points: its card's lane, wider by the ring's reach.
        let wide = BoardMeasure.columnWidth(1100, count: 4)
        let left = Int(BoardMeasure.inset + Double(lane) * (wide + BoardMeasure.columnGap) - Halo.reach), right = left + Int(wide + 2 * Halo.reach) - 1
        let middle = (left + right) / 2
        /// The board as it draws itself now: the rows, of `x`'s column of pixels, that `ink` says are inked.
        func rows(_ x: Int, _ ink: (NSColor) -> Bool) -> [Int] {
            window.layoutIfNeeded()
            window.displayIfNeeded()
            guard let bitmap = try? Support.drawn(host, scale: 1) else { return [] }
            return (0 ..< bitmap.pixelsHigh).filter { y in bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB).map(ink) ?? false }
        }
        let dark = { (color: NSColor) in color.redComponent < 0.3 && color.greenComponent < 0.3 }
        // The cards first drawn: the board's head is over them, their boxes' edges under it.
        try #require(await Support.until { rows(middle) { $0.redComponent < 0.99 }.contains { $0 > 100 } }, "the cards never drew")
        for _ in 0 ..< cards { model.walk(.down) }
        // A side of the ring is a long run of ink, its top and bottom two inked rows a card apart.
        let whole = await Support.until {
            // Below the board's head and the column's.
            let across = rows(middle, dark).filter { $0 > 70 }
            return rows(left, dark).count > 30 && rows(right, dark).count > 30 && (across.last ?? 0) - (across.first ?? 0) > 60
        }
        #expect(whole, "the ring is cut: left \(rows(left, dark).count), right \(rows(right, dark).count), middle \(rows(middle, dark))")
    }

    /// Tasks takes the whole card: no side panel, no channel header or thread; the board of every channel is held while it shows,
    /// in the board's order, each card naming its own channel, and let go when another destination is chosen.
    @Test func tasksTakesTheWholeCardAndLeavingItLetsItGo() async throws {
        let bench = try Bench()
        try await Self.inTasks(bench, [try Self.card(Self.fix, "Fix the flaky upload", "ready"), try Self.card(Self.notes, "Write the notes", "in_review", in: Self.design)])
        let view = bench.view
        #expect(view.tasksChosen && view.shell.chosen == .tasks && !view.shell.showsSidePanel && view.place == .tasks)
        #expect(view.header?.isHidden == true && view.pane.isHidden && view.board.isHidden && !view.tasksPane.isHidden && view.tasksState == nil)
        #expect(bench.store.board?.scope == .everyChannel)
        #expect(view.tasks.columns.map(\.id) == BoardColumns.order.map(\.rawValue) && Self.tiles(bench) == [[Self.fix], [], [Self.notes], []])
        #expect(view.tasks.tile(Self.fix)?.channel?.name == "app" && view.tasks.tile(Self.notes)?.channel == BoardTileFacts.Channel(id: Self.design, name: "design"))
        view.show(.terminals)
        #expect(!view.tasksChosen && bench.store.board == nil && view.tasksPane.isHidden)
        view.show(.tasks)
        _ = try await bench.asked(Self.first)
    }

    /// A card chosen opens its thread in its channel's threads in Home, as a jump there does: Tasks left, its board let go.
    @Test func aCardOpensItsThreadInItsChannel() async throws {
        let bench = try Bench()
        try await Self.inTasks(bench, [try Self.card(Self.fix, "Fix the flaky upload", "ready")])
        bench.view.tasks.choose(Self.fix)
        #expect(bench.view.shell.destination == .home && bench.view.chosen == Wire.channel && bench.store.openThread == Self.fix)
        #expect(bench.view.place == .channel(Wire.channel, part: .threads, thread: Self.fix) && bench.store.board == nil)
        _ = try await bench.asked("GET /v1/threads/\(Self.fix)")
    }

    /// A task's change heard on the stream moves its card at once; a card's menu is sent as the channel's board sends it, the card
    /// under way meanwhile.
    @Test func aChangeHeardMovesItsCardAndTheMenuIsSent() async throws {
        let bench = try Bench()
        let stream = try await Self.inTasks(bench, [try Self.card(Self.fix, "Fix the flaky upload", "ready"), try Self.card(Self.notes, "Write the notes", "ready", in: Self.design)])
        stream.write(try Wire.frame("task-changed", id: 6) { frame in
            (frame["thread_id"], frame["channel_id"]) = (Self.notes, Self.design)
            var task = frame["object"] as? [String: Any] ?? [:]
            (task["stage"], task["stage_at"], task["limit"]) = ("done", "2026-11-11T10:00:00.656Z", nil)
            frame["object"] = task
        })
        await bench.until { Self.tiles(bench) == [[Self.fix], [], [], [Self.notes]] }
        bench.view.tasks.act(.claim, on: Self.fix)
        _ = try await bench.asked("POST /v1/threads/\(Self.fix)/task:claim")
        await bench.until { bench.view.tasks.tile(Self.fix)?.pending == true }
    }

    /// Each card names the people the server names with its page or its task's change, whatever its channel, and no one by the
    /// members of the channels Home reads: one the server has not named is Someone until it does.
    @Test func eachCardNamesThePeopleTheServerNamesWithIt() async throws {
        let bench = try Bench()
        let stream = try await Self.inTasks(bench, [
            try Self.card(Self.fix, "Fix the flaky upload", "in_progress", claimant: ThreadPaneTests.ada),
            try Self.card(Self.notes, "Write the notes", "in_progress", in: Self.design, claimant: ThreadPaneTests.bob),
        ], people: [["id": ThreadPaneTests.bob, "name": "Bob"]])
        #expect(bench.view.tasks.tile(Self.notes)?.card.claimant == "Bob" && bench.view.tasks.tile(Self.fix)?.card.claimant == SessionStore.someone)
        stream.write(try Wire.frame("task-changed", id: 6) { frame in
            (frame["thread_id"], frame["channel_id"]) = (Self.fix, Wire.channel)
            var task = frame["object"] as? [String: Any] ?? [:]
            (task["stage"], task["claimant"], task["claimed_at"], task["limit"]) = ("in_progress", ThreadPaneTests.ada, "2026-11-11T09:00:00.656Z", nil)
            task["people"] = [["id": ThreadPaneTests.ada, "name": "Ada Lovelace"], ["id": ThreadPaneTests.bob, "name": "Bob"]]
            frame["object"] = task
        })
        await bench.until { bench.view.tasks.tile(Self.fix)?.card.claimant == "Ada Lovelace" }
    }

    /// A first read that failed is said in the columns' place, and Try again reads it again; an empty board is said there too.
    @Test func aFailedReadSaysWhyAndTryAgainReadsItAgain() async throws {
        let bench = try Bench()
        try await bench.launch(channels: Self.channels)
        try await bench.answerChannel()
        bench.view.show(.tasks)
        try await bench.asked(Self.first).reply(.failure(.unreachable("The server could not be reached.")))
        await bench.until { bench.view.tasks.shows == .failed(.unreachable("The server could not be reached.")) }
        #expect(bench.view.tasksState?.action != nil)
        bench.view.tasks.tryAgain()
        try await bench.asked(Self.first).answer(try Wire.answer("board", seq: 5) { ($0["cards"], $0["next"]) = ([], nil) })
        await bench.until { bench.view.tasks.shows == .empty }
        #expect(bench.view.tasksState?.action == nil)
    }

    /// A sign-in the server ended is said in the columns' place, and its mend is signing in again.
    @Test func aSignInEndedSaysSoAndOffersToSignInAgain() async throws {
        let bench = try Bench()
        try await bench.launch(channels: Self.channels)
        try await bench.answerChannel()
        var signIns = 0
        bench.view.onSignInAgain = { signIns += 1 }
        bench.view.show(.tasks)
        try await bench.asked(Self.first).reply(.failure(.signIn(.ended)))
        await bench.until { bench.view.tasks.shows == .failed(.signIn(.ended)) }
        bench.view.tasks.tryAgain()
        #expect(signIns == 1 && bench.desk.asked.count == 0 && bench.view.tasksState?.action != nil)
    }
}
