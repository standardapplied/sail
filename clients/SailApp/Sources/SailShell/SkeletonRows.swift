import AppKit
import SailAPI
import SailControls
import SailLook

/// A list before it is listed, as the design's loading frame draws it, three rows with skeleton
/// bars where their words will be, a grid line between them. A workspaces list's rows are wide
/// rows under a head: a name, instance, state and owner in the wide row's columns. A channel's
/// threads are two-line rows: a title with its time at the line's end, a detail under it, past the
/// new mark's slot; the inbox's are the same from the row's inset, as its rows keep no such slot.
@MainActor
final class SkeletonRows: NSView {
    enum Kind {
        case workspaces, threads, inbox

        /// Where its first row starts: under the head, where it has one.
        var top: Double {
            self == .workspaces ? RowStyle.list.head : 0
        }
    }

    static let words: [(name: Double, place: Double)] = [(64, 104), (48, 88), (80, 120)]
    /// A thread's title and detail bars, row by row, and its time's.
    static let threadWords: [(title: Double, detail: Double)] = [(140, 220), (96, 180), (120, 200)], timeWidth = 36.0
    /// The least a name's bars are given before the state's, and the room between a name's two bars.
    static let nameLeast = 130.0, lineGap = Look.Space.xs
    static let height = RowStyle.list.head + Double(words.count) * RowStyle.list.height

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

    init(look: Look, kind: Kind = .workspaces) {
        self.look = look
        self.kind = kind
        switch kind {
        case .workspaces:
            bars = [[Skeleton(width: 46, height: 8, look: look)]] + Self.words.map { words in
                [Skeleton(width: words.name, look: look), Skeleton(width: words.place, height: 8, look: look), Skeleton(width: 74, height: 18, look: look), Skeleton(width: 60, look: look)]
            }
        case .threads, .inbox:
            bars = Self.threadWords.map { words in
                [Skeleton(width: words.title, look: look), Skeleton(width: Self.timeWidth, height: 8, look: look), Skeleton(width: words.detail, height: 8, look: look)]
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
        case .workspaces: layOutWorkspaces()
        case .threads, .inbox: layOutTwoLines()
        }
    }

    /// Each row's state where the wide row's state column starts, its owner after it, and the name's
    /// two lines at the row's leading inset.
    private func layOutWorkspaces() {
        let leading = RowStyle.list.leading, state = max(leading + Self.nameLeast, Double(bounds.width) - RowStyle.list.trailing - ProjectView.actionsColumn - WorkspaceLine.ownerColumn - WorkspaceLine.stateColumn)
        let head = bars[0][0].intrinsicContentSize
        bars[0][0].frame = NSRect(origin: NSPoint(x: leading, y: (RowStyle.list.head - Double(head.height)) / 2), size: head)
        for (index, row) in bars.dropFirst().enumerated() {
            let top = RowStyle.list.head + Double(index) * RowStyle.list.height
            let heights = row.map { Double($0.intrinsicContentSize.height) }
            let lines = heights[0] + Self.lineGap + heights[1], name = top + (RowStyle.list.height - lines) / 2
            let middle = { (height: Double) in top + (RowStyle.list.height - height) / 2 }
            let at = [(leading, name), (leading, name + heights[0] + Self.lineGap), (state, middle(heights[2])), (state + WorkspaceLine.stateColumn, middle(heights[3]))]
            for (bar, (x, y)) in zip(row, at) {
                bar.frame = NSRect(origin: NSPoint(x: x, y: y), size: bar.intrinsicContentSize)
            }
        }
    }

    /// Each row's title and detail from the row's words' start, past the new mark's slot where its
    /// rows keep one, its time at the row's end on the title's line; mirrored right to left.
    private func layOutTwoLines() {
        let start = RowStyle.list.leading + (kind == .threads ? TwoLineRowMeasure.markSlot : 0), end = Double(bounds.width) - RowStyle.list.trailing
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

    override func draw(_: NSRect) {
        NSColor(look.gridLine).setFill()
        for index in (kind == .workspaces ? 0 : 1) ..< Self.words.count {
            NSRect(x: 0, y: kind.top + Double(index) * RowStyle.list.height, width: Double(bounds.width), height: 1).fill()
        }
    }
}
