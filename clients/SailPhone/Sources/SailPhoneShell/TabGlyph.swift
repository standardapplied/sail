import SailTouchLook
import SwiftUI
import UIKit

/// A tab's icon as an outline, selected or not, as the Mac's rail draws the same SF Symbols: the system tab bar swaps a symbol image
/// for its filled variant, so the symbol is drawn once into a plain template bitmap, which it leaves as it is. The selection pill and
/// the ink tell which tab is chosen.
enum TabGlyph {
    /// The rail's symbol size and weight (`rail-symbol`, 17 medium).
    private static let size = 17.0

    @MainActor
    static func image(_ symbol: Symbol, ink: UIColor, scale: CGFloat) -> UIImage {
        let configuration = UIImage.SymbolConfiguration(pointSize: size, weight: .medium)
        guard let source = UIImage(systemName: symbol.rawValue, withConfiguration: configuration)?.withTintColor(ink, renderingMode: .alwaysOriginal) else {
            return UIImage()
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        let flat = UIGraphicsImageRenderer(size: source.size, format: format).image { _ in source.draw(at: .zero) }
        return flat.withRenderingMode(.alwaysTemplate)
    }
}
