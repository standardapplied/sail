import Foundation
import SailAPI

/// A state said by one line-drawn glyph, the ring set of the design's round three (SHELL-LOOK-3): a task's stage, a thread's agent,
/// a workspace and an inbox item's kind, each its own shape so its colour is never all it says. Drawn as ``LineIcon`` is, in a
/// 24-unit box, y down, angles growing clockwise on screen from three o'clock; in one ink (the secondary) but where it needs the
/// person (the ink at full strength) or failed (the danger's), a faint track under a turn, and the parts cut out of a filled
/// disc. At its 16 pt every straight bar across or up stands where it is drawn crisp: the bars are two points wide, their edges
/// on whole pixels at one pixel a point and at two. It is never drawn under ``least``: below it the dashed ring turns to a grey smudge.
public enum StatusGlyph: String, CaseIterable, Sendable {
    /// A task's stage: ready an open ring; in progress half filled, as a clock's face; in review three quarters; done filled with
    /// a check cut out; dropped a ring struck through.
    case ready, inProgress, inReview, done, dropped
    /// A thread's agent: working a quarter arc on a faint ring, which turns; needs you the full ink's disc with a bar and a point
    /// cut out, the one strong mark; waiting a dashed ring, someone else holds it; paused, its channel's agents held, a ring round two upright
    /// bars, as a player's pause; stopped a ring with a bar across, halted (a workspace's too, and a limit an agent reached);
    /// failed a cross in a ring, in the danger's ink (a workspace's too).
    case working, needsYou, waiting, paused, stopped, failed
    /// A workspace running: a ring round a dot, alive. One building turns as working does; one stopped or failed is the agent's.
    case running
    /// An inbox item's kind: a question mark in a ring; leave to act, an arrow in a ring; a review, an eye; a mention, the at sign;
    /// a task that waits on the person, a dashed ring round the full ink's dot.
    case question, approval, review, mention, waitsOnYou

    /// The box, the side it is drawn at, its line, and how far from the middle the ring every glyph is drawn round reaches: 6.5 pt
    /// at 1.5 pt at its side.
    public static let box = 24.0, side = 16.0, width = 2.25, reach = 9.75
    /// The least side it is drawn at.
    public static let least = 14.0
    /// A bar's width: two points at its side, so a bar across or up stands on whole pixels.
    public static let bar = 3.0
    /// How long its working arc takes to turn once (`Look.Timing.glyphTurn`).
    public static let turn = Look.Timing.glyphTurn
    /// How many dashes the waiting ring is cut into, and how much of each dash's span is drawn.
    public static let dashes = 10, dashShare = 0.55

    /// What a part of it is drawn in: the secondary ink; the separator's, under a turn; the ink at full strength; the danger's;
    /// or nothing, cut out of what is drawn before it, so whatever it stands on shows through.
    public enum Ink: Equatable, Sendable {
        case line, track, strong, error, cut
    }

    /// One way a pen goes along a path: straight to a point, or round an arc about `centre` from `from` to `to` degrees, clockwise
    /// where `to` is the larger, anticlockwise where it is the smaller.
    public enum Step: Equatable, Sendable {
        case to(LineIcon.Point)
        case arc(LineIcon.Point, reach: Double, from: Double, to: Double)
    }

    /// One shape of it, round the box's middle where it names no point, `reach` from its middle to its line or its edge: a ring,
    /// dashed into `dashes` or whole; an arc, round capped; a disc; a sector filled from twelve o'clock round by `share` of a turn; a
    /// polyline `width` wide, round capped and joined; a path of steps, one pen's line `width` wide, round capped and joined; a dot.
    public enum Shape: Equatable, Sendable {
        case ring(reach: Double, dashes: Int?)
        case arc(reach: Double, from: Double, to: Double)
        case disc(reach: Double)
        case sector(reach: Double, share: Double)
        case lines([LineIcon.Point], width: Double)
        case path([Step], width: Double)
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
    /// The dot a running workspace and a wait on the person hold, inside the ring with air round it.
    public static let dot = 3.5

    /// The eye's two lids: arcs of one circle each, meeting at the ring's reach either side of the middle, `open` apart at the middle
    /// above and below it; how far each lid's centre stands from the middle, its reach, and where its arc starts from three o'clock.
    static let lid: (reach: Double, off: Double, angle: Double) = {
        // The circle through both corners and the lid's top: its reach is (half² + open²) / (2 open).
        let half = reach, open = 5.25, lidReach = (half * half + open * open) / (2 * open)
        return (lidReach, lidReach - open, atan2(lidReach - open, half) * 180 / .pi)
    }()

    /// Its parts, drawn in order: a part cut out takes away what is drawn before it.
    public var parts: [Part] {
        let ring = Part(.ring(reach: Self.reach, dashes: nil), .line), middle = LineIcon.Point(Self.box / 2, Self.box / 2)
        func point(_ x: Double, _ y: Double) -> LineIcon.Point {
            LineIcon.Point(x, y)
        }
        switch self {
        case .ready: return [ring]
        case .inProgress: return [ring, Part(.sector(reach: Self.fill, share: 0.5), .line)]
        case .inReview: return [ring, Part(.sector(reach: Self.fill, share: 0.75), .line)]
        case .done: return [Part(.disc(reach: Self.disc), .line), Part(.lines([point(7.8, 12.45), point(10.8, 15.3), point(16.35, 9.45)], width: 2.4), .cut)]
        case .dropped: return [ring, Part(.lines([point(6.9, 17.1), point(17.1, 6.9)], width: Self.width), .line)]
        case .working: return [Part(.ring(reach: Self.reach, dashes: nil), .track), Part(.arc(reach: Self.reach, from: -90, to: 10), .line)]
        case .needsYou:
            return [
                Part(.disc(reach: Self.disc), .strong), Part(.lines([point(12, 6.5), point(12, 11.5)], width: Self.bar), .cut),
                Part(.dot(point(12, 16.25), reach: 1.5), .cut),
            ]
        case .waiting: return [Part(.ring(reach: Self.reach, dashes: Self.dashes), .line)]
        case .paused:
            return [ring, Part(.lines([point(9, 9.5), point(9, 14.5)], width: Self.bar), .line), Part(.lines([point(15, 9.5), point(15, 14.5)], width: Self.bar), .line)]
        case .stopped: return [ring, Part(.lines([point(7.5, 12), point(16.5, 12)], width: Self.bar), .line)]
        case .failed:
            return [
                Part(.ring(reach: Self.reach, dashes: nil), .error), Part(.lines([point(8.7, 8.7), point(15.3, 15.3)], width: Self.width), .error),
                Part(.lines([point(15.3, 8.7), point(8.7, 15.3)], width: Self.width), .error),
            ]
        case .running: return [ring, Part(.dot(middle, reach: Self.dot), .line)]
        case .question:
            return [
                ring, Part(.path([.arc(point(12, 9.9), reach: 2.85, from: 200, to: 390), .to(point(12, 12.6)), .to(point(12, 13.5))], width: Self.width), .line),
                Part(.dot(point(12, 17.1), reach: 1.4), .line),
            ]
        case .approval:
            return [ring, Part(.lines([point(7, 12), point(16.5, 12)], width: Self.bar), .line), Part(.lines([point(12.75, 8.25), point(16.5, 12), point(12.75, 15.75)], width: Self.bar), .line)]
        case .review:
            let lid = Self.lid
            return [
                Part(.path([.arc(point(12, 12 + lid.off), reach: lid.reach, from: lid.angle - 180, to: -lid.angle), .arc(point(12, 12 - lid.off), reach: lid.reach, from: lid.angle, to: 180 - lid.angle)], width: Self.width), .line),
                Part(.dot(middle, reach: 2.85), .line),
            ]
        case .mention:
            // The at sign: an inner ring, its stem down the ring's right, a hook under to the outer arc, and the arc anticlockwise
            // round to its tail at the lower right.
            let inner = 3.9, stem = 12 + inner, hook = 2.925, foot = 12.975, tail = -(360 - atan2(4.0, 3.0) * 180 / .pi)
            return [
                Part(.ring(reach: inner, dashes: nil), .line),
                Part(.path([.to(point(stem, 12 - inner)), .to(point(stem, foot)), .arc(point(stem + hook, foot), reach: hook, from: 180, to: 0), .to(point(12 + Self.reach, 12)), .arc(middle, reach: Self.reach, from: 0, to: tail)], width: Self.width), .line),
            ]
        case .waitsOnYou: return [Part(.ring(reach: Self.reach, dashes: Self.dashes), .line), Part(.dot(middle, reach: Self.dot), .strong)]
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

    /// An inbox item's kind as its glyph: a limit an agent reached is the agent stopped, halted until the person lets it go on.
    public init(_ kind: InboxKind) {
        self = switch kind {
        case .ask: .question
        case .approval: .approval
        case .limit: .stopped
        case .agentPaused: .paused
        case .review: .review
        case .waits: .waitsOnYou
        case .mention: .mention
        }
    }
}

/// A state as a glyph shows it and the word said with it: on hover, to VoiceOver, and beside it where a header says it.
public struct Status: Equatable, Sendable {
    public let glyph: StatusGlyph
    public let said: String

    public init(_ glyph: StatusGlyph, said: String) {
        self.glyph = glyph
        self.said = said
    }

    /// A task's stage, as its column and its thread's header say it.
    public init(_ stage: TaskStage) {
        self.init(StatusGlyph(stage), said: stage.said)
    }

    /// What an inbox item asks, as its row says it.
    public init(_ kind: InboxKind) {
        self.init(StatusGlyph(kind), said: kind.said)
    }

    /// The one state a thread leads with, in its row and its header: its agent's while a turn is open, something needs the person
    /// or waits on someone else, or its channel's agents are paused (``ThreadState`` already ranks these, an ask before a wait, a
    /// wait before a pause, a pause before a turn); else its task's `stage` while it is on the board; else none (nil: the thread is
    /// at rest off the board, or its stage is one the app does not know). The thread at rest, or its task done, says its stage. A
    /// card on the board, whose column says its stage, asks with none: it shows its agent's alone.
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
            self.init(stage)
        } else {
            return nil
        }
    }
}
