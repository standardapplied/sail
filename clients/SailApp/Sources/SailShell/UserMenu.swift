import AppKit
import SailAPI
import SailControls
import SailLook

/// The menu behind the rail's avatar: who is signed in and the control plane they are signed in to (its address, said nowhere else);
/// Account (⌘,); Theme (Light, Dark, System, the chosen one ticked), whoever is signed in; and apart Change Server and Sign Out;
/// signed out, Not signed in, Sign In and Theme. It is the app's
/// picker, 260 pt wide over the button: opened by the pointer it highlights nothing, as a Mac menu does; opened by the keys or
/// VoiceOver its first item; ↑ ↓ and Tab stop at each item. The avatar is turned over to ink. It closes on Escape, a click outside
/// it, the button again, a choice, or the window resigning key.
@MainActor
package final class UserMenu: NSObject {
    static let width = 260.0

    var look: Look {
        didSet {
            picker.look = look
            identity.look = look
        }
    }

    var onChoose: @MainActor (UserMenuContent.Item) -> Void = { _ in }
    /// A theme chosen.
    var onTheme: @MainActor (Appearance) -> Void = { _ in }
    /// Told when it closes, so the button stops being drawn open.
    var onClose: @MainActor () -> Void = {}

    package let picker: Picker
    package let identity: UserIdentity
    package private(set) var content = UserMenuContent.signedOut
    /// The theme in force, ticked.
    package private(set) var theme = Appearance.auto

    /// One row of the menu: an item of the account's, or a theme.
    package enum Entry: Equatable {
        case item(UserMenuContent.Item), theme(Appearance)
    }

    /// The rows under the identity, in order: the account's items that stay, the themes, then those that leave the control plane.
    package var entries: [Entry] {
        content.items.filter { !$0.leaves }.map(Entry.item) + Appearance.allCases.map(Entry.theme) + content.items.filter(\.leaves).map(Entry.item)
    }

    init(look: Look, mono: LabelFont) {
        self.look = look
        picker = Picker(look: look, mono: mono)
        identity = UserIdentity(look: look)
        super.init()
        picker.width = Self.width
        picker.list.top = identity
        picker.keys.setAccessibilityLabel("Account")
        picker.onClose = { [weak self] in self?.onClose() }
    }

    package var isOpen: Bool {
        picker.isOpen
    }

    package var popover: Popover {
        picker.popover
    }

    /// Opens from `button` saying `content`, `theme` ticked; `withKeys` when the keys opened it.
    func open(from button: NSView, saying content: UserMenuContent, theme: Appearance, withKeys: Bool) {
        guard !isOpen else { return }
        identity.direction = button.userInterfaceLayoutDirection
        self.theme = theme
        say(content)
        picker.open(items, from: button, withKeys: withKeys) { [weak self] index in self?.chose(index) }
    }

    /// Says `content` while open: who is signed in changed.
    func update(_ content: UserMenuContent) {
        guard isOpen else { return }
        say(content)
        picker.relist(items)
    }

    package func close() {
        picker.close()
    }

    private func say(_ content: UserMenuContent) {
        self.content = content
        identity.show(content)
    }

    /// The rows under the identity's divider: the themes a group under their eyebrow, those that leave apart.
    private var items: [Picker.Item] {
        let entries = entries
        let firstTheme = entries.firstIndex { if case .theme = $0 { true } else { false } }
        let firstLeaving = entries.firstIndex { if case let .item(item) = $0 { item.leaves } else { false } }
        return entries.enumerated().map { index, entry in
            let divided = index == 0 || index == firstTheme || index == firstLeaving
            switch entry {
            case let .item(item): return Picker.Item(MenuRow.Content(item.rawValue, key: item.key.map { "⌘" + $0 }), divided: divided)
            case let .theme(appearance):
                return Picker.Item(MenuRow.Content(appearance.said, current: appearance == theme), head: index == firstTheme ? Self.themeHead : nil, divided: divided)
            }
        }
    }

    /// The eyebrow over the themes.
    static let themeHead = "Theme"

    /// The row chosen, by its words and its group: the rows listed may be those said before the last change, held back under a
    /// press.
    private func chose(_ index: Int) {
        let row = picker.list.items[index]
        if row.row.current != nil, let appearance = Appearance.allCases.first(where: { $0.said == row.row.title }) { return onTheme(appearance) }
        guard let item = UserMenuContent.Item(rawValue: row.row.title) else { return }
        onChoose(item)
    }

    /// The box on screen, for the tests and the drive.
    var box: NSRect {
        popover.frame
    }
}

/// Who a user menu is for, over its items: the avatar's disc, the name, a line under it, and the control plane under that.
@MainActor
package final class UserIdentity: NSView {
    static let padding = MenuRow.leading, top = UserMenuHead.top, foot = Look.Space.m, avatar = Look.avatarSide

    var look: Look {
        didSet { repaint() }
    }

    package private(set) var content = UserMenuContent.signedOut
    private let name = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")
    private let server = NSTextField(labelWithString: "")

    init(look: Look) {
        self.look = look
        super.init(frame: .zero)
        for label in [name, detail, server] {
            label.lineBreakMode = .byTruncatingTail
            label.maximumNumberOfLines = 1
            addSubview(label)
        }
    }

    @available(*, unavailable)
    package required init?(coder: NSCoder) {
        nil
    }

    package override var isFlipped: Bool {
        true
    }

    /// The direction it is laid out in, its button's.
    var direction: NSUserInterfaceLayoutDirection {
        get { userInterfaceLayoutDirection }
        set {
            userInterfaceLayoutDirection = newValue
            needsLayout = true
        }
    }

    func show(_ content: UserMenuContent) {
        self.content = content
        repaint()
    }

    package override var fittingSize: NSSize {
        NSSize(width: UserMenu.width, height: Self.top + max(content.disc == nil ? 18 : Self.avatar, lines) + Self.foot)
    }

    /// The height of its words: the name, and the line under it and the control plane where it says them.
    private var lines: Double {
        UserMenuHead.nameLine + (content.detail == nil ? 0 : UserMenuHead.detailLine) + (content.server == nil ? 0 : UserMenuHead.detailLine)
    }

    /// `rect` laid out left to right, turned about the middle in a right-to-left layout.
    private func mirrored(_ rect: NSRect) -> NSRect {
        guard userInterfaceLayoutDirection == .rightToLeft else { return rect }
        return NSRect(x: Double(bounds.width) - rect.maxX, y: rect.minY, width: rect.width, height: rect.height)
    }

    /// Where the avatar's disc is drawn.
    var avatarDisc: NSRect {
        mirrored(NSRect(x: Self.padding, y: Self.top, width: Self.avatar, height: Self.avatar))
    }

    package override func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        let width = Double(bounds.width), text = Self.padding + (content.disc == nil ? 0 : Self.avatar + UserMenuHead.textGap)
        let alone = content.detail == nil && content.disc != nil
        name.frame = mirrored(NSRect(x: text, y: alone ? Self.top + (Self.avatar - UserMenuHead.nameLine) / 2 : Self.top, width: width - text - Self.padding, height: UserMenuHead.nameLine))
        detail.frame = mirrored(NSRect(x: text, y: Self.top + UserMenuHead.nameLine, width: width - text - Self.padding, height: UserMenuHead.detailLine))
        detail.isHidden = content.detail == nil
        server.frame = mirrored(NSRect(x: text, y: Self.top + UserMenuHead.nameLine + UserMenuHead.detailLine, width: width - text - Self.padding, height: UserMenuHead.detailLine))
        server.isHidden = content.server == nil
    }

    /// `words` on one line in `font` and `ink`, cut at its end with an ellipsis, set to the
    /// layout's leading edge.
    private func line(_ words: String, _ font: NSFont, _ ink: Tint) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        style.alignment = userInterfaceLayoutDirection == .rightToLeft ? .right : .left
        return NSAttributedString(string: words, attributes: [.font: font, .foregroundColor: NSColor(ink), .paragraphStyle: style])
    }

    private func repaint() {
        name.attributedStringValue = line(content.name, .interface(.body.weighted(.semibold)), look.text)
        detail.attributedStringValue = line(content.detail ?? "", .interface(.small), look.textTertiary)
        server.attributedStringValue = line(content.server ?? "", .interface(.small), look.textTertiary)
        needsLayout = true
        needsDisplay = true
    }

    package override func draw(_: NSRect) {
        switch content.disc {
        case let .initial(initial)?:
            let mark = look.menuAvatar, disc = avatarDisc
            if let fill = mark.fill {
                NSColor(fill).setFill()
                NSBezierPath(ovalIn: disc).fill()
            }
            let letter = NSAttributedString(string: initial, attributes: [
                .font: NSFont.interface(.body.weighted(.semibold)), .foregroundColor: NSColor(mark.ink),
            ])
            let size = letter.size()
            letter.draw(at: NSPoint(x: disc.midX - size.width / 2, y: disc.midY - size.height / 2))
        case .person?:
            drawPerson(in: avatarDisc)
        case nil:
            break
        }
    }
}

extension UserIdentity {
    /// No one signed in: the disc an outline in the strong hairline, a person's head and shoulders in
    /// the secondary ink, as the mockup's 16 pt person icon.
    fileprivate func drawPerson(in disc: NSRect) {
        NSColor(look.separatorStrong).setStroke()
        let ring = NSBezierPath(ovalIn: disc.insetBy(dx: 0.5, dy: 0.5))
        ring.lineWidth = 1
        ring.stroke()
        let side = 16.0, unit = side / 24, x = Double(disc.midX) - side / 2, y = Double(disc.midY) - side / 2
        let person = NSBezierPath()
        person.appendOval(in: NSRect(x: x + 8 * unit, y: y + 4 * unit, width: 8 * unit, height: 8 * unit))
        person.move(to: NSPoint(x: x + 5 * unit, y: y + 20 * unit))
        person.curve(to: NSPoint(x: x + 19 * unit, y: y + 20 * unit), controlPoint1: NSPoint(x: x + 6 * unit, y: y + 14 * unit), controlPoint2: NSPoint(x: x + 18 * unit, y: y + 14 * unit))
        person.lineWidth = LineIcon.width * unit
        person.lineCapStyle = .round
        NSColor(look.textSecondary).setStroke()
        person.stroke()
    }
}

extension UserIdentity: Marked {
    package var drawnMarks: [Mark] {
        if case .initial? = content.disc { return look.marks(fill: look.menuAvatar.fill, area: .pi * Self.avatar * Self.avatar / 4) }
        return []
    }
}

extension Appearance {
    /// The app's appearance for this choice: Auto is none of its own, the Mac's.
    package var appearance: NSAppearance? {
        switch self {
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        case .auto: nil
        }
    }
}

