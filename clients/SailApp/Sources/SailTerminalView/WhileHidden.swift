/// How many terminals stay attached while hidden, and how long a hidden one keeps what it holds: each number once.
public enum KeptTerminals {
    /// The Cloud panes kept attached while hidden, the most recently shown; the least recent beyond them is let go, its session
    /// living on at the host.
    public static let cloudPanes = 6
    /// How long a hidden terminal keeps its glyph atlases and drawables; it makes them again as it shows.
    public static let drawingKept = Duration.seconds(60)
    /// How long a hidden Cloud pane stays attached before it lets go (`HiddenCloudLetGo`, the stopgap for BACKEND-GAPS I17).
    public static let cloudAttachedHidden = Duration.seconds(30 * 60)
}

/// What a view does once it has stayed hidden a while, hidden itself or under a hidden ancestor: each plan once, its own length
/// after the view was hidden; shown again first, none that has not run. Its waits are a clock a test may hold.
@MainActor
public final class WhileHidden {
    public typealias Wait = @Sendable (Duration) async throws -> Void

    /// How a plan waits out its length.
    public var wait: Wait = { try await Task.sleep(for: $0) }
    /// Whether the view is hidden now, as it was last told.
    public private(set) var hidden = false
    private var plans: [(after: Duration, act: @MainActor () -> Void)] = []
    private var waiting: [Task<Void, Never>] = []

    public init() {}

    /// `act` once the view has stayed hidden for `length`, each time it is hidden.
    public func after(_ length: Duration, _ act: @escaping @MainActor () -> Void) {
        plans.append((length, act))
        if hidden { begin(length, act) }
    }

    /// The view is hidden now, or shown: hidden, every plan begins its wait; shown, every wait ends unrun.
    public func told(hidden now: Bool) {
        guard now != hidden else { return }
        hidden = now
        stop()
        if now { plans.forEach { begin($0.after, $0.act) } }
    }

    /// Nothing more is done: the view is let go.
    public func end() {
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
