import Foundation

/// The words the window's band says, each once: its buttons' tooltips, the place line's and the jump
/// field's.
public enum ShellWords {
    /// The sidebar toggle's tooltip, as it will act.
    public static let showSidebar = "Show Sidebar", hideSidebar = "Hide Sidebar"
    /// Back and Forward through the places the window showed; their menu's name.
    public static let back = "Back", forward = "Forward", go = "Go"
    /// The menu item and the tooltip of the place line, which ⌘K turns into the jump field.
    public static let jump = "Jump to Place"
    /// Between the parts of a place: "# app › Fix the flaky upload test".
    public static let between = "›"
    /// The jump field's placeholder: what it finds.
    public static let jumpPlaceholder = "Jump to a channel, thread, workspace or tab"
    /// The jump field's one row when nothing matches, and the line under it: it finds only what Sail holds now, as no search of the
    /// server exists yet.
    public static let nothingMatches = "Nothing Sail holds matches", searchLater = "Searching all of Sail comes later."
    /// The jump field's one row when the place chosen went between listing and choosing.
    public static func gone(_ title: String) -> (title: String, about: String) {
        ("\(title) is no longer here", "It was closed, or you can no longer see it.")
    }
    /// The eyebrows over the jump field's groups.
    public static let recent = "Recent", channels = "Channels", threads = "Threads", workspaces = "Workspaces", tabs = "Tabs"
    /// What the place line is called to VoiceOver.
    public static let placeLine = "Where you are"
}
