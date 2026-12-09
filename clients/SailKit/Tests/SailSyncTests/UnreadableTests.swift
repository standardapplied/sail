#if HAS_SQLITE
import Foundation
import SailAPI
import SailKitTestSupport
import SailLocalCopy
@testable import SailSync
import Testing

@MainActor
@Suite(.timeLimit(.minutes(1))) struct UnreadableTests {
    /// A `live` frame this app cannot read drops the copy and starts again; a message the person sent that was in flight is still
    /// owed to the server and must be sent again on the same server.
    @Test func aSendInFlightWhenAnUnreadableLiveComesIsSentAgain() async throws {
        let rig = Rig()
        rig.hold { $0.path == "/v1/threads/\(sharedThread)/messages" }
        try await rig.listenWithThread()
        _ = try rig.sync.send("hi", in: sharedThread)
        await rig.until { rig.server.held.count == 1 }
        rig.server.write(Wire.sse("live", ["schema_version": 1, "nonsense": true]))
        await rig.quiet()
        rig.clock.advance(by: .seconds(60))
        await rig.connect()
        await rig.quiet()
        rig.clock.advance(by: .seconds(60))
        await rig.quiet()
        #expect(rig.copy.unsent().map(\.text) == ["hi"], "still owed")
        #expect(rig.posts.count == 2, "the message owed is sent again: posts \(rig.posts.count), status \(rig.sync.status), held \(rig.server.held.count)")
    }

    /// The same for a read the person made: owed to the server, it must reach it.
    @Test func anOwedReadInFlightWhenAnUnreadableResetComesIsSentAgain() async throws {
        let rig = Rig()
        rig.hold { $0.path.hasSuffix(":read") }
        try rig.warm { try $0.put(try recordedThread(last: 3, read: 1), at: Cursor(0)) }
        await rig.listen()
        rig.sync.markRead(thread: sharedThread, through: 3)
        await rig.until { rig.server.held.count == 1 }
        rig.server.write(Wire.sse("reset", ["schema_version": 1, "nonsense": true]))
        await rig.quiet()
        rig.clock.advance(by: .seconds(60))
        await rig.connect()
        await rig.quiet()
        rig.clock.advance(by: .seconds(60))
        await rig.quiet()
        #expect(rig.copy.owed().count == 1, "still owed: \(rig.copy.owed())")
        #expect(rig.server.requests.filter { $0.path.hasSuffix(":read") }.count == 2, "the owed read is sent again; \(rig.paths)")
    }
}
#endif
