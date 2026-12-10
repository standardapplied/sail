import Foundation
import SailSurface
import Synchronization

/// When a clock's ticks, due every 10 ms, went apart since the last reset, on the measuring
/// process's clock: how long, and when, the thread that ticks it was kept from running. A wait the
/// measuring process's own thread was held through too was the machine's; one only the main thread
/// shares, the main thread's.
public final class Heartbeat: Sendable {
    public static let interval = 0.01
    private let now: @Sendable () -> Double
    private let gaps: Mutex<(last: Double, longest: Double, stalls: Stalls)>

    init(now: @escaping @Sendable () -> Double) {
        self.now = now
        gaps = Mutex((now(), 0, Stalls(tick: Self.interval)))
    }

    /// Ticked by the main run loop in every mode.
    @MainActor public static func onTheMainThread(now: @escaping @Sendable () -> Double) -> Heartbeat {
        let beat = Heartbeat(now: now)
        RunLoop.main.add(Timer(timeInterval: interval, repeats: true) { _ in beat.tick() }, forMode: .common)
        return beat
    }

    /// The name of the thread a heartbeat of its own ticks on.
    public static let threadName = "sh.standardapplied.sail.heartbeat"

    /// Ticked by a thread of its own, which nothing else runs on.
    public static func onItsOwnThread(now: @escaping @Sendable () -> Double) -> Heartbeat {
        let beat = Heartbeat(now: now)
        let thread = Thread {
            while true {
                Thread.sleep(forTimeInterval: interval)
                beat.tick()
            }
        }
        thread.qualityOfService = .userInteractive
        thread.name = threadName
        thread.start()
        return beat
    }

    func tick() {
        let time = now()
        gaps.withLock { gaps in
            gaps.stalls.record(Span(gaps.last, time))
            gaps.longest = max(gaps.longest, time - gaps.last)
            gaps.last = time
        }
    }

    public func reset() {
        let time = now()
        gaps.withLock { $0 = (time, 0, Stalls(tick: Self.interval)) }
    }

    /// When it last ticked.
    public var lastTick: Double {
        gaps.withLock { $0.last }
    }

    /// The longest gap in milliseconds.
    public var longest: Double {
        gaps.withLock { $0.longest } * 1000
    }

    public var stalls: Stalls {
        gaps.withLock { $0.stalls }
    }

    /// A millisecond's sleep: a value, as a public default argument must name (``WallClock/sleep`` says why).
    public static let nap: @Sendable () async -> Void = { try? await Task.sleep(for: .milliseconds(1)) }

    /// Waits, at most `limit`, for a tick at or after `time`: a stall is recorded only by the tick
    /// that ends it, so what held the thread up to `time` is known once one has come. Whether one
    /// came; a clock that stopped ticking never does. It lets the thread run between looks with
    /// `pause`, which a millisecond's sleep is.
    public func ticked(after time: Double, within limit: Duration, pause: () async -> Void = Heartbeat.nap) async -> Bool {
        let deadline = ContinuousClock.now + limit
        while lastTick < time {
            guard ContinuousClock.now < deadline else { return false }
            await pause()
        }
        return true
    }
}
