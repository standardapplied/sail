import SailDesign
import SailVT
import UIKit

public extension UIColor {
    /// A token with its opacity.
    convenience init(_ tint: Tint) {
        self.init(red: Double(tint.rgb.red) / 255, green: Double(tint.rgb.green) / 255, blue: Double(tint.rgb.blue) / 255, alpha: tint.alpha)
    }

    /// A token of whichever look the view it paints is in: it follows the system's appearance and
    /// Increase Contrast by itself, so no view repaints on a change of either.
    static func ink(_ token: @escaping @Sendable (Look) -> Tint) -> UIColor {
        UIColor { UIColor(token($0.look)) }
    }

    /// A ground of whichever look the view it paints is in.
    static func ground(_ token: @escaping @Sendable (Look) -> RGB) -> UIColor {
        ink { Tint(token($0)) }
    }

    /// A token that may be none: nothing is painted where it is.
    static func ink(orNone token: @escaping @Sendable (Look) -> Tint?) -> UIColor {
        UIColor { $0.look.map(token).map(UIColor.init) ?? .clear }
    }
}

private extension Look {
    func map<Value>(_ pick: (Look) -> Value) -> Value {
        pick(self)
    }
}

public extension UITraitCollection {
    /// The Sail look the system asks for: dark or light, and its stronger edges under Increase
    /// Contrast.
    var look: Look {
        let look: Look = userInterfaceStyle == .dark ? .dark : .light
        return accessibilityContrast == .high ? look.contrasted() : look
    }
}
