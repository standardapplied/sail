import AppKit
import SailControls
import SailLook

/// A destination's side panel (DESIGN-SYSTEM.md section 4), in the card at its leading side on the panel's ground with a hairline
/// down its trailing edge, its one line: a title row, the destination's title in the design's `title` style and its one action, a
/// quiet button at the row's end; under it the destination's rows, a list in a scroller. It is 232 pt by default; the divider its
/// holder lays on its trailing edge (``PaneDivider``) drags it between 200 and 360 pt, one width remembered on this Mac whichever
/// destination's panel shows (``remembered``). Laid by arithmetic; right to left its trailing edge is its left.
@MainActor
package class SidePanel: NSView {
    package static let width = (standard: ShellMeasure.sidePanel, least: 200.0, most: 360.0), header = Look.Size.bar
    /// The scroller's room at its trailing edge: its rows' margin.
    static let edge = RowStyle.sidebar.margin
    /// The defaults key every side panel's width is remembered under.
    package static let remembered = "channels.sidebar.width"
    /// The width its divider drags it within.
    package static let span = PaneWidth(least: width.least, standard: width.standard, most: width.most)

    /// Its look; a change redraws its ground, its title, its action and its rows in it.
    var look: Look {
        didSet {
            heading.textColor = NSColor(look.text)
            action.look = look
            scroll.look = look
            relook()
            needsDisplay = true
        }
    }

    let heading: NSTextField
    /// The destination's one action, at the title row's end.
    package let action: SailButton
    package let list: SailList
    package let scroll: QuietScrollView
    /// Its width as chosen: the drag's, or the one remembered, between the least and the most.
    package private(set) var chosenWidth: Double

    init(title: String, action: SailButton, look: Look, mono: LabelFont, defaults: UserDefaults) {
        self.look = look
        self.action = action
        heading = NSTextField(labelWithString: title)
        list = SailList(rowStyle: .sidebar, look: look, mono: mono)
        scroll = QuietScrollView(look: look)
        chosenWidth = RememberedWidth(key: Self.remembered, span: Self.span, defaults: defaults).width
        super.init(frame: .zero)
        heading.font = .interface(.panelTitle)
        heading.textColor = NSColor(look.text)
        heading.lineBreakMode = .byTruncatingTail
        scroll.documentView = list
        scroll.scrollerInsets.right = Self.edge
        list.actionsOver = \.panel
        list.returnKeyShown = false
        for view in [heading, action, scroll] as [NSView] {
            addSubview(view)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override package var isFlipped: Bool {
        true
    }

    override package var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection {
        didSet { needsLayout = true }
    }

    /// The panel `width` wide, kept between its least and most; its holder lays it again.
    func resize(to width: Double) {
        chosenWidth = Self.span.clamped(width)
        superview?.needsLayout = true
    }

    /// Its rows drawn again in its look.
    func relook() {}

    private var rightToLeft: Bool {
        userInterfaceLayoutDirection == .rightToLeft
    }

    /// `rect`, measured from the leading edge, where it stands in the reading direction.
    func reading(_ rect: NSRect) -> NSRect {
        guard rightToLeft else { return rect }
        return NSRect(x: Double(bounds.width) - Double(rect.maxX), y: Double(rect.minY), width: Double(rect.width), height: Double(rect.height))
    }

    /// Where the title stands, from the leading edge: from the rows' head to a gap before the action, centred in the title row.
    var titleBox: NSRect {
        let tall = Double(heading.intrinsicContentSize.height), end = Double(actionBox.minX) - Look.Space.s
        return NSRect(x: RowStyle.sidebarHead, y: ((Self.header - tall) / 2).rounded(.down), width: max(0, end - RowStyle.sidebarHead), height: tall)
    }

    /// Where the action stands, from the leading edge: at the title row's end, as far in from the hairline as the title is from
    /// the leading edge.
    var actionBox: NSRect {
        let size = action.intrinsicContentSize, end = Double(bounds.width) - Look.hairline - RowStyle.sidebarHead
        return NSRect(x: end - Double(size.width), y: ((Self.header - Double(size.height)) / 2).rounded(.down), width: Double(size.width), height: Double(size.height))
    }

    override package func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        heading.frame = reading(titleBox)
        action.frame = action.frame(forAlignmentRect: reading(actionBox))
        let top = Self.header + Look.Space.xs
        let tall = list.numberOfRows > 0 ? Double(list.rect(ofRow: list.numberOfRows - 1).maxY) : 0
        scroll.frame = NSRect(x: rightToLeft ? Look.hairline : 0, y: top, width: max(Double(bounds.width) - Look.hairline, 0), height: max(Double(bounds.height) - top, 0))
        list.frame = NSRect(x: 0, y: 0, width: Double(scroll.contentSize.width), height: tall)
    }

    /// Its ground, and the hairline down its trailing edge between it and the main surface.
    override package func draw(_: NSRect) {
        NSColor(Tint(look.panel)).setFill()
        bounds.fill()
        NSColor(look.separator).setFill()
        NSRect(x: rightToLeft ? 0 : Double(bounds.width) - Look.hairline, y: 0, width: Look.hairline, height: Double(bounds.height)).fill()
    }
}
