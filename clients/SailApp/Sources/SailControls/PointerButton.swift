import AppKit
import SailLook

/// A button AppKit draws (an SF Symbol, no bezel) that answers the pointer as the quiet button
/// does: the hover fill under the pointer (``Hover``) and the pressed fill while its cell is
/// highlighted, which a click does and a drag off the button undoes, neither while disabled. What
/// shows the fill is told by ``pointerChanged()``.
@MainActor
open class PointerButton: NSButton {
    private var hover: Hover?

    public var hovered: Bool {
        hover?.inside == true
    }

    override open class var cellClass: AnyClass? {
        get { PointerCell.self }
        set {}
    }

    override public init(frame: NSRect) {
        super.init(frame: frame)
        hover = Hover(over: self) { [weak self] in self?.pointerChanged() }
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        nil
    }

    /// The fill it stands on now in `look`; nil at rest.
    public func wash(_ look: Look) -> Tint? {
        ButtonPaint(.quiet, ButtonState(enabled: isEnabled, hovered: hovered, pressed: isHighlighted), look: look).fill
    }

    /// The pointer came, went, pressed or let go, or it was turned on or off.
    open func pointerChanged() {}

    override open var isHighlighted: Bool {
        didSet { pointerChanged() }
    }

    override open var isEnabled: Bool {
        didSet { pointerChanged() }
    }
}

/// A pointer button's cell, which tells its button when a click's tracking highlights it or lets
/// it go: AppKit highlights the cell, not the button.
@MainActor
final class PointerCell: NSButtonCell {
    override var isHighlighted: Bool {
        didSet { (controlView as? PointerButton)?.pointerChanged() }
    }

    override func highlight(_ flag: Bool, withFrame cellFrame: NSRect, in controlView: NSView) {
        super.highlight(flag, withFrame: cellFrame, in: controlView)
        (controlView as? PointerButton)?.pointerChanged()
    }
}
