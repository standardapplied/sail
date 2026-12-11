import AppKit
import SailChat
import SailLook

/// A line that opens what it names in place (`›` What Always Allow keeps, an agent's folded work):
/// quiet, its chevron turning down while open, it and its words one step brighter under the
/// pointer, as a menu's segment, and one more while a press is held on it; a click anywhere on it
/// opens or closes, on a release over it, as a button's. Mirrored right to left, its words aligned
/// to the reading direction's start.
@MainActor
package final class FoldLine: Fitted {
    package let words: MessageText
    private let title: String
    private let ink: ChatInk
    private var hover: Hover?
    package var onToggle: @MainActor () -> Void = {}
    package var open = false {
        didSet { if open != oldValue { needsDisplay = true } }
    }

    /// A press is held on it, the pointer still over it.
    package private(set) var pressed = false {
        didSet { if pressed != oldValue { paint() } }
    }

    /// Its words' and chevron's ink: the tertiary, the secondary under the pointer, the text's
    /// while pressed.
    package var wordsInk: Tint {
        pressed ? ink.look.text : hover?.inside == true ? ink.look.textSecondary : ink.look.textTertiary
    }

    package init(_ title: String, ink: ChatInk) {
        self.title = title
        self.ink = ink
        words = MessageText(NSAttributedString(), look: ink.look)
        super.init(frame: .zero)
        words.isSelectable = false
        addSubview(words)
        hover = Hover(over: self) { [weak self] in self?.paint() }
        paint()
    }

    private func paint() {
        words.show(TextSetting.interface(.small).said(title, wordsInk, alignment: rightToLeft ? .right : .left))
        needsDisplay = true
    }

    private var rightToLeft: Bool {
        userInterfaceLayoutDirection == .rightToLeft
    }

    override package var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection {
        didSet { if userInterfaceLayoutDirection != oldValue { paint() } }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override package func mouseDown(with event: NSEvent) {
        pressed = holds(event)
    }

    override package func mouseDragged(with event: NSEvent) {
        pressed = holds(event)
    }

    override package func mouseUp(with event: NSEvent) {
        pressed = false
        guard holds(event) else { return }
        onToggle()
    }

    private func holds(_ event: NSEvent) -> Bool {
        bounds.contains(convert(event.locationInWindow, from: nil))
    }

    override package func hitTest(_ point: NSPoint) -> NSView? {
        !isHidden && frame.contains(point) ? self : nil
    }

    override package func resetCursorRects() {
        addCursorRect(bounds, cursor: .arrow)
    }

    override package func fit(_ width: Double) -> Double {
        let indent = ConversationMeasure.fold.indent, room = max(1, width - indent)
        let tall = words.fit(room)
        words.frame.origin = NSPoint(x: rightToLeft ? width - indent - Double(words.frame.width) : indent, y: 0)
        return tall
    }

    override package func draw(_: NSRect) {
        let side = ConversationMeasure.fold.chevron
        let x = rightToLeft ? Double(bounds.width) - side : 0
        Draw.disclosure(open: open, in: NSRect(x: x, y: (Double(bounds.height) - side) / 2, width: side, height: side), ink: wordsInk, rightToLeft: rightToLeft)
    }
}
