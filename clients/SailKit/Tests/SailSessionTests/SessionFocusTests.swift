import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailSession
import Testing

/// What the server is told of the thread the person looks at (WIRE.md section 4s): through the open stream, a change at a time, the
/// newest alone, and quietly.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SessionFocusTests {
    private static let first = "str_00000000000000000000000000000002", second = "str_00000000000000000000000000000003"
    private static let thread = "00000000-0000-7000-8000-000000000061", other = "00000000-0000-7000-8000-000000000062"
    private static let third = "00000000-0000-7000-8000-000000000063"

    private static func path(_ stream: String) -> String {
        "PUT /v1/stream/\(stream)/focus"
    }

    private static func threads(_ asked: StreamDesk.Asked) throws -> [String] {
        let body = try #require(asked.request.body)
        return try #require(try JSONSerialization.jsonObject(with: body) as? [String: [String]])["thread_ids"] ?? []
    }

    private static let done = HTTPResponse(status: 204, headers: [:], body: Data())

    private func launched(_ bench: Bench, stream: String = first) async throws -> StreamDesk.Opened {
        bench.store.start()
        try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 0) { $0["channels"] = [] })
        let opened = try #require(await bench.desk.opened.next())
        opened.write(Wire.hello(stream: stream), Wire.live(cursor: 0))
        await bench.until { bench.store.connection == .live }
        return opened
    }

    private func reconnect(_ bench: Bench, from stream: StreamDesk.Opened, as name: String) async throws -> StreamDesk.Opened {
        try #require(await bench.clock.sleeps.next() == SessionStore.silence)
        stream.writer.finish()
        bench.clock.advance(by: try #require(await bench.clock.sleeps.next()))
        try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 0) { $0["channels"] = [] })
        let again = try #require(await bench.desk.opened.next())
        again.write(Wire.hello(stream: name), Wire.live(cursor: 0))
        return again
    }

    @Test func theThreadLookedAtIsToldAsTheServerRecordedIt() async throws {
        let recorded = try Exchange("stream-focus-set", in: "wire-next")
        let bench = Bench()
        _ = try await launched(bench)
        bench.store.focus(thread: Self.thread)
        let asked = try await bench.asked(Self.path(Self.first))
        #expect(asked.line == "\(recorded.method) \(recorded.path)")
        #expect(try JSONSerialization.jsonObject(with: try #require(asked.request.body)) as? NSDictionary == JSONSerialization.jsonObject(with: try #require(recorded.requestBody)) as? NSDictionary)
        asked.answer(Self.done)
    }

    @Test func nothingIsToldWhileNothingIsLookedAt() async throws {
        let bench = Bench()
        let stream = try await launched(bench)
        bench.store.focus(thread: nil)
        let again = try await reconnect(bench, from: stream, as: Self.second)
        _ = again
        await bench.until { bench.store.connection == .live }
        #expect(bench.desk.asked.count == 0 && !bench.desk.requests.withLock { $0 }.contains { $0.hasPrefix("PUT") })
    }

    @Test func aThreadLookedAtBeforeTheStreamIsOpenIsToldOnceItIs() async throws {
        let bench = Bench()
        bench.store.focus(thread: Self.thread)
        _ = try await launched(bench)
        let asked = try await bench.asked(Self.path(Self.first))
        #expect(try Self.threads(asked) == [Self.thread])
        asked.answer(Self.done)
    }

    @Test func theSameThreadIsToldOnceAndLeavingItIsToldAtOnce() async throws {
        let bench = Bench()
        _ = try await launched(bench)
        bench.store.focus(thread: Self.thread)
        let set = try await bench.asked(Self.path(Self.first))
        set.answer(Self.done)
        await bench.until { bench.store.running == 1 }
        bench.store.focus(thread: Self.thread)
        bench.store.focus(thread: nil)
        let cleared = try await bench.asked(Self.path(Self.first))
        #expect(try Self.threads(cleared).isEmpty)
        cleared.answer(Self.done)
        await bench.until { bench.store.running == 1 }
        bench.store.focus(thread: nil)
        #expect(bench.desk.asked.count == 0)
    }

    @Test func aChangeWhileARequestIsOutIsToldAfterItAndOnlyTheNewestIs() async throws {
        let bench = Bench()
        _ = try await launched(bench)
        bench.store.focus(thread: Self.thread)
        let first = try await bench.asked(Self.path(Self.first))
        bench.store.focus(thread: Self.other)
        bench.store.focus(thread: Self.third)
        #expect(bench.desk.asked.count == 0, "one request at a time")
        first.answer(Self.done)
        let newest = try await bench.asked(Self.path(Self.first))
        #expect(try Self.threads(newest) == [Self.third])
        newest.answer(Self.done)
        await bench.until { bench.store.running == 1 }
        #expect(bench.desk.asked.count == 0)
    }

    @Test func aWishThatWentBackToWhatIsHeldIsNotToldAgain() async throws {
        let bench = Bench()
        _ = try await launched(bench)
        bench.store.focus(thread: Self.thread)
        let first = try await bench.asked(Self.path(Self.first))
        bench.store.focus(thread: Self.other)
        bench.store.focus(thread: Self.thread)
        first.answer(Self.done)
        await bench.until { bench.store.running == 1 }
        #expect(bench.desk.asked.count == 0)
    }

    /// The wait the store holds before it asks again, and the clock moved past it.
    private func waitOut(_ bench: Bench, _ wait: Duration, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        #expect(try #require(await bench.clock.sleeps.next(), sourceLocation: sourceLocation) == wait, sourceLocation: sourceLocation)
        bench.clock.advance(by: wait)
    }

    @Test func aFailureIsSilentAndIsAskedAgainAfterAGrowingWaitAFewTimesOnly() async throws {
        let bench = Bench()
        _ = try await launched(bench)
        #expect(await bench.clock.sleeps.next() == SessionStore.silence)
        let told = bench.said.count
        bench.store.focus(thread: Self.thread)
        for wait in FocusLine.waits {
            try await bench.asked(Self.path(Self.first)).reply(.failure(.unreachable("down")))
            try await waitOut(bench, wait)
        }
        try await bench.asked(Self.path(Self.first)).reply(.failure(.unreachable("down")))
        await bench.until { bench.store.running == 1 }
        #expect(bench.desk.asked.count == 0 && bench.clock.sleeping == 1, "asked again after the last try, or waiting to")
        #expect(bench.store.failed.isEmpty && bench.store.connection == .live)
        #expect(bench.said.dropFirst(told).allSatisfy { $0.isEmpty }, "a failure tells no screen")
        bench.store.focus(thread: Self.other)
        let changed = try await bench.asked(Self.path(Self.first))
        #expect(try Self.threads(changed) == [Self.other])
        changed.answer(Self.done)
    }

    @Test func aWishThatChangedWhileARequestFailedIsToldAtOnce() async throws {
        let bench = Bench()
        _ = try await launched(bench)
        bench.store.focus(thread: Self.thread)
        let failing = try await bench.asked(Self.path(Self.first))
        bench.store.focus(thread: Self.other)
        failing.reply(.failure(.unreachable("down")))
        let newest = try await bench.asked(Self.path(Self.first))
        #expect(try Self.threads(newest) == [Self.other])
        newest.answer(Self.done)
    }

    @Test func aFailedClearIsAskedAgainSoThePushesAreNotHeldBackForTheLifeOfTheStream() async throws {
        let bench = Bench()
        _ = try await launched(bench)
        #expect(await bench.clock.sleeps.next() == SessionStore.silence)
        bench.store.focus(thread: Self.thread)
        try await bench.asked(Self.path(Self.first)).answer(Self.done)
        bench.store.focus(thread: nil)
        try await bench.asked(Self.path(Self.first)).reply(.failure(.unreachable("down")))
        try await waitOut(bench, FocusLine.waits[0])
        let again = try await bench.asked(Self.path(Self.first))
        #expect(try Self.threads(again).isEmpty)
        again.answer(Self.done)
        await bench.until { bench.store.running == 1 }
        #expect(bench.desk.asked.count == 0)
    }

    @Test func aRequestThatMayHaveBeenAppliedIsNotTakenForNotApplied() async throws {
        let bench = Bench()
        _ = try await launched(bench)
        bench.store.focus(thread: Self.thread)
        try await bench.asked(Self.path(Self.first)).reply(.failure(.unreachable("cut")))
        await bench.until { bench.store.running == 2 }
        bench.store.focus(thread: nil)
        let cleared = try await bench.asked(Self.path(Self.first))
        #expect(try Self.threads(cleared).isEmpty, "the clear was left out because the server was believed to hold nothing")
        cleared.answer(Self.done)
    }

    /// The rule the screens keep, because of what the server does with a first focus (WIRE.md section 4s, BACKEND-GAPS M6): the thread
    /// whose words are drawn stays focused, and what the screens say again about it (the key lost and regained, the app inactive and
    /// back) is no change, so nothing is told; only a screen that draws no thread says none, and the store never clears by itself.
    @Test func theThreadWhoseWordsAreDrawnStaysFocusedWhateverIsToldAgainOfIt() async throws {
        let bench = Bench()
        let stream = try await launched(bench)
        try await bench.open()
        bench.store.focus(thread: threadID)
        try await bench.asked(Self.path(Self.first)).answer(Self.done)
        await bench.until { bench.store.running == 2 }
        for _ in 0 ..< 3 { bench.store.focus(thread: threadID) }
        stream.write(try Wire.frame("words"), try Wire.frame("thread-changed"))
        await bench.until { bench.said.contains { $0.contains(.spoken) || $0.contains(.thread) } }
        #expect(bench.desk.asked.count == 0 && bench.clock.sleeping == 1, "the store told the server something of its own")
        bench.store.focus(thread: nil)
        let cleared = try await bench.asked(Self.path(Self.first))
        #expect(try Self.threads(cleared).isEmpty)
        cleared.answer(Self.done)
    }

    @Test func aStreamThatIsGoneIsRefusedInWordsAndNoneIsSaid() async throws {
        let bench = Bench()
        _ = try await launched(bench)
        bench.store.focus(thread: threadID)
        let refusal = HTTPResponse(status: 404, headers: [:], body: Data(#"{"error":{"code":"not_found","message":"No such stream."}}"#.utf8))
        try await bench.asked(Self.path(Self.first)).answer(refusal)
        await bench.until { bench.store.running == 1 }
        #expect(bench.store.connection == .live && bench.store.failed.isEmpty && bench.desk.asked.count == 0)
    }

    @Test func aNewStreamIsToldTheThreadAgain() async throws {
        let bench = Bench()
        let stream = try await launched(bench)
        bench.store.focus(thread: Self.thread)
        try await bench.asked(Self.path(Self.first)).answer(Self.done)
        _ = try await reconnect(bench, from: stream, as: Self.second)
        let again = try await bench.asked(Self.path(Self.second))
        #expect(try Self.threads(again) == [Self.thread])
        again.answer(Self.done)
    }

    @Test func aThreadLeftWhileTheStreamWasDownIsNotToldToTheNewStream() async throws {
        let bench = Bench()
        let stream = try await launched(bench)
        bench.store.focus(thread: Self.thread)
        try await bench.asked(Self.path(Self.first)).answer(Self.done)
        #expect(await bench.clock.sleeps.next() == SessionStore.silence)
        stream.writer.finish()
        let wait = try #require(await bench.clock.sleeps.next())
        bench.store.focus(thread: nil)
        #expect(bench.desk.asked.count == 0, "no stream is open to be told")
        bench.clock.advance(by: wait)
        try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 0) { $0["channels"] = [] })
        try #require(await bench.desk.opened.next()).write(Wire.hello(stream: Self.second), Wire.live(cursor: 0))
        await bench.until { bench.store.connection == .live }
        #expect(bench.desk.asked.count == 0)
    }

    @Test func theAnswerOfAStreamThatIsOverSaysNothingOfTheNewOne() async throws {
        let bench = Bench()
        let stream = try await launched(bench)
        bench.store.focus(thread: Self.thread)
        let late = try await bench.asked(Self.path(Self.first))
        _ = try await reconnect(bench, from: stream, as: Self.second)
        let again = try await bench.asked(Self.path(Self.second))
        late.answer(Self.done)
        again.reply(.failure(.unreachable("down")))
        bench.store.focus(thread: Self.other)
        let newest = try await bench.asked(Self.path(Self.second))
        #expect(try Self.threads(newest) == [Self.other])
        newest.answer(Self.done)
    }

    @Test func theStreamTheRecordedHelloNamesIsTheOneTold() async throws {
        let bench = Bench()
        bench.store.start()
        try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 0) { $0["channels"] = [] })
        try #require(await bench.desk.opened.next()).write(try Wire.frame("hello"), Wire.live(cursor: 0))
        bench.store.focus(thread: Self.thread)
        let asked = try await bench.asked("PUT /v1/stream/str_00000000000000000000000000000001/focus")
        asked.answer(Self.done)
    }

    @Test func aServerThatNamesNoStreamIsToldNothing() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        bench.store.focus(thread: Self.thread)
        #expect(bench.desk.asked.count == 0)
    }

    @Test func aStoppedStoreTellsNothing() async throws {
        let bench = Bench()
        _ = try await launched(bench)
        bench.store.stop()
        bench.store.focus(thread: Self.thread)
        #expect(bench.desk.asked.count == 0 && !bench.desk.requests.withLock { $0 }.contains { $0.hasPrefix("PUT") })
    }

    @Test func atMostEightThreadsAreWanted() {
        var line = FocusLine()
        let many = (0 ..< 12).map { "t\($0)" } + ["t0"]
        let first = line.want(many)
        #expect(first && line.wanted == (0 ..< 8).map { "t\($0)" })
        let again = line.want(many)
        #expect(!again)
    }
}
