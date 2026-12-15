import AppKit
import SailAPI
import SailControls
import SailLook

/// The Company Rail (DESIGN-SYSTEM.md section 4), 52 pt wide at the window's leading side under the band, on the panel's ground,
/// a full-height hairline down its trailing edge. At its top the company's tile (``Company``): 30 pt at a control's corner in the
/// primary ink, its monogram turned over to the ground, a 2 pt ink bar at the rail's leading edge beside it, the
/// one company there is; none while no one is signed in. At its foot, icon-only, each saying what it is on hover: Configure (its
/// foundations' menu), Theme (Light, Dark, System, the chosen one ticked) and the account's 28 pt avatar (the user menu). No
/// labels, no places: the places are the side panel's. Laid by arithmetic, mirrored right to left.
@MainActor
public final class Rail: NSView {
    public static let width = ShellMeasure.rail
    /// How far the company's tile stands under the band, and the foot's buttons over the window's foot and apart.
    static let top = Look.Space.s, bottom = Look.Space.m, gap = Look.Space.xs

    /// What the rail offers, each a button.
    package enum Item: String, CaseIterable, Sendable {
        case company, configure, theme, account

        var title: String {
            switch self {
            case .company: "Company"
            case .configure: "Configure"
            case .theme: "Theme"
            case .account: "Account"
            }
        }
    }

    /// The company's tile pressed: what it shows comes to the front.
    var onCompany: @MainActor () -> Void = {}
    /// Configure, Theme or the account pressed, with the button its menu hangs from.
    var onConfigure: @MainActor (NSView) -> Void = { _ in }
    var onTheme: @MainActor (NSView) -> Void = { _ in }
    var onAccount: @MainActor (NSView) -> Void = { _ in }

    var look: Look {
        didSet { relook() }
    }

    /// The company signed in to, its tile shown; nil, none.
    package var company: Company? {
        didSet {
            guard company != oldValue else { return }
            tile.monogram = company?.monogram ?? ""
            tile.isHidden = company == nil
            tile.tip = company?.name
            tile.tooltip?.beside = true
            tile.setAccessibilityLabel(company?.name)
            configure.isHidden = company == nil
            needsLayout = true
            needsDisplay = true
        }
    }

    /// Who the avatar is: their initial on a disc, or a person's outline while no one is signed in.
    package var avatar: UserMenuContent.Disc? = .person {
        didSet { if avatar != oldValue { account.disc = avatar } }
    }

    /// The account's menu is open: its avatar drawn pressed.
    package var menuOpen = false {
        didSet { account.held = menuOpen }
    }

    package let tile: CompanyTile
    package let configure: SailButton
    package let theme: SailButton
    package let account: AvatarButton

    package init(look: Look) {
        self.look = look
        tile = CompanyTile(look: look)
        configure = SailButton(icon: .sliders, label: Item.configure.title, kind: .quiet, size: .small, look: look, target: nil, action: nil)
        theme = SailButton(icon: .theme, label: Item.theme.title, kind: .quiet, size: .small, look: look, target: nil, action: nil)
        account = AvatarButton(look: look)
        super.init(frame: .zero)
        wantsLayer = true
        tile.isHidden = true
        configure.isHidden = true
        account.tip = Item.account.title
        for (button, item) in [(tile, Item.company), (configure, .configure), (theme, .theme), (account, .account)] as [(NSButton, Item)] {
            button.target = self
            button.action = #selector(press(_:))
            button.identifier = NSUserInterfaceItemIdentifier(item.rawValue)
            button.tooltip?.beside = true
            addSubview(button)
        }
        account.setAccessibilityLabel(Item.account.title)
        account.setAccessibilityRole(.menuButton)
        account.setAccessibilityHelp("Opens a menu of who is signed in, the control plane, Account, Change server and Sign out.")
        configure.setAccessibilityRole(.menuButton)
        theme.setAccessibilityRole(.menuButton)
        widthAnchor.constraint(equalToConstant: Self.width).isActive = true
        relook()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override public var isFlipped: Bool {
        true
    }

    override public var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection {
        didSet { needsLayout = true }
    }

    /// Whether the press being acted on is the pointer's: a click, not the keys or VoiceOver.
    var pressedByPointer: Bool {
        account.clicked
    }

    package func button(_ item: Item) -> NSButton {
        switch item {
        case .company: tile
        case .configure: configure
        case .theme: theme
        case .account: account
        }
    }

    @objc private func press(_ sender: NSButton) {
        switch sender.identifier.flatMap({ Item(rawValue: $0.rawValue) }) {
        case .company?: onCompany()
        case .configure?: onConfigure(sender)
        case .theme?: onTheme(sender)
        case .account?: onAccount(sender)
        case nil: break
        }
    }

    /// `rect`, measured from the leading edge, where it stands in the reading direction.
    private func reading(_ rect: NSRect) -> NSRect {
        guard userInterfaceLayoutDirection == .rightToLeft else { return rect }
        return NSRect(x: Double(bounds.width) - Double(rect.maxX), y: Double(rect.minY), width: Double(rect.width), height: Double(rect.height))
    }

    /// The company's tile centred across the rail at its top; the avatar centred over its foot, Theme and Configure over it; each on
    /// a whole point, crisp at 1x, and a menu hung from it (a window, on whole points) lines up with it.
    override public func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        let width = Double(bounds.width) - Look.hairline, height = Double(bounds.height)
        func centred(_ side: Double) -> Double {
            ((width - side) / 2).rounded(.down)
        }
        let side = ShellMeasure.tile
        tile.frame = reading(NSRect(x: centred(side), y: Self.top, width: side, height: side))
        let avatar = ShellMeasure.avatar
        let avatarTop = height - Self.bottom - avatar
        account.frame = reading(NSRect(x: centred(avatar), y: avatarTop, width: avatar, height: avatar))
        var y = avatarTop - Self.gap
        for button in [theme, configure] where !button.isHidden {
            let control = ButtonSize.small.height
            y -= control
            button.frame = button.frame(forAlignmentRect: reading(NSRect(x: centred(control), y: y, width: control, height: control)))
            y -= Self.gap
        }
    }

    /// The trailing hairline, and the bar beside the company's tile, the one company there is.
    override public func draw(_: NSRect) {
        NSColor(look.separator).setFill()
        reading(NSRect(x: Double(bounds.width) - Look.hairline, y: 0, width: Look.hairline, height: Double(bounds.height))).fill()
        guard company != nil else { return }
        NSColor(look.text).setFill()
        let bar = ShellMeasure.indicatorHeight
        reading(NSRect(x: 0, y: Self.top + (ShellMeasure.tile - bar) / 2, width: ShellMeasure.indicator, height: bar)).fill()
    }

    private func relook() {
        layer?.backgroundColor = NSColor(look.chrome).cgColor
        tile.look = look
        configure.look = look
        theme.look = look
        account.look = look
        needsDisplay = true
    }
}

/// A company's tile on the rail: its monogram, two letters in the semibold label, on the primary ink at a control's corner.
@MainActor
package final class CompanyTile: PointerButton {
    var look: Look {
        didSet { needsDisplay = true }
    }

    package var monogram = "" {
        didSet { needsDisplay = true }
    }

    init(look: Look) {
        self.look = look
        super.init(frame: .zero)
        title = ""
        isBordered = false
    }

    @available(*, unavailable)
    package required init?(coder: NSCoder) {
        nil
    }

    override package var isFlipped: Bool {
        true
    }

    override package func draw(_: NSRect) {
        Draw.box(bounds, radius: Look.Corner.control, fill: Tint(look.inverse), edge: nil)
        let words = Draw.text(monogram, .interface(.label.weighted(.semibold)), Tint(look.onInverse)), size = words.size()
        words.draw(at: NSPoint(x: Double(bounds.midX) - Double(size.width) / 2, y: Double(bounds.midY) - Double(size.height) / 2))
    }

    override package func pointerChanged() {
        needsDisplay = true
    }

    override package func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds, xRadius: Look.Corner.control, yRadius: Look.Corner.control).fill()
    }

    override package var focusRingMaskBounds: NSRect {
        bounds
    }
}

/// The account's avatar at the rail's foot: the person's initial on a disc in the primary ink, or a person's outline while no one
/// is signed in; under the pointer, pressed or while its menu is open, ringed in the strong hairline. It knows while a click is
/// acting on it, so the user menu tells the pointer from the keys and VoiceOver.
@MainActor
package final class AvatarButton: PointerButton {
    private(set) var clicked = false

    var look: Look {
        didSet { needsDisplay = true }
    }

    var disc: UserMenuContent.Disc? = .person {
        didSet { needsDisplay = true }
    }

    /// Its menu is open.
    var held = false {
        didSet { if held != oldValue { needsDisplay = true } }
    }

    init(look: Look) {
        self.look = look
        super.init(frame: .zero)
        title = ""
        isBordered = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override package var isFlipped: Bool {
        true
    }

    override package func draw(_: NSRect) {
        let round = bounds.insetBy(dx: Look.hairline, dy: Look.hairline)
        switch disc {
        case let .initial(initial)?:
            NSColor(look.inverse).setFill()
            NSBezierPath(ovalIn: round).fill()
            let letter = Draw.text(initial, .interface(.label.weighted(.semibold)), Tint(look.onInverse)), size = letter.size()
            letter.draw(at: NSPoint(x: Double(round.midX) - Double(size.width) / 2, y: Double(round.midY) - Double(size.height) / 2))
        case .person?, nil:
            Draw.icon(.people, in: round.insetBy(dx: Look.Space.xs, dy: Look.Space.xs), ink: look.textSecondary)
        }
        guard hovered || isHighlighted || held else { return }
        NSColor(look.separatorStrong).setStroke()
        let ring = NSBezierPath(ovalIn: bounds.insetBy(dx: Look.hairline / 2, dy: Look.hairline / 2))
        ring.lineWidth = Look.hairline
        ring.stroke()
    }

    override package func pointerChanged() {
        needsDisplay = true
    }

    override package func mouseDown(with event: NSEvent) {
        clicked = true
        defer { clicked = false }
        super.mouseDown(with: event)
    }

    override package func drawFocusRingMask() {
        NSBezierPath(ovalIn: bounds).fill()
    }

    override package var focusRingMaskBounds: NSRect {
        bounds
    }

    /// VoiceOver's press, and its Show Menu, act at once, as a press of the keys.
    override package func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        performClick(nil)
        return true
    }

    override package func accessibilityPerformShowMenu() -> Bool {
        accessibilityPerformPress()
    }
}
