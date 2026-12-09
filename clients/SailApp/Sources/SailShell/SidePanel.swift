import AppKit
import SailControls
import SailLook

/// A panel at the card's leading side, as the approved navigation draws the app's left panel: on
/// the surface, its section's title in a header bar over a hairline, a hairline down its trailing
/// edge. It is 236 pt by default; its trailing edge drags it between 200 and 360 pt, remembered on
/// this Mac under its own key. Right to left its trailing edge is its left.
@MainActor
package class SidePanel: NSView {
    static let width = (standard: 236.0, least: 200.0, most: 360.0), header = Look.Size.bar
    /// The strip at its trailing edge that drags it, and the scroller's room there: its rows' margin.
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
    private(set) var chosenWidth: Double
    private let remembered: String

    init(title: String, remembered: String, look: Look) {
        self.look = look
        self.remembered = remembered
        heading = NSTextField(labelWithString: title)
        chosenWidth = Self.clamped(UserDefaults.standard.object(forKey: remembered) as? Double ?? Self.width.standard)
        super.init(frame: .zero)
        heading.font = .interface(.body.weighted(.semibold))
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

    static func clamped(_ width: Double) -> Double {
        min(max(width, Self.width.least), Self.width.most)
    }

    /// The panel `width` wide, kept between its least and most.
    func resize(to width: Double) {
        chosenWidth = Self.clamped(width)
        widthChanged()
    }

    /// Its chosen width changed: the panel takes it.
    func widthChanged() {}

    override package func draw(_: NSRect) {
        NSColor(Tint(look.surface)).setFill()
        bounds.fill()
        NSColor(look.separator).setFill()
        NSRect(x: 0, y: Self.header, width: Double(bounds.width), height: Look.hairline).fill()
        NSRect(x: rightToLeft ? 0 : Double(bounds.width) - Look.hairline, y: 0, width: Look.hairline, height: Double(bounds.height)).fill()
    }

    private var rightToLeft: Bool {
        userInterfaceLayoutDirection == .rightToLeft
    }

    /// The strip at its trailing edge that drags it.
    private var edgeStrip: NSRect {
        NSRect(x: rightToLeft ? 0 : Double(bounds.width) - Self.edge, y: 0, width: Self.edge, height: Double(bounds.height))
    }

    // MARK: The edge

    /// The drag edge takes the mouse over the rows too: the list runs to the panel's edge.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        guard let superview, !isHidden else { return super.hitTest(point) }
        let at = convert(point, from: superview)
        return edgeStrip.contains(at) ? self : super.hitTest(point)
    }

    override package func resetCursorRects() {
        addCursorRect(edgeStrip, cursor: .resizeLeftRight)
    }

    override package func mouseDown(with event: NSEvent) {
        guard edgeStrip.contains(convert(event.locationInWindow, from: nil)) else { return super.mouseDown(with: event) }
        let start = Double(event.locationInWindow.x), from = chosenWidth, way = rightToLeft ? -1.0 : 1.0
        while let next = window?.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]), next.type == .leftMouseDragged {
            resize(to: from + way * (Double(next.locationInWindow.x) - start))
        }
        UserDefaults.standard.set(chosenWidth, forKey: remembered)
    }
}
