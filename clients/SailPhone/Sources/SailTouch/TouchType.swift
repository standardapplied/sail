import CoreText
import SailDesign
import UIKit

/// The three faces as UIKit fonts: the only maker of a font on the phone, each from a style's name
/// and never a size. Every font scales with the person's Dynamic Type setting; at the system's
/// default size it is the style's own.
@MainActor
public struct TouchType {
    private let title: TitleFont
    private let mono: LabelFont

    /// The faces read from the font files in `directory`, the Mac app's own.
    public init(directory: URL) throws(LookError) {
        title = try TitleFont(directory: directory)
        mono = try LabelFont(directory: directory)
        Self.register(directory)
    }

    /// The faces registered with this process alone: UIKit makes a font's copy at the person's text
    /// size by the face's name, which finds a face only once it is registered; unregistered, every
    /// size but the default fell back to the system face. A face already registered stays as it is.
    private static func register(_ directory: URL) {
        for file in [TitleFont.file] + TextWeight.allCases.map({ LabelFont.face($0) + ".ttf" }) {
            CTFontManagerRegisterFontsForURL(directory.appending(path: file) as CFURL, .process, nil)
        }
    }

    /// A style's font, growing with the person's text size as the system's `text` style does: its
    /// body unless told, and a bar's titles as its large title, which rises gently, so a title
    /// always fits its bar. `traits` are the ones it is sized for: the device's own unless given.
    public func font(_ style: TextStyle<TextFace.Sans>, scaledAs text: UIFont.TextStyle = .body, in traits: UITraitCollection? = nil) -> UIFont {
        Self.scaled(.systemFont(ofSize: style.size, weight: Self.weight(style.weight)), text, traits)
    }

    public func font(_ style: TextStyle<TextFace.Serif>, scaledAs text: UIFont.TextStyle = .body, in traits: UITraitCollection? = nil) -> UIFont {
        Self.scaled(title.font(style) as UIFont, text, traits)
    }

    public func font(_ style: TextStyle<TextFace.Mono>, scaledAs text: UIFont.TextStyle = .body, in traits: UITraitCollection? = nil) -> UIFont {
        Self.scaled(mono.font(style) as UIFont, text, traits)
    }

    /// A style's font, slanted where the words are stressed: what the agent says in emphasis.
    public func font(_ style: TextStyle<TextFace.Sans>, slanted: Bool, in traits: UITraitCollection? = nil) -> UIFont {
        let upright = font(style, in: traits)
        guard slanted, let slant = upright.fontDescriptor.withSymbolicTraits(upright.fontDescriptor.symbolicTraits.union(.traitItalic)) else { return upright }
        return UIFont(descriptor: slant, size: 0)
    }

    /// Words in the interface's face: as many lines as they need, so the largest text size cuts none.
    public func words(_ text: String = "", _ style: TextStyle<TextFace.Sans>, _ ink: @escaping @Sendable (Look) -> Tint) -> UILabel {
        Self.label(text, font(style), ink)
    }

    /// A title in the serif.
    public func title(_ text: String = "", _ style: TextStyle<TextFace.Serif>) -> UILabel {
        Self.label(text, font(style)) { $0.text }
    }

    /// Code, a path or an address in the mono face.
    public func code(_ text: String = "", _ ink: @escaping @Sendable (Look) -> Tint) -> UILabel {
        Self.label(text, font(.code), ink)
    }

    /// The one eyebrow: capitals, tracked, in the mono face and the tertiary ink.
    public func eyebrow(_ text: String = "") -> UILabel {
        let label = Self.label("", font(.eyebrow)) { $0.textTertiary }
        Self.setEyebrow(text, on: label)
        return label
    }

    /// Changes an eyebrow's words, keeping its capitals and tracking.
    public static func setEyebrow(_ text: String, on label: UILabel) {
        label.attributedText = NSAttributedString(string: text.uppercased(), attributes: [.kern: TextStyle.eyebrow.kern])
    }

    private static func label(_ text: String, _ font: UIFont, _ ink: @escaping @Sendable (Look) -> Tint) -> UILabel {
        let label = UILabel()
        label.text = text
        label.font = font
        label.adjustsFontForContentSizeCategory = true
        label.textColor = .ink(ink)
        label.numberOfLines = 0
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }

    private static func scaled(_ font: UIFont, _ text: UIFont.TextStyle, _ traits: UITraitCollection?) -> UIFont {
        UIFontMetrics(forTextStyle: text).scaledFont(for: font, compatibleWith: traits)
    }

    private static func weight(_ weight: TextWeight) -> UIFont.Weight {
        switch weight {
        case .regular: .regular
        case .medium: .medium
        case .semibold: .semibold
        }
    }
}
