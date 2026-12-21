import SailDesign
import SwiftUI

/// What the design's sizes become on a phone. The design is set for a Mac's pointer (body at 13 pt); a thumb reads 17 pt as body,
/// the system's own size, so every style is scaled by the one ratio, then follows Dynamic Type from there.
public enum TouchScale {
    public static let growth = 17.0 / 13.0
}

private struct SailText<Face>: ViewModifier {
    let style: TextStyle<Face>
    let face: Font.Design
    @ScaledMetric private var size: Double

    init(_ style: TextStyle<Face>, face: Font.Design) {
        self.style = style
        self.face = face
        _size = ScaledMetric(wrappedValue: style.size * TouchScale.growth, relativeTo: .body)
    }

    func body(content: Content) -> some View {
        content
            .font(.system(size: size, weight: style.weight.weight, design: face))
            .kerning(style.tracking * size)
    }
}

extension TextWeight {
    var weight: Font.Weight {
        switch self {
        case .regular: .regular
        case .medium: .medium
        case .semibold: .semibold
        }
    }
}

public extension View {
    /// Sets this text in one of the interface's styles, scaled for the phone and with Dynamic Type.
    func sailText(_ style: TextStyle<TextFace.Sans>) -> some View {
        modifier(SailText(style, face: .default))
    }

    /// Sets this text in one of the titles' styles (the serif), scaled for the phone and with Dynamic Type.
    func sailTitle(_ style: TextStyle<TextFace.Serif>) -> some View {
        modifier(SailText(style, face: .serif))
    }

    /// Sets this text in one of the mono styles, scaled for the phone and with Dynamic Type.
    func sailMono(_ style: TextStyle<TextFace.Mono>) -> some View {
        modifier(SailText(style, face: .monospaced))
    }
}
