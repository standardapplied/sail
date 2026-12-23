import Foundation
import SailAPI
import SailDesign
import Testing

/// The status glyphs: each its own shape inside its 24-unit box, its bars crisp at its 16 pt, the full ink, the danger's and the
/// turn each where the set says alone; and the rules by which a thread, a stage and an inbox item choose one.
@Suite struct StatusGlyphTests {
    static let middle = LineIcon.Point(StatusGlyph.box / 2, StatusGlyph.box / 2)

    /// The points a part's ink reaches out to, each with how far round it: a ring or an arc with its line's half, a filled shape to
    /// its edge, a line with its round caps, a path's every corner and points every few degrees along its arcs.
    static func reach(_ shape: StatusGlyph.Shape) -> [(LineIcon.Point, Double)] {
        switch shape {
        case let .ring(radius, _), let .arc(radius, _, _): return [(middle, radius + StatusGlyph.width / 2)]
        case let .disc(radius), let .sector(radius, _): return [(middle, radius)]
        case let .lines(points, width): return points.map { ($0, width / 2) }
        case let .dot(centre, radius): return [(centre, radius)]
        case let .path(steps, width):
            return steps.flatMap { step -> [(LineIcon.Point, Double)] in
                switch step {
                case let .to(point): return [(point, width / 2)]
                case let .arc(centre, radius, from, to):
                    return stride(from: 0.0, through: 1.0, by: 1.0 / 90).map { share in
                        let angle = (from + (to - from) * share) * .pi / 180
                        return (LineIcon.Point(centre.x + radius * cos(angle), centre.y + radius * sin(angle)), width / 2)
                    }
                }
            }
        }
    }

    /// Every part stands inside the box, whole.
    @Test func everyGlyphStaysInItsBox() {
        for glyph in StatusGlyph.allCases {
            #expect(!glyph.parts.isEmpty, "\(glyph) draws nothing")
            for part in glyph.parts {
                for (centre, radius) in Self.reach(part.shape) {
                    #expect(centre.x - radius >= 0 && centre.y - radius >= 0 && centre.x + radius <= StatusGlyph.box && centre.y + radius <= StatusGlyph.box, "\(glyph) leaves its box at \(centre)")
                }
            }
        }
    }

    /// No two glyphs are the same shapes, whatever their inks: colour is never all a glyph says.
    @Test func eachGlyphIsItsOwnShape() {
        let shapes = StatusGlyph.allCases.map { $0.parts.map(\.shape) }
        #expect(Set(shapes.map { "\($0)" }).count == StatusGlyph.allCases.count)
        #expect(StatusGlyph.allCases.count == 17)
    }

    /// The full ink is where the person is needed alone: needs you, and a wait on them; the error's ink failed's alone; the faint
    /// track is under the turn alone, which only working does; what is cut out is cut from a disc drawn before it, inside that
    /// disc's edge.
    @Test func theAccentTheErrorTheTurnAndTheCutsBelongWhereTheySay() {
        #expect(StatusGlyph.allCases.filter { $0.parts.contains { $0.ink == .strong } } == [.needsYou, .waitsOnYou])
        #expect(StatusGlyph.allCases.filter { $0.parts.contains { $0.ink == .error } } == [.failed])
        #expect(StatusGlyph.failed.parts.allSatisfy { $0.ink == .error }, "failed is in the error's ink whole")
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
                let points = Self.reach(part.shape)
                #expect(!points.isEmpty, "\(glyph) cuts \(part.shape)")
                for (point, reach) in points {
                    let off = ((point.x - middle) * (point.x - middle) + (point.y - middle) * (point.y - middle)).squareRoot()
                    #expect(off + reach < radius, "\(glyph)'s cut at \(point) reaches the disc's edge")
                }
            }
        }
    }

    /// Every straight line across or up is a bar, drawn crisp at the glyph's 16 pt: its edges on whole pixels at one pixel a point
    /// and at two. The bars: needs you's, paused's two, stopped's and approval's shaft.
    @Test func itsBarsAreCrispAtItsSide() {
        let scale = StatusGlyph.side / StatusGlyph.box
        var checked: [StatusGlyph] = []
        for glyph in StatusGlyph.allCases {
            for part in glyph.parts {
                guard case let .lines(points, width) = part.shape else { continue }
                for (one, two) in zip(points, points.dropFirst()) where one.x == two.x || one.y == two.y {
                    #expect(width == StatusGlyph.bar, "\(glyph): \(one) to \(two) is \(width) wide, not a bar")
                    let along = one.x == two.x ? one.x : one.y
                    for pixels in [1.0, 2.0] {
                        for edge in [along - width / 2, along + width / 2] {
                            let at = edge * scale * pixels
                            #expect(abs(at - at.rounded()) < 1e-9, "\(glyph): \(one) to \(two) has an edge at \(at) px at \(pixels)x")
                        }
                    }
                    checked.append(glyph)
                }
            }
        }
        #expect(checked == [.needsYou, .paused, .paused, .stopped, .approval])
        #expect(StatusGlyph.bar * StatusGlyph.side / StatusGlyph.box == 2)
        #expect(StatusGlyph.needsYou.parts.contains(StatusGlyph.Part(.lines([LineIcon.Point(12, 6.5), LineIcon.Point(12, 11.5)], width: 3), .cut)))
    }

    /// The stages as the round's sheet drew them: an open ring, a half and three quarters filled, a disc with its check cut out, a
    /// ring struck through; working a quarter's arc and a little more on its track; waiting a ring in ten dashes; paused a ring round
    /// two upright bars, not stopped's one bar across.
    @Test func theStagesAndTheAgentAreTheRoundsDrawings() {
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
        #expect(StatusGlyph.stopped.parts == [ring, StatusGlyph.Part(.lines([LineIcon.Point(7.5, 12), LineIcon.Point(16.5, 12)], width: 3), .line)])
        #expect(StatusGlyph.side == 16 && StatusGlyph.reach * StatusGlyph.side / StatusGlyph.box == 6.5 && StatusGlyph.width * StatusGlyph.side / StatusGlyph.box == 1.5)
        #expect(StatusGlyph.least == 14 && StatusGlyph.least < StatusGlyph.side)
        #expect(StatusGlyph.turn > Look.Timing.turn)
    }

    /// Failed is a ring crossed by two diagonals that meet at the middle and stay inside it; running a ring round a dot, waits on
    /// you the waiting ring round the full ink's dot; a question a hook, its stem and a point under it in a ring; approval an arrow to
    /// the right in a ring; review an eye, its two lids meeting at the ring's reach either side, round a pupil; mention an at sign,
    /// its outer arc on the ring's reach, no ring round it.
    @Test func theRestOfTheSetAreTheRoundsDrawings() throws {
        let ring = StatusGlyph.Part(.ring(reach: StatusGlyph.reach, dashes: nil), .line), middle = Self.middle
        let failed = StatusGlyph.failed.parts
        #expect(failed.first == StatusGlyph.Part(.ring(reach: StatusGlyph.reach, dashes: nil), .error) && failed.count == 3)
        for part in failed.dropFirst() {
            guard case let .lines(points, _) = part.shape, let one = points.first, let two = points.last else {
                Issue.record("failed's \(part.shape) is no line")
                continue
            }
            #expect(abs((one.x + two.x) / 2 - middle.x) < 1e-9 && abs((one.y + two.y) / 2 - middle.y) < 1e-9 && one.x != two.x && one.y != two.y)
        }
        #expect(StatusGlyph.running.parts == [ring, StatusGlyph.Part(.dot(middle, reach: StatusGlyph.dot), .line)])
        #expect(StatusGlyph.waitsOnYou.parts == [StatusGlyph.Part(.ring(reach: StatusGlyph.reach, dashes: StatusGlyph.dashes), .line), StatusGlyph.Part(.dot(middle, reach: StatusGlyph.dot), .strong)])
        let question = StatusGlyph.question.parts
        #expect(question.first == ring && question.count == 3)
        let hook = try #require(question.dropFirst().first)
        guard case let .path(steps, _) = hook.shape, case let .arc(_, _, from, to)? = steps.first, case let .to(end)? = steps.last else {
            Issue.record("the question's hook is \(hook.shape)")
            return
        }
        #expect(to - from > 180 && end.x == middle.x, "the hook turns over its top and its stem ends on the middle line")
        guard case let .dot(point, _)? = question.last?.shape else {
            Issue.record("the question has no point")
            return
        }
        #expect(point.x == middle.x && point.y > end.y)
        #expect(StatusGlyph.approval.parts.first == ring && StatusGlyph.approval.parts.count == 3)
        guard case let .lines(head, _)? = StatusGlyph.approval.parts.last?.shape, head.count == 3 else {
            Issue.record("approval has no head")
            return
        }
        #expect(head[1].y == middle.y && head[0].x < head[1].x && head[2].x < head[1].x, "its head points to the right")
        let review = StatusGlyph.review.parts
        #expect(!review.contains { if case .ring = $0.shape { true } else { false } } && review.last == StatusGlyph.Part(.dot(middle, reach: 2.85), .line))
        let lids = Self.reach(try #require(review.first).shape).map(\.0)
        let west = try #require(lids.min { $0.x < $1.x }), east = try #require(lids.max { $0.x < $1.x })
        #expect(abs(west.x - (middle.x - StatusGlyph.reach)) < 1e-6 && abs(east.x - (middle.x + StatusGlyph.reach)) < 1e-6 && abs(west.y - middle.y) < 1e-6)
        #expect(abs((try #require(lids.min { $0.y < $1.y })).y - (middle.y - 5.25)) < 0.01, "the lids open 5.25 above the middle")
        let mention = StatusGlyph.mention.parts
        #expect(mention.first == StatusGlyph.Part(.ring(reach: 3.9, dashes: nil), .line) && mention.count == 2)
        guard case let .path(at, _)? = mention.last?.shape, case let .arc(centre, radius, _, tail)? = at.last else {
            Issue.record("the at sign has no outer arc")
            return
        }
        #expect(centre == middle && radius == StatusGlyph.reach && tail < -270, "its outer arc goes most of the way round, anticlockwise")
    }

    /// The pair closest at a glance, in progress and in review, differ by a quarter of their fill: at the least side the review's
    /// fill reaches a whole pixel and more further round than the progress's.
    @Test func inProgressAndInReviewDifferAtTheLeastSide() {
        let pixels = StatusGlyph.fill * StatusGlyph.least / StatusGlyph.box
        #expect(pixels * .pi / 2 > 3, "a quarter of the fill's edge is \(pixels * .pi / 2) pt long at \(StatusGlyph.least) pt")
        #expect(StatusGlyph.inProgress.parts.dropFirst().first != StatusGlyph.inReview.parts.dropFirst().first)
    }

    /// A task's stage has its glyph, each its own; an inbox item's kind its glyph, a limit the agent stopped.
    @Test func eachStageAndKindHasItsGlyph() {
        #expect(TaskStage.allCases.map(StatusGlyph.init) == [.ready, .inProgress, .inReview, .done, .dropped])
        #expect(InboxKind.allCases.map(StatusGlyph.init) == [.question, .approval, .stopped, .review, .waitsOnYou, .mention, .paused])
        #expect(Set(InboxKind.allCases.map(StatusGlyph.init)).count == InboxKind.allCases.count)
        #expect(TaskStage.allCases.map(Status.init) == TaskStage.allCases.map { Status(StatusGlyph($0), said: $0.said) })
        #expect(Status(InboxKind.waits) == Status(.waitsOnYou, said: "Waiting on you") && Status(InboxKind.limit) == Status(.stopped, said: "Limit reached"))
        #expect(InboxKind.allCases.map { Status($0).said } == InboxKind.allCases.map(\.said))
    }

    /// A thread leads with the agent's state while a turn is open, it needs the person, waits on someone or its channel's agents
    /// are paused, over the task's stage; with the stage while the agent is at rest or the task is done; with nothing off the board at rest. Its
    /// word is the state's or the stage's.
    @Test func theAgentWinsOverTheTaskWhichWinsOverNothing() {
        let stages: [TaskStage?] = [nil] + TaskStage.allCases
        for stage in stages {
            #expect(Status(.working, stage: stage) == Status(.working, said: "Working"))
            #expect(Status(.needsYou, stage: stage) == Status(.needsYou, said: "Needs you"))
            #expect(Status(.waiting(on: "Grace"), stage: stage) == Status(.waiting, said: "Waits on Grace"))
            #expect(Status(.paused, stage: stage) == Status(.paused, said: "Paused"))
            for rest: ThreadState in [.quiet, .done] {
                #expect(Status(rest, stage: stage) == stage.map { Status(StatusGlyph($0), said: $0.said) }, "\(rest) over \(stage.map(\.rawValue) ?? "no task")")
            }
        }
        #expect(Status(.quiet, stage: .inProgress) == Status(.inProgress, said: "In progress"))
        #expect(Status(.done, stage: .done) == Status(.done, said: "Done"))
        #expect(Status(.quiet, stage: nil) == nil && Status(.done, stage: nil) == nil)
    }
}
