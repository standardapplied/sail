import Foundation
import SailAPI
import SailDesign
import Testing

/// The status glyphs: each its own shape inside its 24-unit box, the needs-you bar crisp at its 16 pt, the accent and the turn
/// each one glyph's alone; and the rule by which a thread's header chooses one.
@Suite struct StatusGlyphTests {
    /// Every part stands inside the box, whole: a ring or an arc with its line's half, a filled shape to its edge, a line with
    /// its round caps.
    @Test func everyGlyphStaysInItsBox() {
        let middle = LineIcon.Point(StatusGlyph.box / 2, StatusGlyph.box / 2)
        for glyph in StatusGlyph.allCases {
            #expect(!glyph.parts.isEmpty, "\(glyph) draws nothing")
            for part in glyph.parts {
                let reach: [(LineIcon.Point, Double)] = switch part.shape {
                case let .ring(radius, _), let .arc(radius, _, _): [(middle, radius + StatusGlyph.width / 2)]
                case let .disc(radius), let .sector(radius, _): [(middle, radius)]
                case let .lines(points, width): points.map { ($0, width / 2) }
                case let .dot(centre, radius): [(centre, radius)]
                }
                for (centre, radius) in reach {
                    #expect(centre.x - radius >= 0 && centre.y - radius >= 0 && centre.x + radius <= StatusGlyph.box && centre.y + radius <= StatusGlyph.box, "\(glyph) leaves its box")
                }
            }
        }
    }

    /// No two glyphs are the same shapes, whatever their inks: colour is never all a glyph says.
    @Test func eachGlyphIsItsOwnShape() {
        let shapes = StatusGlyph.allCases.map { $0.parts.map(\.shape) }
        #expect(Set(shapes.map { "\($0)" }).count == StatusGlyph.allCases.count)
    }

    /// The accent is needs-you's alone, the one hue; the faint track is under the turn alone, which only working does; what is cut
    /// out is cut from a disc drawn before it, inside that disc's edge.
    @Test func theAccentTheTurnAndTheCutsBelongWhereTheySay() {
        #expect(StatusGlyph.allCases.filter { $0.parts.contains { $0.ink == .accent } } == [.needsYou])
        #expect(StatusGlyph.allCases.filter { $0.parts.contains { $0.ink == .track } } == [.working])
        #expect(StatusGlyph.allCases.filter(\.turns) == [.working])
        let middle = StatusGlyph.box / 2
        for glyph in StatusGlyph.allCases {
            let parts = glyph.parts
            for (index, part) in parts.enumerated() where part.ink == .cut {
                guard case let .disc(radius)? = parts.prefix(index).map(\.shape).first(where: { if case .disc = $0 { true } else { false } }) else {
                    Issue.record("\(glyph) cuts \(part.shape) from no disc")
                    continue
                }
                let points: [(LineIcon.Point, Double)] = switch part.shape {
                case let .lines(points, width): points.map { ($0, width / 2) }
                case let .dot(centre, dot): [(centre, dot)]
                default: []
                }
                #expect(!points.isEmpty, "\(glyph) cuts \(part.shape)")
                for (point, reach) in points {
                    let off = ((point.x - middle) * (point.x - middle) + (point.y - middle) * (point.y - middle)).squareRoot()
                    #expect(off + reach < radius, "\(glyph)'s cut at \(point) reaches the disc's edge")
                }
            }
        }
    }

    /// Every straight line across or up is drawn crisp at the glyph's 16 pt: its edges on whole pixels at one pixel a point and at
    /// two. The needs-you bar is one, two points wide on the glyph's middle.
    @Test func itsStraightLinesAreCrispAtItsSide() {
        let scale = StatusGlyph.side / StatusGlyph.box
        var checked = 0
        for glyph in StatusGlyph.allCases {
            for part in glyph.parts {
                guard case let .lines(points, width) = part.shape else { continue }
                for (one, two) in zip(points, points.dropFirst()) where one.x == two.x || one.y == two.y {
                    let along = one.x == two.x ? one.x : one.y
                    for pixels in [1.0, 2.0] {
                        for edge in [along - width / 2, along + width / 2] {
                            let at = edge * scale * pixels
                            #expect(abs(at - at.rounded()) < 1e-9, "\(glyph): \(one) to \(two) has an edge at \(at) px at \(pixels)x")
                        }
                    }
                    checked += 1
                }
            }
        }
        #expect(checked == 3)
        #expect(StatusGlyph.needsYou.parts.contains(StatusGlyph.Part(.lines([LineIcon.Point(12, 6.5), LineIcon.Point(12, 11.5)], width: 3), .cut)))
    }

    /// The stages as the round's sheet drew them: an open ring, a half and three quarters filled, a disc with its check cut out, a
    /// ring struck through; working a quarter's arc and a little more on its track; waiting a ring in ten dashes; paused a ring round
    /// two upright bars, not the round's stopped, one bar across.
    @Test func theGlyphsAreTheRoundsDrawings() {
        let ring = StatusGlyph.Part(.ring(reach: StatusGlyph.reach, dashes: nil), .line)
        #expect(StatusGlyph.ready.parts == [ring])
        #expect(StatusGlyph.inProgress.parts == [ring, StatusGlyph.Part(.sector(reach: StatusGlyph.fill, share: 0.5), .line)])
        #expect(StatusGlyph.inReview.parts == [ring, StatusGlyph.Part(.sector(reach: StatusGlyph.fill, share: 0.75), .line)])
        #expect(StatusGlyph.done.parts.first == StatusGlyph.Part(.disc(reach: StatusGlyph.reach + StatusGlyph.width / 2), .line))
        #expect(StatusGlyph.dropped.parts.first == ring && StatusGlyph.dropped.parts.count == 2)
        #expect(StatusGlyph.working.parts == [
            StatusGlyph.Part(.ring(reach: StatusGlyph.reach, dashes: nil), .track), StatusGlyph.Part(.arc(reach: StatusGlyph.reach, from: -90, to: 10), .line),
        ])
        #expect(StatusGlyph.waiting.parts == [StatusGlyph.Part(.ring(reach: StatusGlyph.reach, dashes: 10), .line)])
        #expect(StatusGlyph.paused.parts.first == ring && StatusGlyph.paused.parts.dropFirst().map(\.shape) == [
            .lines([LineIcon.Point(9, 9.5), LineIcon.Point(9, 14.5)], width: 3), .lines([LineIcon.Point(15, 9.5), LineIcon.Point(15, 14.5)], width: 3),
        ])
        #expect(StatusGlyph.side == 16 && StatusGlyph.reach * StatusGlyph.side / StatusGlyph.box == 6.5 && StatusGlyph.width * StatusGlyph.side / StatusGlyph.box == 1.5)
        #expect(StatusGlyph.turn > Look.Timing.turn)
    }

    /// A task's stage has its glyph, each its own.
    @Test func eachStageHasItsGlyph() {
        #expect(TaskStage.allCases.map(StatusGlyph.init) == [.ready, .inProgress, .inReview, .done, .dropped])
    }

    /// The header leads with the agent's state while a turn is open, it needs the person, waits on someone or its channel's agents
    /// are paused, over the task's stage; with the stage while the agent is at rest or the task is done; with nothing off the board at rest. Its
    /// word is the state's or the stage's.
    @Test func theAgentWinsOverTheTaskWhichWinsOverNothing() {
        let stages: [TaskStage?] = [nil] + TaskStage.allCases
        for stage in stages {
            #expect(ThreadStatus(.working, stage: stage) == ThreadStatus(.working, said: "Working"))
            #expect(ThreadStatus(.needsYou, stage: stage) == ThreadStatus(.needsYou, said: "Needs you"))
            #expect(ThreadStatus(.waiting(on: "Grace"), stage: stage) == ThreadStatus(.waiting, said: "Waits on Grace"))
            #expect(ThreadStatus(.paused, stage: stage) == ThreadStatus(.paused, said: "Paused"))
            for rest: ThreadState in [.quiet, .done] {
                #expect(ThreadStatus(rest, stage: stage) == stage.map { ThreadStatus(StatusGlyph($0), said: $0.said) }, "\(rest) over \(stage.map(\.rawValue) ?? "no task")")
            }
        }
        #expect(ThreadStatus(.quiet, stage: .inProgress) == ThreadStatus(.inProgress, said: "In progress"))
        #expect(ThreadStatus(.done, stage: .done) == ThreadStatus(.done, said: "Done"))
        #expect(ThreadStatus(.quiet, stage: nil) == nil && ThreadStatus(.done, stage: nil) == nil)
    }
}
