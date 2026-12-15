import AppKit
import SailDesign
import SailVT
import SwiftUI

/// The design system as SwiftUI takes it, declared once: a token's colour, a style's font, the look in force as an environment
/// value, and the design's line icons drawn as SwiftUI draws a shape. A SwiftUI view takes its colours, fonts and icons from here
/// and from nowhere else, as an AppKit view takes them from `NSColor(_:)`, `NSFont.interface(_:)` and `Draw`.
public extension Color {
    /// A token with its opacity.
    init(_ tint: Tint) {
        self.init(.sRGB, red: Double(tint.rgb.red) / 255, green: Double(tint.rgb.green) / 255, blue: Double(tint.rgb.blue) / 255, opacity: tint.alpha)
    }

    /// A token with no opacity of its own.
    init(_ rgb: RGB) {
        self.init(Tint(rgb))
    }
}

public extension Font {
    /// The interface's face at `style`'s size and weight, the same font an AppKit view sets.
    static func interface(_ style: NSFont.InterfaceStyle) -> Font {
        Font(NSFont.interface(style) as CTFont)
    }

    /// The interface's face with digits of one width, for a count that changes in place.
    static func digits(_ style: NSFont.InterfaceStyle) -> Font {
        Font(NSFont.digits(style) as CTFont)
    }
}

/// The bundled mono face's styles a SwiftUI view sets: an eyebrow over a group, and a key's hint.
public struct MonoFaces: Sendable {
    public let eyebrow: Font
    public let eyebrowKern: Double

    /// The faces of `labels`, the app's bundled JetBrains Mono.
    public init(_ labels: LabelFont) {
        eyebrow = Font(labels.font(.eyebrow))
        eyebrowKern = TextStyle<TextFace.Mono>.eyebrow.kern
    }

    /// The system's mono face, where the bundled one is not read (a render with no fonts folder).
    public static let system = MonoFaces(eyebrow: Font.interface(.small).monospaced(), eyebrowKern: TextStyle<TextFace.Mono>.eyebrow.kern)

    private init(eyebrow: Font, eyebrowKern: Double) {
        self.eyebrow = eyebrow
        self.eyebrowKern = eyebrowKern
    }
}

private struct LookKey: EnvironmentKey {
    static let defaultValue = Look.light
}

private struct MonoKey: EnvironmentKey {
    static let defaultValue = MonoFaces.system
}

private struct OffscreenKey: EnvironmentKey {
    static let defaultValue = false
}

public extension EnvironmentValues {
    /// The look the window is drawn in: set once at the root, from the appearance, and read by every SwiftUI view.
    var look: Look {
        get { self[LookKey.self] }
        set { self[LookKey.self] = newValue }
    }

    /// The bundled mono face's styles.
    var mono: MonoFaces {
        get { self[MonoKey.self] }
        set { self[MonoKey.self] = newValue }
    }

    /// The view is drawn offscreen into an image (`ImageRenderer`), which draws no view AppKit backs: a scroller's content is laid
    /// in a plain stack there.
    var drawsOffscreen: Bool {
        get { self[OffscreenKey.self] }
        set { self[OffscreenKey.self] = newValue }
    }
}

/// One of the design's line icons, `side` points square, in the foreground's ink: its strokes as the design's SVGs draw them,
/// 1.75 units wide on a 24-unit grid with round caps and joins, scaled with it; its dots and blocks filled. One that points along
/// the line or shows a side mirrors right to left.
public struct LineIconView: View {
    let icon: LineIcon
    let side: Double
    @Environment(\.layoutDirection) private var direction

    public init(_ icon: LineIcon, side: Double) {
        self.icon = icon
        self.side = side
    }

    public var body: some View {
        LineIconShape(strokes: icon.strokes, filled: false)
            .stroke(style: StrokeStyle(lineWidth: LineIcon.width * side / LineIcon.side, lineCap: .round, lineJoin: .round))
            .overlay(LineIconShape(strokes: icon.strokes, filled: true))
            .frame(width: side, height: side)
            .environment(\.layoutDirection, .leftToRight)
            .scaleEffect(x: icon.mirrors && direction == .rightToLeft ? -1 : 1)
            .accessibilityHidden(true)
    }
}

/// A line icon's strokes as a path in the box it is given (`filled`: its dots and blocks alone, which are filled as well as
/// outlined). An arc goes on from the stroke before only where that one ends at its start, as an SVG's next path does.
struct LineIconShape: Shape {
    let strokes: [LineIcon.Stroke]
    let filled: Bool

    func path(in rect: CGRect) -> Path {
        let scale = Double(rect.width) / LineIcon.side
        func at(_ point: LineIcon.Point) -> CGPoint {
            CGPoint(x: Double(rect.minX) + point.x * scale, y: Double(rect.minY) + point.y * scale)
        }
        func oval(_ centre: LineIcon.Point, _ radius: Double) -> CGRect {
            CGRect(origin: at(LineIcon.Point(centre.x - radius, centre.y - radius)), size: CGSize(width: 2 * radius * scale, height: 2 * radius * scale))
        }
        var path = Path()
        for stroke in strokes {
            switch stroke {
            case let .lines(points, closed) where !filled:
                path.move(to: at(points[0]))
                for point in points.dropFirst() { path.addLine(to: at(point)) }
                if closed { path.closeSubpath() }
            case let .circle(centre, radius) where !filled:
                path.addEllipse(in: oval(centre, radius))
            case let .arc(centre, radius, from, to) where !filled:
                let start = at(LineIcon.Point(centre.x + radius * cos(from * .pi / 180), centre.y + radius * sin(from * .pi / 180)))
                if path.currentPoint.map({ hypot($0.x - start.x, $0.y - start.y) > 0.01 }) ?? true { path.move(to: start) }
                path.addArc(center: at(centre), radius: radius * scale, startAngle: .degrees(from), endAngle: .degrees(to), clockwise: false)
            case let .dot(centre, radius) where filled:
                path.addEllipse(in: oval(centre, radius))
            case let .block(origin, side, corner):
                path.addRoundedRect(in: CGRect(origin: at(origin), size: CGSize(width: side * scale, height: side * scale)), cornerSize: CGSize(width: corner * scale, height: corner * scale))
            default:
                break
            }
        }
        return path
    }
}

/// A state glyph (DESIGN.md, "The state glyphs") `side` points square in the foreground's ink, from the kit's parts: its rings and
/// its straight bars, which are all the glyphs a SwiftUI view shows today (a channel's paused agents) are made of.
public struct StatusGlyphView: View {
    let glyph: StatusGlyph
    let side: Double

    public init(_ glyph: StatusGlyph, side: Double) {
        self.glyph = glyph
        self.side = side
    }

    public var body: some View {
        Canvas { context, size in
            let scale = Double(size.width) / StatusGlyph.box
            func at(_ point: LineIcon.Point) -> CGPoint {
                CGPoint(x: point.x * scale, y: point.y * scale)
            }
            for part in glyph.parts {
                switch part.shape {
                case let .ring(reach, nil):
                    let middle = StatusGlyph.box / 2
                    let box = CGRect(x: (middle - reach) * scale, y: (middle - reach) * scale, width: 2 * reach * scale, height: 2 * reach * scale)
                    context.stroke(Path(ellipseIn: box), with: .foreground, lineWidth: StatusGlyph.width * scale)
                case let .lines(points, width):
                    var path = Path()
                    path.addLines(points.map(at))
                    context.stroke(path, with: .foreground, style: StrokeStyle(lineWidth: width * scale, lineCap: .round, lineJoin: .round))
                default:
                    break
                }
            }
        }
        .frame(width: side, height: side)
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityHidden(true)
    }
}
