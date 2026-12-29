import SailLook
import SwiftUI

/// What is pressed or chosen in a SwiftUI view, one recipe (DESIGN-SYSTEM.md section 5, IconButton, and section 6, ListRow): nothing
/// at rest, `hover` under the pointer, `selected` where it is on or chosen (a `hover` fill when chosen in a window in the back),
/// `pressed` while pressed, on a tile at the control's corner; its content in `ink-2` at rest and in full ink lit; dimmed while
/// off, which takes no hover; the focus ring for the keys. Only the fill eases, and only a hover or a press leaving: the chosen
/// fill and the content's ink change at once. A row, an icon button and a rail's destination are each this tile.
public struct TileStyle: ButtonStyle {
    let chosen: Bool
    let radius: Double

    public init(chosen: Bool = false, radius: Double = Look.Corner.control) {
        self.chosen = chosen
        self.radius = radius
    }

    public func makeBody(configuration: Configuration) -> some View {
        Tiled(label: configuration.label, chosen: chosen, pressed: configuration.isPressed, radius: radius)
    }

    private struct Tiled<Label: View>: View {
        let label: Label
        let chosen: Bool
        let pressed: Bool
        let radius: Double
        @Environment(\.look) private var look
        @Environment(\.isEnabled) private var enabled
        @Environment(\.isFocused) private var focused
        @Environment(\.controlActiveState) private var active
        @Environment(\.kitShows) private var shows
        @Environment(\.kitInRow) private var inRow
        @State private var hovering = false

        var body: some View {
            let tile = TileLook(chosen: chosen, hovered: hovering || shows.hovered, pressed: pressed || shows.pressed, enabled: enabled, windowActive: active != .inactive, look: look)
            label
                .foregroundStyle(Color(tile.ink))
                .background(
                    RoundedRectangle(cornerRadius: radius).fill(tile.fill.map { Color($0) } ?? .clear)
                        .animation(nil, value: [chosen, active != .inactive])
                        .animation(KitMotion.leaving(hovering || pressed), value: hovering || pressed)
                )
                .contentShape(RoundedRectangle(cornerRadius: radius))
                .opacity(enabled ? 1 : Look.dim)
                .focusRing((focused && !inRow || shows.focused) && enabled, radius: radius)
                .onHover { hovering = $0 }
        }
    }
}

/// A tile's fill and its content's ink in a state: pressed over chosen over hovered; a chosen tile in a window in the back on the
/// hover fill; nothing lit while off.
struct TileLook: Equatable {
    let fill: Tint?
    let ink: Tint

    init(chosen: Bool, hovered: Bool, pressed: Bool, enabled: Bool, windowActive: Bool = true, look: Look) {
        if pressed, enabled {
            fill = look.fillPressed
        } else if chosen {
            fill = windowActive ? look.fillChosen : look.fillHover
        } else {
            fill = hovered && enabled ? look.fillHover : nil
        }
        ink = chosen || enabled && (hovered || pressed) ? look.text : look.textSecondary
    }
}

/// The press of a control that stands on no tile of its own (a field's clear, an avatar or the company's tile that opens
/// something): dimmed (``Look/dim``) at once while pressed, whole again over `Look.Timing.fade`
/// (DESIGN-SYSTEM.md section 3.6: a press is instant, and leaves over `fast`).
struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? Look.dim : 1)
            .animation(KitMotion.leaving(configuration.isPressed), value: configuration.isPressed)
            .contentShape(Rectangle())
    }
}
