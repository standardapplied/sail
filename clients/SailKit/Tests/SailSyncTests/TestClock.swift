import Foundation
import Synchronization

/// Time a test owns: a sleep returns when the test moves the clock past it, and never otherwise.
final class TestClock: Sendable {
    private struct Sleeper {
        let id: Int
        let deadline: Duration
        let done: CheckedContinuation<Void, any Error>
    }

    private struct State {
        var now = Duration.zero
        var next = 0
        var sleepers: [Sleeper] = []
    }

    static let epoch = Date(timeIntervalSince1970: 1_800_000_000)
    private let state = Mutex(State())

    func sleep(_ length: Duration) async throws {
        let id = state.withLock { state in
            state.next += 1
            return state.next
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { done in
                let cancelled = state.withLock { state in
                    guard !Task.isCancelled else { return true }
                    state.sleepers.append(Sleeper(id: id, deadline: state.now + length, done: done))
                    return false
                }
                if cancelled { done.resume(throwing: CancellationError()) }
            }
        } onCancel: {
            let gone = state.withLock { state in state.sleepers.firstIndex { $0.id == id }.map { state.sleepers.remove(at: $0) } }
            gone?.done.resume(throwing: CancellationError())
        }
    }

    /// The lengths the sleeps still asleep were asked for, the oldest first.
    var pending: [Duration] {
        state.withLock { state in state.sleepers.map { $0.deadline - state.now } }
    }

    var elapsed: Duration {
        state.withLock { $0.now }
    }

    var date: Date {
        let now = state.withLock { $0.now }
        return Self.epoch.addingTimeInterval(Double(now.components.seconds) + Double(now.components.attoseconds) / 1e18)
    }

    func advance(by length: Duration) {
        let due = state.withLock { state in
            state.now += length
            let due = state.sleepers.filter { $0.deadline <= state.now }
            state.sleepers.removeAll { $0.deadline <= state.now }
            return due
        }
        for sleeper in due { sleeper.done.resume() }
    }
}
