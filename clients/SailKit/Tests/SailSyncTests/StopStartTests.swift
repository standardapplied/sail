#if HAS_SQLITE
import Foundation
import SailAPI
import SailKitTestSupport
import SailLocalCopy
@testable import SailSync
import Testing

@MainActor
@Suite(.timeLimit(.minutes(1))) struct StopStartTests {
    /// Stopped and started at once, as a screen's owner going and coming does, the engine still finds a silent connection silent.
    @Test func aConnectionOpenedRightAfterAStopAndAStartIsStillWatchedForSilence() async throws {
        let rig = Rig()
        try rig.warm()
        await rig.listen()
        rig.sync.stop()
        rig.sync.start()
        await rig.connect()
        await rig.quiet()
        #expect(rig.sync.status == .live)
        let opens = rig.server.opened.count
        rig.clock.advance(by: .seconds(46))
        await rig.quiet()
        rig.clock.advance(by: .seconds(60))
        await rig.quiet()
        #expect(rig.server.opened.count > opens, "a connection silent for 45 seconds is ended and opened again: opens \(rig.server.opened.count), status \(rig.sync.status), statuses \(rig.statuses)")
    }

    /// The same with a moment between the stop and the start, as the model plays it.
    @Test func aConnectionOpenedAfterAStopAndALaterStartIsWatchedForSilence() async throws {
        let rig = Rig()
        try rig.warm()
        await rig.listen()
        rig.sync.stop()
        await rig.quiet()
        rig.sync.start()
        await rig.connect()
        await rig.quiet()
        let opens = rig.server.opened.count
        rig.clock.advance(by: .seconds(46))
        await rig.quiet()
        rig.clock.advance(by: .seconds(60))
        await rig.quiet()
        #expect(rig.server.opened.count > opens, "opens \(rig.server.opened.count), status \(rig.sync.status)")
    }

    /// A run of the loop that a stop ended is finishing while the next one works: it owns nothing the next one holds, so a restart
    /// reaches the new connection at once, with no frame to carry it.
    @Test func aRunEndedByAStopCannotTakeTheConnectionOfTheNextOneOutOfReachOfARestart() async throws {
        let rig = Rig()
        try rig.warm()
        await rig.listen()
        rig.sync.stop()
        rig.sync.start()
        await rig.connect()
        await rig.quiet()
        rig.copy.onChange(.reopened)
        await rig.opens(2)
        #expect(rig.server.opened.count == 2, "the connection the new run holds ends at once: opens \(rig.server.opened.map(\.path))")
    }

    /// The same for the wait between two connections.
    @Test func aRunEndedByAStopCannotTakeTheWaitOfTheNextOneOutOfReachOfARestart() async throws {
        let rig = Rig()
        try rig.warm()
        await rig.listen()
        rig.server.drop()
        await rig.until { rig.sync.status == .reconnecting(.closed) }
        rig.sync.stop()
        rig.sync.start()
        await rig.connect()
        await rig.quiet()
        rig.server.drop()
        await rig.until { rig.sync.status == .reconnecting(.closed) && rig.clock.pending == [.milliseconds(500)] }
        rig.copy.onChange(.reopened)
        await rig.opens(3)
        #expect(rig.server.opened.count == 3 && rig.clock.pending.isEmpty, "the wait the new run sleeps ends at once: opens \(rig.server.opened.map(\.path))")
    }
}
#endif
