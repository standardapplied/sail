import AppKit
import SailControls
import SailLook
import SailTerminalView

/// The icon rail, 60 pt wide on the window's chrome under the band: Channels on top where the
/// app shows them (``ShellApp/channelsKey``), Workspaces, Sessions under it, the account at the bottom, as Mast's `.rail` (8 pt in at the top under the compact
/// band, 12 at the bottom, 42 pt items). The chosen item stands on the look's chosen tile, `air` in
/// from each side of the rail, its icon in full ink; one under the pointer on the lighter hover
/// fill.
@MainActor
public final class Rail: NSView {
    public static let width = 60.0
    /// Mast's `.rail` measures: 8 pt in at the top, 12 at the bottom, 42 pt items; the chosen item's
    /// tile keeps `air` of chrome from each side of the rail.
    static let top = Look.Space.s, bottom = Look.Space.m, item = 42.0, air = Look.Space.m, gap = Look.Space.xs
    /// The chosen item's tile: a square as wide as the rail less its air.
    static let wash = width - 2 * air

    public enum Item: String, CaseIterable, Sendable {
        case channels, workspaces, sessions, account

        /// The items the rail shows, top to bottom: Channels only where the app shows them.
        static func shown(channels: Bool) -> [Self] {
            allCases.filter { channels || $0 != .channels }
        }

        var title: String {
            switch self {
            case .channels: "Channels"
            case .workspaces: "Workspaces"
            case .sessions: "Sessions"
            case .account: "Account"
            }
        }

        /// Its SF Symbol; Sessions has none, its icon the design's own ``LineIcon/chatOverTerminal``.
        var symbol: String? {
            switch self {
            case .channels: "number"
            case .workspaces: "shippingbox"
            case .sessions: nil
            case .account: "person.crop.circle"
            }
        }
    }

    /// A symbol's size, and the side of Sessions' drawn icon that reads as large and as heavy as
    /// the two symbols beside it.
    static let points = 20.0, drawn = 22.0

    public private(set) var selected: Item?
    /// The items it shows, top to bottom.
    public let items: [Item]
    var onSelect: @MainActor (Item) -> Void = { _ in }

    /// The look it is drawn in; a new one repaints it.
    var look: Look {
        didSet { show(selected) }
    }

    private var buttons: [Item: RailButton] = [:]
    /// The tile under each item, shown under the chosen one and the one under the pointer: a plain
    /// view sized ``wash`` square by its constraints, so its size does not depend on how a button
    /// draws its own frame.
    private var washes: [Item: NSView] = [:]

    init(look: Look, items: [Item] = Item.shown(channels: false)) {
        self.look = look
        self.items = items
        super.init(frame: .zero)
        wantsLayer = true
        var above: RailButton?
        for item in items {
            let button = RailButton(image: Self.image(item, colour: look.textSecondary), target: self, action: #selector(pick(_:)))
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
            NSLayoutConstraint.activate([
                button.centerXAnchor.constraint(equalTo: centerXAnchor), button.widthAnchor.constraint(equalToConstant: Self.item),
                button.heightAnchor.constraint(equalToConstant: Self.item), placed,
                wash.centerXAnchor.constraint(equalTo: button.centerXAnchor), wash.centerYAnchor.constraint(equalTo: button.centerYAnchor),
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

    /// Whether the press being acted on is the pointer's: a click, not the keys or VoiceOver.
    var pressedByPointer: Bool {
        buttons.values.contains(where: \.clicked)
    }

    /// The user button while its menu is open: outlined in the look's `railOpen`, its icon in ink.
    package var menuOpen = false {
        didSet { if menuOpen != oldValue { show(selected) } }
    }

    /// The square under `item`'s button: the chosen tile when chosen, the hover fill under the
    /// pointer, its outline while its menu is open.
    func wash(_ item: Item) -> NSView? {
        washes[item]
    }

    func show(_ item: Item?) {
        selected = item
        layer?.backgroundColor = NSColor.clear.cgColor
        for (each, button) in buttons {
            let chosen = each == item, hover = chosen ? nil : button.wash(look)
            washes[each]?.layer?.backgroundColor = (chosen ? look.fillChosen : hover).map { NSColor($0).cgColor } ?? NSColor.clear.cgColor
            let open = menuOpen && each == .account
            washes[each]?.layer?.borderWidth = open ? 1 : 0
            washes[each]?.layer?.borderColor = look.railOpen.edge.map { NSColor($0).cgColor }
            button.image = Self.image(each, colour: chosen ? look.text : open ? look.railOpen.ink : hover != nil ? look.text : look.textSecondary)
        }
    }

    public func button(_ item: Item) -> NSButton? {
        buttons[item]
    }

    @objc private func pick(_ sender: NSButton) {
        guard let item = sender.identifier.flatMap({ Item(rawValue: $0.rawValue) }) else { return }
        onSelect(item)
    }

    /// Sessions' icon in each colour it was drawn in, kept as a symbol's is: a look returned to
    /// hands a button the image it had.
    private static var sessions: [Tint: NSImage] = [:]

    /// `item`'s icon in `colour`, made once: its symbol (``SymbolInk``), or Sessions' drawn one.
    private static func image(_ item: Item, colour: Tint) -> NSImage {
        guard let symbol = item.symbol else {
            let image = sessions[colour] ?? MarkImage.image(.chatOverTerminal, side: drawn, ink: colour, scale: 2)
            sessions[colour] = image
            return image
        }
        return SymbolInk.image(symbol, points: points, weight: .regular, colour: colour, accessibility: item.title)
    }
}

extension Rail {
    /// The chosen item's tile: its square and its colour, for the tests.
    var chosenWash: (size: NSSize, colour: CGColor?, button: NSRect, insets: NSEdgeInsets)? {
        guard let selected, let wash = washes[selected], let button = buttons[selected] else { return nil }
        return (wash.bounds.size, wash.layer?.backgroundColor, button.frame, button.alignmentRectInsets)
    }
}

/// A rail item's button, which knows while a click is acting on it: its action runs inside the
/// click's tracking, so the user menu can tell the pointer from the keys and VoiceOver. Under the
/// pointer or pressed its item takes a quiet button's fill on its wash, as Mast's rail item does.
@MainActor
final class RailButton: PointerButton {
    private(set) var clicked = false
    var onPointer: @MainActor () -> Void = {}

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
