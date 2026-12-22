import SailDesign
import SwiftUI

/// Every icon class on the phone at one size, in one place. The design's sizes are the Mac's (a row's glyph 16, a header's icon 16, a
/// tile 32); a thumb asks a little more than a pointer, so the phone stays at or just above them and never at the 17 to 24 the
/// system's own defaults and the first drawings used. Touch targets are not here: they stay `Look.Size.bar` whatever the glyph is.
public enum TouchIcon {
    /// A symbol in a navigation or tool bar. The bar's glass circle is the system's; the glyph in it is drawn at this step, one weight
    /// for every button in a bar.
    public static let bar = TouchFont.SymbolSize.l
    /// The design's own line icons in a bar (the menu, the plus): a box whose strokes stand as tall as ``bar``'s symbols.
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

public extension View {
    /// A symbol as a bar button draws it.
    func barSymbol() -> some View {
        sailSymbol(TouchIcon.bar, weight: .medium)
    }
}
