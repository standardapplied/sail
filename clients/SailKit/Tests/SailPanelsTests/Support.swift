import Foundation

/// What the panel models' suites share: defaults of a test's own, and a wait on the main queue.
@MainActor
enum Support {
    /// Whether `condition` holds within `seconds`, asked again after each turn of the main queue.
    static func until(_ seconds: Double = 5, _ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while !condition() {
            guard ContinuousClock.now < deadline else { return false }
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in DispatchQueue.main.async { done.resume() } }
        }
        return true
    }

    /// Defaults of a test's own, so no suite running beside it reads or overwrites what it keeps.
    static func defaults() -> UserDefaults {
        let name = "sail.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name) ?? .standard
        defaults.removePersistentDomain(forName: name)
        return defaults
    }
}
