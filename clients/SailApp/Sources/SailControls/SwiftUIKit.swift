import SailLook
import SwiftUI

/// What is pressed or chosen in a SwiftUI view, one recipe (DESIGN.md, "Neutral fills"): nothing at rest, `fillHover` under the
/// pointer, `fillChosen` where you are, `fillPressed` while pressed, on a tile at the control's corner; dimmed while off. A row,
/// an icon button and a rail's destination are each this tile round their own content.
public struct TileStyle: ButtonStyle {
    let chosen: Bool

    public init(chosen: Bool = false) {
        self.chosen = chosen
    }

    public func makeBody(configuration: Configuration) -> some View {
        Tiled(label: configuration.label, chosen: chosen, pressed: configuration.isPressed)
    }

    private struct Tiled<Label: View>: View {
        let label: Label
        let chosen: Bool
        let pressed: Bool
        @Environment(\.look) private var look
        @Environment(\.isEnabled) private var enabled
        @State private var hovering = false

        var body: some View {
            label
                .background(RoundedRectangle(cornerRadius: Look.Corner.control).fill(fill))
                .contentShape(RoundedRectangle(cornerRadius: Look.Corner.control))
                .opacity(enabled ? 1 : Look.dim)
                .onHover { hovering = $0 }
        }

        private var fill: Color {
            if pressed, enabled { return Color(look.fillPressed) }
            if chosen { return Color(look.fillChosen) }
            return hovering && enabled ? Color(look.fillHover) : .clear
        }
    }
}

/// An action offered as an icon alone (DESIGN.md, "Which to use where"): the icon in the secondary ink on a quiet tile `side`
/// square, named by its tooltip and to VoiceOver; where it is off, its reason is its tooltip.
public struct IconButton: View {
    let icon: LineIcon
    let label: String
    let side: Double
    let why: String?
    let action: () -> Void
    @Environment(\.look) private var look

    public init(_ icon: LineIcon, label: String, side: Double = Look.Size.controlSmall, why: String? = nil, action: @escaping () -> Void) {
        self.icon = icon
        self.label = label
        self.side = side
        self.why = why
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            LineIconView(icon, side: ButtonSize.mark)
                .foregroundStyle(Color(look.textSecondary))
                .frame(width: side, height: side)
        }
        .buttonStyle(TileStyle())
        .disabled(why != nil)
        .help(why ?? label)
        .accessibilityLabel(label)
        .accessibilityHint(why ?? "")
    }
}

/// Content that scrolls where it is taller than its room; drawn offscreen, where no AppKit-backed scroller draws, a plain stack.
public struct Scrolls<Content: View>: View {
    let content: Content
    @Environment(\.drawsOffscreen) private var offscreen

    public init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    public var body: some View {
        if offscreen {
            VStack(spacing: 0) { content }.frame(maxHeight: .infinity, alignment: .top)
        } else {
            ScrollView { VStack(spacing: 0) { content } }.scrollIndicators(.automatic)
        }
    }
}

/// The one divider's line (DESIGN.md, "Which to use where"): 1 pt of `separator`, across or down.
public struct Hairline: View {
    public enum Axis {
        case across, down
    }

    let axis: Axis
    @Environment(\.look) private var look

    public init(_ axis: Axis) {
        self.axis = axis
    }

    public var body: some View {
        Rectangle()
            .fill(Color(look.separator))
            .frame(width: axis == .down ? Look.hairline : nil, height: axis == .across ? Look.hairline : nil)
            .accessibilityHidden(true)
    }
}
