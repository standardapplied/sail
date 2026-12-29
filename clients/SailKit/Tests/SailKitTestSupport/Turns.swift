import Foundation

/// Waits a test makes on no timer: what it waits for is looked at again after each turn of the main queue.
public enum Turns {
    /// Returns once every block already on the main queue has run, main actor jobs among them: the queue runs them in order.
    public static func one() async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in DispatchQueue.main.async { done.resume() } }
    }

    /// Whether `condition` holds before `seconds` of turns are spent, a bound on a hang. A turn spends 10 ms at most however long
    /// it took, so a process held up (a simulator's font service has stalled a hosted run for minutes) spends none of the wait, and
    /// what is waited for still gets its turns once the process runs again.
    public static func until(_ seconds: Double = 10, isolation _: isolated (any Actor)? = #isolation, _ condition: () -> Bool) async -> Bool {
        var spent = Duration.zero, last = ContinuousClock.now
        while spent < .seconds(seconds) {
            if condition() { return true }
            await one()
            let now = ContinuousClock.now
            spent += min(now - last, .milliseconds(10))
            last = now
        }
        return condition()
    }
}
