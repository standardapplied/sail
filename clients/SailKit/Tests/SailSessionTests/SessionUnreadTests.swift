import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailSession
import Testing

private let first = "GET /v1/threads?filter=unread&limit=50"
private let one = "00000000-0000-7000-8000-000000000095"
private let two = "00000000-0000-7000-8000-000000000096"
private let three = "00000000-0000-7000-8000-000000000097"

/// A page of unread threads, the recorded page's thread as each changes it, true at `seq`, the last unless `next` names one after.
private func unreadPage(_ ids: [String], next: String? = nil, seq: Int) throws -> HTTPResponse {
    try Wire.answer("running-paged", seq: seq) { page in
        let recorded = (page["threads"] as? [[String: Any]])?.first ?? [:]
        page["threads"] = ids.enumerated().map { index, id in
            var thread = recorded
            (thread["id"], thread["activity"], thread["turn"]) = (id, 50 - index, NSNull())
            thread["last"] = ["seq": 4, "author": "claude-code", "text": "Done.", "at": "2026-11-27T09:00:00.000Z"]
            thread["last_read_seq"] = 2
            return thread
        }
        page["next"] = next
    }
}

/// The person's unread threads across every channel (`GET /v1/threads?filter=unread`, WIRE.md 4zl): read each time a screen lists
/// them, what is held kept for the next showing, paged on, and let go after a break where no screen lists them.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SessionUnreadTests {
    @Test func theUnreadThreadsAreReadEachShowingAndPaged() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        bench.store.listUnread()
        #expect(bench.store.unreadThreads?.isRead == false)
        try await bench.asked(first).answer(try unreadPage([one, two], next: "U2", seq: 20))
        await bench.until { bench.store.unreadThreads?.isRead == true }
        #expect(bench.store.unread().map(\.id) == [one, two] && bench.store.unreadThreads?.more == true)
        bench.store.moreUnread()
        try await bench.asked("GET /v1/threads?filter=unread&before=U2&limit=50").answer(try unreadPage([two, three], seq: 21))
        await bench.until { bench.store.unread().count == 3 }
        #expect(bench.store.unread().map(\.id) == [one, two, three] && bench.store.unreadThreads?.more == false)
        bench.store.unlistUnread()
        bench.store.listUnread()
        #expect(bench.store.unread().map(\.id) == [one, two, three], "what is held shows while the list is read again")
        try await bench.asked(first).answer(try unreadPage([three], seq: 22))
        await bench.until { bench.store.unread().count == 1 }
        #expect(bench.store.unread().map(\.id) == [three])
    }

    @Test func aFailedReadIsSaidAndTryAgainAsksIt() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        bench.store.listUnread()
        try await bench.asked(first).answer(HTTPResponse(status: 503, body: Data()))
        await bench.until { bench.store.failed[.unread] != nil }
        #expect(bench.store.unreadThreads?.isRead == false)
        bench.store.retry(.unread)
        try await bench.asked(first).answer(try unreadPage([one], seq: 20))
        await bench.until { bench.store.unreadThreads?.isRead == true }
        #expect(bench.store.failed[.unread] == nil && bench.store.unread().map(\.id) == [one])
    }
}
