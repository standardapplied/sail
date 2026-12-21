import SailDesign
import SailTouchLook

/// How tall the composer's box is and how round: one line is a capsule at least `oneLine` tall (a bar, scaled with the text); it
/// grows with its words to ``tallest`` lines, past which they scroll; and once it is more than a line it is a box, not a capsule,
/// whose ends would be wrong on a tall field.
struct ComposerMetrics: Equatable {
    /// How many lines the box grows to before its words scroll.
    static let tallest = 6.0

    /// Where the words start, in from the box's edge.
    static let textLead = Look.Space.l + 2

    /// The height of the text's line.
    var lineHeight: Double
    /// The box's height at rest: the least a box is, and the one line's.
    var oneLine: Double

    /// The room over and under the words, which centres the one line in the capsule.
    var inset: Double {
        max((oneLine - lineHeight) / 2, 0)
    }

    var tallestHeight: Double {
        lineHeight * Self.tallest + inset * 2
    }

    /// The box's height for words that need `used`, the text's own height; and whether they scroll inside it.
    func fit(_ used: Double) -> (height: Double, scrolls: Bool) {
        let wanted = used.rounded(.up) + inset * 2
        return (min(max(wanted, oneLine), tallestHeight), wanted > tallestHeight + 0.5)
    }

    /// The box's corner at `height`: a capsule's while it is one line, the chat box's once it is more.
    func corner(at height: Double) -> Double {
        height <= oneLine + 0.5 ? Look.Corner.full(oneLine) : Look.Corner.chatBox
    }
}

extension ComposerFacts {
    /// Whether Send may be pressed: the person may post, there are words, and they are not too long.
    func canSend(hasWords: Bool, tooLong: Bool) -> Bool {
        canPost && hasWords && !tooLong
    }
}
