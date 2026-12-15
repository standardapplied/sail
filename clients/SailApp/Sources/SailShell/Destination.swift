import SailControls
import SailLook

/// What kind of work the window shows (DESIGN-SYSTEM.md section 4), the rail's choice: Home (the channels, their threads),
/// the Inbox, and Terminals. The one place that says what each is: its name and icon on the rail, whether it lays a side panel
/// beside its main surface, and which are offered to whom.
package enum Destination: String, CaseIterable, Sendable {
    case home, inbox, terminals

    /// Its name under its icon on the rail, and to VoiceOver.
    package var title: String {
        switch self {
        case .home: "Home"
        case .inbox: InboxWords.inbox
        case .terminals: TerminalsWords.terminals
        }
    }

    package var icon: LineIcon {
        switch self {
        case .home: .home
        case .inbox: InboxWords.icon
        case .terminals: .terminal
        }
    }

    /// Whether a side panel stands beside its main surface: Home's channels and Terminals' terminals; the Inbox takes the card.
    package var hasSidePanel: Bool {
        self != .inbox
    }

    /// The destinations the rail offers: every one to a person signed in; signed out, Terminals alone, as this Mac's terminals
    /// need no sign-in.
    package static func offered(signedIn: Bool) -> [Destination] {
        signedIn ? allCases : [.terminals]
    }
}
