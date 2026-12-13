import AppKit
import SailAPI
import SailControls
import SailLook

/// The state glyphs (``StatusGlyph``), the ring set of SHELL-LOOK-3, in the families the round's sheet groups them by: each at three
/// times, at its 16 pt and at the least it is drawn at, and as the pixels it makes at 16 pt at one and two pixels a point; then the
/// closest pair, in progress and in review, side by side at 14 and 16.
@MainActor
extension GalleryEntry {
    static let statusGlyphs = GalleryEntry(name: "status-glyphs", title: "Status glyphs", columns: 3, specimens: statusGlyphSpecimens)

    /// Each glyph with the family and the word it says there; a glyph two families share is shown in the first.
    static let glyphFamilies: [(family: String, glyphs: [(StatusGlyph, String)])] = [
        ("stage", TaskStage.allCases.map { (StatusGlyph($0), $0.said) }),
        ("agent", [(.working, "Working"), (.needsYou, "Needs you"), (.waiting, "Waits"), (.paused, "Paused"), (.stopped, "Stopped"), (.failed, "Failed")]),
        ("workspace", [(.running, "Running")]),
        ("inbox", InboxKind.allCases.filter { $0 != .limit }.map { (StatusGlyph($0), $0.said) }),
    ]

    /// The sides each glyph is shown at: three times over, its own, and the least it is drawn at.
    static let magnified = [3 * StatusGlyph.side, StatusGlyph.side, StatusGlyph.least]

    static func statusGlyphSpecimens(look: Look, mono _: LabelFont) -> [Specimen] {
        let each = glyphFamilies.flatMap { family in
            family.glyphs.map { glyph, said in
                let card = laidOut([
                    [StatusSizes(glyph, sides: magnified, look: look)],
                    [StatusPixels(glyph, scale: 1, cell: 4, look: look), StatusPixels(glyph, scale: 2, cell: 2, look: look)],
                ])
                return Specimen(label: "\(family.family): \(said)", view: card, size: card.frame.size)
            }
        }
        let pair = laidOut([[StatusSizes(.inProgress, sides: [StatusGlyph.least, StatusGlyph.side], look: look), StatusSizes(.inReview, sides: [StatusGlyph.least, StatusGlyph.side], look: look)]])
        let limit = laidOut([[StatusSizes(StatusGlyph(InboxKind.limit), sides: [StatusGlyph.side], look: look)]])
        return each + [
            Specimen(label: "in progress, in review: 14, 16", view: pair, size: pair.frame.size),
            Specimen(label: "inbox: Limit reached", view: limit, size: limit.frame.size),
        ]
    }
}

/// A glyph at each of `sides`, side by side on the surface, centred on one line, each on whole points.
final class StatusSizes: NSView {
    private let glyph: StatusGlyph
    private let sides: [Double]
    private let look: Look

    init(_ glyph: StatusGlyph, sides: [Double], look: Look) {
        self.glyph = glyph
        self.sides = sides
        self.look = look
        super.init(frame: Self.frame(sides))
    }

    /// The frame that holds `sides` side by side, `Look.Space.l` apart, as tall as the largest.
    private static func frame(_ sides: [Double]) -> NSRect {
        NSRect(x: 0, y: 0, width: sides.reduce(0, +) + Double(max(sides.count - 1, 0)) * Look.Space.l, height: sides.max() ?? 0)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var isFlipped: Bool {
        true
    }

    override func draw(_: NSRect) {
        NSColor(Tint(look.surface)).setFill()
        bounds.fill()
        var left = 0.0
        for side in sides {
            Draw.status(glyph, in: NSRect(x: left, y: ((Double(bounds.height) - side) / 2).rounded(.down), width: side, height: side), look: look)
            left += side + Look.Space.l
        }
    }
}

/// A glyph drawn at its 16 pt at `scale` pixels a point on the surface, each pixel shown as a square `cell` points wide.
final class StatusPixels: NSView {
    private let pixels: NSBitmapImageRep?

    init(_ glyph: StatusGlyph, scale: Double, cell: Double, look: Look) {
        let side = StatusGlyph.side
        pixels = Painted(look: look, frame: NSRect(x: 0, y: 0, width: side, height: side)) { rect in
            Draw.status(glyph, in: rect, look: look)
        }.drawn(scale: scale)
        super.init(frame: NSRect(x: 0, y: 0, width: side * scale * cell, height: side * scale * cell))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var isFlipped: Bool {
        true
    }

    override func draw(_: NSRect) {
        guard let pixels else { return }
        let cell = Double(bounds.width) / Double(pixels.pixelsWide)
        for y in 0 ..< pixels.pixelsHigh {
            for x in 0 ..< pixels.pixelsWide {
                guard let colour = pixels.colorAt(x: x, y: y) else { continue }
                colour.setFill()
                NSRect(x: Double(x) * cell, y: Double(y) * cell, width: cell, height: cell).fill()
            }
        }
    }
}
