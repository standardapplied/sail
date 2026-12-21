@_exported import SailDesign
import SailVT
import SwiftUI

/// The design system as SwiftUI takes it on the phone, declared once, as the Mac's `SailLook` declares it: a token's colour, the look
/// in force as an environment value. A view takes its colours from here and from nowhere else.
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
