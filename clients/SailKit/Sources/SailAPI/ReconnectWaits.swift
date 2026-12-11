/// The wall clock, for the kit's own pauses unless a test hands in its own.
public enum WallClock {
    /// The task's sleep. A value, which a public default argument names: an async closure written as the default itself is
    /// compiled by Swift 6.2.3 into every module that calls by the default as well as its own, the copies size its async context
    /// differently (0x80 bytes in a caller's, 0x90 in `SessionStore`'s module), and the linker paired one copy's body with another's
    /// size, so each cancelled sleep wrote its error past its context and the process ended in `swift_task_dealloc` ("freed pointer
    /// was not the last allocation").
    public static let sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
}

/// How a connection to a runner is tried again after a drop: the waits before each attempt, and
/// how long the attempts may go on in all before they stop and wait to be asked. A terminal session
/// and a workspace's files connection ride out the same drops the same way.
public struct ReconnectWaits: Equatable, Sendable {
    /// Half a second, then doubling to 8 s, for up to a minute in all: a network gone for well under a
    /// minute, as on a train or a moved laptop, is ridden out.
    public static let standard = ReconnectWaits(waits: [.milliseconds(500), .seconds(1), .seconds(2), .seconds(4), .seconds(8)], patience: .seconds(60))

    /// The waits before each attempt after a drop; past the last, its cap again.
    public let waits: [Duration]
    /// How long the waits and attempts may add up to before the connection stops trying.
    public let patience: Duration

    public init(waits: [Duration], patience: Duration) {
        precondition(!waits.isEmpty, "a reconnect needs at least one wait")
        self.waits = waits
        self.patience = patience
    }

    /// The wait before the attempt after `failures` failures in a row.
    public func wait(after failures: Int) -> Duration {
        waits[min(max(failures, 0), waits.count - 1)]
    }

    /// The wait before the attempt after `failures` failures in a row of what is asked again with no end of its own: these
    /// waits, then the last doubled each time, never past `ceiling`.
    public func wait(after failures: Int, ceiling: Duration) -> Duration {
        let doublings = min(max(failures - waits.count + 1, 0), 30)
        return min(wait(after: failures) * (1 << doublings), ceiling)
    }

    /// Whether, after `failures` failures in a row and `waited` spent on them, the attempts stop.
    public func parks(after failures: Int, waited: Duration) -> Bool {
        failures >= waits.count && waited >= patience
    }
}
