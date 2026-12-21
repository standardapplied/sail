import SailDesign
import SailTouchLook
import SwiftUI

/// Sail's mark, as the Mac's welcome and the app's icon draw it from the design's own numbers (``BrandGlyph``): the sigma in the ink
/// turned over and the short line over it in flare, on a tile of ink.
struct SailMark: View {
    var side = 64.0
    @Environment(\.look) private var look

    var body: some View {
        Canvas { context, size in
            let unit = size.width / BrandGlyph.tileBox
            let tile = Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: BrandGlyph.tileRadius * unit)
            context.fill(tile, with: .color(Color(look.inverse)))
            let inset = (BrandGlyph.tileBox - BrandGlyph.box) / 2
            func line(_ points: [LineIcon.Point]) -> Path {
                var path = Path()
                path.addLines(points.map { CGPoint(x: (inset + $0.x) * unit, y: (inset + $0.y) * unit) })
                return path
            }
            let ink = GraphicsContext.Shading.color(Color(look.onInverse))
            context.stroke(line(BrandGlyph.sigma), with: ink, style: StrokeStyle(lineWidth: BrandGlyph.sigmaStroke * unit, lineCap: .round, lineJoin: .round))
            context.stroke(line(BrandGlyph.line), with: .color(Color(look.accent)), style: StrokeStyle(lineWidth: BrandGlyph.lineStroke * unit, lineCap: .round, lineJoin: .round))
        }
        .frame(width: side, height: side)
        .accessibilityHidden(true)
    }
}
