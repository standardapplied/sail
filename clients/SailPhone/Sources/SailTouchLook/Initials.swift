import SailDesign
import SwiftUI

/// A person's initials on their disc, one way everywhere a disc is drawn (the drawer's person, a row's avatar, the Account page's head,
/// a message's author, a pile's face): the first letters of the name's first two words, in the label's strong weight at the phone
/// ramp's step that fills the disc. A disc is a mark and keeps its side, so its letters keep theirs whatever the type size.
public enum Initials {
    /// The first letters of a name's first two words; of one word, its first letter.
    public static func of(_ name: String) -> String {
        String(name.split(whereSeparator: \.isWhitespace).prefix(2).compactMap(\.first)).uppercased()
    }

    /// The font of the initials on a disc `side` across: the largest step of the phone's ramp (badge 11 to title 20, then the hero
    /// symbol's 28) no taller than ``part`` of the side, and never under the ramp's least.
    public static func font(side: Double) -> Font {
        Font(TouchFont.sans(.labelStrong, size: points(side: side)))
    }

    /// The step ``font(side:)`` sets the initials at.
    public static func points(side: Double) -> Double {
        let fits = side * part
        return steps.last { $0 <= fits } ?? steps[0]
    }

    /// How tall the initials stand on their disc at most, as a part of its side.
    public static let part = 0.42

    /// The steps the initials may take, smallest first: the phone's ramp (``TouchScale/points(_:)``), then the hero symbol's.
    static let steps: [Double] = [10.0, 11, 12, 13, 15, 22].map(TouchScale.points) + [TouchFont.SymbolSize.hero.rawValue]
}
