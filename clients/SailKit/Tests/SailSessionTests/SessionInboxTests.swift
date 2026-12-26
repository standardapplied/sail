import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailSession
import Testing

/// Items of the person's inbox, their ids made after the recorded ones so the greater id is the later made.
let item1 = "00000000-0000-7000-8000-000000000041", item2 = "00000000-0000-7000-8000-000000000042"
let item3 = "00000000-0000-7000-8000-000000000043", item4 = "00000000-0000-7000-8000-000000000044"
/// The recorded mention of Bob, and the task that waits on him.
let mentionItem = "00000000-0000-7000-8000-000000000028", waitsItem = "00000000-0000-7000-8000-000000000030"

/// The recorded mention of Bob as item `id`, open since `minutes` after the recorded instant, or snoozed `until` an instant or
/// `"next_reply"`.
func inboxItem(_ id: String, at minutes: Int = 0, snoozed until: String? = nil) throws -> [String: Any] {
    let page = try Goldens.object("wire/inbox.json")["response"] as? [String: Any]
    var item = try #require(((page?["body"] as? [String: Any])?["items"] as? [[String: Any]])?.last)
    item["id"] = id
    item["at"] = minute(minutes)
    if let until { (item["state"], item["snoozed_until"]) = ("snoozed", until) }
    return item
}

/// The recorded page of the inbox, true at `seq`, holding `items` and `open` of the person's open, the last page unless `next` names
/// one after.
func inboxPage(_ items: [[String: Any]], next: String? = nil, open: Int, seq: Int) throws -> HTTPResponse {
    try Wire.answer("inbox", seq: seq) { page in (page["items"], page["next"], page["inbox_open"]) = (items, next, open) }
}

/// A recorded `inbox.added` or `inbox.changed` (`type`) of `item` at `event`, the person's open count after it `open`.
func inboxEvent(_ type: String, _ item: [String: Any], open: Int, at event: Int) throws -> [UInt8] {
    try Wire.frame("inbox-\(type)", id: event) { frame in
        (frame["object"], frame["thread_id"], frame["channel_id"]) = (item.merging(["inbox_open": open]) { $1 }, item["thread_id"], item["channel_id"])
    }
}

/// A recorded `inbox.removed` of item `id` at `event`, the person's open count after it `open`.
func inboxRemoved(_ id: String, open: Int, at event: Int) throws -> [UInt8] {
    try Wire.frame("inbox-removed", id: event) { $0["object"] = ["id": id, "inbox_open": open] }
}

/// Opens the inbox and answers its first page at `cursor` with `items`, the last page unless `next` names one after.
@MainActor
func openInbox(_ bench: Bench, at cursor: Int = 9, items: [[String: Any]], next: String? = nil, open: Int = 0) async throws {
    bench.store.openInbox()
    try await bench.asked("GET /v1/inbox?limit=50").answer(try inboxPage(items, next: next, open: open, seq: cursor))
    await bench.until { bench.store.inbox?.isRead == true }
}

@MainActor
func items(_ bench: Bench) -> [String] {
    bench.store.inbox?.items.map(\.id) ?? []
}

@MainActor
func inboxOpen(_ bench: Bench) -> Int? {
    bench.store.me?.inboxOpen
}

/// The person's inbox: read a page at a time in the server's order and held at its cursor, kept true by its own events alone, each
/// item in its place and held only where the pages read reach, read again after a break; its count of open items kept true by every
/// read, answer and event whether it is open or not.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SessionInboxTests {
    @Test func anInboxIsReadAPageAtATimeAndHeldWhileItShows() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        bench.store.openInbox()
        #expect(bench.store.inbox?.isRead == false && bench.store.inboxItems() == [])
        try await bench.asked("GET /v1/inbox?limit=50").answer(try Wire.answer("inbox-first-page", seq: 11))
        await bench.until { bench.store.inbox?.isRead == true }
        #expect(items(bench) == [waitsItem] && bench.store.inbox?.more == true && inboxOpen(bench) == 2)
        bench.store.openInbox()
        bench.store.moreInbox()
        let next = try #require(bench.store.inbox?.next)
        try await bench.asked("GET /v1/inbox?before=\(next)&limit=50").answer(try Wire.answer("inbox-next-page", seq: 11))
        await bench.until { items(bench).count == 2 }
        #expect(items(bench) == [waitsItem, mentionItem], "two open at the same instant, the greater id first")
        #expect(bench.store.inbox?.more == false && bench.desk.asked.count == 0, "held while it shows: opening it again asks nothing")
        let mention = try #require(bench.store.inbox?.items.last)
        #expect(mention.threadID == "00000000-0000-7000-8000-000000000027" && mention.channelID == "00000000-0000-7000-8000-000000000026")
        bench.store.closeInbox()
        #expect(bench.store.inbox == nil && bench.store.inboxItems() == nil && inboxOpen(bench) == 2, "the count stays")
    }

    @Test func anInboxReadThatFailedIsSaidAndAskedAgain() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        bench.store.openInbox()
        try await bench.asked("GET /v1/inbox?limit=50").reply(.failure(.unreachable("gone")))
        await bench.until { bench.store.failed[.inbox(.active)] != nil }
        bench.store.retry(.inbox(.active))
        #expect(bench.store.failed[.inbox(.active)] == nil)
        try await bench.asked("GET /v1/inbox?limit=50").answer(try Wire.answer("inbox", seq: 11))
        await bench.until { bench.store.inbox?.isRead == true }
        #expect(items(bench) == [waitsItem, mentionItem])
    }

    /// The badge needs no inbox open: every inbox event carries the person's count of open items, and it replaces the one held, asking
    /// nothing.
    @Test func theCountOfOpenItemsIsKeptTrueByTheEventsWithTheInboxClosed() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        #expect(inboxOpen(bench) == 0)
        for (frame, event, open) in [("inbox-added", 9, 1), ("inbox-added-waits", 11, 2), ("inbox-changed", 14, 1), ("inbox-changed-replied", 17, 1), ("inbox-removed", 21, 1)] {
            stream.write(try Wire.frame(frame, id: event))
            await bench.until { bench.store.cursor == Cursor(event) }
            #expect(inboxOpen(bench) == open && bench.said.last == .inbox, "\(frame)")
        }
        #expect(bench.store.inbox == nil && bench.desk.asked.count == 0)
    }

    /// Another server in the place of the first starts its cursors again lower: its read of the person says the count of open items,
    /// though the count the first told was at a later cursor.
    @Test func anotherServersCountIsHeldThoughItsCursorIsLower() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        stream.write(try inboxEvent("added", try inboxItem(item1), open: 3, at: 50))
        await bench.until { inboxOpen(bench) == 3 }
        #expect(await bench.clock.sleeps.next() == SessionStore.silence)
        stream.write(Wire.hello(server: "another"))
        bench.clock.advance(by: try #require(await bench.clock.sleeps.next()))
        try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 4) { $0["inbox_open"] = 1 })
        await bench.until { inboxOpen(bench) == 1 }
    }

    /// Each item stands where its own state and `at` put it: every open item before every snoozed one, the latest first, the greater
    /// id first at the same millisecond; one snoozed goes among the snoozed at once, and one open again back among the open.
    @Test func eachItemStandsWhereItsStateAndAtPutIt() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await openInbox(bench, items: [try inboxItem(item3, at: 3), try inboxItem(item1, at: 1), try inboxItem(item2, at: 5, snoozed: "next_reply")], open: 2)
        #expect(items(bench) == [item3, item1, item2])
        stream.write(try inboxEvent("added", try inboxItem(item4, at: 1), open: 3, at: 10))
        await bench.until { items(bench) == [item3, item4, item1, item2] }
        stream.write(try inboxEvent("changed", try inboxItem(item3, at: 3, snoozed: minute(90)), open: 2, at: 11))
        await bench.until { items(bench) == [item4, item1, item2, item3] }
        stream.write(try inboxEvent("changed", try inboxItem(item2, at: 5), open: 3, at: 12))
        await bench.until { items(bench) == [item2, item4, item1, item3] }
        #expect(inboxOpen(bench) == 3 && bench.desk.asked.count == 0)
    }

    /// While a page is left, the inbox holds the items at or before the last item read and none after it: one an event places past it
    /// is let go, one it places above it is held, and the page after holds the rest, none twice and none lost.
    @Test func anItemCrossingThePagesBoundaryIsLetGoOrHeld() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await openInbox(bench, items: [try inboxItem(item1, at: 5), try inboxItem(item2, at: 4)], next: "past", open: 4)
        stream.write(try inboxEvent("added", try inboxItem(item3, at: 7), open: 5, at: 10))
        await bench.until { items(bench) == [item3, item1, item2] }
        stream.write(try inboxEvent("added", try inboxItem(item4, at: 1), open: 6, at: 11))
        await bench.until { inboxOpen(bench) == 6 }
        #expect(items(bench) == [item3, item1, item2], "an item past the pages read is not held")
        stream.write(try inboxEvent("changed", try inboxItem(item1, at: 5, snoozed: "next_reply"), open: 5, at: 12))
        await bench.until { items(bench) == [item3, item2] }
        bench.store.moreInbox()
        let rest = [try inboxItem(item4, at: 1), try inboxItem(item1, at: 5, snoozed: "next_reply")]
        try await bench.asked("GET /v1/inbox?before=past&limit=50").answer(try inboxPage(rest, open: 5, seq: 12))
        await bench.until { items(bench).count == 4 }
        #expect(items(bench) == [item3, item2, item4, item1] && bench.store.inbox?.more == false && bench.desk.asked.count == 0)
    }

    /// An `inbox.removed` takes its item out; one of an item the inbox does not hold changes only the count.
    @Test func aRemovedItemGoesAndOneNotHeldChangesOnlyTheCount() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await openInbox(bench, items: [try inboxItem(item1, at: 2), try inboxItem(item2, at: 1)], next: "past", open: 3)
        stream.write(try inboxRemoved(item1, open: 2, at: 10))
        await bench.until { items(bench) == [item2] && inboxOpen(bench) == 2 }
        stream.write(try inboxRemoved(item4, open: 1, at: 11))
        await bench.until { inboxOpen(bench) == 1 }
        #expect(items(bench) == [item2] && bench.store.inbox?.at == Cursor(11))
        var doneItem = try inboxItem(item2, at: 1)
        (doneItem["state"], doneItem["done_at"]) = ("done", minute(2))
        stream.write(try inboxEvent("changed", doneItem, open: 0, at: 12))
        await bench.until { items(bench).isEmpty && inboxOpen(bench) == 0 }
    }

    /// An event at or below what the inbox was read at is not applied again; one heard while its read was on its way is applied to the
    /// read's answer.
    @Test func anEventIsAppliedOnceAndOneHeardDuringTheReadIsAppliedToItsAnswer() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        bench.store.openInbox()
        let read = try await bench.asked("GET /v1/inbox?limit=50")
        stream.write(try inboxEvent("added", try inboxItem(item2, at: 7), open: 2, at: 10))
        stream.write(try inboxEvent("added", try inboxItem(item3, at: 8), open: 3, at: 12))
        await bench.until { bench.store.cursor == Cursor(12) }
        read.answer(try inboxPage([try inboxItem(item2, at: 7), try inboxItem(item1, at: 1)], open: 2, seq: 11))
        await bench.until { bench.store.inbox?.isRead == true }
        #expect(items(bench) == [item3, item2, item1] && inboxOpen(bench) == 3 && bench.store.inbox?.at == Cursor(12))
        stream.write(try inboxRemoved(item3, open: 9, at: 12))
        stream.write(try inboxEvent("changed", try inboxItem(item1, at: 1, snoozed: "next_reply"), open: 2, at: 13))
        await bench.until { bench.store.cursor == Cursor(13) }
        #expect(items(bench) == [item3, item2, item1] && bench.store.inbox?.items.last?.state == .known(.snoozed) && inboxOpen(bench) == 2)
    }

    /// The server could not replay what was missed (a `reset`): the inbox is read again from its first page and held in place of
    /// what was, with the count the read says; a read again that fails leaves it at no cursor, its failure said.
    @Test func anInboxIsReadAgainFromItsFirstPageWhenTheStreamCannotReplay() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await openInbox(bench, items: [try inboxItem(item1, at: 1)], next: "past", open: 1)
        #expect(await bench.clock.sleeps.next() == SessionStore.silence)
        stream.write(try Wire.frame("reset"))
        bench.clock.advance(by: try #require(await bench.clock.sleeps.next()))
        try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 20) { $0["inbox_open"] = 2 })
        try await bench.asked("GET /v1/inbox?limit=50").answer(try inboxPage([try inboxItem(item2, at: 2), try inboxItem(item1, at: 1)], open: 2, seq: 20))
        let opened = try #require(await bench.desk.opened.next())
        #expect(items(bench) == [item2, item1] && bench.store.inbox?.at == Cursor(20) && bench.store.inbox?.more == false && inboxOpen(bench) == 2)
        try await breakStream(bench, opened)
        try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 30) { $0["inbox_open"] = 2 })
        try await bench.asked("GET /v1/inbox?limit=50").reply(.failure(.unreachable("gone")))
        await bench.until { bench.store.failed[.inbox(.active)] != nil }
        #expect(items(bench) == [item2, item1] && bench.store.inbox?.isRead == false)
    }

    /// A read again whose inbox was opened again meanwhile is not placed over the newer read.
    @Test func anInboxReadAgainIsNotPlacedOverOneOpenedSince() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await openInbox(bench, items: [try inboxItem(item1)])
        try await breakStream(bench, stream)
        try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 20))
        let again = try await bench.asked("GET /v1/inbox?limit=50")
        bench.store.closeInbox()
        bench.store.openInbox()
        try await bench.asked("GET /v1/inbox?limit=50").answer(try inboxPage([try inboxItem(item2)], open: 1, seq: 21))
        await bench.until { items(bench) == [item2] }
        again.answer(try inboxPage([try inboxItem(item1)], open: 1, seq: 20))
        _ = try #require(await bench.desk.opened.next())
        #expect(items(bench) == [item2] && bench.store.inbox?.at == Cursor(21))
    }

    @Test func aStopLetsGoOfTheInboxAndTheWritesOfItems() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await openInbox(bench, items: [try inboxItem(mentionItem)], open: 1)
        bench.store.done(item: mentionItem)
        _ = try await bench.asked("POST /v1/inbox/\(mentionItem):done")
        bench.store.stop()
        #expect(bench.store.inbox == nil && bench.store.inboxWrites.isEmpty)
    }
}
