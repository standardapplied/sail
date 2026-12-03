import AppKit
import SailLook
import SailVT

/// Where a drag of files would land, said as the contract says where input goes: the accent's 1 pt
/// edge, on a pane over what it holds, taking no click. A list's row draws the same edge inside its
/// tile (``stroke(_:radius:accent:)``).
public final class DropEdge: NSView {
    public var accent = Look.light.accent {
        didSet { needsDisplay = true }
    }

    /// The edge drawn just inside `rect`, its corners rounded by `radius`.
    public static func stroke(_ rect: NSRect, radius: Double = 0, accent: RGB) {
        let edge = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
        edge.lineWidth = 1
        NSColor(Tint(accent)).setStroke()
        edge.stroke()
    }

    override public func draw(_: NSRect) {
        Self.stroke(bounds, accent: accent)
    }

    override public func hitTest(_: NSPoint) -> NSView? {
        nil
    }
}
