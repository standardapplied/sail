import SailDesign
import SailTouchLook
import SwiftUI

/// An inbox item's state glyph (``StatusGlyph``), drawn from the kit's own parts so it is the Mac's mark at any size: the secondary
/// ink for its lines, the full ink or `flare` where it asks the person, its cut-outs letting what it stands on show through.
struct StatusMark: View {
    let glyph: StatusGlyph
    /// The ink of a part that needs the person; the accent where the row asks for it.
    var strong: Color?
    /// Its lines in the strong ink too: the row asks the person.
    var flare = false
    var side = StatusGlyph.side * 1.25
    @Environment(\.look) private var look

    var body: some View {
        Canvas { context, size in
            let scale = min(size.width, size.height) / StatusGlyph.box
            context.drawLayer { layer in
                for part in glyph.parts {
                    Self.draw(part, in: &layer, scale: scale, ink: ink(part.ink))
                }
            }
        }
        .frame(width: side, height: side)
        .accessibilityHidden(true)
    }

    private func ink(_ ink: StatusGlyph.Ink) -> Color {
        switch ink {
        case .line: flare ? (strong ?? Color(look.text)) : Color(look.textSecondary)
        case .track: Color(look.separator)
        case .strong: strong ?? Color(look.text)
        case .error: Color(look.error)
        case .cut: .clear
        }
    }

    private static func draw(_ part: StatusGlyph.Part, in layer: inout GraphicsContext, scale: Double, ink: Color) {
        let cut = part.ink == .cut
        let shading = GraphicsContext.Shading.color(cut ? .black : ink)
        func point(_ p: LineIcon.Point) -> CGPoint {
            CGPoint(x: p.x * scale, y: p.y * scale)
        }
        let middle = CGPoint(x: StatusGlyph.box / 2 * scale, y: StatusGlyph.box / 2 * scale)
        func stroke(_ path: Path, width: Double, dash: [CGFloat] = []) {
            let style = StrokeStyle(lineWidth: width * scale, lineCap: dash.isEmpty ? .round : .butt, lineJoin: .round, dash: dash)
            if cut { layer.blendMode = .clear }
            layer.stroke(path, with: shading, style: style)
            layer.blendMode = .normal
        }
        func fill(_ path: Path) {
            if cut { layer.blendMode = .clear }
            layer.fill(path, with: shading)
            layer.blendMode = .normal
        }
        func arc(_ path: inout Path, centre: CGPoint, reach: Double, from: Double, to: Double, move: Bool) {
            let steps = max(2, Int(abs(to - from) / 4))
            for step in 0 ... steps {
                let angle = (from + (to - from) * Double(step) / Double(steps)) * .pi / 180
                let at = CGPoint(x: centre.x + cos(angle) * reach * scale, y: centre.y + sin(angle) * reach * scale)
                if step == 0, move { path.move(to: at) } else { path.addLine(to: at) }
            }
        }
        switch part.shape {
        case let .ring(reach, dashes):
            let path = Path(ellipseIn: CGRect(x: middle.x - reach * scale, y: middle.y - reach * scale, width: reach * 2 * scale, height: reach * 2 * scale))
            if let dashes {
                let span = 2 * Double.pi * reach / Double(dashes)
                stroke(path, width: StatusGlyph.width, dash: [span * StatusGlyph.dashShare * scale, span * (1 - StatusGlyph.dashShare) * scale])
            } else {
                stroke(path, width: StatusGlyph.width)
            }
        case let .arc(reach, from, to):
            var path = Path()
            arc(&path, centre: middle, reach: reach, from: from, to: to, move: true)
            stroke(path, width: StatusGlyph.width)
        case let .disc(reach):
            fill(Path(ellipseIn: CGRect(x: middle.x - reach * scale, y: middle.y - reach * scale, width: reach * 2 * scale, height: reach * 2 * scale)))
        case let .sector(reach, share):
            var path = Path()
            path.move(to: middle)
            arc(&path, centre: middle, reach: reach, from: -90, to: -90 + 360 * share, move: false)
            path.closeSubpath()
            fill(path)
        case let .lines(points, width):
            var path = Path()
            for (index, p) in points.enumerated() {
                if index == 0 { path.move(to: point(p)) } else { path.addLine(to: point(p)) }
            }
            stroke(path, width: width)
        case let .path(steps, width):
            var path = Path()
            for step in steps {
                switch step {
                case let .to(p):
                    if path.isEmpty { path.move(to: point(p)) } else { path.addLine(to: point(p)) }
                case let .arc(centre, reach, from, to):
                    arc(&path, centre: point(centre), reach: reach, from: from, to: to, move: path.isEmpty)
                }
            }
            stroke(path, width: width)
        case let .dot(at, reach):
            let c = point(at)
            fill(Path(ellipseIn: CGRect(x: c.x - reach * scale, y: c.y - reach * scale, width: reach * 2 * scale, height: reach * 2 * scale)))
        }
    }
}
