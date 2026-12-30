import SailLook
import SwiftUI

extension Kit {
    /// On or off (DESIGN-SYSTEM.md section 3.2: a switch is ink, never flare): its words in `label` with a quiet helper line under them
    /// where it has one, and at its end a small track with its thumb (``SwitchPaint``), `inverse` while on. A click anywhere on it
    /// turns it, as Space does while it holds the keys; the focus ring is round its track; the thumb slides over `Look.Timing.slide`,
    /// at once where motion is reduced. VoiceOver hears a switch named by its words.
    public struct Switch: View {
        let label: String
        let helper: String?
        @Binding var on: Bool
        let id: String?
        @FocusState private var focused: Bool
        @State private var hovering = false
        @Environment(\.look) private var look
        @Environment(\.isEnabled) private var enabled
        @Environment(\.kitShows) private var shows

        public init(_ label: String, helper: String? = nil, on: Binding<Bool>, id: String? = nil) {
            self.label = label
            self.helper = helper
            _on = on
            self.id = id
        }

        public var body: some View {
            SwiftUI.Button { on.toggle() } label: {
                HStack(alignment: .top, spacing: SwitchMeasure.gap) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(label).font(.interface(.label)).foregroundStyle(Color(look.text))
                        if let helper {
                            Text(helper).font(.interface(.small)).foregroundStyle(Color(look.textTertiary)).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    track.padding(.top, (TextStyle.label.lineHeight - SwitchMeasure.track.height) / 2)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusable(false)
            .focusable(interactions: .activate)
            .focusEffectDisabled()
            .focused($focused)
            .onKeyPress(.space) {
                on.toggle()
                return .handled
            }
            .onHover { hovering = $0 }
            .accessibilityRepresentation { Toggle(label, isOn: $on) }
            .accessibilityIdentifier(id ?? "")
        }

        private var track: some View {
            let state = ButtonState(enabled: enabled, hovered: hovering || shows.hovered, pressed: shows.pressed, focused: focused || shows.focused)
            let paint = SwitchPaint(on: on, state, look: look), shape = Capsule()
            return shape.fill(Color(paint.track))
                .overlay(shape.strokeBorder(paint.edge.map { Color($0) } ?? .clear, lineWidth: Look.hairline))
                .overlay(alignment: .leading) {
                    Circle()
                        .fill(Color(paint.thumb))
                        .frame(width: SwitchMeasure.thumb, height: SwitchMeasure.thumb)
                        .padding(SwitchMeasure.inset)
                        .offset(x: on ? SwitchMeasure.travel : 0)
                        .animation(KitMotion.move(Look.Timing.slide), value: on)
                }
                .frame(width: SwitchMeasure.track.width, height: SwitchMeasure.track.height)
                .opacity(paint.opacity)
                .focusRing(paint.halo != nil, radius: Look.Corner.full(SwitchMeasure.track.height))
                .environment(\.layoutDirection, .leftToRight)
        }
    }
}
