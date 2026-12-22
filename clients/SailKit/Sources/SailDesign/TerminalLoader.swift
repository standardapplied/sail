/// What a terminal's cover says while its first attach waits (DESIGN-SYSTEM.md section 3.6, the terminal loader): nothing but the
/// ground for ``Look/Timing/skeletonDelay``, so a fast attach flashes nothing; then `connecting to <place>` with its typed dots;
/// from ``Look/Timing/slowSaid`` a second line saying what it waits on. The screen shown lifts it: at once while it said nothing,
/// else over ``Look/Timing/fade``.
public struct AttachLoader: Equatable, Sendable {
    public enum Stage: Int, Comparable, Sendable {
        case ground, connecting, slow, gone

        public static func < (lhs: Stage, rhs: Stage) -> Bool {
            lhs.rawValue < rhs.rawValue
        }
    }

    /// How the cover leaves as the screen shows.
    public enum Reveal: Equatable, Sendable {
        case atOnce
        case fade(Double)
    }

    /// Its lines, in the terminal's lowercase as a shell's own message reads: where it connects, and what it waits on.
    public let connecting: String, waiting: String
    public private(set) var stage = Stage.ground
    /// Whether it said anything in this attach: past its delay before the screen showed.
    public private(set) var said = false

    /// The loader of a first attach to `place`, as a person reads it (`Place.label(titled:)`; nil, this Mac's).
    public init(to place: String?) {
        let place = place ?? "this Mac's terminals"
        connecting = "connecting to \(place)"
        waiting = "still waiting for \(place) to answer"
    }

    /// How long it waits, from the stage it is at, before it looks again; nil once it waits on nothing more.
    public var nextWait: Double? {
        switch stage {
        case .ground: Look.Timing.skeletonDelay
        case .connecting: Look.Timing.slowSaid - Look.Timing.skeletonDelay
        case .slow, .gone: nil
        }
    }

    /// A wait it asked for ended with the screen still covered: it says the next line.
    public mutating func waited() {
        guard let next = Stage(rawValue: stage.rawValue + 1), stage < .slow else { return }
        stage = next
        said = true
    }

    /// The screen shows: how the cover leaves, once.
    public mutating func reveal() -> Reveal {
        defer { stage = .gone }
        return stage == .ground ? .atOnce : .fade(Look.Timing.fade)
    }

    /// The lines it shows now.
    public var lines: [String] {
        switch stage {
        case .ground, .gone: []
        case .connecting: [connecting]
        case .slow: [connecting, waiting]
        }
    }
}

/// Three dots typed one after another and cleared, again every pulse, behind a cursor that steps along as it types and breathes: the
/// wait a terminal's loader and its reconnecting card say (DESIGN-SYSTEM.md section 3.6, the terminal loader). This is when each
/// dot stands typed; the Mac runs it on Core Animation and the phone on a timeline, from these moments. While motion is reduced
/// the dots stand typed and the cursor still.
public enum TypedDots {
    public static let count = 3

    /// The moments a pulse's typing changes, as fractions of a pulse, and how many dots stand typed from each: one more each
    /// ``Look/Timing/stagger``, all of them until a stagger before the pulse ends, then none.
    public static var steps: [(at: Double, typed: Int)] {
        let typing = (0 ... count).map { (at: Double($0) * Look.Timing.stagger / Look.Timing.pulse, typed: $0) }
        return typing + [(at: (Look.Timing.pulse - Look.Timing.stagger) / Look.Timing.pulse, typed: 0)]
    }

    /// How many dots are typed `seconds` into a pulse (the moments of ``steps`` taken to the millisecond).
    public static func typed(at seconds: Double) -> Int {
        let into = (seconds.truncatingRemainder(dividingBy: Look.Timing.pulse) / Look.Timing.pulse * 1000).rounded() / 1000
        return steps.last { ($0.at * 1000).rounded() / 1000 <= into }?.typed ?? 0
    }
}
