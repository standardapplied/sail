import SailDesign
import SailVT
import UIKit

extension UIColor {
    /// A token as the editor's text view draws it.
    convenience init(_ tint: Tint) {
        self.init(red: CGFloat(tint.rgb.red) / 255, green: CGFloat(tint.rgb.green) / 255, blue: CGFloat(tint.rgb.blue) / 255, alpha: tint.alpha)
    }

    convenience init(_ rgb: RGB) {
        self.init(Tint(rgb))
    }
}
