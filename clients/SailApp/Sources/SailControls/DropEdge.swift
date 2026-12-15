import AppKit
import SailLook

/// Where a drag of files would land: a 1 pt edge in ink, on a pane over what it holds, taking no
/// click. A list's row draws the same edge inside its tile (``stroke(_:radius:ink:)``).
public final class DropEdge: NSView {
    public var ink = Look.light.text {
        didSet { needsDisplay = true }
    }

    /// The edge drawn just inside `rect`, its corners rounded by `radius`.
    public static func stroke(_ rect: NSRect, radius: Double = 0, ink: Tint) {
        let edge = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
        edge.lineWidth = 1
        NSColor(ink).setStroke()
        edge.stroke()
    }

    override public func draw(_: NSRect) {
        Self.stroke(bounds, ink: ink)
    }

    override public func hitTest(_: NSPoint) -> NSView? {
        nil
    }
}
