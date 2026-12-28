import SailAPI
import SailTouchLook
import SwiftUI

/// The person at the foot of the drawer and of the side column: their avatar and name, and the way into Settings. There is no row
/// for Settings; this is it.
struct PersonRow: View {
    let me: Me
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            PersonLabel(me: me)
                .contentShape(RoundedRectangle(cornerRadius: Look.Corner.box))
        }
        .buttonStyle(.row(.inPlace))
        .accessibilityLabel(me.person.name)
        .accessibilityHint("Opens settings")
        .accessibilityIdentifier("side-account")
    }
}

/// The page dimmed behind the brought-out column. A tap on it puts the menu away, and so does VoiceOver's activate,
/// which finds it as the button that closes the menu while the menu is up (the screen under it is hidden to VoiceOver).
struct SideScrim: View {
    let opacity: Double
    /// Whether the menu is out, and so whether the scrim takes touches and shows to VoiceOver.
    let isUp: Bool
    let close: @MainActor () -> Void
    @Environment(\.look) private var look

    var body: some View {
        Color(look.scrim)
            .opacity(opacity)
            .ignoresSafeArea()
            .allowsHitTesting(isUp)
            .onTapGesture { close() }
            .accessibilityElement()
            .accessibilityLabel("Close menu")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { close() }
            .accessibilityHidden(!isUp)
    }
}
