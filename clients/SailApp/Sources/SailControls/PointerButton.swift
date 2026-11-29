import AppKit
import SailLook

/// A button AppKit draws (an SF Symbol, no bezel) that answers the pointer as the quiet button
/// does: the hover fill under the pointer and the pressed fill while held (``ButtonPaint``'s quiet
/// kind), neither while disabled. What shows the fill is told by ``pointerChanged()``.
@MainActor
open class PointerButton: NSButton {
    public private(set) var hovered = false
    /// A click is being tracked on it: AppKit's own highlight during a click is the cell's, which
    /// never passes through ``isHighlighted``'s setter.
    private var clicking = false

    /// The fill it stands on now in `look`; nil at rest.
    public func wash(_ look: Look) -> Tint? {
        ButtonPaint(.quiet, ButtonState(enabled: isEnabled, hovered: hovered, pressed: isHighlighted || clicking), look: look).fill
    }

    /// The pointer came, went, pressed or let go, or it was turned on or off.
    open func pointerChanged() {}

    override open func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.filter { $0.owner === self }.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    }

    override open func mouseEntered(with _: NSEvent) {
        hovered = true
        pointerChanged()
    }

    override open func mouseExited(with _: NSEvent) {
        hovered = false
        pointerChanged()
    }

    override open func mouseDown(with event: NSEvent) {
        clicking = true
        pointerChanged()
        defer {
            clicking = false
            pointerChanged()
        }
        super.mouseDown(with: event)
    }

    override open var isHighlighted: Bool {
        didSet { pointerChanged() }
    }

    override open var isEnabled: Bool {
        didSet { pointerChanged() }
    }
}
