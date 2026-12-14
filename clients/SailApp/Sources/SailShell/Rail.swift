import AppKit
import SailControls
import SailLook
import SailTerminalView

/// The labelled rail, 72 pt wide on the window's chrome under the band: each place's icon on its
/// tile with its word under it, Channels and the person's Inbox on top where the app shows them
/// (``ShellApp/channelsKey``), Workspaces, Sessions under them, the account at the bottom. The
/// chosen place's tile is the look's chosen fill at a control's corner, its icon and word in full
/// ink, the word semibold; one under the pointer stands on the lighter hover fill. The Inbox says
/// how many items are open in a small tile turned over to ink at its tile's top trailing corner. Its
/// trailing edge is the sheet's leading hairline (``CardEdge``), drawn by the sheet.
@MainActor
public final class Rail: NSView {
    public static let width = 72.0
    /// A place's tile, its icon's side in it, and how far the tiles start under the band and the
    /// account sits over the window's foot.
    static let tile = Look.Size.controlLarge, top = Look.Space.s, bottom = Look.Space.m
    /// A place's height: its tile, a gap, its word; and the room between two places.
    static let item = tile + Look.Space.xs + TextStyle.micro.lineHeight, gap = Look.Space.s
    /// The chosen place's tile, and the chrome it keeps from each side of the rail.
    static let wash = tile, air = (width - tile) / 2
    /// The inbox's count: its tile's height, and how far its middle stands in from its place's
    /// tile's trailing edge.
    static let badge = Look.Space.l, badgeIn = Look.Space.xs

    public enum Item: String, CaseIterable, Sendable {
        case channels, inbox, workspaces, sessions, account

        /// The items the rail shows, top to bottom: Channels and the Inbox only where the app shows
        /// them.
        package static func shown(channels: Bool) -> [Self] {
            allCases.filter { channels || ($0 != .channels && $0 != .inbox) }
        }

        var title: String {
            switch self {
            case .channels: "Channels"
            case .inbox: InboxWords.inbox
            case .workspaces: "Workspaces"
            case .sessions: "Sessions"
            case .account: "Account"
            }
        }

        /// The section it shows: the Inbox is Channels', in place of a channel.
        package var section: Self {
            self == .inbox ? .channels : self
        }

        /// Its word under its tile; the account has none, its menu says who it is.
        var labelled: Bool {
            self != .account
        }

        /// Its SF Symbol; the Inbox and Sessions have none, their icons the design's own
        /// (``LineIcon/inbox``, ``LineIcon/chatOverTerminal``).
        var symbol: String? {
            switch self {
            case .channels: "number"
            case .workspaces: "shippingbox"
            case .inbox, .sessions: nil
            case .account: "person.crop.circle"
            }
        }

        /// The design's own icon where it has no symbol.
        var drawn: LineIcon? {
            switch self {
            case .inbox: InboxWords.icon
            case .sessions: .chatOverTerminal
            default: nil
            }
        }
    }

    /// A symbol's size, and the side of a drawn icon that reads as large and as heavy as the
    /// symbols beside it.
    static let points = 20.0, drawn = 22.0

    public private(set) var selected: Item?
    /// The items it shows, top to bottom.
    public let items: [Item]
    var onSelect: @MainActor (Item) -> Void = { _ in }

    /// The look it is drawn in; a new one repaints it.
    var look: Look {
        didSet { show(selected) }
    }

    /// How many items of the person's inbox are open, said on the Inbox, and to VoiceOver as its value; nil or none, nothing.
    package var inboxOpen: Int? {
        didSet {
            guard inboxOpen != oldValue else { return }
            buttons[.inbox]?.badge = inboxOpen.flatMap { $0 > 0 ? String($0) : nil }
            buttons[.inbox]?.setAccessibilityValue(inboxOpen.flatMap { $0 > 0 ? InboxWords.open($0) : nil })
        }
    }

    private var buttons: [Item: RailButton] = [:]
    /// The tile under each item, shown under the chosen one and the one under the pointer: a plain
    /// view sized ``wash`` square by its constraints, so its size does not depend on how a button
    /// draws its own frame.
    private var washes: [Item: NSView] = [:]

    package init(look: Look, items: [Item] = Item.shown(channels: false)) {
        self.look = look
        self.items = items
        super.init(frame: .zero)
        wantsLayer = true
        var above: RailButton?
        for item in items {
            let button = RailButton(word: item.labelled ? item.title : nil, look: look, target: self, action: #selector(pick(_:)))
            button.image = Self.image(item, colour: look.textSecondary)
            button.isBordered = false
            button.onPointer = { [weak self] in self.map { $0.show($0.selected) } }
            button.tip = item.title
            button.tooltip?.beside = true
            button.setAccessibilityLabel(item.title)
            if item == .account {
                button.setAccessibilityRole(.menuButton)
                button.setAccessibilityHelp("Opens a menu of who is signed in, the control plane and Appearance.")
            }
            button.identifier = NSUserInterfaceItemIdentifier(item.rawValue)
            button.translatesAutoresizingMaskIntoConstraints = false
            let wash = NSView()
            wash.wantsLayer = true
            wash.layer?.cornerRadius = Look.Corner.control
            wash.translatesAutoresizingMaskIntoConstraints = false
            addSubview(wash, positioned: .below, relativeTo: nil)
            washes[item] = wash
            addSubview(button)
            buttons[item] = button
            let placed = if item == .account {
                button.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Self.bottom)
            } else {
                button.topAnchor.constraint(equalTo: above?.bottomAnchor ?? topAnchor, constant: above == nil ? Self.top : Self.gap)
            }
            if item != .account { above = button }
            let across = item.labelled
                ? [button.leadingAnchor.constraint(equalTo: leadingAnchor), button.trailingAnchor.constraint(equalTo: trailingAnchor)]
                : [button.centerXAnchor.constraint(equalTo: centerXAnchor), button.widthAnchor.constraint(equalToConstant: Self.tile)]
            NSLayoutConstraint.activate(across + [
                button.heightAnchor.constraint(equalToConstant: item.labelled ? Self.item : Self.tile), placed,
                wash.centerXAnchor.constraint(equalTo: button.centerXAnchor), wash.topAnchor.constraint(equalTo: button.topAnchor),
                wash.widthAnchor.constraint(equalToConstant: Self.wash), wash.heightAnchor.constraint(equalToConstant: Self.wash),
            ])
        }
        widthAnchor.constraint(equalToConstant: Self.width).isActive = true
        show(nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    /// Its buttons take its direction: the Inbox's count stands at its tile's top trailing corner.
    override public var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection {
        didSet { buttons.values.forEach { $0.userInterfaceLayoutDirection = userInterfaceLayoutDirection } }
    }

    /// Whether the press being acted on is the pointer's: a click, not the keys or VoiceOver.
    var pressedByPointer: Bool {
        buttons.values.contains(where: \.clicked)
    }

    /// The user button while its menu is open: outlined in the look's `railOpen`, its icon in ink.
    package var menuOpen = false {
        didSet { if menuOpen != oldValue { show(selected) } }
    }

    /// The square under `item`'s icon: the chosen tile when chosen, the hover fill under the
    /// pointer, its outline while its menu is open.
    func wash(_ item: Item) -> NSView? {
        washes[item]
    }

    package func show(_ item: Item?) {
        selected = item
        layer?.backgroundColor = NSColor.clear.cgColor
        for (each, button) in buttons {
            let chosen = each == item, hover = chosen ? nil : button.wash(look)
            washes[each]?.layer?.backgroundColor = (chosen ? look.fillChosen : hover).map { NSColor($0).cgColor } ?? NSColor.clear.cgColor
            let open = menuOpen && each == .account
            washes[each]?.layer?.borderWidth = open ? Look.hairline : 0
            washes[each]?.layer?.borderColor = look.railOpen.edge.map { NSColor($0).cgColor }
            let ink = chosen ? look.text : open ? look.railOpen.ink : hover != nil ? look.text : look.textSecondary
            button.image = Self.image(each, colour: ink)
            button.paint(ink: ink, chosen: chosen, look: look)
        }
    }

    public func button(_ item: Item) -> NSButton? {
        buttons[item]
    }

    @objc private func pick(_ sender: NSButton) {
        guard let item = sender.identifier.flatMap({ Item(rawValue: $0.rawValue) }) else { return }
        onSelect(item)
    }

    /// The drawn icons in each colour they were drawn in, kept as a symbol's is: a look returned to
    /// hands a button the image it had.
    private static var drawnImages: [LineIcon: [Tint: NSImage]] = [:]

    /// `item`'s icon in `colour`, made once: its symbol (``SymbolInk``), or its drawn one.
    static func image(_ item: Item, colour: Tint) -> NSImage {
        guard let icon = item.drawn else {
            return SymbolInk.image(item.symbol ?? "", points: points, weight: .regular, colour: colour, accessibility: item.title)
        }
        let image = drawnImages[icon]?[colour] ?? MarkImage.image(icon, side: drawn, ink: colour, scale: 2)
        drawnImages[icon, default: [:]][colour] = image
        return image
    }
}

extension Rail {
    /// The chosen item's tile: its square and its colour, for the tests.
    var chosenWash: (size: NSSize, colour: CGColor?, button: NSRect)? {
        guard let selected, let wash = washes[selected], let button = buttons[selected] else { return nil }
        return (wash.bounds.size, wash.layer?.backgroundColor, button.frame)
    }

    /// The word under `item`'s icon; none for the account, or an item it does not show.
    package func word(_ item: Item) -> String? {
        buttons[item]?.word
    }

    /// The Inbox's count's tile in the rail, nil while none is drawn.
    var badgeBox: NSRect? {
        guard let button = buttons[.inbox], let box = button.badgeBox else { return nil }
        return convert(box, from: button)
    }

    /// The Inbox's count as drawn, nil while none is.
    package var inboxBadge: String? {
        buttons[.inbox]?.badge
    }
}

/// A rail item's button: a place's as wide as the rail, its icon centred on its tile at its top and
/// its word under it in `micro`, medium and semibold while chosen, the whole of it taking the click;
/// the account's its tile alone, so its menu hangs from that square. It knows
/// while a click is acting on it: its action runs inside the click's tracking, so the user menu can
/// tell the pointer from the keys and VoiceOver. Under the pointer or pressed its item takes a quiet
/// button's fill on its wash, as Mast's rail item does.
@MainActor
final class RailButton: PointerButton {
    private(set) var clicked = false
    var onPointer: @MainActor () -> Void = {}
    /// Its word under its tile; none for the account.
    let word: String?
    /// The count on its tile's top trailing corner; nil, none.
    var badge: String? {
        didSet { if badge != oldValue { needsDisplay = true } }
    }

    override var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection {
        didSet { needsDisplay = true }
    }

    private var ink: Tint
    private var chosen = false
    private var look: Look

    init(word: String?, look: Look, target: AnyObject, action: Selector) {
        self.word = word
        self.look = look
        ink = look.textSecondary
        super.init(frame: .zero)
        self.target = target
        self.action = action
        title = ""
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var isFlipped: Bool {
        true
    }

    /// Its icon's tile, at its top, centred across it.
    var tileRect: NSRect {
        NSRect(x: (Double(bounds.width) - Rail.tile) / 2, y: 0, width: Rail.tile, height: Rail.tile)
    }

    /// The count's tile: as wide as its digits and their room, at least square, its middle
    /// ``Rail/badgeIn`` inside the tile's top trailing corner (its left right to left).
    var badgeBox: NSRect? {
        guard let badge else { return nil }
        let size = Draw.text(badge, .digits(.micro.weighted(.semibold)), Tint(look.onInverse)).size(), tile = tileRect
        let wide = max(Double(size.width) + Look.Space.s, Rail.badge)
        let middle = userInterfaceLayoutDirection == .rightToLeft ? Double(tile.minX) + Rail.badgeIn : Double(tile.maxX) - Rail.badgeIn
        return NSRect(x: middle - wide / 2, y: Double(tile.minY), width: wide, height: Rail.badge)
    }

    /// The word's and the badge's ink and weight now.
    func paint(ink: Tint, chosen: Bool, look: Look) {
        guard ink != self.ink || chosen != self.chosen || look != self.look else { return }
        self.ink = ink
        self.chosen = chosen
        self.look = look
        needsDisplay = true
    }

    /// The icon centred on its tile, the word under it, and the badge; nothing of the cell's own.
    override func draw(_: NSRect) {
        let tile = tileRect
        if let image {
            let size = image.size
            image.draw(in: NSRect(x: Double(tile.midX) - Double(size.width) / 2, y: Double(tile.midY) - Double(size.height) / 2, width: Double(size.width), height: Double(size.height)),
                       from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        if let word {
            let said = Draw.text(word, .interface(.micro.weighted(chosen ? .semibold : .medium)), ink), size = said.size()
            said.draw(at: NSPoint(x: (Double(bounds.width) - Double(size.width)) / 2, y: Double(tile.maxY) + Look.Space.xs))
        }
        if let badge, let box = badgeBox {
            let said = Draw.text(badge, .digits(.micro.weighted(.semibold)), Tint(look.onInverse)), size = said.size()
            Draw.box(box, radius: Look.Corner.control, fill: Tint(look.inverse), edge: nil)
            said.draw(at: NSPoint(x: Double(box.midX) - Double(size.width) / 2, y: Double(box.midY) - Double(size.height) / 2))
        }
    }

    /// Its frame is its place, tile and word: no inset AppKit keeps for a symbol image, which would
    /// set the tile its wash stands under off the icon it draws.
    override var alignmentRectInsets: NSEdgeInsets {
        NSEdgeInsetsZero
    }

    /// Full Keyboard Access rings its tile, not the whole place.
    override var focusRingMaskBounds: NSRect {
        tileRect
    }

    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: tileRect, xRadius: Look.Corner.control, yRadius: Look.Corner.control).fill()
    }

    override func pointerChanged() {
        onPointer()
    }

    override func mouseDown(with event: NSEvent) {
        clicked = true
        defer { clicked = false }
        super.mouseDown(with: event)
    }

    /// VoiceOver's press, and its Show Menu on a menu button, act at once, as a press of the keys:
    /// AppKit's own press of this menu-button-role button did not open the menu in the test.
    override func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        performClick(nil)
        return true
    }

    override func accessibilityPerformShowMenu() -> Bool {
        accessibilityPerformPress()
    }
}
