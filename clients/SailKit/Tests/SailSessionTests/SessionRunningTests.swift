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

/// The recorded thread at work, its turn ended and a computer of the person's in `state` on it.
private func computing(_ id: String, activity: Int, state: String) throws -> [String: Any] {
    var thread = try atWork(id, activity: activity, turn: false)
    (thread["owner"], thread["computer"]) = (me, ["kind": "workspace", "state": state])
    return thread
}

/// The person the bench signs in.
private let me = "fde_00000000000000000000000000000002"
/// The channel the recorded threads at work are in.
private let workChannel = "00000000-0000-7000-8000-000000000091"

/// A `message.added` in thread `id` at `event`, moving its activity there.
private func message(in id: String, at event: Int) throws -> [UInt8] {
    try Wire.frame("message-added", id: event) { frame in
        var object = frame["object"] as? [String: Any] ?? [:]
        (object["thread_id"], object["event"], object["seq"], object["id"]) = (id, event, 2, "\(id).2")
        (frame["object"], frame["thread_id"], frame["channel_id"]) = (object, id, workChannel)
    }
}

/// A `channel.removed` of `channel` at `event`.
private func removed(channel: String, at event: Int) throws -> [UInt8] {
    try Wire.frame("channel-removed", id: event) { frame in
        var object = frame["object"] as? [String: Any] ?? [:]
        object["id"] = channel
        (frame["object"], frame["channel_id"]) = (object, channel)
    }
}

/// A `computer.changed` of thread `id` in `state` at `event`.
private func computer(_ id: String, _ state: String, at event: Int) throws -> [UInt8] {
    try Wire.frame("computer-changed-\(state)", id: event) { frame in
        (frame["thread_id"], frame["channel_id"]) = (id, workChannel)
    }
}

/// The answer to a read of one thread at `seq`, as `thread` says it.
private func one(_ thread: [String: Any], seq: Int) throws -> HTTPResponse {
    try Wire.answer("thread", seq: seq) { body in
        for (key, value) in thread { body[key] = value }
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

    // MARK: Events during a read, joins, messages, counts and computers

    /// A channel the person leaves while the first read is on its way: the event is applied again to the read's answer, which lists
    /// the channel's threads, so none of them stays.
    @Test func aChannelLeftWhileTheFirstReadIsOnItsWayTakesItsThreadsWithIt() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        bench.store.watchRunning()
        let reading = try await bench.asked(first)
        stream.write(try removed(channel: workChannel, at: 21))
        await bench.until { bench.store.cursor == Cursor(21) }
        reading.answer(try runningPage([try atWork(busy, activity: 12)], seq: 20))
        await bench.until { bench.store.runningThreads?.isRead == true && bench.store.reading == 0 }
        #expect(held(bench) == [])
    }

    @Test func aChannelLeftWhileANextPageIsOnItsWayTakesThatPagesThreadsWithIt() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        bench.store.watchRunning()
        try await bench.asked(first).answer(try runningPage([try atWork(busy, activity: 12)], next: "UA", seq: 20))
        await bench.until { held(bench) == [busy] }
        bench.store.moreRunning()
        let page = try await bench.asked("GET /v1/running?before=UA&limit=50")
        stream.write(try removed(channel: workChannel, at: 22))
        await bench.until { held(bench) == [] }
        page.answer(try runningPage([try atWork(late, activity: 4)], seq: 21))
        await bench.until { bench.store.reading == 0 }
        #expect(held(bench) == [] && bench.store.runningThreads?.more == false)
    }

    /// A join read again from below it asks once more and is then done; a server in the place of the first, whose cursors start
    /// lower, asks no more than one read.
    @Test func aJoinIsDoneOnceReadAboveAndAnotherServersLowerCursorsAskNoMore() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        bench.store.watchRunning()
        try await bench.asked(first).answer(try runningPage([try atWork(busy, activity: 12)], seq: 20))
        await bench.until { held(bench) == [busy] }
        stream.write(try Wire.frame("channel-added", id: 30) { frame in
            var object = frame["object"] as? [String: Any] ?? [:]
            object["id"] = workChannel
            (frame["object"], frame["channel_id"]) = (object, workChannel)
        })
        let again = try await bench.asked(first)
        #expect(held(bench) == [busy], "what is held stays shown while it is read again")
        again.answer(try runningPage([try atWork(busy, activity: 12)], seq: 25))
        try await bench.asked(first).answer(try runningPage([try atWork(busy, activity: 12), try atWork(other, activity: 9)], seq: 31))
        await bench.until { held(bench) == [busy, other] && bench.store.reading == 0 }
        #expect(await bench.clock.sleeps.next() == SessionStore.silence)
        stream.write(Wire.hello(server: "another"))
        bench.clock.advance(by: try #require(await bench.clock.sleeps.next()))
        try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 4))
        try await bench.asked(first).answer(try runningPage([try atWork(late, activity: 2)], seq: 4))
        await bench.until { held(bench) == [late] && bench.store.reading == 0 }
        #expect(bench.desk.asked.count == 0)
    }

    /// A message moves a thread held to its place by the server's order; one known to be at work past the pages read that a message
    /// moves above them is read alone and joins.
    @Test func aMessageReordersAndBringsUpAThreadKnownPastThePages() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        bench.store.watchRunning()
        try await bench.asked(first).answer(try runningPage([try atWork(busy, activity: 12), try atWork(other, activity: 9)], next: "UA", seq: 20))
        await bench.until { held(bench) == [busy, other] }
        stream.write(try message(in: other, at: 30))
        await bench.until { held(bench) == [other, busy] }
        stream.write(try changed(try atWork(late, activity: 3), at: 31))
        await bench.until { bench.store.cursor == Cursor(31) }
        #expect(held(bench) == [other, busy] && bench.store.runningThreads?.beyond == [late])
        stream.write(try message(in: late, at: 40))
        try await bench.asked("GET /v1/threads/\(late)").answer(try one(try atWork(late, activity: 40), seq: 40))
        await bench.until { held(bench) == [late, other, busy] }
        stream.write(try Wire.frame("thread-removed", id: 41) { frame in
            (frame["object"], frame["thread_id"], frame["channel_id"]) = (try? atWork(late, activity: 40), late, workChannel)
        })
        await bench.until { held(bench) == [other, busy] }
    }

    /// The server's count of what is at work is held, and one that differs from every thread held reads the first page again.
    @Test func theCountOfWhatIsAtWorkIsHeldAndADifferenceReadsTheListAgain() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        bench.store.watchRunning()
        try await bench.asked(first).answer(try runningPage([try atWork(busy, activity: 12)], seq: 20))
        await bench.until { held(bench) == [busy] }
        stream.write(try Wire.frame("counts-changed", id: 21) { $0["object"] = ["running": 2, "tasks_open": 1] })
        try await bench.asked(first).answer(try runningPage([try atWork(busy, activity: 12), try atWork(other, activity: 9)], seq: 21))
        await bench.until { held(bench) == [busy, other] }
        #expect(bench.store.me?.running == 2 && bench.store.me?.tasksOpen == 1)
        stream.write(try Wire.frame("counts-changed", id: 22) { $0["object"] = ["running": 2, "tasks_open": 1] })
        await bench.until { bench.store.cursor == Cursor(22) && bench.store.reading == 0 }
        #expect(bench.desk.asked.count == 0, "a count that agrees asks nothing")
    }

    /// A computer of the person's starting on a thread not held reads it alone to place it; stopping, with no turn, lets it go.
    @Test func aComputerStartingOrStoppingIsPlaced() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        bench.store.watchRunning()
        try await bench.asked(first).answer(try runningPage([try atWork(busy, activity: 12)], seq: 20))
        await bench.until { held(bench) == [busy] }
        stream.write(try computer(late, "starting", at: 21))
        try await bench.asked("GET /v1/threads/\(late)").answer(try one(try computing(late, activity: 5, state: "starting"), seq: 21))
        await bench.until { held(bench) == [busy, late] }
        stream.write(try computer(late, "stopped", at: 22))
        await bench.until { held(bench) == [busy] }
    }

    /// The Inbox opened on its active list after Home takes what Home holds; a reconnect reads the active list once for both.
    @Test func theActiveListIsReadOnceForHomeAndTheInbox() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        bench.store.watchNeeding()
        try await bench.asked("GET /v1/inbox?limit=50").answer(try inboxPage([try inboxItem(item1, at: 1)], open: 1, seq: 10))
        await bench.until { bench.store.needing?.isRead == true }
        bench.store.openInbox()
        #expect(items(bench) == [item1] && bench.desk.asked.count == 0)
        try await breakStream(bench, stream)
        try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 30))
        try await bench.asked("GET /v1/inbox?limit=50").answer(try inboxPage([try inboxItem(item2, at: 2)], open: 1, seq: 30))
        await bench.until { bench.store.needing?.items.map(\.id) == [item2] && items(bench) == [item2] }
        let next = try #require(await bench.desk.opened.next())
        next.write(Wire.hello(), Wire.live(cursor: 30))
        await bench.until { bench.store.connection == .live && bench.store.reading == 0 }
        #expect(bench.desk.asked.count == 0)
    }

    @Test func whatNeedsThePersonPagesOn() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        bench.store.watchNeeding()
        try await bench.asked("GET /v1/inbox?limit=50").answer(try inboxPage([try inboxItem(item3, at: 3)], next: "Ng", open: 2, seq: 10))
        await bench.until { bench.store.needing?.more == true }
        bench.store.moreNeeding()
        try await bench.asked("GET /v1/inbox?before=Ng&limit=50").answer(try inboxPage([try inboxItem(item1, at: 1)], open: 2, seq: 11))
        await bench.until { bench.store.needing?.items.map(\.id) == [item3, item1] && bench.store.needing?.more == false }
    }
}
