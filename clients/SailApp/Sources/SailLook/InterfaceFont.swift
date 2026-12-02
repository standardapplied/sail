import AppKit
import SailDesign

/// The system's face for the interface, at one of its own styles' size and weight: with `LabelFont`
/// and `TitleFont` the only makers of a font, so text is set by a style's name and never by a size,
/// and a title's or a mono style is no argument here.
public extension NSFont {
    typealias InterfaceStyle = SailDesign.TextStyle<TextFace.Sans>

    static func interface(_ style: InterfaceStyle) -> NSFont {
        .systemFont(ofSize: style.size, weight: weight(style))
    }

    /// This font of the interface's as words stressed in a line: strong in semibold, the weight of
    /// a title in a line and never a fourth weight; emphasis slanted.
    func stressed(strong: Bool, emphasis: Bool) -> NSFont {
        let font = strong ? NSFont.systemFont(ofSize: pointSize, weight: .semibold) : self
        guard emphasis else { return font }
        return NSFont(descriptor: font.fontDescriptor.withSymbolicTraits(font.fontDescriptor.symbolicTraits.union(.italic)), size: pointSize) ?? font
    }

    /// The interface's face with digits of one width, for a number that changes in place.
    static func digits(_ style: InterfaceStyle) -> NSFont {
        .monospacedDigitSystemFont(ofSize: style.size, weight: weight(style))
    }

    /// For a character that only holds room: so small that its own glyph adds none.
    static var spacer: NSFont {
        .systemFont(ofSize: 1)
    }

    private static func weight(_ style: InterfaceStyle) -> NSFont.Weight {
        switch style.weight {
        case .regular: .regular
        case .medium: .medium
        case .semibold: .semibold
        }
    }
}
