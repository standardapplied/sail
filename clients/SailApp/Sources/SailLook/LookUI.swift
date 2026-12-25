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

/// The bundled mono face's styles a SwiftUI view sets: an eyebrow over a group, a shortcut's keys, and code.
public struct MonoFaces: Sendable {
    public let eyebrow: Font
    public let eyebrowKern: Double
    public let key: Font
    public let code: Font

    /// The faces of `labels`, the app's bundled JetBrains Mono.
    public init(_ labels: LabelFont) {
        self.init(eyebrow: Font(labels.font(.eyebrow)), key: Font(labels.font(.key)), code: Font(labels.font(.code)))
    }

    /// The system's mono face, where the bundled one is not read (a render with no fonts folder).
    public static let system = MonoFaces(
        eyebrow: Font(NSFont.systemMono(.eyebrow) as CTFont), key: Font(NSFont.systemMono(.key) as CTFont), code: Font(NSFont.systemMono(.code) as CTFont)
    )

    private init(eyebrow: Font, key: Font, code: Font) {
        self.eyebrow = eyebrow
        eyebrowKern = TextStyle<TextFace.Mono>.eyebrow.kern
        self.key = key
        self.code = code
    }
}

/// The bundled serif's styles a SwiftUI view sets: the design's `display`, a document's and an empty state's title, and its
/// `heading`, a sheet's title as the AppKit sheets set it.
public struct SerifFaces: Sendable {
    public let display: Font
    public let heading: Font

    /// The face of `titles`, the app's bundled Newsreader Medium.
    public init(_ titles: TitleFont) {
        display = Font(titles.font(.display))
        heading = Font(titles.font(.heading))
    }

    /// The system's serif, where the bundled one is not read.
    public static let system = SerifFaces(display: Font(NSFont.systemSerif(.display) as CTFont), heading: Font(NSFont.systemSerif(.heading) as CTFont))

    private init(display: Font, heading: Font) {
        self.display = display
        self.heading = heading
    }
}

private struct LookKey: EnvironmentKey {
    static let defaultValue = Look.light
}

private struct MonoKey: EnvironmentKey {
    static let defaultValue = MonoFaces.system
}

private struct SerifKey: EnvironmentKey {
    static let defaultValue = SerifFaces.system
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

    /// The bundled serif's styles.
    var serif: SerifFaces {
        get { self[SerifKey.self] }
        set { self[SerifKey.self] = newValue }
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
