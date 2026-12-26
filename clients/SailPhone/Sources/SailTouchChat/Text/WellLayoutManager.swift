import SailTouchLook
import UIKit

/// A layout manager that draws the wells behind words that stand in one: inline code and mentions, each a rounded ground a little
/// taller than its words. The one place a well is drawn, for the composer's text and for a message's; each says which attributes
/// mark a well (``wellKeys``).
class WellLayoutManager: NSLayoutManager {
    var look = Look.light
    /// The attributes whose runs stand in a well.
    var wellKeys: [NSAttributedString.Key] = []

    /// Whether a run marked by `key` at `index` stands in a well: all do unless a subclass says otherwise.
    func draws(_: NSAttributedString.Key, at _: Int) -> Bool {
        true
    }

    /// How far a well stands out before and after its run marked by `key` at `index`.
    func outset(_: NSAttributedString.Key, at _: Int) -> (lead: Double, trail: Double) {
        (2, 2)
    }

    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: CGPoint) {
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
        guard let container = textContainers.first else { return }
        drawWells(in: characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil), container: container, origin: origin)
    }

    func drawWells(in characters: NSRange, container: NSTextContainer, origin: CGPoint) {
        guard let storage = textStorage else { return }
        for key in wellKeys {
            storage.enumerateAttribute(key, in: characters) { value, range, _ in
                guard value != nil, draws(key, at: range.location) else { return }
                let edge = outset(key, at: range.location)
                UIColor(look.fillWellStrong).setFill()
                enumerateEnclosingRects(forGlyphRange: glyphRange(forCharacterRange: range, actualCharacterRange: nil), withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: container) { rect, _ in
                    // A well that wraps ends at its line's last word, not at the line's edge.
                    var rect = rect
                    let glyph = self.glyphIndex(for: CGPoint(x: rect.midX, y: rect.midY), in: container)
                    rect.size.width = min(rect.maxX, self.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil).maxX) - rect.minX
                    var well = rect.offsetBy(dx: origin.x, dy: origin.y).insetBy(dx: 0, dy: rect.height * 0.12)
                    well.origin.x -= edge.lead
                    well.size.width += edge.lead + edge.trail
                    UIBezierPath(roundedRect: well, cornerRadius: min(Look.Corner.control, Look.Corner.full(well.height))).fill()
                }
            }
        }
    }
}
