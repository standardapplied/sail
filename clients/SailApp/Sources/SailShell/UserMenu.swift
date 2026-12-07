import AppKit
import SailAPI
import SailControls
import SailLook

/// The menu behind the rail's user button: who is signed in; Account (⌘,), Keys (the Account view
/// at its keys), Appearance Light / Dark / Auto filling its width, and Sign Out apart; signed out,
/// Not signed in, Sign In and Appearance. It never names the control plane: its address is the
/// Account view's. It is the app's picker, 260 pt wide over the button: opened by the pointer it
/// highlights nothing, as a Mac menu does; opened by the keys or VoiceOver its first item; ↑ ↓
/// and Tab stop at each item and at Appearance, which ← → step. The avatar and the chosen
/// Appearance are turned over to ink. It closes on Escape, a click outside it, the button again, a
/// choice (but Appearance), or the window resigning key.
@MainActor
package final class UserMenu: NSObject {
    static let width = 260.0

    var look: Look {
        didSet {
            picker.look = look
            identity.look = look
            segments.look = look
        }
    }

    var onChoose: @MainActor (UserMenuContent.Item) -> Void = { _ in }
    var onAppearance: @MainActor (Appearance) -> Void = { _ in }
    /// Told when it closes, so the button stops being drawn open.
    var onClose: @MainActor () -> Void = {}

    package let picker: Picker
    package let identity: UserIdentity
    package let segments: Segments<Appearance>
    package private(set) var content = UserMenuContent.signedOut

    init(look: Look, mono: LabelFont) {
        self.look = look
        picker = Picker(look: look, mono: mono)
        identity = UserIdentity(look: look)
        segments = Segments(Appearance.allCases, chosen: .auto, height: ButtonSize.small.height, style: .menu, voice: "Appearance", look: look, said: \.said)
        super.init()
        picker.width = Self.width
        picker.list.top = identity
        picker.keys.setAccessibilityLabel("Account")
        picker.onClose = { [weak self] in self?.onClose() }
        segments.onChoose = { [weak self] appearance in self?.onAppearance(appearance) }
    }

    package var isOpen: Bool {
        picker.isOpen
    }

    package var popover: Popover {
        picker.popover
    }

    /// Opens from `button` saying `content`, `appearance` chosen; `withKeys` when the keys opened it.
    func open(from button: NSView, saying content: UserMenuContent, appearance: Appearance, withKeys: Bool) {
        guard !isOpen else { return }
        identity.direction = button.userInterfaceLayoutDirection
        say(content, appearance: appearance)
        picker.open(items, from: button, withKeys: withKeys) { [weak self] index in self?.chose(index) }
    }

    /// Says `content` while open: who is signed in changed.
    func update(_ content: UserMenuContent, appearance: Appearance) {
        guard isOpen else { return }
        say(content, appearance: appearance)
        picker.relist(items)
    }

    package func close() {
        picker.close()
    }

    private func say(_ content: UserMenuContent, appearance: Appearance) {
        self.content = content
        identity.show(content)
        segments.chosen = appearance
        picker.list.control = PickerList.Control(segments, head: "Appearance", before: content.items.firstIndex(where: \.leaves) ?? content.items.count)
    }

    /// The items under the identity's divider, those that leave apart under Appearance.
    private var items: [Picker.Item] {
        let firstLeaving = content.items.firstIndex(where: \.leaves)
        return content.items.enumerated().map { index, item in
            Picker.Item(MenuRow.Content(item.rawValue, key: item.key.map { "⌘" + $0 }), divided: index == 0 || index == firstLeaving)
        }
    }

    /// The row chosen, by its words: the rows listed may be those said before the last change,
    /// held back under a press.
    private func chose(_ index: Int) {
        guard let item = UserMenuContent.Item(rawValue: picker.list.items[index].row.title) else { return }
        onChoose(item)
    }

    /// The box on screen, for the tests and the drive.
    var box: NSRect {
        popover.frame
    }
}

/// Who a user menu is for, over its items: the avatar's disc, the name, and a line under it.
@MainActor
package final class UserIdentity: NSView {
    static let padding = MenuRow.leading, top = UserMenuHead.top, foot = Look.Space.m, avatar = Look.avatarSide

    var look: Look {
        didSet { repaint() }
    }

    package private(set) var content = UserMenuContent.signedOut
    private let name = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")

    init(look: Look) {
        self.look = look
        super.init(frame: .zero)
        for label in [name, detail] {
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
        NSSize(width: UserMenu.width, height: Self.top + (content.disc == nil ? 18 : Self.avatar) + Self.foot)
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

