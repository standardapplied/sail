import AppKit
import SailLook

/// The floating box's drawing, one for everything that floats over the page (a popover, a toast):
/// the pop surface in the strong hairline, or turned over to ink (`inverse`, a toast's) with no
/// line of its own, in a panel's corners, what it holds (``inside``) cut to them, over the look's
/// floating shadow, which reaches past its frame.
@MainActor
package final class PopBox: NSView {
    /// What it holds, cut to its corners.
    package let inside = NSView()
    private let shade: ShadowView

    /// A new look is painted where it stands: no layout pass.
    package var look: Look {
        didSet {
            shade.look = look
            paint()
        }
    }

    /// Turned over to ink.
    private let inverse: Bool

    package init(look: Look, inverse: Bool = false) {
        self.look = look
        self.inverse = inverse
        shade = ShadowView(.floating, look: look)
        shade.radius = Look.Corner.panel
        super.init(frame: .zero)
        wantsLayer = true
        inside.wantsLayer = true
        inside.layer?.cornerRadius = Look.Corner.panel
        inside.layer?.borderWidth = Look.hairline
        inside.layer?.masksToBounds = true
        for view: NSView in [shade, inside] {
            view.autoresizingMask = [.width, .height]
            addSubview(view)
        }
        paint()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    private func paint() {
        inside.layer?.borderColor = NSColor(inverse ? Tint(look.inverse) : look.separatorStrong).cgColor
        inside.layer?.backgroundColor = NSColor(Tint(inverse ? look.inverse : look.surfacePop)).cgColor
    }

    /// Its ground, edge and corner, as painted.
    package var ground: (fill: CGColor?, edge: CGColor?, corner: Double) {
        (inside.layer?.backgroundColor, inside.layer?.borderColor, Double(inside.layer?.cornerRadius ?? 0))
    }

    /// The shadow it casts, as drawn.
    package var cast: (depth: Look.Shadow, radius: Double, frame: NSRect) {
        (shade.depth, shade.radius, shade.frame)
    }

    /// The shadow follows a new size: its layers are placed by its layout.
    override package func setFrameSize(_ size: NSSize) {
        let resized = size != frame.size
        super.setFrameSize(size)
        if resized { shade.needsLayout = true }
    }
}
