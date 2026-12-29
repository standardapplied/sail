import SailPhoneSession
import SailSession

/// A pull to refresh's wait (DESIGN-SYSTEM.md section 3.7, Loading, rule 3): the pull holds its spinner until the read it asked for
/// has answered. The store's reads of a channel, a board and a thread's artifacts are asked and told of, not awaited, so the pull
/// asks, then waits here for the store to say the read landed or failed.
@MainActor
enum PulledRead {
    /// Asks with `ask`, then returns once `answered` holds, looked at as it is asked and after each change of `kinds` the session
    /// tells: at once where the ask started no read, and as the pull is cancelled (its page left).
    static func wait(
        on session: PhoneSession, for kinds: SessionStore.Changed, ask: @MainActor () -> Void, answered: @escaping @MainActor () -> Bool
    ) async {
        let (changes, tell) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let subscription = session.subscribe(to: kinds) { _ in tell.yield() }
        defer { subscription.cancel() }
        ask()
        if answered() { return }
        for await _ in changes where answered() { return }
    }

    /// Whether a list's page asked again after it failed has answered: it failed again, or the list's token moved on with the page
    /// read. Where no read had failed the pull asked nothing, which is answered.
    nonisolated static func pageAnswered(failedBefore: Bool, nextBefore: String?, failed: Bool, next: String?) -> Bool {
        !failedBefore || failed || next != nextBefore
    }
}
