import AppKit
import SailControls
import SailLook

/// The design's line icons, each on its 24-unit grid four times over, then drawn at the size a
/// button's leading mark takes, one and two pixels a point, each pixel shown as a square, then at
/// the sizes the app draws them, in the ink of the text and of the text beside it.
@MainActor
extension GalleryEntry {
    static let lineIcons = GalleryEntry(name: "line-icons", title: "Line icons", columns: 4, specimens: lineIconSpecimens)

    /// The sizes the app draws its icons at: a tile's, a button's mark, an icon button's, a tab's,
    /// and an empty state's.
    static let drawnAt = [TilePaint.icon, ButtonSize.mark, ButtonSize.icon, 16, 24]

    static func lineIconSpecimens(look: Look, mono _: LabelFont) -> [Specimen] {
        LineIcon.allCases.map { glyphCard($0.rawValue, $0.strokes, look: look) }
    }

    /// `strokes` on the grid, in pixels at a button's mark, and at every size the app draws them.
    static func glyphCard(_ label: String, _ strokes: [LineIcon.Stroke], look: Look) -> Specimen {
        let grid = GlyphView(.grid(unit: 4), strokes, look: look)
        let one = GlyphView(.pixels(side: ButtonSize.mark, scale: 1, cell: 6), strokes, look: look)
        let two = GlyphView(.pixels(side: ButtonSize.mark, scale: 2, cell: 3), strokes, look: look)
        let sizes = GlyphView(.sizes(drawnAt), strokes, look: look)
        let card = laidOut([[grid, one, two], [sizes]])
        return Specimen(label: label, view: card, size: card.frame.size)
    }

    /// `lines` of views, each line left to right a step apart, the lines a step apart.
    static func laidOut(_ lines: [[NSView]]) -> NSView {
        let step = Look.Space.m, box = Flipped()
        var top = 0.0, widest = 0.0
        for line in lines {
            var left = 0.0, tallest = 0.0
            for view in line {
                view.frame.origin = NSPoint(x: left, y: top)
                box.addSubview(view)
                left += Double(view.frame.width) + step
                tallest = max(tallest, Double(view.frame.height))
            }
            widest = max(widest, left - step)
            top += tallest + step
        }
        box.frame = NSRect(x: 0, y: 0, width: widest, height: top - step)
        return box
    }
}

/// A view read from the top, holding others.
final class Flipped: NSView {
    override var isFlipped: Bool {
        true
    }
}

/// Line-icon strokes drawn for the eye: on the 24-unit grid, `unit` points a unit, its 2-unit
/// margin and its centre marked; as the pixels they make at `side` points and `scale` pixels a point,
/// each pixel `cell` points square on its grid; or at each of `sides`, in the text's ink over the
/// secondary text's.
final class GlyphView: NSView {
    enum Shown {
        case grid(unit: Double)
        case pixels(side: Double, scale: Double, cell: Double)
        case sizes([Double])
    }

    private let shown: Shown
    private let strokes: [LineIcon.Stroke]
    private let look: Look
    private var pixels: NSBitmapImageRep?

    init(_ shown: Shown, _ strokes: [LineIcon.Stroke], look: Look) {
        self.shown = shown
        self.strokes = strokes
        self.look = look
        let size: NSSize = switch shown {
        case let .grid(unit): NSSize(width: LineIcon.side * unit, height: LineIcon.side * unit)
        case let .pixels(side, scale, cell): NSSize(width: side * scale * cell, height: side * scale * cell)
        case let .sizes(sides): NSSize(width: sides.reduce(0, +) + Double(sides.count - 1) * Look.Space.m, height: 2 * (sides.max() ?? 0) + Look.Space.s)
        }
        super.init(frame: NSRect(origin: .zero, size: size))
        if case let .pixels(side, scale, _) = shown { pixels = Self.rendered(strokes, side: side, scale: scale, look: look) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var isFlipped: Bool {
        true
    }

    /// `strokes` drawn `side` points square on the surface at `scale` pixels a point, as a control draws them.
    static func rendered(_ strokes: [LineIcon.Stroke], side: Double, scale: Double, look: Look) -> NSBitmapImageRep? {
        let canvas = Painted(look: look, frame: NSRect(x: 0, y: 0, width: side, height: side)) { rect in
            Draw.strokes(strokes, in: rect, ink: look.text)
        }
        return canvas.drawn(scale: scale)
    }

    override func draw(_: NSRect) {
        NSColor(Tint(look.surface)).setFill()
        bounds.fill()
        switch shown {
        case let .grid(unit): drawGrid(unit: unit)
        case let .pixels(_, _, cell): drawPixels(cell: cell)
        case let .sizes(sides): drawSizes(sides)
        }
    }

    private func drawGrid(unit: Double) {
        let lines = NSBezierPath(), keys = NSBezierPath()
        for step in 0 ... Int(LineIcon.side) {
            let at = Double(step) * unit
            let path = step == 12 || step == 2 || step == 22 ? keys : lines
            path.move(to: NSPoint(x: at, y: 0))
            path.line(to: NSPoint(x: at, y: Double(bounds.height)))
            path.move(to: NSPoint(x: 0, y: at))
            path.line(to: NSPoint(x: Double(bounds.width), y: at))
        }
        lines.lineWidth = Look.hairline
        keys.lineWidth = Look.hairline
        NSColor(look.separator).setStroke()
        lines.stroke()
        NSColor(look.separatorStrong).setStroke()
        keys.stroke()
        Draw.strokes(strokes, in: bounds, ink: look.text)
    }

    private func drawPixels(cell: Double) {
        guard let pixels else { return }
        for y in 0 ..< pixels.pixelsHigh {
            for x in 0 ..< pixels.pixelsWide {
                guard let colour = pixels.colorAt(x: x, y: y) else { continue }
                colour.setFill()
                NSRect(x: Double(x) * cell, y: Double(y) * cell, width: cell, height: cell).fill()
            }
        }
        let grid = NSBezierPath()
        for step in 0 ... pixels.pixelsWide {
            let at = Double(step) * cell
            grid.move(to: NSPoint(x: at, y: 0))
            grid.line(to: NSPoint(x: at, y: Double(bounds.height)))
            grid.move(to: NSPoint(x: 0, y: at))
            grid.line(to: NSPoint(x: Double(bounds.width), y: at))
        }
        grid.lineWidth = Look.hairline / 2
        NSColor(look.separator).setStroke()
        grid.stroke()
    }

    private func drawSizes(_ sides: [Double]) {
        let tallest = sides.max() ?? 0
        for (row, ink) in [look.text, look.textSecondary].enumerated() {
            var left = 0.0
            for side in sides {
                let top = Double(row) * (tallest + Look.Space.s) + ((tallest - side) / 2).rounded()
                Draw.strokes(strokes, in: NSRect(x: left, y: top, width: side, height: side), ink: ink)
                left += side + Look.Space.m
            }
        }
    }
}

/// The surface with what `paint` draws over it, read from the top.
final class Painted: NSView {
    private let look: Look
    private let paint: @MainActor (NSRect) -> Void

    init(look: Look, frame: NSRect, paint: @escaping @MainActor (NSRect) -> Void) {
        self.look = look
        self.paint = paint
        super.init(frame: frame)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var isFlipped: Bool {
        true
    }

    override func draw(_: NSRect) {
        NSColor(Tint(look.surface)).setFill()
        bounds.fill()
        paint(bounds)
    }
}
