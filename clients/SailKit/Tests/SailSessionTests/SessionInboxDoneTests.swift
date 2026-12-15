import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailSession
import Testing

/// The items the person marked done (WIRE.md 4h, I7): a list of their own, read a page at a time the latest done first, held in place
/// of the active list and kept true by the same events (an item marked done joins it, one reopened leaves it), and a done item put
/// back open by Reopen, shown at once and placed by its answer, a refusal said in the server's words.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SessionInboxDoneTests {
    static let first = "GET /v1/inbox?state=done&limit=50"

    /// The recorded done page held: Bob's mention, done.
    private func held() async throws -> (Bench, StreamDesk.Opened) {
        let bench = Bench()
        let stream = try await bench.launch()
        bench.store.openInbox(.done)
        try await bench.asked(Self.first).answer(try Wire.answer("inbox-done-page", seq: 16))
        await bench.until { bench.store.inbox?.isRead == true }
        return (bench, stream)
    }

    /// Item `id` done `minutes` after the recorded instant.
    private func done(_ id: String, at minutes: Int) throws -> [String: Any] {
        var item = try inboxItem(id)
        (item["state"], item["done_at"]) = ("done", minute(minutes))
        return item
    }

    @Test func theItemsDoneAreAListOfTheirOwnHeldInPlaceOfTheActiveOne() async throws {
        let (bench, _) = try await held()
        #expect(bench.store.inbox?.list == .done && items(bench) == [mentionItem] && inboxOpen(bench) == 1)
        bench.store.openInbox()
        #expect(bench.store.inbox?.list == .active && items(bench).isEmpty)
        try await bench.asked("GET /v1/inbox?limit=50").answer(try Wire.answer("inbox", seq: 17))
        await bench.until { bench.store.inbox?.isRead == true }
        #expect(items(bench) == [waitsItem, mentionItem])
    }

    /// A list chosen while the other's read is on its way is read for itself, and the other's late answer is not held in it.
    @Test func aListChosenWhileTheOthersReadIsOnItsWayHoldsOnlyItsOwn() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        bench.store.openInbox()
        let active = try await bench.asked("GET /v1/inbox?limit=50")
        bench.store.openInbox(.done)
        let done = try await bench.asked(Self.first)
        let told = bench.said.count
        active.answer(try Wire.answer("inbox", seq: 11))
        await bench.until { bench.said.count > told }
        #expect(bench.store.inbox?.isRead == false && items(bench).isEmpty)
        done.answer(try Wire.answer("inbox-done-page", seq: 16))
        await bench.until { bench.store.inbox?.isRead == true }
        #expect(bench.store.inbox?.list == .done && items(bench) == [mentionItem])
    }

    /// A read of one list that fails once the other is held, or none, says nothing of the list held: what fails of a list is its own.
    @Test func aFailedReadOfTheListLetGoIsNotSaid() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        bench.store.openInbox()
        let active = try await bench.asked("GET /v1/inbox?limit=50")
        bench.store.openInbox(.done)
        let done = try await bench.asked(Self.first)
        let told = bench.said.count
        active.reply(.failure(.unreachable("gone")))
        await bench.until { bench.said.count > told }
        #expect(bench.store.failed.isEmpty)
        bench.store.closeInbox()
        done.reply(.failure(.unreachable("gone")))
        for _ in 0 ..< 50 { await Task.yield() }
        #expect(bench.store.failed.isEmpty)
    }

    /// An item marked done on another client joins the list in its place, the latest done first; one reopened there, or gone, leaves.
    @Test func theEventsKeepTheItemsDoneTrue() async throws {
        let (bench, stream) = try await held()
        stream.write(try inboxEvent("changed", try done(item1, at: 5), open: 1, at: 17))
        await bench.until { items(bench) == [item1, mentionItem] }
        stream.write(try inboxEvent("changed", try inboxItem(item1, at: 6), open: 2, at: 18))
        await bench.until { items(bench) == [mentionItem] }
        #expect(inboxOpen(bench) == 2)
        stream.write(try inboxEvent("added", try inboxItem(item2, at: 7), open: 3, at: 19))
        stream.write(try inboxRemoved(mentionItem, open: 3, at: 20))
        await bench.until { items(bench).isEmpty && inboxOpen(bench) == 3 }
    }

    /// The recorded frame of a mention marked done takes it out of the active list.
    @Test func anItemMarkedDoneElsewhereLeavesTheActiveList() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        bench.store.openInbox()
        try await bench.asked("GET /v1/inbox?limit=50").answer(try Wire.answer("inbox", seq: 11))
        await bench.until { bench.store.inbox?.isRead == true }
        stream.write(try Wire.frame("inbox-changed-done"))
        await bench.until { items(bench) == [waitsItem] }
        #expect(inboxOpen(bench) == 1)
    }

    /// Reopen leaves the list at once; its answer takes the item out with the count it carries, and an older event heard after it
    /// does not put it back.
    @Test func aReopenedItemLeavesAtOnceAndItsAnswerTakesItOut() async throws {
        let (bench, stream) = try await held()
        bench.store.reopen(item: mentionItem)
        let reopen = try await bench.asked("POST /v1/inbox/\(mentionItem):reopen")
        #expect(reopen.request.body == nil && bench.store.inboxItems()?.isEmpty == true && items(bench) == [mentionItem])
        bench.store.reopen(item: mentionItem)
        #expect(bench.desk.asked.count == 0, "one write of an item at a time")
        reopen.answer(try Wire.answer("inbox-reopened", seq: 18))
        await bench.until { bench.store.inboxWrites.isEmpty }
        #expect(items(bench).isEmpty && inboxOpen(bench) == 2)
        stream.write(try inboxEvent("changed", try done(mentionItem, at: 0), open: 1, at: 17))
        await bench.until { bench.store.cursor == Cursor(17) }
        #expect(items(bench).isEmpty && inboxOpen(bench) == 2)
    }

    /// A reopen the server refuses (the item snoozed, or its cause ended) is said in its words, the item shown as it was.
    @Test func aRefusedReopenIsSaidAndTheItemStays() async throws {
        let (bench, _) = try await held()
        bench.store.reopen(item: mentionItem)
        let words = "This item cannot be reopened: its cause has ended."
        let body = #"{"error":{"code":"conflict","message":"\#(words)"},"schema_version":1}"#
        try await bench.asked("POST /v1/inbox/\(mentionItem):reopen").answer(HTTPResponse(status: 409, body: Data(body.utf8)))
        await bench.until { bench.store.outcome(ofItem: mentionItem) != .underWay }
        #expect(bench.store.outcome(ofItem: mentionItem) == .refused(words) && bench.store.inboxItems()?.map(\.id) == [mentionItem])
    }

    /// Marked done from the active list, an item leaves it by the answer and, when the done list is chosen, is read there.
    @Test func anItemMarkedDoneHereIsReadAmongTheDone() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        bench.store.openInbox()
        try await bench.asked("GET /v1/inbox?limit=50").answer(try Wire.answer("inbox", seq: 11))
        await bench.until { bench.store.inbox?.isRead == true }
        bench.store.done(item: mentionItem)
        try await bench.asked("POST /v1/inbox/\(mentionItem):done").answer(try Wire.answer("inbox-done", seq: 16))
        await bench.until { bench.store.inboxWrites.isEmpty }
        #expect(items(bench) == [waitsItem])
        bench.store.openInbox(.done)
        try await bench.asked(Self.first).answer(try Wire.answer("inbox-done-page", seq: 16))
        await bench.until { bench.store.inbox?.isRead == true }
        #expect(items(bench) == [mentionItem] && bench.store.inbox?.items.first?.doneAt != nil)
    }
}
