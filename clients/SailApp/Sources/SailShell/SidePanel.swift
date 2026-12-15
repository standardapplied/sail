import AppKit
import SailControls
import SailLook

/// A panel at the canvas's leading side, as the approved navigation draws the app's left panel: on
/// the chrome, its title in the design's `title` style in a header bar over a hairline, a hairline down its trailing
/// edge. It is 232 pt by default; the divider its holder lays on its trailing edge (``PaneDivider``)
/// drags it between 200 and 360 pt, remembered on this Mac under its own key (``remembered``). Right
/// to left its trailing edge is its left.
@MainActor
package class SidePanel: NSView {
    package static let width = (standard: ShellMeasure.sidePanel, least: 200.0, most: 360.0), header = Look.Size.bar
    /// The scroller's room at its trailing edge: its rows' margin.
    static let edge = RowStyle.sidebar.margin

    /// Its look; a change redraws its ground and its title in it.
    var look: Look {
        didSet {
            heading.textColor = NSColor(look.text)
            needsDisplay = true
        }
    }

    let heading: NSTextField
    /// Its width as chosen: the drag's, or the one remembered, between the least and the most.
    package private(set) var chosenWidth: Double
    /// The defaults key its width is remembered under.
    package let remembered: String

    init(title: String, remembered: String, look: Look, defaults: UserDefaults) {
        self.look = look
        self.remembered = remembered
        heading = NSTextField(labelWithString: title)
        chosenWidth = RememberedWidth(key: remembered, span: Self.span, defaults: defaults).width
        super.init(frame: .zero)
        heading.font = .interface(.panelTitle)
        heading.textColor = NSColor(look.text)
        heading.translatesAutoresizingMaskIntoConstraints = false
        addSubview(heading)
        NSLayoutConstraint.activate([
            heading.leadingAnchor.constraint(equalTo: leadingAnchor, constant: RowStyle.sidebarHead),
            heading.centerYAnchor.constraint(equalTo: topAnchor, constant: Self.header / 2),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override package var isFlipped: Bool {
        true
    }

    /// The width its divider drags it within.
    package static let span = PaneWidth(least: width.least, standard: width.standard, most: width.most)

    static func clamped(_ width: Double) -> Double {
        span.clamped(width)
    }

    /// The panel `width` wide, kept between its least and most.
    func resize(to width: Double) {
        chosenWidth = Self.clamped(width)
        widthChanged()
    }

    /// Its chosen width changed: the panel takes it.
    func widthChanged() {}

    override package func draw(_: NSRect) {
        NSColor(Tint(look.chrome)).setFill()
        bounds.fill()
        NSColor(look.separator).setFill()
        NSRect(x: 0, y: Self.header, width: Double(bounds.width), height: Look.hairline).fill()
        NSRect(x: rightToLeft ? 0 : Double(bounds.width) - Look.hairline, y: 0, width: Look.hairline, height: Double(bounds.height)).fill()
    }

    private var rightToLeft: Bool {
        userInterfaceLayoutDirection == .rightToLeft
    }
}
