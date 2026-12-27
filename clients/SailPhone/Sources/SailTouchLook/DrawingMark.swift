import SailDesign
import SwiftUI

/// Sail's mark drawing itself, as the Mac's `BrandMark(.drawing)` draws it and from the same numbers (``BrandGlyph``,
/// ``BrandCycle``): no tile, the 100-unit box the mark's side, the sigma in the secondary ink drawing itself and leaving while the
/// short line over it flares at its full strength (``Look/flare``), which is the mark's own (owner, 27 Dec). It stands for a wait
/// that owns the screen. It draws only while it is on screen and the app is in front; under Reduce Motion, and where its wait
/// ended (`still`), it holds still and whole. `held` holds it at that part of its cycle, whatever the motion: a frame of it.
/// VoiceOver hears `label` as work under way.
public struct DrawingMark: View {
    let side: Double
    let label: String
    let held: Double?
    let still: Bool
    @State private var began = Date()
    @Environment(\.look) private var look
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.scenePhase) private var scene

    public init(side: Double = BrandGlyph.side, label: String, held: Double? = nil, still: Bool = false) {
        self.side = side
        self.label = label
        self.held = held
        self.still = still
    }

    public var body: some View {
        TimelineView(.animation(paused: stands || scene != .active)) { timeline in
            Canvas { context, size in
                draw(frame(at: timeline.date), in: &context, side: size.width)
            }
        }
        .frame(width: side, height: side)
        .onAppear { began = Date() }
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityAddTraits(.updatesFrequently)
    }

    /// It stands at one frame: held, still, or with motion reduced.
    private var stands: Bool {
        held != nil || still || reduced
    }

    private func frame(at date: Date) -> BrandCycle.Frame {
        if still { return BrandCycle.whole }
        if let held { return BrandCycle.frame(at: held) }
        return reduced ? BrandCycle.whole : BrandCycle.frame(after: date.timeIntervalSince(began))
    }

    private func draw(_ frame: BrandCycle.Frame, in context: inout GraphicsContext, side: Double) {
        let unit = side / BrandGlyph.box
        func path(_ points: [LineIcon.Point]) -> Path {
            var path = Path()
            path.addLines(points.map { CGPoint(x: $0.x * unit, y: $0.y * unit) })
            return path
        }
        let sigma = path(BrandGlyph.sigma).trimmedPath(from: frame.strokeStart, to: frame.strokeEnd)
        context.stroke(
            sigma, with: .color(Color(look.textSecondary).opacity(frame.sigmaOpacity)),
            style: StrokeStyle(lineWidth: BrandGlyph.sigmaStroke * unit, lineCap: .round, lineJoin: .round)
        )
        context.stroke(
            path(BrandGlyph.line), with: .color(Color(Look.flare).opacity(frame.lineOpacity)),
            style: StrokeStyle(lineWidth: BrandGlyph.lineStroke * unit, lineCap: .round, lineJoin: .round)
        )
    }
}
