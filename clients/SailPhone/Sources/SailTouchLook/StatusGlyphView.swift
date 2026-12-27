import SailDesign
import SwiftUI

/// A state's glyph drawn from the design's own parts (``StatusGlyph/parts``): rings, arcs, discs and strokes in the look's inks, the
/// working arc turning unless Reduce Motion is on. The one drawing of a thread's state, in the drawer, the channel's rows and the chat.
public struct StatusGlyphView: View {
    let glyph: StatusGlyph
    var side: Double
    /// Whether it is in sight: a glyph drawn where nobody sees it (the drawer while it is shut) stands still, so it costs no frame.
    var seen: Bool
    @Environment(\.look) private var look
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .body) private var scale = 1.0

    public init(glyph: StatusGlyph, side: Double = StatusGlyph.side, seen: Bool = true) {
        self.glyph = glyph
        self.side = side
        self.seen = seen
    }

    /// Whether `glyph` turns: one that turns, in sight, unless Reduce Motion is on.
    public static func turns(_ glyph: StatusGlyph, seen: Bool, reduceMotion: Bool) -> Bool {
        glyph.turns && seen && !reduceMotion
    }

    public var body: some View {
        let side = side * scale
        Group {
            if Self.turns(glyph, seen: seen, reduceMotion: reduceMotion) {
                TimelineView(.animation) { timeline in
                    draw(angle: timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: StatusGlyph.turn) / StatusGlyph.turn * 360)
                }
            } else {
                draw(angle: 0)
            }
        }
        .frame(width: side, height: side)
        .accessibilityHidden(true)
    }

    private func draw(angle: Double) -> some View {
        Canvas { context, size in
            let unit = size.width / StatusGlyph.box
            context.scaleBy(x: unit, y: unit)
            context.translateBy(x: StatusGlyph.box / 2, y: StatusGlyph.box / 2)
            context.rotate(by: .degrees(angle))
            context.translateBy(x: -StatusGlyph.box / 2, y: -StatusGlyph.box / 2)
            context.drawLayer { layer in
                for part in glyph.parts { paint(part, in: &layer) }
            }
        }
    }

    private func ink(_ ink: StatusGlyph.Ink) -> Color {
        switch ink {
        case .line: Color(look.textSecondary)
        case .track: Color(look.separatorStrong)
        case .strong: Color(look.text)
        case .error: Color(look.error)
        case .cut: Color(look.text)
        }
    }

    private func paint(_ part: StatusGlyph.Part, in context: inout GraphicsContext) {
        context.blendMode = part.ink == .cut ? .destinationOut : .normal
        let colour = ink(part.ink), middle = CGPoint(x: StatusGlyph.box / 2, y: StatusGlyph.box / 2)
        func circle(_ centre: CGPoint, _ reach: Double) -> Path {
            Path(ellipseIn: CGRect(x: centre.x - reach, y: centre.y - reach, width: reach * 2, height: reach * 2))
        }
        func point(_ point: LineIcon.Point) -> CGPoint {
            CGPoint(x: point.x, y: point.y)
        }
        func arc(_ path: inout Path, centre: CGPoint, reach: Double, from: Double, to: Double) {
            path.addArc(center: centre, radius: reach, startAngle: .degrees(from), endAngle: .degrees(to), clockwise: to < from)
        }
        let round = StrokeStyle(lineWidth: StatusGlyph.width, lineCap: .round, lineJoin: .round)
        switch part.shape {
        case let .ring(reach, dashes):
            var style = round
            if let dashes {
                let span = 2 * Double.pi * reach / Double(dashes)
                style.dash = [span * StatusGlyph.dashShare, span * (1 - StatusGlyph.dashShare)]
                style.lineCap = .butt
            }
            context.stroke(circle(middle, reach), with: .color(colour), style: style)
        case let .arc(reach, from, to):
            var path = Path()
            arc(&path, centre: middle, reach: reach, from: from, to: to)
            context.stroke(path, with: .color(colour), style: round)
        case let .disc(reach):
            context.fill(circle(middle, reach), with: .color(colour))
        case let .sector(reach, share):
            var path = Path()
            path.move(to: middle)
            arc(&path, centre: middle, reach: reach, from: -90, to: -90 + 360 * share)
            path.closeSubpath()
            context.fill(path, with: .color(colour))
        case let .lines(points, width):
            var path = Path()
            if let first = points.first { path.move(to: point(first)) }
            for next in points.dropFirst() { path.addLine(to: point(next)) }
            context.stroke(path, with: .color(colour), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
        case let .path(steps, width):
            var path = Path()
            for step in steps {
                switch step {
                case let .to(next): path.isEmpty ? path.move(to: point(next)) : path.addLine(to: point(next))
                case let .arc(centre, reach, from, to): arc(&path, centre: point(centre), reach: reach, from: from, to: to)
                }
            }
            context.stroke(path, with: .color(colour), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
        case let .dot(centre, reach):
            context.fill(circle(point(centre), reach), with: .color(colour))
        }
    }
}
