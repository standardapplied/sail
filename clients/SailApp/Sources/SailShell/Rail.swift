import AppKit
import SailAPI
import SailControls
import SailLook

/// The rail (DESIGN-SYSTEM.md section 4), 64 pt wide at the window's leading side under the band, on the chrome with no line: at
/// its top the company's tile (``Company``), 32 pt at the tile's corner in the primary ink with its monogram turned over to the
/// ground, saying the company's name on hover; none while no one is signed in. Under it the destinations it is given
/// (``Destination``), each its icon over its name, the chosen one on the chosen fill, the Inbox's open count in a badge at its icon's
/// corner. At its foot, icon-only and each saying what it is on hover: Configure (its foundations' menu), then the account's 28 pt
/// avatar (the user menu). Laid by arithmetic, mirrored right to left.
@MainActor
public final class Rail: NSView {
    public static let width = ShellMeasure.rail
    /// How far the company's tile stands under the band, the destinations under the tile, and the foot's buttons over the window's
    /// foot and apart.
    static let top = Look.Space.s, belowTile = Look.Space.m, bottom = Look.Space.m, gap = Look.Space.xs

    /// What the rail offers besides its destinations, each a button.
    package enum Item: String, CaseIterable, Sendable {
        case company, configure, account

        package var title: String {
            switch self {
            case .company: "Company"
            case .configure: "Configure"
            case .account: "Account"
            }
        }
    }

    /// What the rail says: the company signed in to (none, no one is), the destinations offered and the one chosen, and each one's
    /// count.
    package struct Facts: Equatable {
        package var company: Company?
        package var destinations: [Destination]
        package var chosen: Destination?
        package var counts: [Destination: Int]

        package init(company: Company?, destinations: [Destination], chosen: Destination?, counts: [Destination: Int] = [:]) {
            self.company = company
            self.destinations = destinations
            self.chosen = chosen
            self.counts = counts
        }
    }

    /// The company's tile pressed: what it shows comes to the front.
    var onCompany: @MainActor () -> Void = {}
    /// A destination pressed.
    var onDestination: @MainActor (Destination) -> Void = { _ in }
    /// Configure or the account pressed, with the button its menu hangs from.
    var onConfigure: @MainActor (NSView) -> Void = { _ in }
    var onAccount: @MainActor (NSView) -> Void = { _ in }

    var look: Look {
        didSet { relook() }
    }

    package private(set) var facts = Facts(company: nil, destinations: [], chosen: nil)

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
    package let account: AvatarButton
    /// The destinations' buttons, in the rail's order.
    package private(set) var destinations: [DestinationButton] = []

    package init(look: Look) {
        self.look = look
        tile = CompanyTile(look: look)
        configure = SailButton(icon: .sliders, label: Item.configure.title, kind: .quiet, size: .small, look: look, target: nil, action: nil)
        account = AvatarButton(look: look)
        super.init(frame: .zero)
        wantsLayer = true
        tile.isHidden = true
        configure.isHidden = true
        account.tip = Item.account.title
        for (button, item) in [(tile, Item.company), (configure, .configure), (account, .account)] as [(NSButton, Item)] {
            button.target = self
            button.action = #selector(press(_:))
            button.identifier = NSUserInterfaceItemIdentifier(item.rawValue)
            button.tooltip?.beside = true
            addSubview(button)
        }
        account.setAccessibilityLabel(Item.account.title)
        account.setAccessibilityRole(.menuButton)
        account.setAccessibilityHelp("Opens a menu of who is signed in, the control plane, Theme, Account, Change server and Sign out.")
        configure.setAccessibilityRole(.menuButton)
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
        case .account: account
        }
    }

    /// The button of `destination`, nil while it is not offered.
    package func button(_ destination: Destination) -> DestinationButton? {
        destinations.first { $0.destination == destination }
    }

    /// Says `facts`: the company's tile, a button a destination offered (made again only when they change), the chosen one and
    /// each count; Configure while someone is signed in.
    package func show(_ facts: Facts) {
        guard facts != self.facts else { return }
        if facts.destinations != self.facts.destinations {
            destinations.forEach { $0.removeFromSuperview() }
            destinations = facts.destinations.map { destination in
                let button = DestinationButton(destination, look: look)
                button.target = self
                button.action = #selector(choose(_:))
                addSubview(button)
                return button
            }
        }
        for button in destinations {
            button.chosen = button.destination == facts.chosen
            button.count = facts.counts[button.destination]
        }
        let company = facts.company
        tile.monogram = company?.monogram ?? ""
        tile.isHidden = company == nil
        tile.tip = company?.name
        tile.tooltip?.beside = true
        tile.setAccessibilityLabel(company?.name)
        configure.isHidden = company == nil
        self.facts = facts
        needsLayout = true
    }

    @objc private func press(_ sender: NSButton) {
        switch sender.identifier.flatMap({ Item(rawValue: $0.rawValue) }) {
        case .company?: onCompany()
        case .configure?: onConfigure(sender)
        case .account?: onAccount(sender)
        case nil: break
        }
    }

    @objc private func choose(_ sender: DestinationButton) {
        onDestination(sender.destination)
    }

    /// `rect`, measured from the leading edge, where it stands in the reading direction.
    private func reading(_ rect: NSRect) -> NSRect {
        guard userInterfaceLayoutDirection == .rightToLeft else { return rect }
        return NSRect(x: Double(bounds.width) - Double(rect.maxX), y: Double(rect.minY), width: Double(rect.width), height: Double(rect.height))
    }

    /// The company's tile centred across the rail at its top, the destinations under it a gap apart; the avatar centred over its
    /// foot and Configure over it; each on a whole point, crisp at 1x, and a menu hung from it (a window, on whole points) lines up
    /// with it.
    override public func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        let width = Double(bounds.width), height = Double(bounds.height)
        func centred(_ side: Double) -> Double {
            ((width - side) / 2).rounded(.down)
        }
        let side = ShellMeasure.tile
        tile.frame = reading(NSRect(x: centred(side), y: Self.top, width: side, height: side))
        var y = tile.isHidden ? Self.top : Self.top + side + Self.belowTile
        let tall = ShellMeasure.destination
        for button in destinations {
            button.frame = reading(NSRect(x: centred(tall), y: y, width: tall, height: tall))
            y += tall + ShellMeasure.destinationGap
        }
        let avatar = ShellMeasure.avatar
        let avatarTop = height - Self.bottom - avatar
        account.frame = reading(NSRect(x: centred(avatar), y: avatarTop, width: avatar, height: avatar))
        let control = ButtonSize.small.height
        configure.frame = configure.frame(forAlignmentRect: reading(NSRect(x: centred(control), y: avatarTop - Self.gap - control, width: control, height: control)))
    }

    private func relook() {
        layer?.backgroundColor = NSColor(look.chrome).cgColor
        tile.look = look
        configure.look = look
        account.look = look
        destinations.forEach { $0.look = look }
    }
}

/// A destination on the rail: its icon over its name in the rail's label, in the secondary ink, and in full ink on the chosen fill
/// while it is chosen; under the pointer on the hover fill, pressed on the pressed one. A count over nothing is no badge; any other
/// stands at the icon's trailing corner, its digits turned over to ink, and is said to VoiceOver after its name.
@MainActor
package final class DestinationButton: PointerButton {
    /// The badge's height and the room each side of its digits; how far it reaches past the icon's corner.
    static let badge = 14.0, badgeInset = Look.Space.xs, badgeReach = Look.Space.s

    package let destination: Destination

    var look: Look {
        didSet { needsDisplay = true }
    }

    package var chosen = false {
        didSet {
            guard chosen != oldValue else { return }
            setAccessibilityValue(chosen ? 1 : 0)
            needsDisplay = true
        }
    }

    /// Its count; nil or 0, none.
    package var count: Int? {
        didSet {
            guard count != oldValue else { return }
            setAccessibilityLabel(said)
            needsDisplay = true
        }
    }

    init(_ destination: Destination, look: Look) {
        self.destination = destination
        self.look = look
        super.init(frame: .zero)
        title = ""
        isBordered = false
        identifier = NSUserInterfaceItemIdentifier("destination.\(destination.rawValue)")
        setAccessibilityRole(.radioButton)
        setAccessibilityLabel(said)
        setAccessibilityValue(0)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override package var isFlipped: Bool {
        true
    }

    /// Its name, and its count where it shows one: "Inbox, 3 open".
    package var said: String {
        guard let shown else { return destination.title }
        return destination == .inbox ? "\(destination.title), \(InboxWords.open(shown))" : "\(destination.title), \(shown)"
    }

    private var shown: Int? {
        count.flatMap { $0 > 0 ? $0 : nil }
    }

    /// Where its icon, its name and its badge stand, from its leading edge.
    package var arrangement: (icon: NSRect, name: NSRect, badge: NSRect?) {
        let width = Double(bounds.width), side = ShellMeasure.destinationIcon, line = TextStyle<TextFace.Sans>.railLabel.lineHeight
        let top = ((Double(bounds.height) - side - Look.Space.xs - line) / 2).rounded(.down)
        let icon = NSRect(x: ((width - side) / 2).rounded(.down), y: top, width: side, height: side)
        let name = NSRect(x: 0, y: top + side + Look.Space.xs, width: width, height: line)
        let badge = shown.map { count -> NSRect in
            let digits = Double(Draw.text("\(count)", .digits(.railLabel), Tint(look.onInverse)).size().width).rounded(.up)
            let wide = max(Self.badge, digits + 2 * Self.badgeInset)
            return NSRect(x: Double(icon.maxX) + Self.badgeReach - wide, y: top - Self.badgeInset, width: wide, height: Self.badge)
        }
        return (icon, name, badge)
    }

    private var rightToLeft: Bool {
        userInterfaceLayoutDirection == .rightToLeft
    }

    private func reading(_ rect: NSRect) -> NSRect {
        guard rightToLeft else { return rect }
        return NSRect(x: Double(bounds.width) - Double(rect.maxX), y: Double(rect.minY), width: Double(rect.width), height: Double(rect.height))
    }

    override package func draw(_: NSRect) {
        let fill: Tint? = isHighlighted ? look.fillPressed : chosen ? look.fillChosen : hovered ? look.fillHover : nil
        if let fill { Draw.box(bounds, radius: Look.Corner.control, fill: fill, edge: nil) }
        let laid = arrangement, ink = chosen ? look.text : look.textSecondary
        Draw.icon(destination.icon, in: reading(laid.icon), ink: ink)
        let centred = NSMutableParagraphStyle()
        centred.alignment = .center
        let name = NSMutableAttributedString(attributedString: Draw.text(destination.title, .interface(.railLabel), ink))
        name.addAttribute(.paragraphStyle, value: centred, range: NSRange(location: 0, length: name.length))
        name.draw(in: laid.name)
        guard let badge = laid.badge.map(reading), let shown else { return }
        Draw.box(badge, radius: Look.Corner.full(Self.badge), fill: Tint(look.inverse), edge: nil)
        let digits = Draw.text("\(shown)", .digits(.railLabel), Tint(look.onInverse)), size = digits.size()
        digits.draw(at: NSPoint(x: Double(badge.midX) - Double(size.width) / 2, y: Double(badge.midY) - Double(size.height) / 2))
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

/// A company's tile on the rail: its monogram, two letters in the semibold label, on the primary ink at the tile's corner.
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
        Draw.box(bounds, radius: Look.Corner.tile, fill: Tint(look.inverse), edge: nil)
        let words = Draw.text(monogram, .interface(.label.weighted(.semibold)), Tint(look.onInverse)), size = words.size()
        words.draw(at: NSPoint(x: Double(bounds.midX) - Double(size.width) / 2, y: Double(bounds.midY) - Double(size.height) / 2))
    }

    override package func pointerChanged() {
        needsDisplay = true
    }

    override package func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds, xRadius: Look.Corner.tile, yRadius: Look.Corner.tile).fill()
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
