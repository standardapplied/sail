import SailLook
import SwiftUI

/// The app's component kit in SwiftUI (`sail-plan/DESIGN-SYSTEM.md` sections 5 and 6): one type a component, each with every state
/// its table lists, taking its colours, type, corners, sizes and motion from `Look` and nothing else. A screen composes these and
/// adds no colour, size, corner or control of its own. No component knows about a screen.
public enum Kit {}

extension Kit {
    /// An icon `side` points square in the foreground's ink: a line icon drawn as the design draws it, or an SF Symbol at the one
    /// outline weight, mirrored right to left where it points along the line. `even`: a symbol drawn wider or taller than a
    /// symbol's usual box at `side` is set smaller to fit it (``SymbolFit``), so a column of them stands even.
    public struct Icon: View {
        let icon: KitIcon
        let side: Double
        let even: Bool
        @Environment(\.layoutDirection) private var direction

        public init(_ icon: KitIcon, side: Double, even: Bool = false) {
            self.icon = icon
            self.side = side
            self.even = even
        }

        public var body: some View {
            switch icon {
            case let .line(line):
                LineIconView(line, side: side)
            case let .symbol(symbol):
                Image(systemName: symbol.rawValue)
                    .font(Font(NSFont.symbol(even ? SymbolFit.size(symbol.rawValue, side: side) : side) as CTFont))
                    .symbolRenderingMode(.monochrome)
                    .frame(width: side, height: side)
                    .scaleEffect(x: symbol.mirrors && direction == .rightToLeft ? -1 : 1)
                    .accessibilityHidden(true)
            }
        }
    }
}

/// The point size an SF Symbol is set at to stand in the box most symbols draw in at `side` (`side` and a quarter, AppKit's room
/// round the glyph): `side`, less where the symbol drawn at `side` is wider or taller than that box, each measured once.
@MainActor
package enum SymbolFit {
    /// The box most symbols draw in, for each point of their size.
    package static let box = 1.25

    private static var sizes: [String: Double] = [:]

    package static func size(_ name: String, side: Double) -> Double {
        let key = "\(name) \(side)"
        if let size = sizes[key] { return size }
        let drawn = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: side, weight: .regular))?.size ?? .zero
        let widest = max(Double(drawn.width), Double(drawn.height))
        let room = side * box, size = widest > room ? (side * room / widest * 2).rounded(.down) / 2 : side
        sizes[key] = size
        return size
    }
}

/// A state a kit sheet shows a control in without a pointer or the keys (its specimens: hovered, pressed, with the keys): each
/// control reads it beside its own. The app never sets it.
public struct KitShows: Equatable, Sendable {
    public var hovered = false
    public var pressed = false
    public var focused = false

    public init(hovered: Bool = false, pressed: Bool = false, focused: Bool = false) {
        self.hovered = hovered
        self.pressed = pressed
        self.focused = focused
    }
}

private struct ShowsKey: EnvironmentKey {
    static let defaultValue = KitShows()
}

private struct InRowKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// A row's or a head's own actions: inside a list that holds the keys as a whole, they read its focus as their own
    /// (`isFocused` is the nearest focusable ancestor's), so they draw no focus ring of the list's.
    var kitInRow: Bool {
        get { self[InRowKey.self] }
        set { self[InRowKey.self] = newValue }
    }
}

public extension EnvironmentValues {
    /// The state a kit sheet shows the controls under it in.
    var kitShows: KitShows {
        get { self[ShowsKey.self] }
        set { self[ShowsKey.self] = newValue }
    }
}

/// The curve and the fades every kit control moves by (DESIGN-SYSTEM.md section 3.6), each off where motion is reduced: what moves
/// into place takes the mechanical curve, what leaves a short linear fade.
public enum KitMotion {
    public static func mechanical(_ duration: Double) -> Animation {
        .timingCurve(Look.Ease.mechanical.x1, Look.Ease.mechanical.y1, Look.Ease.mechanical.x2, Look.Ease.mechanical.y2, duration: duration)
    }

    /// The mechanical curve as a keyframe's (``Look/Ease/mechanical``).
    public static let mechanicalCurve = UnitCurve.bezier(
        startControlPoint: UnitPoint(x: Look.Ease.mechanical.x1, y: Look.Ease.mechanical.y1), endControlPoint: UnitPoint(x: Look.Ease.mechanical.x2, y: Look.Ease.mechanical.y2)
    )

    /// `leg` as a SwiftUI animation: its time on the mechanical curve where it travels or fades in, linear where it only fades
    /// out; none where there is no leg.
    @MainActor
    package static func of(_ leg: Leg?) -> Animation? {
        guard let leg else { return nil }
        let duration = leg.duration * Motion.shared.pace
        return leg.travel == nil && leg.fade?.curve == .linear ? .linear(duration: duration) : mechanical(duration)
    }

    /// A hover's fill and a press: there at once, gone over `Look.Timing.fade`.
    public static func leaving(_ on: Bool) -> Animation? {
        on ? nil : .linear(duration: Look.Timing.fade)
    }
}

extension View {
    /// The focus ring round a control (DESIGN-SYSTEM.md section 5, Button): shown for the keys only, 2 pt of the accent after a
    /// 1 pt gap, following the control's corner `radius` grown by its reach; it never animates.
    func focusRing(_ shown: Bool, radius: Double) -> some View {
        modifier(FocusRing(shown: shown, radius: radius))
    }

    /// The shadow of a thing floating over the window, one of the two depths (`Look.Shadow`), each of its layers in the look's ink.
    public func depth(_ depth: Look.Shadow) -> some View {
        modifier(Depth(depth: depth))
    }
}

private struct FocusRing: ViewModifier {
    let shown: Bool
    let radius: Double
    @Environment(\.look) private var look

    func body(content: Content) -> some View {
        content.overlay {
            if shown {
                RoundedRectangle(cornerRadius: radius + Halo.reach)
                    .strokeBorder(Color(look.focus), lineWidth: Halo.width)
                    .padding(-Halo.reach)
                    .allowsHitTesting(false)
            }
        }
    }
}

private struct Depth: ViewModifier {
    let depth: Look.Shadow
    @Environment(\.look) private var look

    func body(content: Content) -> some View {
        depth.layers(look).reduce(AnyView(content)) { shaded, layer in
            let blur = layer.blur / 2
            return AnyView(shaded.shadow(color: Color(layer.color), radius: blur, x: 0, y: layer.y))
        }
    }
}

extension Kit {
    /// Work under way, 14 pt: a ring arc turning once in `Look.Timing.turn` in the foreground's ink, still where motion is reduced.
    public struct Spinner: View {
        let side: Double
        @State private var turned = false
        @Environment(\.accessibilityReduceMotion) private var reduced

        public init(side: Double = ButtonSize.mark) {
            self.side = side
        }

        public var body: some View {
            Circle()
                .trim(from: 0, to: 2 / 3)
                .stroke(style: StrokeStyle(lineWidth: LineIcon.width * side / LineIcon.side, lineCap: .round))
                .frame(width: side, height: side)
                .rotationEffect(.degrees(turned ? 360 : 0))
                .animation(reduced ? nil : .linear(duration: Look.Timing.turn).repeatForever(autoreverses: false), value: turned)
                .onAppear { turned = !reduced }
                .accessibilityHidden(true)
        }
    }
}
