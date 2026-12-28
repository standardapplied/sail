import SailDesign
import SailTouchLook
import SwiftUI

/// Undo or Redo in an editing page's bar, at a bar glyph's size.
public struct EditGlyph: View {
    let symbol: Symbol

    public init(symbol: Symbol) {
        self.symbol = symbol
    }

    public var body: some View {
        Image(systemName: symbol.rawValue)
            .font(TouchFont.symbol(points: BarSymbolShape.square.points, weight: .medium))
            .imageScale(.large)
    }
}
