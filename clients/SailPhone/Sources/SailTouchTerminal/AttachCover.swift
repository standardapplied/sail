import SailDesign
import SailRenderer
import SailSurface
import SailTouchLook
import SwiftUI

/// The terminal's ground over its screen until the screen is ready, and the loader drawn in it, as the Mac draws it (DESIGN-SYSTEM.md
/// section 3.3, First attach): the terminal's own font at its size, in its idle cursor's ink, on its grid where its first lines will
/// be, the dots typed by a block cursor. What it says and when is ``AttachLoader``'s, the dots' moments ``TypedDots``'s: nothing but
/// the ground for 150 ms, then `connecting to <place>`, at 3 s a second line. The screen ready lifts it, at once while it said
/// nothing, else over ``Look/Timing/fade``, linear. Drawn, never hit. Reduce Motion: the dots stand typed, the cursor steady.
struct AttachCover: View {
    let place: String
    let fonts: Result<TerminalFonts, any Error>
    let points: Double
    /// The screen is ready: the cover lifts.
    let ready: Bool
    /// The card over it says the connection failed or is tried again: its lines go, the ground stays.
    let hushed: Bool

    @Environment(\.look) private var look
    @Environment(\.displayScale) private var scale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var loader: AttachLoader
    @State private var gone: Bool
    @State private var opacity: Double
    @State private var began = Date()
    @State private var breathing = false

    init(place: String, fonts: Result<TerminalFonts, any Error>, points: Double, ready: Bool, hushed: Bool = false) {
        self.place = place
        self.fonts = fonts
        self.points = points
        self.ready = ready
        self.hushed = hushed
        _loader = State(initialValue: AttachLoader(to: place))
        _gone = State(initialValue: ready)
        _opacity = State(initialValue: ready ? 0 : 1)
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if !gone {
                Color(look.terminal).ignoresSafeArea()
                if !hushed, let grid = Grid(fonts: fonts, points: points, scale: scale) {
                    lines(grid)
                }
            }
        }
        .opacity(opacity)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: ready) { await run() }
    }

    /// The lines on the grid: each fades in over `fade` as it is said.
    private func lines(_ grid: Grid) -> some View {
        let said = loader.lines
        return VStack(alignment: .leading, spacing: 0) {
            first(grid).opacity(said.isEmpty ? 0 : 1)
            word(loader.waiting, grid).opacity(said.count > 1 ? 1 : 0)
        }
        .animation(.linear(duration: Look.Timing.fade), value: said.count)
        .padding(.leading, grid.left)
        .padding(.top, grid.top)
    }

    /// Where it connects, then the dots typed after it and the block cursor after them.
    private func first(_ grid: Grid) -> some View {
        let ink = Color(look.palette.idleCursor ?? look.palette.foreground)
        return TimelineView(.periodic(from: began, by: Look.Timing.stagger)) { context in
            let typed = reduceMotion ? TypedDots.count : TypedDots.typed(at: context.date.timeIntervalSince(began))
            ZStack(alignment: .topLeading) {
                word(loader.connecting, grid)
                ForEach(0 ..< TypedDots.count, id: \.self) { dot in
                    word(".", grid).offset(x: Double(loader.connecting.count + dot) * grid.cell).opacity(typed > dot ? 1 : 0)
                }
                Rectangle().fill(ink)
                    .frame(width: grid.cell, height: grid.row)
                    .offset(x: Double(loader.connecting.count + typed) * grid.cell)
                    .opacity(breathing ? Look.breath : 1)
            }
        }
        .frame(height: grid.row)
    }

    /// `text`, a character to a cell, in the idle cursor's ink.
    private func word(_ text: String, _ grid: Grid) -> some View {
        HStack(spacing: 0) {
            ForEach(Array(text.enumerated()), id: \.offset) { _, character in
                Text(String(character))
                    .font(grid.font)
                    .foregroundStyle(Color(look.palette.idleCursor ?? look.palette.foreground))
                    .frame(width: grid.cell, height: grid.row)
            }
        }
        .fixedSize()
    }

    /// The cover's life: a first attach begun asks again after each wait until the screen is ready, then lifts.
    private func run() async {
        if ready {
            lift()
            return
        }
        loader = AttachLoader(to: place)
        gone = false
        opacity = 1
        began = Date()
        breathing = false
        if !reduceMotion {
            withAnimation(.timingCurve(Look.Ease.breathe.x1, Look.Ease.breathe.y1, Look.Ease.breathe.x2, Look.Ease.breathe.y2, duration: Look.Timing.pulse / 2).repeatForever(autoreverses: true)) { breathing = true }
        }
        while let seconds = loader.nextWait {
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            loader.waited()
        }
    }

    private func lift() {
        guard !gone else { return }
        switch loader.reveal() {
        case .atOnce:
            gone = true
            opacity = 0
        case let .fade(seconds):
            withAnimation(.linear(duration: seconds)) { opacity = 0 } completion: { gone = true }
        }
    }

    /// The terminal's cell where its first lines go, in points: from the same faces and padding the terminal draws with, its font at
    /// one pixel to the point, which is what SwiftUI sets text in.
    struct Grid {
        let font: Font
        let cell: Double, row: Double, left: Double, top: Double

        init?(fonts: Result<TerminalFonts, any Error>, points: Double, scale: Double) {
            guard case let .success(fonts) = fonts, let faces = try? fonts.faces(points: points, scale: scale), let drawn = try? fonts.faces(points: points, scale: 1)
            else { return nil }
            let metrics = faces.metrics
            cell = Double(metrics.width) / scale
            row = Double(metrics.height) / scale
            left = Double(metrics.padding.width) / scale
            top = Double(metrics.padding.height) / scale
            font = Font(drawn.font(.regular))
        }
    }
}
