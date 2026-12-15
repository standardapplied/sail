import AppKit
import SailControls
import SailLook

/// The card the window's work sits in on the chrome (DESIGN-SYSTEM.md section 4), right of the rail and under the band, flush to the
/// window's trailing and bottom edges: a hairline of the card's edge along its top and down its leading side, its top-leading corner
/// rounded at the panel's corner, the chrome showing outside the curve. What it holds is laid inside its edge, filling the rest, and
/// the corner is drawn over it by a small view of its own, so nothing it holds is clipped or drawn again for it. Mirrored right to
/// left.
@MainActor
package final class ShellCard: NSView {
    var look: Look {
        didSet {
            corner.look = look
            needsDisplay = true
        }
    }

    /// The corner drawn over what the card holds.
    package let corner: CardCorner

    package init(look: Look) {
        self.look = look
        corner = CardCorner(look: look)
        super.init(frame: .zero)
        addSubview(corner)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override package var isFlipped: Bool {
        true
    }

    override package var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection {
        didSet {
            corner.userInterfaceLayoutDirection = userInterfaceLayoutDirection
            needsLayout = true
        }
    }

    private var rightToLeft: Bool {
        userInterfaceLayoutDirection == .rightToLeft
    }

    /// Where what it holds stands: inside its edge, along its top and its leading side.
    package var inside: NSRect {
        let edge = Look.hairline
        return NSRect(x: rightToLeft ? 0 : edge, y: edge, width: max(0, Double(bounds.width) - edge), height: max(0, Double(bounds.height) - edge))
    }

    /// Adds `view`, laid inside its edge, under the corner.
    package func hold(_ view: NSView) {
        addSubview(view, positioned: .below, relativeTo: corner)
        needsLayout = true
    }

    override package func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        let inside = inside
        for view in subviews where view !== corner && view.frame != inside {
            view.frame = inside
        }
        let side = Look.Corner.panel
        corner.frame = NSRect(x: rightToLeft ? Double(bounds.width) - side : 0, y: 0, width: side, height: side)
    }

    /// The chrome under it and its edge along its top and its leading side.
    override package func draw(_: NSRect) {
        NSColor(look.chrome).setFill()
        bounds.fill()
        guard let edge = look.cardEdge else { return }
        NSColor(edge).setFill()
        NSRect(x: 0, y: 0, width: Double(bounds.width), height: Look.hairline).fill()
        NSRect(x: rightToLeft ? Double(bounds.width) - Look.hairline : 0, y: 0, width: Look.hairline, height: Double(bounds.height)).fill()
    }
}

/// The card's top-leading corner: the chrome outside the curve and the card's edge along it, over what the card holds. It takes no
/// click.
@MainActor
package final class CardCorner: NSView {
    var look: Look {
        didSet { needsDisplay = true }
    }

    package init(look: Look) {
        self.look = look
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override package var isFlipped: Bool {
        true
    }

    override package var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection {
        didSet { needsDisplay = true }
    }

    override package func hitTest(_: NSPoint) -> NSView? {
        nil
    }

    /// The curve, a quarter circle of the panel's corner from the card's leading side to its top, centred on the hairline; the
    /// chrome fills what lies outside it.
    override package func draw(_: NSRect) {
        let radius = Look.Corner.panel, half = Look.hairline / 2, rightToLeft = userInterfaceLayoutDirection == .rightToLeft
        let centre = NSPoint(x: rightToLeft ? 0 : radius, y: radius)
        let curve = NSBezierPath()
        curve.appendArc(withCenter: centre, radius: radius - half, startAngle: rightToLeft ? 0 : 180, endAngle: 270, clockwise: rightToLeft)
        let outside = NSBezierPath()
        outside.move(to: NSPoint(x: rightToLeft ? radius : 0, y: 0))
        outside.line(to: NSPoint(x: rightToLeft ? radius : 0, y: radius))
        outside.appendArc(withCenter: centre, radius: radius - half, startAngle: rightToLeft ? 0 : 180, endAngle: 270, clockwise: rightToLeft)
        outside.line(to: NSPoint(x: rightToLeft ? 0 : radius, y: 0))
        outside.close()
        NSColor(look.chrome).setFill()
        outside.fill()
        guard let edge = look.cardEdge else { return }
        NSColor(edge).setStroke()
        curve.lineWidth = Look.hairline
        curve.stroke()
    }
}
