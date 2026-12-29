import SailDesign
import SwiftUI

/// A tile: a small box of the lifted paper on the page's ground that is one thing to press (Home's counts, Search's kinds). One
/// look wherever a tile stands: the box's corner, a hairline edge, no shadow. A card (``TouchCard``) holds rows and has the card's
/// larger corner; a tile is one target and has the box's.
public enum TouchTile {
    /// A tile's shape: the box's corner.
    public static var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: Look.Corner.box)
    }
}

/// A tile's ground and its press: the lifted paper, the pressed fill over it from the finger's landing, let go over `fast`, and the
/// hairline edge. A `lit` tile (one that wants the person) stands on the quiet well alone, with no edge, and is pressed the same.
public struct TouchTilePress: ButtonStyle {
    let lit: Bool
    @Environment(\.look) private var look

    public init(lit: Bool = false) {
        self.lit = lit
    }

    public func makeBody(configuration: Configuration) -> some View {
        FingerPress(pressed: configuration.isPressed) { shows, release in
            configuration.label
                .background(lit ? Color(look.fillWell) : Color(look.surface), in: TouchTile.shape)
                .overlay { TouchTile.shape.fill(shows ? Color(look.fillPressed) : .clear).animation(release, value: shows) }
                .overlay { if !lit { TouchTile.shape.strokeBorder(Color(look.separator), lineWidth: Look.hairline) } }
                .contentShape(TouchTile.shape)
        }
    }
}
