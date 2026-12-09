#if HAS_SQLITE
import Foundation
import SailAPI
import SailKitTestSupport
import SailLocalCopy
@testable import SailSync
import Testing

@MainActor
@Suite(.timeLimit(.minutes(1))) struct StopStartReadTests {
    /// A thread renamed while the list of its channel was in flight is read again once the older list lands; a stop and a start while
    /// that read is in flight must not leave the list's older row: the stream goes on after the rename and never tells it again.
    @Test func aReadAgainOfWhatAnOlderListBroughtSurvivesAStopAndAStart() async throws {
        let rig = Rig(serving: ["channel-members"])
        try rig.warm()
        let threadPath = "/v1/threads/\(sharedThread)"
        rig.hold { $0.path == rig.threadsPath || $0.path == threadPath }
        await rig.listen()
        rig.sync.open(channel: channelID)
        await rig.until { rig.server.held.count == 1 }
        var renamed = try Wire.object("stream-thread-changed")
        renamed["title"] = "Renamed"
        await rig.hear(Wire.change(12, "thread.changed", thread: sharedThread, object: renamed))
        var brought = try Wire.object("thread")
        brought["activity"] = 7
        rig.server.release(try rig.page([brought], seq: 5))
        await rig.until { rig.server.held.contains { $0.request.path == threadPath } }
        #expect(rig.copy.thread(sharedThread)?.value.title == "Launch checklist")
        rig.sync.stop()
        rig.sync.start()
        var fresh = try Wire.object("thread")
        fresh["title"] = "Renamed"
        fresh["last_read_seq"] = 0
        rig.answer("GET", threadPath, try Wire.answer(fresh, seq: 20))
        rig.server.replies = { [weak rig] request in rig?.answers[Rig.key(method: request.method.rawValue, path: request.path)].map { .answer($0) } ?? .unreachable }
        await rig.connect(cursor: 12)
        await rig.quiet()
        rig.clock.advance(by: .seconds(60))
        await rig.quiet()
        #expect(rig.copy.thread(sharedThread)?.value.title == "Renamed", "held \(rig.copy.thread(sharedThread)?.value.title ?? "-"), asked \(rig.paths)")
    }
}
#endif

#if HAS_SQLITE
@MainActor
@Suite(.timeLimit(.minutes(1))) struct StopStartWantedTests {
    /// A message of a thread not held in a held list makes the copy want the thread, once; a stop and a start while that read is in
    /// flight must not leave the list without it.
    @Test func aWantedThreadsReadInFlightAtAStopIsAskedAgainAfterTheStart() async throws {
        let rig = Rig()
        try rig.warm { _ = try $0.put(ThreadPage(threads: []), in: channelID, after: nil, at: Cursor(0)) }
        let threadPath = "/v1/threads/\(sharedThread)"
        rig.hold { $0.path == threadPath }
        await rig.listen()
        await rig.hear(try Wire.recorded("message-added"))
        await rig.until { rig.server.held.count == 1 }
        rig.sync.stop()
        rig.sync.start()
        rig.serve(["thread"])
        rig.server.replies = { [weak rig] request in rig?.answers[Rig.key(method: request.method.rawValue, path: request.path)].map { .answer($0) } ?? .unreachable }
        await rig.connect(cursor: 5)
        await rig.quiet()
        rig.clock.advance(by: .seconds(60))
        await rig.quiet()
        #expect(rig.copy.thread(sharedThread) != nil, "the wanted thread is held: asked \(rig.paths), wanted \(rig.copy.wantedThreads(in: channelID))")
    }
}
#endif
