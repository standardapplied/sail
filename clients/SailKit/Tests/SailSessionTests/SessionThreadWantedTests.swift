import Foundation
import SailAPI
import SailDesign
import SailKitTestSupport
@testable import SailSession
import Testing

/// The thread a screen asked for stays asked for: before the store starts it waits to be read with the person; once the store lets it go
/// as gone (removed, its channel removed, or refused on a read again) it says so as the thread's failure, and asking again reads it.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SessionThreadWantedTests {
    /// The recorded removal of a thread, told of thread `id`.
    private static func removed(_ id: String) throws -> [UInt8] {
        try Wire.frame("thread-removed", id: 10) { removed in
            var object = removed["object"] as? [String: Any] ?? [:]
            object["id"] = id
            removed["object"] = object
            removed["thread_id"] = id
        }
    }

    @Test func aThreadAskedForBeforeTheStoreStartsIsReadWithThePerson() async throws {
        let bench = Bench()
        bench.store.open(thread: threadID)
        #expect(bench.store.openThread == threadID && bench.store.threadAt == nil && bench.desk.requests.withLock { $0 }.isEmpty)
        bench.store.start()
        try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 0))
        try await bench.asked("GET /v1/threads/\(threadID)").answer(try Wire.answer("thread", seq: 0))
        try await bench.asked("GET /v1/threads/\(threadID)/messages?limit=50").answer(try Wire.answer("thread-messages", seq: 0))
        await bench.until { bench.store.thread != nil }
        #expect(bench.store.openThread == threadID && bench.store.threadAt != nil && bench.store.failed.isEmpty)
    }

    @Test func aRefusedReadAgainLeavesTheFailureAndAskingAgainReadsTheThread() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await bench.open(thread: threadID)
        #expect(await bench.clock.sleeps.next() == SessionStore.silence)
        stream.writer.finish()
        bench.clock.advance(by: try #require(await bench.clock.sleeps.next()))
        try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 30))
        let refusal = try Exchange("refusal-not-found", in: "wire")
        try await bench.asked("GET /v1/threads/\(threadID)").answer(HTTPResponse(status: refusal.status, body: refusal.body))
        _ = try #require(await bench.desk.opened.next())
        #expect(bench.store.openThread == nil && bench.store.gone(thread: threadID) && bench.store.failed[.thread(threadID)] != nil)
        bench.store.retry(.thread(threadID))
        #expect(bench.store.openThread == threadID && !bench.store.gone(thread: threadID))
        try await bench.asked("GET /v1/threads/\(threadID)").answer(try Wire.answer("thread", seq: 30))
        try await bench.asked("GET /v1/threads/\(threadID)/messages?limit=50").answer(try Wire.answer("thread-messages", seq: 30))
        await bench.until { bench.store.thread != nil }
        #expect(bench.store.failed[.thread(threadID)] == nil)
    }

    @Test func aThreadRemovedWhileOpenIsSaidGone() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await bench.open(thread: threadID)
        stream.write(try Self.removed(threadID))
        await bench.until { bench.store.openThread == nil }
        #expect(bench.store.gone(thread: threadID) && bench.store.failed[.thread(threadID)]?.description == ThreadWords.gone)
    }

    @Test func aChannelRemovedWhileItsThreadIsOpenSaysTheThreadGone() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await bench.open(thread: threadID)
        stream.write(try Wire.frame("channel-removed", id: 10))
        await bench.until { bench.store.openThread == nil }
        #expect(bench.store.gone(thread: threadID))
    }

    @Test func aThreadGoneIsAskedForAgainByOpeningIt() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await bench.open(thread: threadID)
        stream.write(try Self.removed(threadID))
        await bench.until { bench.store.openThread == nil }
        bench.store.open(thread: threadID)
        #expect(bench.store.openThread == threadID && !bench.store.gone(thread: threadID))
    }
}
