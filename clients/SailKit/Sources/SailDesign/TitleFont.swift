#if canImport(CoreText)
import CoreText
import Foundation

/// Newsreader 500 for titles, read from the file the app ships beside JetBrains Mono and checked to
/// be that face; made from the file's own descriptor, so nothing is registered system-wide.
public struct TitleFont {
    public static let file = "Newsreader16pt-Medium.ttf"
    public static let family = "Newsreader 16pt"

    private let descriptor: CTFontDescriptor

    /// A serif of the platform's for every style: where the bundled file is not read (a test, a preview).
    public static var unbundled: TitleFont {
        TitleFont(descriptor: CTFontDescriptorCreateWithNameAndSize("Georgia" as CFString, TextStyle.title.size))
    }

    private init(descriptor: CTFontDescriptor) {
        self.descriptor = descriptor
    }

    public init(directory: URL) throws(LookError) {
        let url = directory.appending(path: Self.file)
        guard let found = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor], let descriptor = found.first
        else { throw .missing("no font in \(url.path)") }
        let font = CTFontCreateWithFontDescriptor(descriptor, TextStyle.title.size, nil)
        let family = CTFontCopyFamilyName(font) as String
        let style = CTFontCopyName(font, kCTFontStyleNameKey).map { $0 as String } ?? ""
        guard family == Self.family, style == "Medium" else { throw .missing("\(url.path) is \(family) \(style), not \(Self.family) Medium") }
        self.descriptor = descriptor
    }

    /// The serif at one of its own styles' size: the face has the one weight.
    public func font(_ style: TextStyle<TextFace.Serif>) -> CTFont {
        font(style, size: style.size)
    }

    /// The serif at a size asked for: a screen that scales the design's sizes asks here, and never resizes a font it was given.
    public func font(_ style: TextStyle<TextFace.Serif>, size: Double) -> CTFont {
        CTFontCreateWithFontDescriptor(descriptor, size, nil)
    }
}
#endif
