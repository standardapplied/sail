import SwiftUI

public extension EnvironmentValues {
    /// The shell a screen is shown in, for a screen that opens another page or says what it is: nil where a screen is shown alone (a
    /// preview, a test), where it opens nothing and is remembered by no one.
    @Entry var phoneShell: PhoneShellModel?

    /// Whether this thread screen is the one on top of its path and in sight: the one that owns the store's open thread. The shell sets
    /// it (``PhoneShellModel/isOnTop(_:in:)``): false on a screen another covers or in a tab not selected; a screen alone is on top.
    @Entry var threadIsOnTop = true
}

public extension View {
    /// Says what this screen is called, so the drawer's Recent lists it by that: told when the screen appears and each time its words
    /// change. A screen that has no title yet (still being read) says nothing.
    func remembered(_ recent: Recent) -> some View {
        modifier(Remembering(recent: recent))
    }
}

private struct Remembering: ViewModifier {
    let recent: Recent
    @Environment(\.phoneShell) private var shell

    func body(content: Content) -> some View {
        content.onChange(of: recent, initial: true) { _, recent in
            if !recent.title.isEmpty { shell?.remember(recent) }
        }
    }
}
