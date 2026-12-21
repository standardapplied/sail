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

    /// This font of the interface's as a mention's words are set in a line: the medium weight, and as it is where it is
    /// already that heavy or heavier (strong words, a heading).
    var mentioning: NSFont {
        let traits = fontDescriptor.object(forKey: .traits) as? [NSFontDescriptor.TraitKey: Any]
        let weight = (traits?[.weight] as? NSNumber).map { NSFont.Weight(CGFloat($0.doubleValue)) } ?? .regular
        return weight.rawValue >= NSFont.Weight.medium.rawValue ? self : .systemFont(ofSize: pointSize, weight: .medium)
    }

    /// The interface's face with digits of one width, for a number that changes in place.
    static func digits(_ style: InterfaceStyle) -> NSFont {
        .monospacedDigitSystemFont(ofSize: style.size, weight: weight(style))
    }

    /// The system's mono face at a mono style's size and weight, where the bundled one is not read (a render with no fonts folder).
    static func systemMono(_ style: SailDesign.TextStyle<TextFace.Mono>) -> NSFont {
        .monospacedSystemFont(ofSize: style.size, weight: weight(style.weight))
    }

    /// The system's serif at a title's size, where the bundled one is not read.
    static func systemSerif(_ style: SailDesign.TextStyle<TextFace.Serif>) -> NSFont {
        let plain = NSFont.systemFont(ofSize: style.size, weight: weight(style.weight))
        return plain.fontDescriptor.withDesign(.serif).flatMap { NSFont(descriptor: $0, size: style.size) } ?? plain
    }

    /// An SF Symbol `side` points square, at the one outline weight every symbol of the app is drawn in.
    static func symbol(_ side: Double) -> NSFont {
        .systemFont(ofSize: side, weight: .regular)
    }

    /// For a character that only holds room: so small that its own glyph adds none.
    static var spacer: NSFont {
        .systemFont(ofSize: 1)
    }

    private static func weight(_ style: InterfaceStyle) -> NSFont.Weight {
        weight(style.weight)
    }

    private static func weight(_ weight: TextWeight) -> NSFont.Weight {
        switch weight {
        case .regular: .regular
        case .medium: .medium
        case .semibold: .semibold
        }
    }
}
