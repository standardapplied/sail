import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailSession
import Testing

private let first = "GET /v1/running?limit=50"
private let busy = "00000000-0000-7000-8000-000000000092"
private let other = "00000000-0000-7000-8000-000000000093"
private let late = "00000000-0000-7000-8000-000000000094"

/// The recorded page of threads at work, true at `seq`, holding `threads` (each the recorded thread as it changes it), the last page
/// unless `next` names one after.
private func runningPage(_ threads: [[String: Any]], next: String? = nil, seq: Int) throws -> HTTPResponse {
    try Wire.answer("running-paged", seq: seq) { page in
        let recorded = (page["threads"] as? [[String: Any]])?.first ?? [:]
        page["threads"] = threads.map { recorded.merging($0) { $1 } }
        page["next"] = next
    }
}

/// The recorded thread at work, as `change` makes it.
private func atWork(_ id: String, activity: Int, turn: Bool = true, doing: String? = nil) throws -> [String: Any] {
    let page = try Goldens.object("wire/running-paged.json")["response"] as? [String: Any]
    var thread = try #require(((page?["body"] as? [String: Any])?["threads"] as? [[String: Any]])?.first)
    (thread["id"], thread["activity"]) = (id, activity)
    var told: [String: Any] = ["agent": "claude-code", "since": "2026-11-27T09:00:00.000Z", "turn_id": "\(id).1"]
    told["doing"] = doing
    thread["turn"] = turn ? told : nil
    return thread
}

/// A `thread.changed` of `thread` at `event`.
private func changed(_ thread: [String: Any], at event: Int) throws -> [UInt8] {
    try Wire.frame("thread-changed-renamed", id: event) { frame in
        (frame["object"], frame["channel_id"], frame["thread_id"]) = (thread, thread["channel_id"], thread["id"])
    }
}

@MainActor
private func held(_ bench: Bench) -> [String] {
    bench.store.runningThreads?.threads.map(\.id) ?? []
}

/// Home's two reads across every channel: the threads at work (`GET /v1/running`), paged and kept true by each thread's own events,
/// and what needs the person (the active inbox's first page), held apart from the inbox the Inbox shows and kept true by the same
/// inbox events. Each is read once, stays held for a screen shown again, and is read again after a break.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SessionRunningTests {
    @Test func theThreadsAtWorkAreReadOncePagedAndKeptInTheServersOrder() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        bench.store.watchRunning()
        #expect(bench.store.runningThreads?.isRead == false)
        try await bench.asked(first).answer(try runningPage([try atWork(busy, activity: 12), try atWork(other, activity: 9)], next: "UA", seq: 20))
        await bench.until { bench.store.runningThreads?.isRead == true }
        #expect(held(bench) == [busy, other] && bench.store.runningThreads?.more == true)
        bench.store.watchRunning()
        bench.store.moreRunning()
        try await bench.asked("GET /v1/running?before=UA&limit=50").answer(try runningPage([try atWork(late, activity: 4)], seq: 21))
        await bench.until { held(bench).count == 3 }
        #expect(held(bench) == [busy, other, late] && bench.store.runningThreads?.more == false && bench.desk.asked.count == 0)
    }

    /// A step the agent moves to is told in place; a turn that ends lets its thread go; a turn that opens on a thread not held joins
    /// where the pages read list it, and one past them is left to its page.
    @Test func eachThreadsOwnEventsKeepTheListTrue() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        bench.store.watchRunning()
        try await bench.asked(first).answer(try runningPage([try atWork(busy, activity: 12), try atWork(other, activity: 9)], next: "UA", seq: 20))
        await bench.until { bench.store.runningThreads?.isRead == true }
        stream.write(try changed(try atWork(busy, activity: 12, doing: "Running the suites"), at: 21))
        await bench.until { bench.store.runningThreads?.threads.first?.turn?.doing == "Running the suites" }
        #expect(held(bench) == [busy, other] && bench.said.last?.contains(.running) == true)
        stream.write(try changed(try atWork(late, activity: 3), at: 22))
        stream.write(try changed(try atWork(late, activity: 10), at: 23))
        await bench.until { held(bench) == [busy, late, other] }
        stream.write(try changed(try atWork(busy, activity: 13, turn: false), at: 24))
        await bench.until { held(bench) == [late, other] }
        #expect(bench.desk.asked.count == 0)
    }

    @Test func aFailedReadIsSaidAndAskedAgainAndABreakReadsTheListAgain() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        bench.store.watchRunning()
        try await bench.asked(first).reply(.failure(.unreachable("gone")))
        await bench.until { bench.store.failed[.running] != nil }
        bench.store.retry(.running)
        try await bench.asked(first).answer(try runningPage([try atWork(busy, activity: 12)], seq: 20))
        await bench.until { held(bench) == [busy] }
        try await breakStream(bench, stream)
        try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 30) { $0["channels"] = [["id": channelID, "name": "app", "agents_paused": false, "unread": false]] })
        try await bench.asked(first).answer(try runningPage([try atWork(other, activity: 14)], seq: 30))
        await bench.until { held(bench) == [other] }
    }

    /// What needs the person is read for Home whatever the Inbox shows; the inbox's events keep both; the Inbox's own active list,
    /// held already, is taken with no request.
    @Test func whatNeedsThePersonIsHeldApartFromTheInboxAndKeptByItsEvents() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await openInbox(bench, items: [try inboxItem(item1, at: 1)], open: 1)
        bench.store.watchNeeding()
        #expect(bench.store.needing?.items.map(\.id) == [item1] && bench.desk.asked.count == 0, "the Inbox's active list, as it stands")
        bench.store.closeInbox()
        stream.write(try inboxEvent("added", try inboxItem(item2, at: 3), open: 2, at: 12))
        await bench.until { bench.store.needing?.items.map(\.id) == [item2, item1] }
        stream.write(try inboxRemoved(item1, open: 1, at: 13))
        await bench.until { bench.store.needing?.items.map(\.id) == [item2] }
        #expect(bench.store.inbox == nil && inboxOpen(bench) == 1)
    }

    @Test func whatNeedsThePersonIsReadForItselfWhileTheInboxShowsItsDoneList() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        bench.store.openInbox(.done)
        try await bench.asked("GET /v1/inbox?state=done&limit=50").answer(try Wire.answer("inbox-done-page", seq: 9))
        bench.store.watchNeeding()
        try await bench.asked("GET /v1/inbox?limit=50").answer(try inboxPage([try inboxItem(item3, at: 2)], open: 1, seq: 10))
        await bench.until { bench.store.needing?.isRead == true }
        #expect(bench.store.needing?.items.map(\.id) == [item3] && bench.store.inbox?.list == .done)
    }
}
