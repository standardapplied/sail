#if HAS_SQLITE
import Foundation
import SailAPI
import SailLocalCopy

/// What one run of the loop that keeps the stream owns: its connection, the watch on its silence, the wait before its next
/// connection, why the engine ended the connection, and how long the silence may last. A run writes only its own: ``Link`` makes
/// a new one at each start and ends the old one for good, so a loop that is finishing after a stop and a start cannot write what
/// the new one holds.
@MainActor
final class Session {
    private(set) var lost: SailSync.Lost?
    private(set) var deadline = Duration.zero
    private var loop: Task<Void, Never>?
    private var connection: Task<Outcome, Never>?
    private var watchdog: Task<Void, Never>?
    private var backoff: Task<Void, Never>?

    func run(_ loop: Task<Void, Never>) {
        self.loop = loop
    }

    /// A connection is about to be asked for: what ended the last one no longer says anything. Anything that ends the engine's
    /// connection after this is for the connection this asks for, whether it is open yet or not.
    func connecting() {
        lost = nil
    }

    /// A connection begins to be read.
    func reading(_ task: Task<Outcome, Never>) {
        connection = task
    }

    func finishedReading() {
        watchdog?.cancel()
        connection = nil
    }

    /// Waits for `task`, which ``end()`` and ``restart()`` end early; false when the loop itself was ended.
    func wait(_ task: Task<Void, Never>) async -> Bool {
        backoff = task
        await task.value
        backoff = nil
        return !Task.isCancelled
    }

    /// A chunk, a heartbeat included, came: it is silence when none comes by `deadline`.
    func hearing(until deadline: Duration) {
        self.deadline = deadline
    }

    func watching(_ task: Task<Void, Never>) {
        watchdog?.cancel()
        watchdog = task
    }

    /// The silence ended: the connection is told to end.
    func silenced() {
        lost = .silent
        connection?.cancel()
    }

    /// The engine ends the connection, or the request for one, to ask again from what the copy holds, and ends a wait that was sleeping.
    func restart() {
        lost = .restart
        connection?.cancel()
        backoff?.cancel()
    }

    func end() {
        loop?.cancel()
        connection?.cancel()
        watchdog?.cancel()
        backoff?.cancel()
    }
}

/// Where the stream stands: the phase, the cursor the next connection asks after, how many connections in a row failed, and the
/// run of the loop that keeps the stream. Its state changes only through what it is asked to do.
@MainActor
final class Link {
    private(set) var phase = SailSync.Phase.connecting
    private(set) var cursor: Cursor?
    private(set) var failures = 0
    private(set) var stopped = false
    private(set) var session: Session?

    var isOver: Bool {
        phase == .signedOut || phase == .needsUpdate || phase == .notAStream
    }

    var isFollowing: Bool {
        session != nil
    }

    func move(to phase: SailSync.Phase) {
        self.phase = phase
    }

    /// A new run of the loop that keeps the stream starts (or starts again after ``end()``): `make` is given the session it owns.
    func follow(_ make: (Session) -> Task<Void, Never>) {
        stopped = false
        let next = Session()
        next.run(make(next))
        session = next
    }

    /// Ends the run, and every task it owns.
    func end() {
        stopped = true
        session?.end()
        session = nil
    }

    /// A change was told at `cursor`: the next connection asks after it, never after less.
    func heard(at cursor: Cursor) {
        self.cursor = max(self.cursor ?? cursor, cursor)
    }

    /// A reset of everything leaves the stream at `cursor` exactly; one of a scope never moves it back.
    func reset(to cursor: Cursor, everything: Bool) {
        self.cursor = everything ? cursor : max(self.cursor ?? cursor, cursor)
    }

    /// What the copy holds is no longer what the cursor says: the next connection asks after what the copy holds.
    func forgetCursor() {
        cursor = nil
    }

    /// A connection failed: how many failed before it, for the wait that follows.
    func failed() -> Int {
        defer { failures += 1 }
        return failures
    }

    func recovered() {
        failures = 0
    }

    /// The engine ends the connection to ask again from what the copy holds: the cursor is forgotten, and the run's connection, or its
    /// request for one, ends.
    func restart() {
        cursor = nil
        session?.restart()
    }
}
#endif
