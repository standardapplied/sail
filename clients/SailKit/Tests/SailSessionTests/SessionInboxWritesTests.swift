import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailSession
import Testing

/// The person's writes to inbox items: each is shown as the server will take it while it is on its way, its answer places what it
/// tells and the count it carries as a command's answer does, once whichever of the answer and its own event comes first; a `:done` of
/// an item no longer in the inbox is done; a refusal is said in the server's words; and a write whose answer never came is not known,
/// and is sent again, as it was, only when the person asks.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SessionInboxWritesTests {
    /// The recorded approval Claude Code asks of Sam.
    private let approvalItem = "00000000-0000-7000-8000-000000000017"

    /// Bob's inbox, the task that waits on him above his mention, both open, and the stream.
    private func held() async throws -> (Bench, StreamDesk.Opened) {
        let bench = Bench()
        let stream = try await bench.launch()
        bench.store.openInbox()
        try await bench.asked("GET /v1/inbox?limit=50").answer(try Wire.answer("inbox", seq: 11))
        await bench.until { bench.store.inbox?.isRead == true }
        return (bench, stream)
    }

    private let tomorrow = (try? Date.ISO8601FormatStyle().parse("2026-11-12T09:00:00Z")) ?? .distantPast

    @Test func aSnoozeIsShownAtOnceAmongTheSnoozedAndItsAnswerPlacesItWithTheCount() async throws {
        let (bench, _) = try await held()
        bench.store.snooze(item: mentionItem, until: .instant(tomorrow))
        let snooze = try await bench.asked("POST /v1/inbox/\(mentionItem):snooze")
        #expect(try object(snooze.request.body) == ["until": "2026-11-12T09:00:00.000Z"])
        #expect(bench.store.outcome(ofItem: mentionItem) == .underWay && items(bench) == [waitsItem, mentionItem])
        #expect(bench.store.inboxItems()?.map(\.state) == [.known(.open), .known(.snoozed)] && bench.store.inboxItems()?.last?.snoozedUntil == .instant(tomorrow))
        snooze.answer(try Wire.answer("inbox-snoozed", seq: 12))
        await bench.until { bench.store.inboxWrites.isEmpty }
        #expect(bench.store.inbox?.items.last?.state == .known(.snoozed) && inboxOpen(bench) == 1 && bench.store.outcome(ofItem: mentionItem) == nil)
    }

    /// Snoozed to the next reply, an item waits among the snoozed; the reply opens it again by its event, at the top.
    @Test func anItemSnoozedToTheNextReplyIsOpenAgainByTheReply() async throws {
        let (bench, stream) = try await held()
        bench.store.snooze(item: waitsItem, until: .nextReply)
        let snooze = try await bench.asked("POST /v1/inbox/\(waitsItem):snooze")
        #expect(try object(snooze.request.body) == ["until": "next_reply"])
        #expect(bench.store.inboxItems()?.map(\.id) == [mentionItem, waitsItem], "shown among the snoozed while on its way")
        snooze.answer(try Wire.answer("inbox-snoozed-next-reply", seq: 13))
        await bench.until { items(bench) == [mentionItem, waitsItem] && inboxOpen(bench) == 0 }
        stream.write(try Wire.frame("inbox-changed-replied", id: 15))
        await bench.until { items(bench) == [waitsItem, mentionItem] && inboxOpen(bench) == 1 }
    }

    @Test func aDoneItemLeavesAtOnceAndItsAnswerTakesItOutWithTheCount() async throws {
        let (bench, _) = try await held()
        bench.store.done(item: mentionItem)
        let done = try await bench.asked("POST /v1/inbox/\(mentionItem):done")
        #expect(done.request.body == nil && bench.store.inboxItems()?.map(\.id) == [waitsItem] && items(bench) == [waitsItem, mentionItem])
        done.answer(try Wire.answer("inbox-done", seq: 16))
        await bench.until { bench.store.inboxWrites.isEmpty }
        #expect(items(bench) == [waitsItem] && inboxOpen(bench) == 1)
    }

    /// The server keeps no record of what was done: a `:done` refused as not in the inbox says the item is gone, and is done.
    @Test func aDoneRefusedAsNotInTheInboxIsDone() async throws {
        let (bench, stream) = try await held()
        bench.store.done(item: mentionItem)
        try await bench.asked("POST /v1/inbox/\(mentionItem):done").answer(try Wire.answer("refusal-inbox-not-yours", seq: 0))
        await bench.until { bench.store.inboxWrites.isEmpty }
        #expect(items(bench) == [waitsItem] && bench.store.outcome(ofItem: mentionItem) == nil && inboxOpen(bench) == 2)
        stream.write(try inboxRemoved(mentionItem, open: 1, at: 16))
        await bench.until { inboxOpen(bench) == 1 }
        #expect(items(bench) == [waitsItem])
    }

    /// An agent's ask is answered in its thread or snoozed, never marked done: the server's refusal is said in its words, and the item
    /// stays as it was.
    @Test func aDoneOfAnAgentsAskIsRefusedInTheServersWordsAndTheItemStays() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        bench.store.openInbox()
        try await bench.asked("GET /v1/inbox?limit=50").answer(try Wire.answer("inbox-approval", seq: 11))
        await bench.until { bench.store.inbox?.isRead == true }
        bench.store.done(item: approvalItem)
        try await bench.asked("POST /v1/inbox/\(approvalItem):done").answer(try Wire.answer("refusal-inbox-done-ask", seq: 0))
        await bench.until { bench.store.outcome(ofItem: approvalItem) != .underWay }
        #expect(bench.store.outcome(ofItem: approvalItem) == .refused("Answer this in the thread, or snooze it."))
        #expect(bench.store.inboxItems()?.map(\.id) == [approvalItem] && items(bench) == [approvalItem] && inboxOpen(bench) == 1)
    }

    private func approval() async throws -> (bench: Bench, stream: StreamDesk.Opened) {
        let bench = Bench()
        let stream = try await bench.launch()
        bench.store.openInbox()
        try await bench.asked("GET /v1/inbox?limit=50").answer(try Wire.answer("inbox-approval", seq: 11))
        await bench.until { bench.store.inbox?.isRead == true }
        return (bench, stream)
    }

    /// An ask is answered from its row with no thread open: the item leaves at once, the answer is the ask's own, and the answer takes it out.
    @Test func anAskAnsweredFromItsRowLeavesAtOnceAndItsAnswerTakesItOut() async throws {
        let (bench, _) = try await approval()
        bench.store.answer(item: approvalItem, with: .allow)
        let answer = try await bench.asked("POST /v1/threads/00000000-0000-7000-8000-000000000014/messages/00000000-0000-7000-8000-000000000014%2E2:answer")
        #expect(try object(answer.request.body)["decision"] as? String == "allow")
        #expect(bench.store.outcome(ofItem: approvalItem) == .underWay && bench.store.inboxItems()?.isEmpty == true)
        bench.store.answer(item: approvalItem, with: .deny(nil))
        let id = try #require(try object(answer.request.body)["client_id"] as? String)
        answer.answer(try Wire.answer("ask-answered", in: "wire-next", seq: 25) { $0["client_id"] = id })
        await bench.until { bench.store.inboxWrites.isEmpty }
        #expect(items(bench).isEmpty && bench.desk.asked.count == 0)
    }

    /// A refused answer is said in the server's words and the item is back as it was, to be discarded or asked again under its client id.
    @Test func aRefusedAnswerFromARowIsSaidAndTheItemStays() async throws {
        let (bench, _) = try await approval()
        bench.store.answer(item: approvalItem, with: .allow)
        try await bench.asked("POST /v1/threads/00000000-0000-7000-8000-000000000014/messages/00000000-0000-7000-8000-000000000014%2E2:answer")
            .answer(try Wire.answer("refusal-answer-already", in: "wire-next", seq: 25))
        await bench.until { bench.store.outcome(ofItem: approvalItem) != .underWay }
        guard case .refused? = bench.store.outcome(ofItem: approvalItem) else { Issue.record("not refused"); return }
        #expect(bench.store.inboxItems()?.map(\.id) == [approvalItem])
        bench.store.discard(item: approvalItem)
        #expect(bench.store.outcome(ofItem: approvalItem) == nil)
    }

    /// An event older than the answer, heard after it, does not put the answered item back: the answer's cursor is its floor.
    @Test func anOlderEventHeardAfterAnAnswerFromARowDoesNotPutTheItemBack() async throws {
        let (bench, stream) = try await approval()
        bench.store.answer(item: approvalItem, with: .allow)
        let answer = try await bench.asked("POST /v1/threads/00000000-0000-7000-8000-000000000014/messages/00000000-0000-7000-8000-000000000014%2E2:answer")
        let id = try #require(try object(answer.request.body)["client_id"] as? String)
        answer.answer(try Wire.answer("ask-answered", in: "wire-next", seq: 25) { $0["client_id"] = id })
        await bench.until { bench.store.inboxWrites.isEmpty }
        stream.write(try Wire.frame("inbox-added-approval", id: 20))
        await bench.until { bench.store.cursor == Cursor(20) }
        #expect(items(bench).isEmpty && bench.store.inboxItems()?.isEmpty == true)
    }

    /// The same answer pressed again on a row whose answer failed is the same request: sent under the client id it had.
    @Test func theSameAnswerPressedAgainAfterAFailureKeepsItsClientID() async throws {
        let (bench, _) = try await approval()
        let path = "POST /v1/threads/00000000-0000-7000-8000-000000000014/messages/00000000-0000-7000-8000-000000000014%2E2:answer"
        bench.store.answer(item: approvalItem, with: .allow)
        let first = try await bench.asked(path)
        let id = try #require(try object(first.request.body)["client_id"] as? String)
        first.answer(try Wire.answer("refusal-answer-already", in: "wire-next", seq: 25))
        await bench.until { bench.store.inboxWrites[approvalItem]?.failed != nil }
        bench.store.answer(item: approvalItem, with: .allow)
        let again = try await bench.asked(path)
        #expect(try object(again.request.body)["client_id"] as? String == id)
        again.answer(try Wire.answer("refusal-answer-already", in: "wire-next", seq: 25))
        await bench.until { bench.store.inboxWrites[approvalItem]?.failed != nil }
        bench.store.answer(item: approvalItem, with: .deny(nil))
        let other = try await bench.asked(path)
        #expect(try object(other.request.body)["client_id"] as? String != id)
    }

    @Test func aMentionHasNoAskToAnswer() async throws {
        let (bench, _) = try await held()
        bench.store.answer(item: mentionItem, with: .allow)
        #expect(bench.store.inboxWrites.isEmpty && bench.desk.asked.count == 0)
    }

    @Test func aRefusedWriteIsSaidInTheServersWordsShowsTheItemAsItWasAndIsLetGoByThePerson() async throws {
        let (bench, _) = try await held()
        bench.store.snooze(item: mentionItem, until: .nextReply)
        try await bench.asked("POST /v1/inbox/\(mentionItem):snooze").answer(try Wire.answer("refusal-inbox-not-yours", seq: 0))
        await bench.until { bench.store.outcome(ofItem: mentionItem) != .underWay }
        #expect(bench.store.outcome(ofItem: mentionItem) == .refused("That item is not in your inbox."))
        #expect(bench.store.inboxItems()?.map(\.state) == [.known(.open), .known(.open)])
        bench.store.done(item: mentionItem)
        let done = try await bench.asked("POST /v1/inbox/\(mentionItem):done")
        done.answer(try Wire.answer("inbox-done", seq: 16))
        await bench.until { bench.store.inboxWrites.isEmpty }
        bench.store.snooze(item: waitsItem, until: .nextReply)
        try await bench.asked("POST /v1/inbox/\(waitsItem):snooze").answer(try Wire.answer("refusal-inbox-not-yours", seq: 0))
        await bench.until { bench.store.inboxWrites[waitsItem]?.failed != nil }
        bench.store.discard(item: waitsItem)
        #expect(bench.store.outcome(ofItem: waitsItem) == nil && bench.desk.asked.count == 0)
    }

    /// A write whose answer never came may be the server's: it says so, is sent again only when the person asks, as it was, and a
    /// refusal of that send leaves it not confirmed.
    @Test(arguments: [true, false])
    func aWriteWhoseAnswerNeverCameIsSentAgainOnlyWhenThePersonAsks(_ snoozing: Bool) async throws {
        let (bench, _) = try await held()
        let route = "POST /v1/inbox/\(mentionItem):\(snoozing ? "snooze" : "done")"
        if snoozing { bench.store.snooze(item: mentionItem, until: .instant(tomorrow)) } else { bench.store.done(item: mentionItem) }
        let first = try await bench.asked(route)
        first.reply(.failure(.unreachable("cut")))
        await bench.until { bench.store.outcome(ofItem: mentionItem) != .underWay }
        let unconfirmed = if case .unconfirmed? = bench.store.outcome(ofItem: mentionItem) { true } else { false }
        #expect(unconfirmed && bench.desk.asked.count == 0, "not known, and never sent again by the store")
        #expect(bench.store.inboxItems()?.map(\.id) == [waitsItem, mentionItem], "a failed write shows its item as the server last told it")
        bench.store.retry(item: mentionItem)
        let again = try await bench.asked(route)
        #expect(again.request.body == first.request.body)
        again.answer(try Wire.answer("refusal-inbox-not-yours", seq: 0) { $0["error"] = ["code": "rate_limited", "message": "Slow down.", "field_errors": [Any]()] })
        await bench.until { bench.store.inboxWrites[mentionItem]?.failed != nil }
        #expect(bench.store.inboxWrites[mentionItem]?.mayBeTaken == true)
        bench.store.retry(item: mentionItem)
        try await bench.asked(route).answer(try Wire.answer(snoozing ? "inbox-snoozed" : "inbox-done", seq: 16))
        await bench.until { bench.store.inboxWrites.isEmpty }
        #expect(inboxOpen(bench) == 1)
    }

    @Test func aSecondWriteOfAnItemIsNotSentWhileTheFirstIsOnItsWay() async throws {
        let (bench, _) = try await held()
        bench.store.snooze(item: mentionItem, until: .nextReply)
        let first = try await bench.asked("POST /v1/inbox/\(mentionItem):snooze")
        bench.store.done(item: mentionItem)
        #expect(bench.store.inboxWrites[mentionItem]?.kind == .snooze(.nextReply))
        first.answer(try Wire.answer("inbox-snoozed", seq: 12))
        await bench.until { bench.store.inboxWrites.isEmpty }
        #expect(bench.desk.asked.count == 0)
    }

    /// A write's answer and its own event, at the same cursor, place it once, whichever comes first, with the same count.
    @Test(arguments: [true, false])
    func aWritesAnswerAndItsOwnEventPlaceItOnceInEitherOrder(_ answerFirst: Bool) async throws {
        let (bench, stream) = try await held()
        bench.store.snooze(item: mentionItem, until: .instant(tomorrow))
        let snooze = try await bench.asked("POST /v1/inbox/\(mentionItem):snooze")
        if answerFirst {
            snooze.answer(try Wire.answer("inbox-snoozed", seq: 14))
            await bench.until { bench.store.inboxWrites.isEmpty }
            stream.write(try Wire.frame("inbox-changed"))
        } else {
            stream.write(try Wire.frame("inbox-changed"))
            await bench.until { bench.store.cursor == Cursor(14) }
            snooze.answer(try Wire.answer("inbox-snoozed", seq: 14))
            await bench.until { bench.store.inboxWrites.isEmpty }
        }
        await bench.until { bench.store.cursor == Cursor(14) }
        #expect(items(bench) == [waitsItem, mentionItem] && bench.store.inbox?.items.last?.state == .known(.snoozed) && inboxOpen(bench) == 1)
    }

    /// An event below a write's answer, heard after it, takes back neither the item nor the count it placed; one above it changes both.
    @Test func anOlderEventHeardAfterAWritesAnswerDoesNotUndoIt() async throws {
        let (bench, stream) = try await held()
        bench.store.snooze(item: mentionItem, until: .instant(tomorrow))
        try await bench.asked("POST /v1/inbox/\(mentionItem):snooze").answer(try Wire.answer("inbox-snoozed", seq: 14))
        await bench.until { bench.store.inboxWrites.isEmpty }
        stream.write(try inboxEvent("changed", try inboxItem(mentionItem), open: 2, at: 13))
        await bench.until { bench.store.cursor == Cursor(13) }
        #expect(bench.store.inbox?.items.last?.state == .known(.snoozed) && inboxOpen(bench) == 1)
        bench.store.done(item: waitsItem)
        try await bench.asked("POST /v1/inbox/\(waitsItem):done").answer(try Wire.answer("inbox-done", seq: 16) { $0["id"] = waitsItem })
        await bench.until { items(bench) == [mentionItem] }
        stream.write(try inboxEvent("changed", try inboxItem(waitsItem), open: 2, at: 15))
        await bench.until { bench.store.cursor == Cursor(15) }
        #expect(items(bench) == [mentionItem] && inboxOpen(bench) == 1)
        stream.write(try inboxEvent("changed", try inboxItem(mentionItem, at: 9), open: 1, at: 17))
        await bench.until { bench.store.inbox?.items.first?.state == .known(.open) }
        #expect(items(bench) == [mentionItem] && inboxOpen(bench) == 1 && bench.desk.asked.count == 0)
    }

    /// A snooze answered while the next page is on its way places its item past the pages read, so lets it go; the page, read
    /// before the snooze, does not list it, and the snooze's own event, applied again to the page, holds it among the snoozed.
    @Test func anItemSnoozedPastThePagesReadWhileTheNextIsOnItsWayIsHeldByItsEvent() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await openInbox(bench, items: [try inboxItem(item1, at: 5), try inboxItem(item2, at: 4)], next: "past", open: 2)
        bench.store.moreInbox()
        let more = try await bench.asked("GET /v1/inbox?before=past&limit=50")
        bench.store.snooze(item: item1, until: .nextReply)
        let snoozed = try inboxItem(item1, at: 5, snoozed: "next_reply")
        try await bench.asked("POST /v1/inbox/\(item1):snooze").answer(try Wire.answer("inbox-snoozed", seq: 14) { body in
            body.merge(snoozed) { $1 }
            body["inbox_open"] = 1
        })
        await bench.until { bench.store.inboxWrites.isEmpty }
        #expect(items(bench) == [item2], "past the pages read, it is let go")
        stream.write(try inboxEvent("changed", snoozed, open: 1, at: 14))
        await bench.until { bench.store.cursor == Cursor(14) }
        more.answer(try inboxPage([], open: 2, seq: 13))
        await bench.until { bench.store.inbox?.more == false }
        #expect(items(bench) == [item2, item1] && bench.store.inbox?.items.last?.state == .known(.snoozed) && inboxOpen(bench) == 1)
    }

    /// An event about an item while a write of it is on its way is applied as any is, and the write's answer, newer, is placed over it.
    @Test func anEventAboutAnItemWhileItsWriteIsOnItsWayIsAppliedAndTheAnswerPlacedOverIt() async throws {
        let (bench, stream) = try await held()
        bench.store.done(item: mentionItem)
        let done = try await bench.asked("POST /v1/inbox/\(mentionItem):done")
        stream.write(try inboxEvent("changed", try inboxItem(mentionItem, at: 9), open: 2, at: 14))
        await bench.until { items(bench) == [mentionItem, waitsItem] }
        #expect(bench.store.inboxItems()?.map(\.id) == [waitsItem], "still shown done while on its way")
        done.answer(try Wire.answer("inbox-done", seq: 16))
        await bench.until { bench.store.inboxWrites.isEmpty }
        #expect(items(bench) == [waitsItem] && inboxOpen(bench) == 1)
    }
}
