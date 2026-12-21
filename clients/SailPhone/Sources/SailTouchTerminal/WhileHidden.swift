import Foundation

/// How long a hidden terminal keeps its glyph atlases and drawables on the phone, where memory is tighter than on a Mac: a
/// terminal left for the length of a call is drawn again at once, one left longer makes its atlases again as it shows.
enum KeptTerminals {
    static let drawingKept = Duration.seconds(120)
}

/// What a view does once it has stayed hidden a while, out of a window, hidden itself or its app in the background (the Mac view's, copied: it lives in the Mac app's module): each plan once, its own length
/// after the view was hidden; shown again first, none that has not run. Its waits are a clock a test may hold.
@MainActor
final class WhileHidden {
    typealias Wait = @Sendable (Duration) async throws -> Void

    /// How a plan waits out its length.
    var wait: Wait = { try await Task.sleep(for: $0) }
    /// Whether the view is hidden now, as it was last told.
    private(set) var hidden = false
    private var plans: [(after: Duration, act: @MainActor () -> Void)] = []
    private var waiting: [Task<Void, Never>] = []

    init() {}

    /// `act` once the view has stayed hidden for `length`, each time it is hidden.
    func after(_ length: Duration, _ act: @escaping @MainActor () -> Void) {
        plans.append((length, act))
        if hidden { begin(length, act) }
    }

    /// The view is hidden now, or shown: hidden, every plan begins its wait; shown, every wait ends unrun.
    func told(hidden now: Bool) {
        guard now != hidden else { return }
        hidden = now
        stop()
        if now { plans.forEach { begin($0.after, $0.act) } }
    }

    /// Nothing more is done: the view is let go.
    func end() {
        plans = []
        stop()
    }

    private func stop() {
        waiting.forEach { $0.cancel() }
        waiting = []
    }

    private func begin(_ length: Duration, _ act: @escaping @MainActor () -> Void) {
        let wait = wait
        waiting.append(Task { @MainActor in
            do {
                try await wait(length)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            act()
        })
    }

    isolated deinit {
        waiting.forEach { $0.cancel() }
    }
}
