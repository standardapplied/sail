#if canImport(CoreText)
import CoreText
import Foundation

/// JetBrains Mono as the controls set it: Medium for eyebrows, Regular for code and key hints,
/// SemiBold for a project tile's initial; read from the files the app ships and checked to be those
/// faces. Apart from `TerminalFonts`, so a terminal never needs the controls' faces to open.
public struct LabelFont {
    private let descriptors: [TextWeight: CTFontDescriptor]

    public init(directory: URL) throws(LookError) {
        var descriptors: [TextWeight: CTFontDescriptor] = [:]
        for weight in TextWeight.allCases {
            let face = Self.face(weight), url = directory.appending(path: face + ".ttf")
            guard let found = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor], let descriptor = found.first
            else { throw .missing("no font in \(url.path)") }
            let name = CTFontCopyPostScriptName(CTFontCreateWithFontDescriptor(descriptor, TextStyle.code.size, nil)) as String
            guard name == face else { throw .missing("\(url.path) is \(name), not \(face)") }
            descriptors[weight] = descriptor
        }
        self.descriptors = descriptors
    }

    /// The PostScript name of the face at `weight`, which its file is named for.
    public static func face(_ weight: TextWeight) -> String {
        switch weight {
        case .regular: "JetBrainsMono-Regular"
        case .medium: "JetBrainsMono-Medium"
        case .semibold: "JetBrainsMono-SemiBold"
        }
    }

    /// The mono face at one of its own styles' size and weight.
    public func font(_ style: TextStyle<TextFace.Mono>) -> CTFont {
        descriptors[style.weight].map { CTFontCreateWithFontDescriptor($0, style.size, nil) } ?? CTFontCreateWithName("Menlo" as CFString, style.size, nil)
    }
}
#endif
