import SailTerminal

/// A key pressing itself again while it is held, where the system does not: an arrow of the row
/// over a phone's keyboard under a resting finger, and a key of a keyboard with keys that the
/// text system never sees. It waits, then presses at a steady pace until told the key was let go.
/// One key repeats at a time: the last one pressed, as on any keyboard.
@MainActor
public final class KeyRepeat {
    /// How long a key is held before it repeats, and how long between repeats: iOS's own key
    /// repeat as it is set when new.
    public static let delay = Duration.milliseconds(400), period = Duration.milliseconds(100)

    private let sleep: @Sendable (Duration) async throws -> Void
    private var held: Task<Void, Never>?

    /// `sleep` waits; a test gives its own.
    public init(sleep: @escaping @Sendable (Duration) async throws -> Void = Door.wallClock) {
        self.sleep = sleep
    }

    /// A key went down: `press` runs after ``delay`` and every ``period`` from then on, until
    /// ``end()`` or another key going down. Answers the repeating itself, over once the key is
    /// let go.
    @discardableResult
    public func begin(_ press: @escaping @MainActor () -> Void) -> Task<Void, Never> {
        end()
        let repeating = Task { [sleep] in
            var wait = Self.delay
            while (try? await sleep(wait)) != nil, !Task.isCancelled {
                press()
                wait = Self.period
            }
        }
        held = repeating
        return repeating
    }

    /// The key was let go.
    public func end() {
        held?.cancel()
        held = nil
    }

    /// Whether a key is held and repeating, or about to.
    public var isHeld: Bool {
        held != nil
    }
}
