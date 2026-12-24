import SailDesign
import SwiftUI
import UIKit

/// Every icon class on the phone at one size, in one place. The design's sizes are the Mac's (a row's glyph 16, a header's icon 16, a
/// tile 32); a thumb asks a little more than a pointer, so the phone stays at or just above them and never at the 17 to 24 the
/// system's own defaults and the first drawings used. Touch targets are not here: they stay `Look.Size.bar` whatever the glyph is.
public enum TouchIcon {
    /// The box every glyph in a navigation or tool bar stands in, measured on its longer side: our own line icons and every symbol
    /// read as one family because each is drawn to it, never past it by more than its edge. A symbol's point size is not its box (a
    /// wide symbol at a square one's size stands half again as wide), so each shape of symbol has the size below that fills it.
    public static let barBox = 17.0
    /// A symbol in a bar about as wide as it is tall, or wider and thin (the pencil, the ellipsis): at this step its longer side is
    /// ``barBox``. The bar's glass circle is the system's.
    public static let bar = TouchFont.SymbolSize.m
    /// A symbol in a bar half again as wide as it is tall (the keyboard and its hiding twin): drawn at these points so its width is
    /// ``barBox``. No step is this small; it serves only here.
    public static let barWide = 11.0
    /// The weight of a symbol in a bar: at ``bar`` its stroke is the design's line icons' beside it (about 1.6).
    public static let barWeight = TextWeight.medium
    /// The weight of a wide symbol, one heavier: a symbol's stroke follows its point size, and at ``barWide`` the bar's weight drew
    /// the keyboard's at 1.2, a lighter glyph than its neighbours.
    public static let barWideWeight = TextWeight.semibold
    /// The design's own line icons in a bar (the menu, the plus): a 24-unit box whose strokes stand inside ``barBox``.
    public static let barLine = 22.0
    /// A symbol that leads a row of the drawer and the side column, and the New thread pencil at a section's head.
    public static let row = TouchFont.SymbolSize.l
    /// A state glyph that leads an inbox row: the design's row glyph (16) and two points, for a row of two lines.
    public static let inboxGlyph = StatusGlyph.side + 2
    /// The program's mark that leads a terminal's row, in its 28 tile.
    public static let programMark = 20.0
    /// The composer's mention and send symbols, and the disc the send and stop symbols stand in.
    public static let composer = TouchFont.SymbolSize.l
    public static let composerDisc = Look.Size.controlRegular
    /// The company's tile and the person's avatar in the drawer: the rail's tile.
    public static let tile = Look.Size.railTile
}

/// The shape of a symbol in a bar, which says the size that brings it to ``TouchIcon/barBox``.
public enum BarSymbolShape: CaseIterable, Sendable {
    /// About as wide as tall, or wider and thin: the pencil, the ellipsis.
    case square
    /// Half again as wide as tall: the keyboard.
    case wide

    /// The points the symbol is drawn at.
    public var points: Double {
        switch self {
        case .square: TouchIcon.bar.rawValue
        case .wide: TouchIcon.barWide
        }
    }

    /// The weight it is drawn at, which keeps its stroke the bar's.
    public var weight: TextWeight {
        switch self {
        case .square: TouchIcon.barWeight
        case .wide: TouchIcon.barWideWeight
        }
    }
}

/// Every system symbol a bar on the phone draws, each with its shape: a bar names one of these and never a symbol's name or a size.
public enum BarSymbol: String, CaseIterable, Sendable {
    case newThread = "square.and.pencil"
    case more = "ellipsis"
    case keyboard
    case hideKeyboard = "keyboard.chevron.compact.down"

    public var shape: BarSymbolShape {
        switch self {
        case .keyboard, .hideKeyboard: .wide
        case .newThread, .more: .square
        }
    }

    /// The symbol as a bar button's label draws it. A bar draws its symbols at the large scale, a quarter over the font's; it is
    /// said here, so the symbol is the same in a bar and out of one, and the sizes above are the drawn ones.
    @MainActor public var image: some View {
        Image(systemName: rawValue)
            .font(TouchFont.symbol(points: shape.points, weight: shape.weight))
            .imageScale(.large)
    }

    /// The symbol as UIKit draws it, at the same size, weight and scale: what the bar's test measures.
    public var uiImage: UIImage? {
        let drawn = TouchFont.symbolConfiguration(points: shape.points, weight: shape.weight)
        return UIImage(systemName: rawValue, withConfiguration: drawn.applying(UIImage.SymbolConfiguration(scale: .large)))
    }
}
