import AppKit
import SailControls
import SailLook

/// What a channel's Environment page is assembled from, approved parts each: a column of blocks, a section's eyebrow head with its
/// actions at its end, a list's frame holding label-and-value rows, a line of words, skeleton rows, and a frame holding one view.
/// Each is made in one look, and made again when the look changes.
@MainActor
package enum EnvironmentParts {
    /// The page's reading column: as wide as the page less its sides, but no wider than this.
    package static let column = 640.0
    /// The page's padding (`PageColumn`'s), between sections, a head to what it heads, a frame's inside.
    package static let top = Look.Space.xxl, sides = Look.Space.x3l, sectionGap = Look.Space.xxl, headGap = Look.Space.s
    static let frameInset = (across: Look.Space.l, down: Look.Space.s)

    /// A block of a column: its view, the room over it, and its height at a width.
    package struct Block {
        let view: NSView
        var gap = 0.0
        let height: @MainActor (Double) -> Double
    }

    /// `view` at its own fixed `height`.
    static func fixed(_ view: NSView, _ height: Double, gap: Double = 0) -> Block {
        Block(view: view, gap: gap) { _ in height }
    }

    /// A banner at its height for the width.
    static func banner(_ banner: Banner, gap: Double = headGap) -> Block {
        Block(view: banner, gap: gap) { banner.height(width: $0) }
    }

    /// A section's head: its name in the eyebrow at the leading edge, its actions at the trailing edge.
    static func head(_ name: String, actions: [SailButton] = [], mono: LabelFont, look: Look, gap: Double = sectionGap) -> Block {
        fixed(SectionHead(name, actions: actions, mono: mono, look: look), Look.Size.controlSmall, gap: gap)
    }

    /// A list's frame holding `rows`, their labels in one column as wide as the widest of `labels` (theirs, where none is given: a
    /// page gives every section of words one column, so their values line up down the page).
    static func rows(_ rows: [(String?, String)], labels: [String]? = nil, mono: LabelFont? = nil, look: Look, gap: Double = headGap) -> Block {
        let made = rows.map { LabelValueRow(label: $0.0, value: $0.1, mono: mono, look: look) }
        let column = labels ?? rows.compactMap(\.0)
        let frame = Framed(made, look: look) { width in LabelValueRow.labelColumn(for: column, mono: mono, width: width) }
        return Block(view: frame, gap: gap) { _ in frame.height }
    }

    /// A list's frame holding one row: `label`, then `button`, a menu's, where a row's value stands.
    static func menuRow(_ label: String, button: SailButton, look: Look, gap: Double = headGap) -> Block {
        let frame = Framed([MenuValueRow(label: label, button: button, look: look)], look: look) { width in LabelValueRow.labelColumn(for: [label], width: width) }
        return Block(view: frame, gap: gap) { _ in frame.height }
    }

    /// A list's frame holding one line of words in the secondary ink: what a section says when it holds nothing.
    static func none(_ words: String, look: Look, gap: Double = headGap) -> Block {
        let frame = Framed([Line(words, style: .label, ink: look.textSecondary)], look: look) { _ in 0 }
        return Block(view: frame, gap: gap) { _ in frame.height }
    }

    /// A list's frame holding skeleton bars `widths` long, a row each.
    static func skeletons(_ widths: [Double], look: Look, gap: Double = headGap) -> Block {
        let frame = Framed(widths.map { SkeletonLine(width: $0, look: look) }, look: look) { _ in 0 }
        return Block(view: frame, gap: gap) { _ in frame.height }
    }

    /// The one line a slow wait adds under its skeleton rows (``SlowLine``), its room kept from the start.
    static func slow(_ waitsOn: String, look: Look) -> Block {
        fixed(SlowLine(waitsOn, look: look), SkeletonMeasure.slowLine)
    }

    /// Whether a skeleton bar in `view` showed: its wait ran long enough to draw one, so what takes its place fades in.
    static func skeletonShowed(in view: NSView) -> Bool {
        (view as? Skeleton)?.shown == true || view.subviews.contains(where: skeletonShowed)
    }

    /// Words wrapping in the column: a quiet line under a frame.
    static func line(_ words: String, style: NSFont.InterfaceStyle = .small, ink: Tint, gap: Double = headGap) -> Block {
        let line = Line(words, style: style, ink: ink)
        return Block(view: line, gap: gap) { line.height(width: $0) }
    }

    /// A list's frame holding `view` from edge to edge at its height for the width: a build card.
    static func card(_ view: NSView, look: Look, gap: Double = headGap, height: @escaping @MainActor (Double) -> Double) -> Block {
        let frame = Holder(view, look: look)
        return Block(view: frame, gap: gap) { height($0 - 2 * Look.hairline) + 2 * Look.hairline }
    }
}

/// Blocks down a column, each spanning it, each under its gap.
@MainActor
package final class BlockColumn: NSView {
    let blocks: [EnvironmentParts.Block]

    init(_ blocks: [EnvironmentParts.Block]) {
        self.blocks = blocks
        super.init(frame: .zero)
        for block in blocks {
            addSubview(block.view)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override package var isFlipped: Bool {
        true
    }

    package func height(width: Double) -> Double {
        blocks.reduce(0) { $0 + $1.gap + $1.height(width) }
    }

    override package func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        let width = Double(bounds.width)
        var y = 0.0
        for block in blocks {
            y += block.gap
            let height = block.height(width)
            block.view.frame = NSRect(x: 0, y: y, width: width, height: height)
            y += height
        }
    }
}

/// A section's head: its name in the eyebrow at the leading edge, centred on its actions at the trailing edge.
@MainActor
package final class SectionHead: NSView {
    package let name = NSTextField(labelWithString: "")
    package let actions: [SailButton]

    init(_ words: String, actions: [SailButton], mono: LabelFont, look: Look) {
        self.actions = actions
        super.init(frame: .zero)
        name.attributedStringValue = Draw.eyebrow(words, mono: mono, ink: look.textTertiary)
        addSubview(name)
        for action in actions {
            addSubview(action)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override package var isFlipped: Bool {
        true
    }

    override package func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        let width = Double(bounds.width), height = Double(bounds.height), rightToLeft = userInterfaceLayoutDirection == .rightToLeft
        func reading(_ rect: NSRect) -> NSRect {
            rightToLeft ? NSRect(x: width - Double(rect.maxX), y: Double(rect.minY), width: Double(rect.width), height: Double(rect.height)) : rect
        }
        let size = name.cell?.cellSize ?? .zero
        name.frame = reading(NSRect(x: 0, y: ((height - Double(size.height)) / 2).rounded(), width: Double(ceil(size.width)), height: Double(ceil(size.height))))
        var end = width
        for action in actions.reversed() {
            let size = action.intrinsicContentSize
            let box = NSRect(x: end - Double(size.width), y: ((height - Double(size.height)) / 2).rounded(), width: Double(size.width), height: Double(size.height))
            action.frame = action.frame(forAlignmentRect: reading(box))
            end = Double(box.minX) - Look.Space.s
        }
    }
}

/// A list's frame (the surface in a panel's corners with a hairline) holding rows a side panel's row tall, inset across and down;
/// their label column given by `column` at the rows' width.
@MainActor
package final class Framed: NSView {
    package let rows: [NSView]
    private let column: @MainActor (Double) -> Double
    private let look: Look

    init(_ rows: [NSView], look: Look, column: @escaping @MainActor (Double) -> Double) {
        self.rows = rows
        self.look = look
        self.column = column
        super.init(frame: .zero)
        for row in rows {
            addSubview(row)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override package var isFlipped: Bool {
        true
    }

    var height: Double {
        Double(rows.count) * LabelValueMeasure.height + 2 * EnvironmentParts.frameInset.down + 2 * Look.hairline
    }

    override package func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        let inset = EnvironmentParts.frameInset, width = Double(bounds.width) - 2 * inset.across, labels = column(width)
        for (at, row) in rows.enumerated() {
            row.frame = NSRect(x: inset.across, y: Look.hairline + inset.down + Double(at) * LabelValueMeasure.height, width: width, height: LabelValueMeasure.height)
            (row as? LabelValueRow)?.labelColumn = labels
            (row as? MenuValueRow)?.labelColumn = labels
        }
    }

    override package func draw(_: NSRect) {
        Framed.frame(bounds, look: look)
    }

    /// The list's frame in `bounds`.
    static func frame(_ bounds: NSRect, look: Look) {
        Draw.box(bounds.insetBy(dx: 0.5, dy: 0.5), radius: Look.Corner.box - 0.5, fill: Tint(look.surface), edge: look.separator)
    }
}

/// A label-and-value row whose value is chosen from a menu: the label as any row's (``LabelValueRow``), and the menu's button
/// where the value stands, centred on the row; mirrored right to left. VoiceOver reads the button by the label, its title its value.
@MainActor
package final class MenuValueRow: NSView {
    package let button: SailButton
    private let label: LabelValueRow
    /// The label's column, as its frame gives every row.
    var labelColumn = 0.0 {
        didSet {
            label.labelColumn = labelColumn
            needsLayout = true
        }
    }

    init(label words: String, button: SailButton, look: Look) {
        self.button = button
        label = LabelValueRow(label: words, value: "", look: look)
        super.init(frame: .zero)
        label.setAccessibilityElement(false)
        button.setAccessibilityLabel(words)
        button.setAccessibilityValue(button.title)
        addSubview(label)
        addSubview(button)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override package var isFlipped: Bool {
        true
    }

    override package func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        let width = Double(bounds.width), height = Double(bounds.height), size = button.intrinsicContentSize
        let start = min(labelColumn, width) + LabelValueMeasure.gap, wide = max(0, min(Double(size.width), width - start))
        label.frame = bounds
        label.userInterfaceLayoutDirection = userInterfaceLayoutDirection
        button.widest = wide
        let x = userInterfaceLayoutDirection == .rightToLeft ? width - start - wide : start
        button.frame = button.frame(forAlignmentRect: NSRect(x: x, y: ((height - Double(size.height)) / 2).rounded(), width: wide, height: Double(size.height)))
    }
}

/// A list's frame holding one view from edge to edge, inside its hairline.
@MainActor
package final class Holder: NSView {
    private let held: NSView
    private let look: Look

    package init(_ held: NSView, look: Look) {
        self.held = held
        self.look = look
        super.init(frame: .zero)
        addSubview(held)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override package var isFlipped: Bool {
        true
    }

    override package func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        held.frame = bounds.insetBy(dx: Look.hairline, dy: Look.hairline)
    }

    override package func draw(_: NSRect) {
        Framed.frame(bounds, look: look)
    }
}

/// Words wrapping at the width they are given, set to the leading edge.
@MainActor
package final class Line: NSView {
    package let field: NSTextField

    init(_ words: String, style: NSFont.InterfaceStyle, ink: Tint) {
        field = NSTextField(wrappingLabelWithString: "")
        field.attributedStringValue = NSAttributedString(string: words, attributes: [.font: NSFont.interface(style), .foregroundColor: NSColor(ink)])
        super.init(frame: .zero)
        addSubview(field)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override package var isFlipped: Bool {
        true
    }

    func height(width: Double) -> Double {
        SheetLayout.height(field, width)
    }

    override package var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection {
        didSet { field.alignment = userInterfaceLayoutDirection == .rightToLeft ? .right : .left }
    }

    override package func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        let width = Double(bounds.width), tall = height(width: width)
        field.frame = NSRect(x: 0, y: ((Double(bounds.height) - tall) / 2).rounded(), width: width, height: tall)
    }
}

/// A skeleton bar standing for a row's words, at the row's leading edge, shown once its wait is over.
@MainActor
package final class SkeletonLine: NSView {
    package let bar: Skeleton
    private let width: Double

    init(width: Double, look: Look) {
        self.width = width
        bar = Skeleton(width: width, look: look)
        super.init(frame: .zero)
        addSubview(bar)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override package var isFlipped: Bool {
        true
    }

    override package func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        let height = Double(bar.intrinsicContentSize.height), x = userInterfaceLayoutDirection == .rightToLeft ? Double(bounds.width) - width : 0
        bar.frame = NSRect(x: x, y: ((Double(bounds.height) - height) / 2).rounded(), width: width, height: height)
    }
}
