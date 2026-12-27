import CoreText
import SailDesign
import SwiftUI
import UIKit

/// What the design's sizes become on a phone. The design is set for a Mac's pointer (body at 13 pt). A phone does not grow every
/// size by one ratio (that made titles and detail lines loud, owner 23 Dec): each step of the design has its own phone size, the
/// steps the system's own ramp has (title 20, headline 17, body 15, detail 13, caption 12), then follows Dynamic Type from there.
public enum TouchScale {
    /// What a measure tied to the body's size (an indent, a marker's gap) grows by.
    public static let growth = 15.0 / 13.0

    /// The phone's size for a design size: its step's, or grown as the body is where the design has no such step.
    public static func points(_ design: Double) -> Double {
        switch design {
        case 22: 20
        case 15: 17
        case 13: 15
        case 12: 13
        case 11: 12
        case 10: 11
        default: (design * growth).rounded()
        }
    }

    /// The phone's display step, over every title: the serif name at the head of the drawer, as the Claude app's drawer sets its own
    /// (owner, 27 Dec). The design has no step this large; the phone alone draws it, and Dynamic Type scales it from here.
    public static let display = 28.0
}

private struct SailText<Face>: ViewModifier {
    let style: TextStyle<Face>
    let make: (TextStyle<Face>, Double) -> CTFont
    @ScaledMetric private var size: Double

    /// `style` at the phone's size for it, or at `points` where the phone sets a step the design has not.
    init(_ style: TextStyle<Face>, points: Double? = nil, make: @escaping (TextStyle<Face>, Double) -> CTFont) {
        self.style = style
        self.make = make
        _size = ScaledMetric(wrappedValue: points ?? TouchScale.points(style.size), relativeTo: .body)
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
        UIFontMetrics(forTextStyle: .body).scaledValue(for: points(size), compatibleWith: traits)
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

    /// Sets this text in the serif at the phone's display step (``TouchScale/display``), with Dynamic Type: a name at the head of the
    /// drawer.
    func sailDisplay() -> some View {
        modifier(SailText(TextStyle<TextFace.Serif>.display, points: TouchScale.display, make: { TouchFont.serif($0, size: $1) }))
    }

    /// Sets this text in one of the mono styles, scaled for the phone and with Dynamic Type.
    func sailMono(_ style: TextStyle<TextFace.Mono>) -> some View {
        modifier(SailText(style, make: { TouchFont.mono($0, size: $1) }))
    }
}
