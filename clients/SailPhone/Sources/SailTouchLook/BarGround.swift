import SailDesign
import SwiftUI

public extension View {
    /// The bar's own ground, so nothing of the page reads through it: the page's surface drawn behind the system's bar, from the
    /// screen's top to the bar's foot. The page draws it rather than the bar (`toolbarBackground`), which would give the page a bar
    /// appearance of its own without ``TouchBar``'s Back.
    func barGround() -> some View {
        modifier(BarGround())
    }
}

private struct BarGround: ViewModifier {
    @Environment(\.look) private var look

    func body(content: Content) -> some View {
        content.overlay(alignment: .top) {
            Color.clear
                .frame(height: 0)
                .background(Color(look.surface).ignoresSafeArea(edges: .top))
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}
