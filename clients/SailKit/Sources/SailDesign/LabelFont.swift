#if canImport(CoreText)
import CoreText
import Foundation

/// JetBrains Mono as the controls set it: Medium for eyebrows, Regular for code and key hints,
/// SemiBold for a project tile's initial; read from the files the app ships and checked to be those
/// faces. Apart from `TerminalFonts`, so a terminal never needs the controls' faces to open.
public struct LabelFont {
    private let descriptors: [TextWeight: CTFontDescriptor]

    /// Menlo for every style: where the bundled files are not read (a test, a preview).
    public static var unbundled: LabelFont {
        LabelFont(descriptors: [:])
    }

    private init(descriptors: [TextWeight: CTFontDescriptor]) {
        self.descriptors = descriptors
    }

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
        font(style, size: style.size)
    }

    /// The mono face at one of its own styles' weight and a size asked for: a screen that scales the design's sizes (a phone's, with
    /// Dynamic Type) asks here, and never resizes a font it was given.
    public func font(_ style: TextStyle<TextFace.Mono>, size: Double) -> CTFont {
        descriptors[style.weight].map { CTFontCreateWithFontDescriptor($0, size, nil) } ?? CTFontCreateWithName("Menlo" as CFString, size, nil)
    }
}

/// The system's own face for the interface, as the platform draws it at a size (SF, with its optical sizes), in one of the three
/// weights: the one maker of it, for AppKit's and UIKit's text and for SwiftUI's `Font(_:)` alike.
public struct InterfaceFont: Sendable {
    public init() {}

    /// The face at one of its own styles' weight and a size asked for, slanted for words stressed in a line.
    public func font(_ style: TextStyle<TextFace.Sans>, size: Double, emphasis: Bool = false) -> CTFont {
        let base = CTFontCreateUIFontForLanguage(.system, size, nil) ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
        let weight = CTFontDescriptorCreateWithAttributes([kCTFontTraitsAttribute: [kCTFontWeightTrait: Self.weight(style.weight)]] as CFDictionary)
        let weighted = CTFontCreateCopyWithAttributes(base, size, nil, weight)
        guard emphasis else { return weighted }
        return CTFontCreateCopyWithSymbolicTraits(weighted, size, nil, .italicTrait, .italicTrait) ?? weighted
    }

    /// What the platform's weight scale gives each of the design's three (`UIFont.Weight` and `NSFont.Weight` read the same).
    static func weight(_ weight: TextWeight) -> Double {
        switch weight {
        case .regular: 0
        case .medium: 0.23
        case .semibold: 0.3
        }
    }
}
#endif
