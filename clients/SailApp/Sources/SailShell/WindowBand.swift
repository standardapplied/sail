import AppKit
import SailAPI
import SailControls
import SailLook

/// The band across the window's top, in the title bar's row beside the window buttons: the title
/// bar accessory's view, from where AppKit starts it after the buttons to the window's far edge (right
/// to left, from the window's left edge to the buttons), or, in full screen, where the title bar
/// hides, the window's top row. It draws no ground: the window's chrome shows through it, with no
/// line under it. It holds what is global alone (DESIGN-SYSTEM.md section 4): at its leading end,
/// ``gap`` after the window buttons, the sidebar toggle; in the window's middle the search line
/// (``SearchLine``), which a click or ⌘K turns into the jump field, centred on the window's width,
/// Back and Forward just before it. Narrow, the line gives way, then moves along so it never meets
/// the toggle; right to left all of it mirrors. Nothing contextual stands in it and it does not say
/// the place: the main surface's header does. There is no Help: the app has no help to open.
///
/// Its empty part takes no mouse event (it hit-tests to nil), so in the title bar the title bar's
/// own view gets it: a drag there moves the window and a double-click does what System Settings
/// says (`AppleActionOnDoubleClick`), as AppKit does them. Its controls never move the window.
@MainActor
package final class WindowBand: NSView {
    /// The room its first control keeps from the window buttons, and from the window's edge where
    /// no buttons show; and from its far end.
    package static let gap = Look.Space.m
    /// Back to Forward, and Forward to the search line.
    static let navGap = Look.Space.xs, lineGap = Look.Space.s

    package let sidebar: SailButton
    package let back: SailButton
    package let forward: SailButton
    package let line: SearchLine

    package var look: Look {
        didSet {
            guard look != oldValue else { return }
            [sidebar, back, forward].forEach { $0.look = look }
            line.look = look
        }
    }

    /// The band's own room before its first control: what the window buttons leave of it, and at
    /// least ``gap``.
    package var leading = gap {
        didSet { if leading != oldValue { needsLayout = true } }
    }

    package init(look: Look, mono: LabelFont) {
        self.look = look
        sidebar = SailButton(icon: .sidebar, label: ShellWords.hideSidebar, kind: .quiet, size: .small, look: look, target: nil, action: nil)
        back = SailButton(icon: .back, label: ShellWords.back, kind: .quiet, size: .small, look: look, target: nil, action: nil)
        forward = SailButton(icon: .right, label: ShellWords.forward, kind: .quiet, size: .small, look: look, target: nil, action: nil)
        line = SearchLine(look: look, mono: mono)
        super.init(frame: NSRect(x: 0, y: 0, width: 600, height: ShellApp.titleRow))
        for view in [sidebar, back, forward, line] as [NSView] {
            addSubview(view)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.toolbar)
        setAccessibilityLabel("Window")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override package var isFlipped: Bool {
        true
    }

    /// Its controls take its direction, so their icons mirror as it does.
    override package var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection {
        didSet {
            guard userInterfaceLayoutDirection != oldValue else { return }
            for view in [sidebar, back, forward, line] as [NSView] {
                view.userInterfaceLayoutDirection = userInterfaceLayoutDirection
            }
            needsLayout = true
        }
    }

    /// Its controls are laid from where it stands in the window: moved, by its own frame or its
    /// superview's (AppKit places the title bar's accessory late on the way out of full screen),
    /// they are laid again.
    override package func setFrameOrigin(_ origin: NSPoint) {
        super.setFrameOrigin(origin)
        needsLayout = true
    }

    override package func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        needsLayout = true
    }

    /// Its empty part is the title bar's: only a control under the point takes the click.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }

    /// The window's middle, measured from the band's leading edge: half the window's width past where the band starts in it (right
    /// to left, from its right edge); the band's own middle while it is in no window.
    package var windowMiddle: Double {
        let width = Double(bounds.width)
        guard let window else { return width / 2 }
        let start = Double(convert(NSPoint.zero, to: nil).x), half = Double(window.frame.width) / 2
        return userInterfaceLayoutDirection == .rightToLeft ? start + width - half : half - start
    }

    /// Where each control stands, measured from the band's leading edge (``laid(width:leading:middle:button:)``), then mirrored
    /// right to left.
    override package func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        let rightToLeft = userInterfaceLayoutDirection == .rightToLeft
        let side = Look.Size.controlSmall, laid = Self.laid(width: Double(bounds.width), leading: leading, middle: windowMiddle, button: side)
        let middle = Double(bounds.height) / 2
        func place(_ view: NSView, at x: Double, width: Double, height: Double) {
            let box = NSRect(x: rightToLeft ? Double(bounds.width) - x - width : x, y: middle - height / 2, width: width, height: height)
            if let button = view as? SailButton { button.frame = button.frame(forAlignmentRect: box) } else { view.frame = box }
        }
        place(sidebar, at: laid.sidebar, width: side, height: side)
        place(back, at: laid.back, width: side, height: side)
        place(forward, at: laid.forward, width: side, height: side)
        place(line, at: laid.line.lowerBound, width: laid.line.upperBound - laid.line.lowerBound, height: SearchLine.height)
    }

    /// Where its controls stand in a band `width` wide, from its leading edge: the toggle `leading` in; the search line as wide as
    /// reads well (`Look.readableWidth`), centred on `middle` (the window's), Back and Forward just before it; narrower, the line
    /// gives way, then the three move along so Back stands ``gap`` after the toggle, and the line ends no nearer than ``gap`` to the
    /// band's end.
    package static func laid(width: Double, leading: Double, middle: Double, button: Double) -> (sidebar: Double, back: Double, forward: Double, line: ClosedRange<Double>) {
        let nav = 2 * button + navGap + lineGap
        let first = leading + button + gap, last = width - gap
        let lineWidth = min(Look.readableWidth, max(0, last - first - nav))
        let lineStart = min(max(middle - lineWidth / 2, first + nav), last - lineWidth)
        let backAt = lineStart - nav
        return (leading, backAt, backAt + button + navGap, lineStart ... lineStart + lineWidth)
    }
}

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
