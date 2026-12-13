import SailAPI

/// A state said by one line-drawn glyph, as the design's round three drew them: a task's stage and a thread's agent, each its own
/// shape so its colour is never all it says. Drawn as ``LineIcon`` is, in a 24-unit box, y down, angles growing clockwise on
/// screen from three o'clock; in one ink (the secondary) but where it needs the person (the accent), a faint track under a turn,
/// and the parts cut out of a filled disc. At its 16 pt every straight line across or up stands where it is drawn crisp: the
/// needs-you bar and the pause's bars are two points wide, their edges on whole pixels at one pixel a point and at two.
public enum StatusGlyph: String, CaseIterable, Sendable {
    /// A task's stage: ready an open ring; in progress half filled, as a clock's face; in review three quarters; done filled with
    /// a check cut out; dropped a ring struck through.
    case ready, inProgress, inReview, done, dropped
    /// A thread's agent: working a quarter arc on a faint ring, which turns; needs you the accent's disc with a bar and a point cut
    /// out, the one hue; waiting a dashed ring, someone else holds it; paused, its channel's agents held, a ring round two upright
    /// bars, as a player's pause, never the halted bar across of the round's stopped.
    case working, needsYou, waiting, paused

    /// The box, the side it is drawn at, its line, and how far from the middle the ring every glyph is drawn round reaches: 6.5 pt
    /// at 1.5 pt at its side.
    public static let box = 24.0, side = 16.0, width = 2.25, reach = 9.75
    /// How long its working arc takes to turn once: slower than a spinner's, as it says a state, not a wait.
    public static let turn = 2.4
    /// How many dashes the waiting ring is cut into, and how much of each dash's span is drawn.
    public static let dashes = 10, dashShare = 0.55

    /// What a part of it is drawn in: the secondary ink; the separator's, under a turn; the accent; or nothing, cut out of what is
    /// drawn before it, so whatever it stands on shows through.
    public enum Ink: Equatable, Sendable {
        case line, track, accent, cut
    }

    /// One shape of it, round the box's middle where it names no point, `reach` from its middle to its line or its edge: a ring,
    /// dashed into `dashes` or whole; an arc, round capped; a disc; a sector filled from twelve o'clock round by `share` of a turn; a
    /// polyline `width` wide, round capped and joined; a dot.
    public enum Shape: Equatable, Sendable {
        case ring(reach: Double, dashes: Int?)
        case arc(reach: Double, from: Double, to: Double)
        case disc(reach: Double)
        case sector(reach: Double, share: Double)
        case lines([LineIcon.Point], width: Double)
        case dot(LineIcon.Point, reach: Double)
    }

    public struct Part: Equatable, Sendable {
        public let shape: Shape
        public let ink: Ink

        public init(_ shape: Shape, _ ink: Ink) {
            self.shape = shape
            self.ink = ink
        }
    }

    /// The disc the filled glyphs are: the ring's outer edge.
    public static let disc = reach + width / 2
    /// The sector a stage under way fills, inside the ring with air round it.
    public static let fill = 5.4

    /// Its parts, drawn in order: a part cut out takes away what is drawn before it.
    public var parts: [Part] {
        let ring = Part(.ring(reach: Self.reach, dashes: nil), .line)
        switch self {
        case .ready: return [ring]
        case .inProgress: return [ring, Part(.sector(reach: Self.fill, share: 0.5), .line)]
        case .inReview: return [ring, Part(.sector(reach: Self.fill, share: 0.75), .line)]
        case .done:
            return [Part(.disc(reach: Self.disc), .line), Part(.lines([LineIcon.Point(7.8, 12.45), LineIcon.Point(10.8, 15.3), LineIcon.Point(16.35, 9.45)], width: 2.4), .cut)]
        case .dropped: return [ring, Part(.lines([LineIcon.Point(6.9, 17.1), LineIcon.Point(17.1, 6.9)], width: Self.width), .line)]
        case .working: return [Part(.ring(reach: Self.reach, dashes: nil), .track), Part(.arc(reach: Self.reach, from: -90, to: 10), .line)]
        case .needsYou:
            return [
                Part(.disc(reach: Self.disc), .accent), Part(.lines([LineIcon.Point(12, 6.5), LineIcon.Point(12, 11.5)], width: 3), .cut),
                Part(.dot(LineIcon.Point(12, 16.25), reach: 1.5), .cut),
            ]
        case .waiting: return [Part(.ring(reach: Self.reach, dashes: Self.dashes), .line)]
        case .paused:
            return [
                ring, Part(.lines([LineIcon.Point(9, 9.5), LineIcon.Point(9, 14.5)], width: 3), .line),
                Part(.lines([LineIcon.Point(15, 9.5), LineIcon.Point(15, 14.5)], width: 3), .line),
            ]
        }
    }

    /// It turns while it shows, unless motion is reduced: its arc goes round on its still track.
    public var turns: Bool {
        self == .working
    }

    /// A task's stage as its glyph.
    public init(_ stage: TaskStage) {
        self = switch stage {
        case .ready: .ready
        case .inProgress: .inProgress
        case .inReview: .inReview
        case .done: .done
        case .dropped: .dropped
        }
    }
}

/// The one state a thread's header leads with, as its glyph and the word said on hover and to VoiceOver: its agent's while a turn
/// is open, something needs the person or waits on someone else, or its channel's agents are paused (``ThreadState`` already ranks
/// these, an ask before a wait, a wait before a pause, a pause before a turn); else its task's stage while it is on the board; else
/// none. The thread at rest, or its task done, says its stage.
public struct ThreadStatus: Equatable, Sendable {
    public let glyph: StatusGlyph
    public let said: String

    public init(_ glyph: StatusGlyph, said: String) {
        self.glyph = glyph
        self.said = said
    }

    /// What `state` says over `stage` (nil: the thread is off the board, or its stage is one the app does not know).
    public init?(_ state: ThreadState, stage: TaskStage?) {
        let agent: StatusGlyph? = switch state {
        case .working: .working
        case .needsYou: .needsYou
        case .waiting: .waiting
        case .paused: .paused
        case .quiet, .done: nil
        }
        if let agent, let said = state.said {
            self.init(agent, said: said)
        } else if let stage {
            self.init(StatusGlyph(stage), said: stage.said)
        } else {
            return nil
        }
    }
}
