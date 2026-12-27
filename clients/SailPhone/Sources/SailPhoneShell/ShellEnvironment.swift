import SwiftUI

public extension EnvironmentValues {
    /// The shell a screen is shown in, for a screen that opens another page or says what it is: nil where a screen is shown alone (a
    /// preview, a test), where it opens nothing and is remembered by no one.
    @Entry var phoneShell: PhoneShellModel?

    /// Whether this thread screen is the one on top of its path and in sight: the one that owns the store's open thread. The shell sets
    /// it (``PhoneShellModel/isOnTop(_:in:)``): false on a screen another covers or in a tab not selected; a screen alone is on top.
    @Entry var threadIsOnTop = true

    /// Whether this list (the Inbox's, the Terminals') is drawn with its first page beside it, as a wide page does: its rows then show
    /// the one open, and choosing a row replaces it. Where it is false the list is the root of its stack and a row pushes a page.
    @Entry var listHasPageBeside = false

    /// Whether this tab's root has the menu button in its bar (a compact width, or a regular one whose side column is brought out):
    /// a root that draws nothing else in its bar hides the bar where it would stand empty.
    @Entry var rootHasMenu = false
}

public extension View {
    /// Says what this screen is called, so the drawer's Recent lists it by that: told when the screen appears and each time its words
    /// change, while it is the page on top. A screen that has no title yet (still being read) says nothing.
    func remembered(_ recent: Recent) -> some View {
        modifier(Remembering(recent: recent))
    }
}

private struct Remembering: ViewModifier {
    let recent: Recent
    @Environment(\.phoneShell) private var shell
    @Environment(\.threadIsOnTop) private var onTop

    /// What is said and whether it may be: only the page on top of the tab shown tells the drawer, so a thread renamed in the
    /// background does not jump to the front of Recent.
    private struct Telling: Equatable {
        let recent: Recent
        let onTop: Bool
    }

    func body(content: Content) -> some View {
        content.onChange(of: Telling(recent: recent, onTop: onTop), initial: true) { _, telling in
            if telling.onTop, !telling.recent.title.isEmpty { shell?.remember(telling.recent) }
        }
    }
}
