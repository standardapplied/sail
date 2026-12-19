/// One line of a menu (DESIGN-SYSTEM.md section 5, Menu): a row that may be chosen, a section head, or a separator.
public enum MenuItem: Equatable, Sendable {
    case row(MenuChoice)
    case head(String)
    case separator

    public var choice: MenuChoice? {
        if case let .row(choice) = self { choice } else { nil }
    }
}

/// A menu's row: its words, an icon in the icon column, a word of its state after its words (``detail``), its shortcut in the shortcut column, a check where it is the value in
/// force, why it is off where it is (its tooltip), the danger's ink where it destroys, and the rows of its submenu.
public struct MenuChoice: Equatable, Identifiable, Sendable {
    public let id: String
    public var title: String
    public var icon: KitIcon?
    public var shortcut: String?
    public var detail: String?
    public var checked: Bool
    public var offBecause: String?
    public var destructive: Bool
    public var submenu: [MenuItem]?

    public init(
        _ id: String, _ title: String, icon: KitIcon? = nil, shortcut: String? = nil, detail: String? = nil, checked: Bool = false, offBecause: String? = nil, destructive: Bool = false,
        submenu: [MenuItem]? = nil
    ) {
        self.id = id
        self.title = title
        self.icon = icon
        self.shortcut = shortcut
        self.detail = detail
        self.checked = checked
        self.offBecause = offBecause
        self.destructive = destructive
        self.submenu = submenu
    }

    public var enabled: Bool {
        offBecause == nil
    }
}

/// The kit's menu's measures (DESIGN-SYSTEM.md section 5, Menu), beside the list's own (``edge``, ``head``, ``divider``,
/// ``mostRows``): the box's padding, its least and most width, a row's height, an icon 16 at ``edge`` with the words 8 after it (38
/// from the box's edge), a shortcut at least 24 after the label, the value in force's 12 check and a submenu's 10 chevron, the gap
/// to its trigger and the room kept from the window's edges, and a popover's padding.
public extension MenuMeasure {
    static let padding = Look.Space.xs, least = 200.0, most = 360.0, row = Look.Size.rowSide
    static let icon = 16.0, iconGap = Look.Space.s, shortcutGap = Look.Space.xxl, check = 12.0, chevron = 10.0
    static let gap = Look.Space.xs, margin = Look.Space.s, popoverPadding = Look.Space.l

    /// Where the words start inside a row: after the icon column where any row of the menu has an icon.
    static func textStart(icons: Bool) -> Double {
        edge + (icons ? icon + iconGap : 0)
    }

    /// The height `items` take inside the padding: at most the first ``mostRows`` rows with the heads and separators above them,
    /// past which the menu scrolls.
    static func height(_ items: [MenuItem]) -> Double {
        var rows = 0, total = 2 * padding
        for item in items {
            switch item {
            case .row:
                guard rows < mostRows else { return total }
                rows += 1
                total += row
            case .head: total += head
            case .separator: total += divider
            }
        }
        return total
    }
}
