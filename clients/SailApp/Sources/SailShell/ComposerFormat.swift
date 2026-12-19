import AppKit
import SailChat
import SailControls
import SailLook

/// One formatting the composer offers (DESIGN-SYSTEM.md section 5, Composer): a style of the words selected, or typed from here
/// on, or what the lines selected are. Each has one key in the shortcut registry (section 6a), one icon and one name, which its
/// button's tooltip, VoiceOver and the Format menu say.
enum ComposerFormat: CaseIterable {
    case bold, italic, strikethrough, link, numberedList, bulletedList, quote, code, codeBlock

    /// Its key in the registry.
    var key: KeyAction {
        switch self {
        case .bold: .bold
        case .italic: .italic
        case .strikethrough: .strikethrough
        case .link: .link
        case .numberedList: .numberedList
        case .bulletedList: .bulletedList
        case .quote: .quote
        case .code: .code
        case .codeBlock: .codeBlock
        }
    }

    var icon: LineIcon {
        switch self {
        case .bold: .bold
        case .italic: .italic
        case .strikethrough: .strikethrough
        case .link: .link
        case .numberedList: .numberedList
        case .bulletedList: .bulletedList
        case .quote: .quote
        case .code: .code
        case .codeBlock: .codeBlock
        }
    }

    /// What its tooltip and VoiceOver call it.
    var label: String {
        switch self {
        case .bold: "Bold"
        case .italic: "Italic"
        case .strikethrough: "Strikethrough"
        case .link: "Link"
        case .numberedList: "Numbered list"
        case .bulletedList: "Bulleted list"
        case .quote: "Quote"
        case .code: "Code"
        case .codeBlock: "Code block"
        }
    }

    /// The style of words it turns on and off; nil for a link, which has an address, and for what a line is.
    var style: NSAttributedString.Key? {
        switch self {
        case .bold: ComposerStyle.strong
        case .italic: ComposerStyle.emphasis
        case .strikethrough: ComposerStyle.struck
        case .code: ComposerStyle.code
        case .link, .numberedList, .bulletedList, .quote, .codeBlock: nil
        }
    }

    /// What it makes the lines selected, and a paragraph again; nil for a style of words.
    var kind: ComposedText.Kind? {
        switch self {
        case .numberedList: .numbered
        case .bulletedList: .bullet
        case .quote: .quote
        case .codeBlock: .code
        case .bold, .italic, .strikethrough, .link, .code: nil
        }
    }

    /// Whether it starts a group of the row: the styles of words, the link, the lists, the quote, the two of code.
    var startsGroup: Bool {
        self == .link || self == .numberedList || self == .quote || self == .code
    }

    /// Why Link does nothing with no words selected outside a link.
    static let selectToLink = "Select the words to link"
    /// Why a style of words does nothing in a code block, whose words are as typed.
    static let plainInCode = "A code block’s words have no style"
}

/// The composer's formatting row (DESIGN-SYSTEM.md section 5, Composer): the nine formats as icon buttons of the bar's size, 4 pt
/// apart, a hairline between their groups; each named by its tooltip with its key while the composer's field holds the keys,
/// drawn on while the selection has its style, and off, saying why, where it can do nothing. No flare on any of them.
@MainActor
final class ComposerFormatBar: NSView {
    static let gap = Look.Space.xs, groupGap = Look.Space.s
    /// A group's divider, as tall as a button's icon.
    static let divider = ButtonSize.iconBar.icon

    let buttons: [SailButton]
    var onFormat: @MainActor (ComposerFormat) -> Void = { _ in }
    var look: Look {
        didSet {
            guard look != oldValue else { return }
            buttons.forEach { $0.look = look }
            needsDisplay = true
        }
    }

    /// The words are not the person's to change now: every button is off, and says no reason.
    var locked = false

    private let mono: LabelFont
    private var named = false

    init(look: Look, mono: LabelFont) {
        self.look = look
        self.mono = mono
        buttons = ComposerFormat.allCases.map { SailButton(icon: $0.icon, label: $0.label, kind: .quiet, size: ComposerView.control, look: look, target: nil, action: nil) }
        super.init(frame: .zero)
        for button in buttons {
            button.target = self
            button.action = #selector(pressed(_:))
            addSubview(button)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.toolbar)
        setAccessibilityLabel("Formatting")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var isFlipped: Bool {
        true
    }

    /// The button of `format`.
    func button(_ format: ComposerFormat) -> SailButton? {
        zip(ComposerFormat.allCases, buttons).first { $0.0 == format }?.1
    }

    /// Each button as the selection has it: on with `on`, off and saying `why` where it can do nothing.
    func show(_ state: (ComposerFormat) -> (on: Bool, why: String?)) {
        for (format, button) in zip(ComposerFormat.allCases, buttons) {
            let (on, why) = state(format)
            button.held = on
            button.why = why
            button.isEnabled = why == nil && !locked
            button.setAccessibilityValue(on ? "on" : "off")
        }
    }

    /// Whether the buttons' tooltips name their keys: only while the composer's field holds the keys, where the keys work.
    func names(keys: Bool) {
        guard keys != named else { return }
        named = keys
        for (format, button) in zip(ComposerFormat.allCases, buttons) {
            button.says(menuKey: keys ? Keys.chord(format.key).said : nil, mono: mono)
        }
    }

    /// As wide as its buttons and what stands between them: with its groups set apart by their dividers, or `packed`, every
    /// button a gap from the next.
    static func width(packed: Bool) -> Double {
        ComposerFormat.allCases.enumerated().reduce(0) { width, entry in
            width + ComposerView.bar + (entry.offset == 0 ? 0 : entry.element.startsGroup && !packed ? 2 * groupGap + Look.hairline : gap)
        }
    }

    /// Where each group's divider stands, from the leading edge.
    private var dividers: [Double] = []

    /// Its buttons from the leading edge, mirrored right to left; its groups set apart where there is room for that, packed
    /// where there is not, and a button there is no room for at all not shown: its key and the Format menu still do it.
    override func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        let rightToLeft = userInterfaceLayoutDirection == .rightToLeft, side = ComposerView.bar, room = Double(bounds.width)
        let packed = room < Self.width(packed: false)
        var x = 0.0
        dividers = []
        for (index, (format, button)) in zip(ComposerFormat.allCases, buttons).enumerated() {
            if index > 0, format.startsGroup, !packed {
                dividers.append(x + Self.groupGap)
                x += 2 * Self.groupGap + Look.hairline
            } else if index > 0 {
                x += Self.gap
            }
            button.isHidden = x + side > room
            let start = rightToLeft ? room - x - side : x
            button.frame = button.frame(forAlignmentRect: NSRect(x: start, y: (Double(bounds.height) - side) / 2, width: side, height: side))
            x += side
        }
        needsDisplay = true
    }

    override func draw(_: NSRect) {
        NSColor(look.separator).setFill()
        let rightToLeft = userInterfaceLayoutDirection == .rightToLeft
        for x in dividers {
            let start = rightToLeft ? Double(bounds.width) - x - Look.hairline : x
            NSRect(x: start, y: (Double(bounds.height) - Self.divider) / 2, width: Look.hairline, height: Self.divider).fill()
        }
    }

    @objc private func pressed(_ sender: SailButton) {
        guard let format = zip(ComposerFormat.allCases, buttons).first(where: { $0.1 === sender })?.0 else { return }
        onFormat(format)
    }
}
