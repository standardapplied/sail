import CoreText
import SailDesign
import SwiftUI
import UIKit

/// What the design's sizes become on a phone. The design is set for a Mac's pointer (body at 13 pt); a thumb reads 17 pt as body,
/// the system's own size, so every style is scaled by the one ratio, then follows Dynamic Type from there.
public enum TouchScale {
    public static let growth = 17.0 / 13.0
}

private struct SailText<Face>: ViewModifier {
    let style: TextStyle<Face>
    let make: (TextStyle<Face>, Double) -> CTFont
    @ScaledMetric private var size: Double

    init(_ style: TextStyle<Face>, make: @escaping (TextStyle<Face>, Double) -> CTFont) {
        self.style = style
        self.make = make
        _size = ScaledMetric(wrappedValue: style.size * TouchScale.growth, relativeTo: .body)
    }

    func body(content: Content) -> some View {
        content
            .font(Font(make(style, size)))
            .kerning(style.tracking * size)
    }
}

public extension TouchScale {
    /// A design size as the phone sets it at the Dynamic Type of `traits`: for UIKit text, where `@ScaledMetric` is not.
    static func scaled(_ size: Double, traits: UITraitCollection) -> Double {
        UIFontMetrics(forTextStyle: .body).scaledValue(for: size * growth, compatibleWith: traits)
    }
}

public extension View {
    /// Sets this text in one of the interface's styles, scaled for the phone and with Dynamic Type.
    func sailText(_ style: TextStyle<TextFace.Sans>) -> some View {
        modifier(SailText(style, make: { TouchFont.sans($0, size: $1) }))
    }

    /// Sets this text in one of the titles' styles (the serif), scaled for the phone and with Dynamic Type.
    func sailTitle(_ style: TextStyle<TextFace.Serif>) -> some View {
        modifier(SailText(style, make: { TouchFont.serif($0, size: $1) }))
    }

    /// Sets this text in one of the mono styles, scaled for the phone and with Dynamic Type.
    func sailMono(_ style: TextStyle<TextFace.Mono>) -> some View {
        modifier(SailText(style, make: { TouchFont.mono($0, size: $1) }))
    }
}
