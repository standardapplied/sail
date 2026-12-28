import SailDesign
import SwiftUI

/// A card's row with a switch at its end, the one every form on the phone has (a skill's "every channel", an agent's "silent", a
/// trigger's "on"): its title, a quiet line under it where it has one, and the switch, on in the ink. VoiceOver reads it as one switch.
public struct TouchCardSwitch: View {
    let title: String
    let detail: String?
    @Binding var on: Bool
    @Environment(\.look) private var look

    public init(_ title: String, detail: String? = nil, on: Binding<Bool>) {
        self.title = title
        self.detail = detail
        _on = on
    }

    public var body: some View {
        HStack(spacing: TouchCard.gap) {
            VStack(alignment: .leading, spacing: TouchCard.between) {
                Text(title).sailText(.body).foregroundStyle(Color(look.text)).fixedSize(horizontal: false, vertical: true)
                if let detail {
                    Text(detail).sailText(.small).foregroundStyle(Color(look.textTertiary)).fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Toggle(title, isOn: $on)
                .labelsHidden()
                .tint(Color(look.inverse))
        }
        .padding(.leading, TouchCard.lead)
        .padding(.trailing, TouchCard.trail)
        .padding(.vertical, Look.Space.s)
        .frame(maxWidth: .infinity, minHeight: detail == nil ? TouchCard.line : TouchCard.row, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
