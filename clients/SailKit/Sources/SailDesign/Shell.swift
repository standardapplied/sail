import Foundation

/// The words the window's band says, each once: its buttons' tooltips, the place line's and the jump
/// field's.
public enum ShellWords {
    /// The sidebar toggle's tooltip, as it will act (DESIGN-SYSTEM.md section 6a: "Hide / show side panel"); and View ▸ ⌘\'s title,
    /// in the menu bar's title case.
    public static let showSidePanel = "Show side panel", hideSidePanel = "Hide side panel"
    public static let showSidebarItem = "Show Sidebar", hideSidebarItem = "Hide Sidebar"
    /// Back and Forward through the places the window showed; their menu's name; why each is off where it leads nowhere.
    public static let back = "Back", forward = "Forward", go = "Go"
    public static let nowhereBack = "Nothing to go back to", nowhereForward = "Nothing to go forward to"
    /// The tooltip of the search line, which ⌘K turns into the jump field; and its menu item, in the menu bar's title case.
    public static let jump = "Jump to place", jumpItem = "Jump to Place"
    /// Between the parts of a place: "# app › Fix the flaky upload test".
    public static let between = "›"
    /// The search line's words and the jump field's placeholder: the company it searches, "Search Harbor Works".
    public static func search(_ company: String) -> String {
        "Search \(company)"
    }
    /// The jump field's one row when nothing matches, and the line under it: it finds only what Sail holds now, as no search of the
    /// server exists yet.
    public static let nothingMatches = "Nothing Sail holds matches", searchLater = "Searching all of Sail comes later."
    /// The jump field's one row when the place chosen went between listing and choosing.
    public static func gone(_ title: String) -> (title: String, about: String) {
        ("\(title) is no longer here", "It was closed, or you can no longer see it.")
    }
    /// Window's split submenus, and Zoom Split's title while a split is zoomed, in the menu bar's title case.
    public static let selectSplit = "Select Split", resizeSplit = "Resize Split", unzoomSplit = "Show All Splits"
    /// The eyebrows over the jump field's groups.
    public static let recent = "Recent", channels = "Channels", threads = "Threads", terminals = "Terminals"
    /// What the search line is called to VoiceOver.
    public static let searchLine = "Search"
    /// Why ⌘\ does nothing where it is off.
    public static let sheetOpen = "A sheet is open.", accountHasNoSidebar = "The account has no sidebar.", noSidebar = "This place has no sidebar."
    public static func hasNoSidebar(_ destination: String) -> String {
        "\(destination) has no sidebar."
    }
    /// What the rail is called to VoiceOver, and the Inbox's count as it says it.
    public static let rail = "Destinations"
    public static func open(_ count: Int) -> String {
        "\(count) open"
    }
    /// What the side panel's divider is called to VoiceOver.
    public static let sidePanelWidth = "Sidebar width"
}

/// The window's frame, each measure declared once (DESIGN-SYSTEM.md section 4): the rail at the leading side, its company's tile
/// and the account's avatar at its foot, and the side panel's width and its two-line row.
public enum ShellMeasure {
    /// The rail's width, icons only, and the company's tile at its top.
    public static let rail = Look.Size.rail, tile = Look.Size.railTile
    /// A destination's icon button on the rail, its hit target.
    public static let destination = Look.Size.railTile
    /// The account's avatar at the rail's foot.
    public static let avatar = Look.Size.avatar
    /// The side panel's width until the person drags it.
    public static let sidePanel = 232.0
    /// A two-line row in the side panel: a terminal's title over where it is, an inbox item's words over its channel.
    public static let twoLineRow = 44.0
}
