import AppKit
import SailAPI
import SailControls
import SailLook

/// A list before it is listed, as the design's loading frame draws it, three rows with skeleton
/// bars where their words will be. A channel's
/// threads are two-line rows, a grid line between them: a title with its time at the line's end, a detail under it, past the
/// glyph's slot. The inbox's are one-line rows (`RowStyle.line`), no grid line between them: its
/// words and its place past the glyph's slot, its time at the line's end.
@MainActor
final class SkeletonRows: NSView {
    enum Kind {
        case threads, inbox
    }

    static let words: [(name: Double, place: Double)] = [(64, 104), (48, 88), (80, 120)]
    /// A thread's title and detail bars, row by row, and its time's.
    static let threadWords: [(title: Double, detail: Double)] = [(140, 220), (96, 180), (120, 200)], timeWidth = 36.0
    /// The room between a row's two bars.
    static let lineGap = Look.Space.xs

    var look: Look {
        didSet {
            for bar in bars.joined() {
                bar.look = look
            }
            needsDisplay = true
        }
    }

    private let kind: Kind
    private let bars: [[Skeleton]]

    init(look: Look, kind: Kind) {
        self.look = look
        self.kind = kind
        switch kind {
        case .threads:
            bars = Self.threadWords.map { words in
                [Skeleton(width: words.title, look: look), Skeleton(width: Self.timeWidth, height: 8, look: look), Skeleton(width: words.detail, height: 8, look: look)]
            }
        case .inbox:
            bars = Self.words.map { words in
                [Skeleton(width: words.place + words.name, look: look), Skeleton(width: Self.timeWidth, height: 8, look: look), Skeleton(width: words.name / 2, height: 8, look: look)]
            }
        }
        super.init(frame: .zero)
        for bar in bars.joined() {
            addSubview(bar)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var isFlipped: Bool {
        true
    }

    override func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        switch kind {
        case .threads: layOutTwoLines()
        case .inbox: layOutOneLine()
        }
    }

    /// Each row's title and detail from the row's words' start, past the glyph's slot, its time at
    /// the row's end on the title's line; mirrored right to left.
    private func layOutTwoLines() {
        let start = RowStyle.list.leading + TwoLineRowMeasure.glyphSlot, end = Double(bounds.width) - RowStyle.list.trailing
        for (index, row) in bars.enumerated() {
            let top = Double(index) * RowStyle.list.height
            let heights = row.map { Double($0.intrinsicContentSize.height) }
            let title = top + (RowStyle.list.height - heights[0] - Self.lineGap - heights[2]) / 2
            let at = [(start, title), (end - Self.timeWidth, title), (start, title + heights[0] + Self.lineGap)]
            for (bar, (x, y)) in zip(row, at) {
                let size = bar.intrinsicContentSize
                let mirrored = userInterfaceLayoutDirection == .rightToLeft ? Double(bounds.width) - x - Double(size.width) : x
                bar.frame = NSRect(origin: NSPoint(x: mirrored, y: y), size: size)
            }
        }
    }

    /// Each row's words and place past the glyph's slot, its time at the row's end, each centred in
    /// the row, the place ending before the time where the row is narrow; mirrored right to left.
    private func layOutOneLine() {
        let style = RowStyle.line, start = style.margin + style.leading + InboxLineMeasure.glyphSlot, end = Double(bounds.width) - style.margin - style.trailing
        for (index, row) in bars.enumerated() {
            let top = Double(index) * style.height, sizes = row.map(\.intrinsicContentSize)
            let timeStart = end - Self.timeWidth, placeStart = start + Double(sizes[0].width) + InboxLineMeasure.gap
            let widths = [Double(sizes[0].width), Self.timeWidth, min(Double(sizes[2].width), max(timeStart - InboxLineMeasure.gap - placeStart, 0))]
            for ((bar, size), (x, wide)) in zip(zip(row, sizes), zip([start, timeStart, placeStart], widths)) {
                let mirrored = userInterfaceLayoutDirection == .rightToLeft ? Double(bounds.width) - x - wide : x
                bar.frame = NSRect(x: mirrored, y: top + ((style.height - Double(size.height)) / 2).rounded(.down), width: wide, height: Double(size.height))
            }
        }
    }

    override func draw(_: NSRect) {
        guard kind != .inbox else { return }
        NSColor(look.gridLine).setFill()
        for index in 1 ..< Self.words.count {
            NSRect(x: 0, y: Double(index) * RowStyle.list.height, width: Double(bounds.width), height: 1).fill()
        }
    }
}
