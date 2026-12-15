import AppKit
import SailAPI
import SailControls
import SailLook

/// The band's middle: a quiet tile on the hover fill at a control's corner, a lens before its words and the ⌘K keycap at its end,
/// its words "Search" and the company's name in the tertiary ink, as a field's placeholder, cut at their end where the tile is
/// short. A click on it (or ⌘K, the menu's) asks for the jump field (``onPress``): while ``editing`` the same tile holds a field in
/// the words' place, the same words its placeholder, and no keycap. It never moves the window, standing in the title bar.
@MainActor
package final class SearchLine: NSView {
    /// Its height, a small control's; its least width.
    package static let height = Look.Size.controlSmall, least = 160.0
    /// Its lens's side, and the room each side of the lens and of the keycap.
    static let lens = ButtonSize.mark, inset = Look.Space.s

    /// The company it searches, by its name.
    package var company = Company.unnamed.name {
        didSet {
            guard company != oldValue else { return }
            paintField()
            setAccessibilityValue(words)
            needsDisplay = true
        }
    }

    /// Its words: "Search Harbor Works".
    package var words: String {
        ShellWords.search(company)
    }

    package var look: Look {
        didSet {
            key.look = look
            paintField()
            needsDisplay = true
        }
    }

    /// The field's words and placeholder in the look's inks.
    private func paintField() {
        field.textColor = NSColor(look.text)
        field.placeholderAttributedString = Draw.text(words, .interface(.label), look.textTertiary)
    }

    package let key: Keycap
    /// The jump field, shown in the words' place while ``editing``.
    package let field = NSTextField()
    package var onPress: @MainActor () -> Void = {}

    /// It is the jump field: the field shown and the words and keycap not, the line no element of its own to VoiceOver, which
    /// reads the field, and saying nothing on hover.
    package var editing = false {
        didSet {
            guard editing != oldValue else { return }
            field.isHidden = !editing
            key.isHidden = editing
            setAccessibilityElement(!editing)
            tip = editing ? nil : ShellWords.jump
            needsLayout = true
            needsDisplay = true
        }
    }
    private var hover: Hover?
    package var hovered: Bool {
        hover?.inside == true
    }

    package init(look: Look, mono: LabelFont) {
        self.look = look
        key = Keycap("⌘K", look: look, mono: mono)
        super.init(frame: .zero)
        addSubview(key)
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .interface(.label)
        field.lineBreakMode = .byTruncatingTail
        field.cell?.usesSingleLineMode = true
        field.isHidden = true
        field.setAccessibilityLabel(ShellWords.jump)
        addSubview(field)
        paintField()
        hover = Hover(over: self) { [weak self] in self?.needsDisplay = true }
        tip = ShellWords.jump
        tooltip?.hint("⌘K", mono: mono)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(ShellWords.searchLine)
        setAccessibilityValue(words)
        setAccessibilityHelp(ShellWords.jump)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override package var isFlipped: Bool {
        true
    }

    /// It is a control in the title bar: a press on it is its own, never the window's to move.
    override package var mouseDownCanMoveWindow: Bool {
        false
    }

    override package var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection {
        didSet { needsLayout = true }
    }

    private var rightToLeft: Bool {
        userInterfaceLayoutDirection == .rightToLeft
    }

    /// `rect`, measured from the leading edge, where it stands in the reading direction.
    private func reading(_ rect: NSRect) -> NSRect {
        guard rightToLeft else { return rect }
        return NSRect(x: Double(bounds.width) - Double(rect.maxX), y: Double(rect.minY), width: Double(rect.width), height: Double(rect.height))
    }

    override package func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        let size = key.intrinsicContentSize
        key.frame = reading(NSRect(x: Double(bounds.width) - Self.inset - Double(size.width), y: ((Double(bounds.height) - Double(size.height)) / 2).rounded(), width: Double(size.width), height: Double(size.height)))
        let start = 2 * Self.inset + Self.lens, tall = Double(field.intrinsicContentSize.height)
        field.frame = reading(NSRect(x: start, y: ((Double(bounds.height) - tall) / 2).rounded(), width: max(0, Double(bounds.width) - start - Self.inset), height: tall))
    }

    /// The words it draws: its own, in the tertiary ink, cut at their end.
    package var said: NSAttributedString {
        let words = NSMutableAttributedString(attributedString: Draw.text(self.words, .interface(.label), look.textTertiary))
        let lines = NSMutableParagraphStyle()
        lines.lineBreakMode = .byTruncatingTail
        lines.baseWritingDirection = .natural
        lines.alignment = rightToLeft ? .right : .left
        words.addAttribute(.paragraphStyle, value: lines, range: NSRange(location: 0, length: words.length))
        return words
    }

    override package func draw(_: NSRect) {
        Draw.box(bounds, radius: Look.Corner.control, fill: hovered ? look.fillChosen : look.fillHover, edge: nil)
        let height = Double(bounds.height), lens = Self.lens
        Draw.icon(.search, in: reading(NSRect(x: Self.inset, y: (height - lens) / 2, width: lens, height: lens)), ink: look.textTertiary)
        guard !editing else { return }
        let wordsStart = 2 * Self.inset + lens, wordsEnd = Double(bounds.width) - 2 * Self.inset - Double(key.intrinsicContentSize.width)
        let words = said, tall = Double(words.size().height)
        words.draw(with: reading(NSRect(x: wordsStart, y: (height - tall) / 2, width: max(0, wordsEnd - wordsStart), height: tall)), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    /// The whole tile is its own, its keycap too: only the field, while it shows, takes its clicks.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return editing && hit.isDescendant(of: field) ? hit : self
    }

    override package func mouseDown(with event: NSEvent) {
        guard !editing else { return super.mouseDown(with: event) }
        onPress()
    }

    override package func accessibilityPerformPress() -> Bool {
        onPress()
        return true
    }
}
