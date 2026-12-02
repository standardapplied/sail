import AppKit
import SailControls
import SailLook
import SailTerminalView

/// The icon rail on the window's chrome under the band, as wide as the band is tall, so the corner
/// over it is square: Workspaces on top, Sessions under it, the account at the bottom, as Mast's
/// `.rail` (8 pt in at the top under the compact band, 12 at the bottom, 42 pt items). The chosen
/// item takes the chrome's wash, `air` in from each side of the rail, and a 2 pt bar at its leading
/// edge.
@MainActor
public final class Rail: NSView {
    /// Mast's `.rail` measures: 8 pt in at the top, 12 at the bottom, 42 pt items, a 2 pt bar; the
    /// chosen item's wash keeps `air` of chrome from each side of the rail.
    static let top = 8.0, bottom = 12.0, item = 42.0, air = 4.0, bar = 2.0, barHeight = 24.0, gap = 4.0

    /// Its width: the title row's height, which AppKit sets in a window (``ShellApp/titleRow`` until
    /// the window says).
    var width = ShellApp.titleRow {
        didSet {
            guard width != oldValue else { return }
            widthHeld.constant = width
            for constraint in washSides.flatMap({ [$0.0, $0.1] }) {
                constraint.constant = wash
            }
        }
    }

    /// The chosen item's wash: a square as wide as the rail less its air.
    var wash: Double {
        width - 2 * Self.air
    }

    private lazy var widthHeld = widthAnchor.constraint(equalToConstant: width)
    private var washSides: [(NSLayoutConstraint, NSLayoutConstraint)] = []

    public enum Item: String, CaseIterable, Sendable {
        case workspaces, sessions, account

        var title: String {
            switch self {
            case .workspaces: "Workspaces"
            case .sessions: "Sessions"
            case .account: "Account"
            }
        }

        var symbol: String {
            switch self {
            case .workspaces: "shippingbox"
            case .sessions: "apple.terminal.on.rectangle"
            case .account: "person.crop.circle"
            }
        }

        /// The symbol's size: the stacked terminals are wider than their neighbours at one size, so
        /// they are drawn smaller to read as large as those, with as much wash around them.
        var points: Double {
            self == .sessions ? 17 : 20
        }
    }

    public private(set) var selected: Item?
    var onSelect: @MainActor (Item) -> Void = { _ in }

    /// The look it is drawn in; a new one repaints it.
    var look: Look {
        didSet { show(selected) }
    }

    private var buttons: [Item: RailButton] = [:]
    /// The wash under each item, shown under the chosen one: a plain view sized ``wash`` square by its
    /// constraints, so its size does not depend on how a button draws its own frame.
    private var washes: [Item: NSView] = [:]
    private var bars: [Item: NSView] = [:]

    init(look: Look) {
        self.look = look
        super.init(frame: .zero)
        wantsLayer = true
        for item in Item.allCases {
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
            wash.layer?.cornerRadius = Look.contentRadius
            wash.translatesAutoresizingMaskIntoConstraints = false
            addSubview(wash, positioned: .below, relativeTo: nil)
            washes[item] = wash
            let bar = NSView()
            bar.wantsLayer = true
            bar.translatesAutoresizingMaskIntoConstraints = false
            addSubview(button)
            addSubview(bar)
            buttons[item] = button
            bars[item] = bar
            let placed: NSLayoutConstraint = switch item {
            case .workspaces: button.topAnchor.constraint(equalTo: topAnchor, constant: Self.top)
            case .sessions: button.topAnchor.constraint(equalTo: buttons[.workspaces]?.bottomAnchor ?? topAnchor, constant: Self.gap)
            case .account: button.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Self.bottom)
            }
            NSLayoutConstraint.activate([
                button.centerXAnchor.constraint(equalTo: centerXAnchor), button.widthAnchor.constraint(equalTo: widthAnchor),
                button.heightAnchor.constraint(equalToConstant: Self.item), bar.leadingAnchor.constraint(equalTo: leadingAnchor),
                bar.widthAnchor.constraint(equalToConstant: Self.bar), bar.centerYAnchor.constraint(equalTo: button.centerYAnchor),
                bar.heightAnchor.constraint(equalToConstant: Self.barHeight), placed,
                wash.centerXAnchor.constraint(equalTo: button.centerXAnchor), wash.centerYAnchor.constraint(equalTo: button.centerYAnchor),
            ])
            let sides = (wash.widthAnchor.constraint(equalToConstant: self.wash), wash.heightAnchor.constraint(equalToConstant: self.wash))
            NSLayoutConstraint.activate([sides.0, sides.1])
            washSides.append(sides)
        }
        widthHeld.isActive = true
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

    /// The square under `item`'s button: its wash when chosen, its outline while its menu is open.
    func wash(_ item: Item) -> NSView? {
        washes[item]
    }

    /// The bar beside `item`'s button, which marks it chosen.
    func bar(_ item: Item) -> NSView? {
        bars[item]
    }

    func show(_ item: Item?) {
        selected = item
        layer?.backgroundColor = NSColor.clear.cgColor
        for (each, button) in buttons {
            bars[each]?.layer?.backgroundColor = NSColor(chosenInk.bar).cgColor
            let chosen = each == item, hover = chosen ? nil : button.wash(look)
            washes[each]?.layer?.backgroundColor = (chosen ? chosenInk.fill : hover).map { NSColor($0).cgColor } ?? NSColor.clear.cgColor
            let open = menuOpen && each == .account
            washes[each]?.layer?.borderWidth = open ? 1 : 0
            washes[each]?.layer?.borderColor = look.railOpen.edge.map { NSColor($0).cgColor }
            button.image = Self.image(each, colour: chosen ? chosenInk.icon : open ? look.railOpen.ink : hover != nil ? look.text : look.textSecondary)
            bars[each]?.isHidden = !chosen
        }
    }

    public func button(_ item: Item) -> NSButton? {
        buttons[item]
    }

    @objc private func pick(_ sender: NSButton) {
        guard let item = sender.identifier.flatMap({ Item(rawValue: $0.rawValue) }) else { return }
        onSelect(item)
    }

    /// `item`'s symbol in `colour`, made once (``SymbolInk``).
    private static func image(_ item: Item, colour: Tint) -> NSImage {
        SymbolInk.image(item.symbol, points: item.points, weight: .regular, colour: colour, accessibility: item.title)
    }
}

extension Rail: Marked {
    /// The chosen item: its ink fill and icon, and the accent bar that says which.
    var chosenInk: (fill: Tint?, icon: Tint, bar: Tint) {
        (look.railChosen.fill, look.railChosen.ink, Tint(look.accent))
    }

    /// Its chosen item's icon and bar; the wash under it is the chrome's, on the chrome, and not
    /// counted as the card's.
    package var drawnMarks: [Mark] {
        guard selected != nil else { return [] }
        let ink = chosenInk
        return look.marks(line: ink.icon) + look.marks(line: ink.bar)
    }

    /// The chosen item's wash: its square and its colour, for the tests.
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
