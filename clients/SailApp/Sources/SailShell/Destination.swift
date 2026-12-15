import SailControls
import SailLook

/// What kind of work the window shows (DESIGN-SYSTEM.md section 4), the rail's choice: Home (the channels and their threads), the
/// Inbox, Tasks (the board across channels), Terminals and, at the rail's foot, Configure (the company and its foundations), each
/// laying its side panel beside its main surface but Tasks, whose board takes the whole card. The one place that says what each is:
/// its name and icon on the rail, whether it stands at the rail's foot, whether it lays a side panel, and which are offered to whom.
package enum Destination: String, CaseIterable, Sendable {
    case home, inbox, tasks, terminals, configure

    /// Its name, said by its tooltip and to VoiceOver: the rail shows its icon alone.
    package var title: String {
        switch self {
        case .home: "Home"
        case .inbox: InboxWords.inbox
        case .tasks: BoardWords.tasks
        case .terminals: TerminalsWords.terminals
        case .configure: ConfigureWords.configure
        }
    }

    /// Its icon on the rail, a system symbol's outline: the rail's icons are one set, drawn at one size and weight
    /// (``RailSymbol``).
    package var symbol: String {
        switch self {
        case .home: "house"
        case .inbox: "tray"
        case .tasks: "checklist"
        case .terminals: "apple.terminal"
        case .configure: "slider.horizontal.3"
        }
    }

    /// Whether it stands at the rail's foot, over the account, apart from the kinds of work: Configure alone.
    package var atFoot: Bool {
        self == .configure
    }

    /// Whether it lays a side panel beside its main surface: every one but Tasks, whose board takes the whole card.
    package var hasSidePanel: Bool {
        self != .tasks
    }

    /// The destinations the rail offers, in its order: every one to a person signed in; signed out, Terminals alone, as this Mac's
    /// terminals need no sign-in.
    package static func offered(signedIn: Bool) -> [Destination] {
        signedIn ? allCases : [.terminals]
    }
}
