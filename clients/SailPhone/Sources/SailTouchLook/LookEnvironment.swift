import SailDesign
import SwiftUI

private struct LookKey: EnvironmentKey {
    static let defaultValue = Look.light
}

public extension EnvironmentValues {
    /// The look the app is drawn in: set once at the root by ``SwiftUI/View/sailLook()`` from the appearance, and read by every view.
    var look: Look {
        get { self[LookKey.self] }
        set { self[LookKey.self] = newValue }
    }
}

/// The look an appearance and a contrast setting call for: dark or light, and its stronger lines under Increase Contrast.
public func look(for scheme: ColorScheme, contrast: ColorSchemeContrast) -> Look {
    let base = scheme == .dark ? Look.dark : Look.light
    return contrast == .increased ? base.contrasted() : base
}

private struct SailLookModifier: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let look = look(for: scheme, contrast: contrast)
        content
            .environment(\.look, look)
            .tint(Color(look.text))
    }
}

public extension View {
    /// Draws this view and everything under it in the Sail look of the appearance in force, tinting controls in ink: the accent
    /// marks the one thing to act on and is never a tint.
    func sailLook() -> some View {
        modifier(SailLookModifier())
    }
}
