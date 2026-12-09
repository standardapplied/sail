#if HAS_SQLITE
import Foundation
import SailAPI
import SailKitTestSupport
import SailLocalCopy
@testable import SailSync
import Testing

@MainActor
@Suite(.timeLimit(.minutes(1))) struct RestartTests {
    /// The file reopens while a connection is being opened: that connection was asked after the cursor of before, so it must not be
    /// the one the engine goes on with; the stream is asked again after what the copy holds.
    @Test func aFileReopenedWhileAConnectionIsBeingOpenedIsTakenUpFromTheFilesCursor() async throws {
        let rig = Rig()
        try rig.warm()
        await rig.listen()
        await rig.hear(Wire.change(9, "channel.changed", object: ["id": channelID, "name": "app2", "agents_paused": false]))
        rig.server.gated = true
        rig.server.drop()
        await rig.quiet()
        rig.clock.advance(by: .seconds(60))
        await rig.until { rig.server.waitingToBeAsked >= 1 }
        rig.copy.onChange(.reopened)
        for _ in 0 ..< 20 {
            while rig.server.admitNext() {}
            await rig.quiet()
        }
        rig.server.gated = false
        rig.server.write(Wire.hello(cursor: 9))
        rig.server.write(Wire.live(cursor: 9))
        await rig.quiet()
        rig.clock.advance(by: .seconds(60))
        await rig.quiet()
        let earliest = rig.copy.earliestCursor()?.value ?? -1
        #expect(rig.server.opened.last?.path == "/v1/stream?after=\(earliest)", "opened \(rig.server.opened.map(\.path)), the copy's earliest \(earliest), status \(rig.sync.status)")
    }

    /// The same, when the connection asked for before the reopening opens and the server writes nothing on it: no frame comes to
    /// end it, so it is left at once and the stream asked again, not read until its silence.
    @Test func aConnectionOpenedAfterTheFileReopenedIsLeftEvenWhenNothingIsWrittenOnIt() async throws {
        let rig = Rig()
        try rig.warm()
        await rig.listen()
        await rig.hear(Wire.change(9, "channel.changed", object: ["id": channelID, "name": "app2", "agents_paused": false]))
        rig.server.gated = true
        rig.server.drop()
        await rig.quiet()
        rig.clock.advance(by: .seconds(60))
        await rig.until { rig.server.waitingToBeAsked >= 1 }
        let before = rig.server.opened.count
        rig.copy.onChange(.reopened)
        for _ in 0 ..< 20 {
            while rig.server.admitNext() {}
            await rig.quiet()
        }
        let earliest = rig.copy.earliestCursor()?.value ?? -1
        let opened = rig.server.opened.dropFirst(before).map(\.path)
        #expect(opened == ["/v1/stream?after=9", "/v1/stream?after=\(earliest)"], "opened \(opened), status \(rig.sync.status)")
    }
}
#endif
