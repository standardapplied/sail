import SailDesign
import SwiftUI

/// One of the design's own line icons, drawn from its strokes as the Mac draws them: a 24-unit box, round caps and joins, in the ink
/// the view is given.
public struct LineIconView: View {
    let icon: LineIcon
    let size: Double

    public init(icon: LineIcon, size: Double = 22) {
        self.icon = icon
        self.size = size
    }

    public var body: some View {
        Canvas { context, canvas in
            let unit = canvas.width / LineIcon.side
            let style = StrokeStyle(lineWidth: LineIcon.width * unit, lineCap: .round, lineJoin: .round)
            func point(_ p: LineIcon.Point) -> CGPoint { CGPoint(x: p.x * unit, y: p.y * unit) }
            let ink = GraphicsContext.Shading.foreground
            // Every stroke goes into one path, drawn once: strokes drawn one after another in an ink with some transparency show a
            // darker dot wherever two meet, which made a frame look broken at its corners.
            var drawn = Path()
            for stroke in icon.strokes {
                switch stroke {
                case let .lines(points, closed):
                    var path = Path()
                    path.addLines(points.map(point))
                    if closed { path.closeSubpath() }
                    drawn.addPath(path)
                case let .circle(center, radius):
                    let c = point(center), r = radius * unit
                    drawn.addEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
                case let .arc(center, radius, from, to):
                    // Sampled along its angle, which grows clockwise on screen with y down: no direction to get backwards.
                    let steps = max(8, Int(abs(to - from) / 6))
                    var path = Path()
                    for step in 0 ... steps {
                        let angle = (from + (to - from) * Double(step) / Double(steps)) * .pi / 180
                        let p = CGPoint(x: (center.x + radius * cos(angle)) * unit, y: (center.y + radius * sin(angle)) * unit)
                        step == 0 ? path.move(to: p) : path.addLine(to: p)
                    }
                    drawn.addPath(path)
                case let .dot(center, radius):
                    let c = point(center), r = radius * unit
                    context.fill(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)), with: ink)
                case let .block(origin, side, corner):
                    let o = point(origin)
                    let path = Path(roundedRect: CGRect(x: o.x, y: o.y, width: side * unit, height: side * unit), cornerRadius: corner * unit)
                    context.fill(path, with: ink)
                    drawn.addPath(path)
                }
            }
            context.stroke(drawn, with: ink, style: style)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
