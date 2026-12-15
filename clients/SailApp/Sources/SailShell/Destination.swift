import SailControls
import SailLook

/// What kind of work the window shows (DESIGN-SYSTEM.md section 4), the rail's choice: Home (the channels and their threads), the
/// Inbox, and Terminals, each laying its side panel beside its main surface. The one place that says what each is: its name and
/// icon on the rail, and which are offered to whom.
package enum Destination: String, CaseIterable, Sendable {
    case home, inbox, terminals

    /// Its name, said by its tooltip and to VoiceOver: the rail shows its icon alone.
    package var title: String {
        switch self {
        case .home: "Home"
        case .inbox: InboxWords.inbox
        case .terminals: TerminalsWords.terminals
        }
    }

    /// Its icon on the rail, a system symbol's outline: the rail's icons are one set, drawn at one size and weight
    /// (``RailSymbol``).
    package var symbol: String {
        switch self {
        case .home: "house"
        case .inbox: "tray"
        case .terminals: "apple.terminal"
        }
    }

    /// The destinations the rail offers: every one to a person signed in; signed out, Terminals alone, as this Mac's terminals
    /// need no sign-in.
    package static func offered(signedIn: Bool) -> [Destination] {
        signedIn ? allCases : [.terminals]
    }
}
