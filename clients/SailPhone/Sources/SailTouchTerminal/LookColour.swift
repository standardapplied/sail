import SailDesign
import SailTouchLook
import SailVT
import UIKit

extension Look {
    /// The look a trait collection calls for: dark or light, and its stronger lines under Increase Contrast; the one rule
    /// ``look(for:contrast:)`` has for SwiftUI, read from UIKit's traits.
    static func current(_ traits: UITraitCollection) -> Look {
        look(for: traits.userInterfaceStyle == .dark ? .dark : .light, contrast: traits.accessibilityContrast == .high ? .increased : .standard)
    }
}

extension UIColor {
    /// A token as a colour.
    convenience init(_ tint: Tint) {
        self.init(red: CGFloat(tint.rgb.red) / 255, green: CGFloat(tint.rgb.green) / 255, blue: CGFloat(tint.rgb.blue) / 255, alpha: tint.alpha)
    }

    convenience init(_ rgb: RGB) {
        self.init(Tint(rgb))
    }

    /// The token `pick` takes from the look in force, followed as the appearance changes.
    static func look(_ pick: @escaping @Sendable (Look) -> Tint) -> UIColor {
        UIColor { traits in UIColor(pick(.current(traits))) }
    }
}
