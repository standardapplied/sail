import CoreText
import SailDesign
import SwiftUI
import UIKit

/// The design's faces as the phone asks for them. SailDesign makes every font (the bundled JetBrains Mono and Newsreader from the
/// app's `Fonts`, the system's face for the interface); the phone gives each the size it wants, the style's scaled for a thumb and for
/// Dynamic Type, and never resizes a font it was given.
public enum TouchFaces {
    /// JetBrains Mono, read once from the bundle's `Fonts` as `ci/bundle` lays them down; the platform's mono where they are not
    /// there (a test, a preview).
    nonisolated(unsafe) public static let mono = (try? LabelFont(directory: directory)) ?? .unbundled
    /// Newsreader, read once beside it; the platform's serif where it is not there.
    nonisolated(unsafe) public static let serif = (try? TitleFont(directory: directory)) ?? .unbundled
    /// The system's face.
    public static let interface = InterfaceFont()

    private static var directory: URL {
        Bundle.main.bundleURL.appending(path: "Fonts")
    }
}

public enum TouchFont {
    /// The sizes an SF Symbol is drawn at beside text, by step as the spacing is: a symbol is no text, so the style scale does not move it.
    public enum SymbolSize: Double, Sendable {
        case xs = 12, s = 13, m = 14, l = 15, xl = 17, xxl = 18, hero = 28
    }

    /// The interface's face in one of its styles at `size` points (the style's, scaled by the caller), slanted for emphasis.
    public static func sans(_ style: TextStyle<TextFace.Sans>, size: Double, emphasis: Bool = false) -> CTFont {
        TouchFaces.interface.font(style, size: size, emphasis: emphasis)
    }

    /// JetBrains Mono in one of its styles at `size` points.
    public static func mono(_ style: TextStyle<TextFace.Mono>, size: Double) -> CTFont {
        TouchFaces.mono.font(style, size: size)
    }

    /// Newsreader in one of its styles at `size` points.
    public static func serif(_ style: TextStyle<TextFace.Serif>, size: Double) -> CTFont {
        TouchFaces.serif.font(style, size: size)
    }

    /// A symbol's font at one of its steps and a weight: the interface's face as the rail's symbols are set, so the symbol takes its
    /// size and weight from the font as it does from any text.
    public static func symbol(_ size: SymbolSize, weight: TextWeight = .regular) -> Font {
        symbol(points: size.rawValue, weight: weight)
    }

    /// A symbol's font at `points`, where a step is not what it follows (a chevron that follows its row's measure).
    public static func symbol(points: Double, weight: TextWeight = .regular) -> Font {
        Font(sans(.railSymbol.weighted(weight), size: points))
    }

    /// A UIKit symbol drawn at one of its steps.
    public static func symbolConfiguration(_ size: SymbolSize, weight: TextWeight = .regular) -> UIImage.SymbolConfiguration {
        symbolConfiguration(points: size.rawValue, weight: weight)
    }

    /// A UIKit symbol drawn at `points`, where a step is not what it follows.
    public static func symbolConfiguration(points: Double, weight: TextWeight = .regular) -> UIImage.SymbolConfiguration {
        UIImage.SymbolConfiguration(font: ui(sans(.railSymbol.weighted(weight), size: points)))
    }

    /// A font as UIKit holds it: `CTFont` and `UIFont` are one object.
    public static func ui(_ font: CTFont) -> UIFont {
        unsafeBitCast(font, to: UIFont.self)
    }
}

public extension View {
    /// Draws this symbol at one of its steps and weight.
    func sailSymbol(_ size: TouchFont.SymbolSize, weight: TextWeight = .regular) -> some View {
        font(TouchFont.symbol(size, weight: weight))
    }
}

/// How the words of one paragraph are set: an interface style at the size the screen asks of it, and from that size, in the same
/// faces, strong and stressed words, a mention, and code at the mono face's own step under the body.
public struct TouchWords: Equatable, Sendable {
    public let style: TextStyle<TextFace.Sans>
    public let size: Double

    public init(_ style: TextStyle<TextFace.Sans>, size: Double) {
        self.style = style
        self.size = size
    }

    /// The face of words that are strong, a mention or stressed: strong is the semibold, a mention at least the medium.
    public func sans(strong: Bool = false, mention: Bool = false, emphasis: Bool = false) -> CTFont {
        let weight: TextWeight = strong || style.weight == .semibold ? .semibold : mention && style.weight == .regular ? .medium : style.weight
        return TouchFont.sans(style.weighted(weight), size: size, emphasis: emphasis)
    }

    /// Code in the words, `code` as far under the body as the design sets it.
    public func code(strong: Bool = false) -> CTFont {
        let code = TextStyle<TextFace.Mono>.code
        return TouchFont.mono(strong ? code.weighted(.semibold) : code, size: size * code.size / TextStyle<TextFace.Sans>.body.size)
    }

    public func font(strong: Bool = false, mention: Bool = false, emphasis: Bool = false) -> Font {
        Font(sans(strong: strong, mention: mention, emphasis: emphasis))
    }

    public func codeFont(strong: Bool = false) -> Font {
        Font(code(strong: strong))
    }

    public func ui(strong: Bool = false, mention: Bool = false, emphasis: Bool = false) -> UIFont {
        TouchFont.ui(sans(strong: strong, mention: mention, emphasis: emphasis))
    }

    public func uiCode(strong: Bool = false) -> UIFont {
        TouchFont.ui(code(strong: strong))
    }
}
