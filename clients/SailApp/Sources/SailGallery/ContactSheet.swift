import AppKit
import SailControls
import SailLook

/// A component's specimens in a grid on the surface, `columns` a line in reading order, each under
/// its caption in the eyebrow, the sheet's title over them all in the label's strong style; each
/// column as wide as its widest specimen and each line as tall as its tallest.
@MainActor
final class ContactSheet: NSView {
    private let title: String
    private let cells: [(caption: String, image: NSBitmapImageRep)]
    private let columns: Int
    private let look: Look
    private let mono: LabelFont

    init(title: String, cells: [(String, NSBitmapImageRep)], columns: Int, look: Look, mono: LabelFont) {
        self.title = title
        self.cells = cells.map { (caption: $0.0, image: $0.1) }
        self.columns = max(1, columns)
        self.look = look
        self.mono = mono
        super.init(frame: .zero)
        setFrameSize(size)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var isFlipped: Bool {
        true
    }

    private var lines: [ArraySlice<(caption: String, image: NSBitmapImageRep)>] {
        stride(from: 0, to: cells.count, by: columns).map { cells[$0 ..< min($0 + columns, cells.count)] }
    }

    private var widths: [Double] {
        (0 ..< columns).map { column in lines.compactMap { $0.dropFirst(column).first }.map { Double($0.image.size.width) }.max() ?? 0 }
    }

    private var heights: [Double] {
        lines.map { line in TextStyle.eyebrow.lineHeight + Gallery.captionGap + (line.map { Double($0.image.size.height) }.max() ?? 0) }
    }

    private var head: Double {
        TextStyle<TextFace.Sans>.labelStrong.lineHeight + Gallery.down
    }

    /// The sheet's size: its margins round the title and the grid.
    var size: NSSize {
        let width = 2 * Gallery.margin + widths.reduce(0, +) + Double(columns - 1) * Gallery.across
        let height = 2 * Gallery.margin + head + heights.reduce(0, +) + Double(max(0, lines.count - 1)) * Gallery.down
        return NSSize(width: width, height: height)
    }

    override func draw(_: NSRect) {
        NSColor(Tint(look.surface)).setFill()
        bounds.fill()
        let heading = NSAttributedString(string: title, attributes: TextSetting.interface(.labelStrong).attributes(look.text))
        heading.draw(at: NSPoint(x: Gallery.margin, y: Gallery.margin))
        var top = Gallery.margin + head
        for (line, height) in zip(lines, heights) {
            var left = Gallery.margin
            for (cell, width) in zip(line, widths) {
                Draw.eyebrow(cell.caption, mono: mono, ink: look.textTertiary).draw(at: NSPoint(x: left, y: top))
                let image = NSRect(x: left, y: top + TextStyle.eyebrow.lineHeight + Gallery.captionGap, width: Double(cell.image.size.width), height: Double(cell.image.size.height))
                cell.image.draw(in: image, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                left += width + Gallery.across
            }
            top += height + Gallery.down
        }
    }
}
