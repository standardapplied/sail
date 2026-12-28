import SailControls
import SailLook
import SailPanels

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
        case .configure: FoundationWords.configure
        }
    }

    /// Its key in the shortcut registry, ⌥⌘ and its place on the rail (``Keys/destinations``).
    package var key: KeyAction {
        switch self {
        case .home: .home
        case .inbox: .inbox
        case .tasks: .tasks
        case .terminals: .terminals
        case .configure: .configure
        }
    }

    /// Its icon on the rail, the kit's SF Symbol at the rail's size.
    package var icon: KitIcon {
        switch self {
        case .home: .symbol(.home)
        case .inbox: .symbol(.inbox)
        case .tasks: .symbol(.tasks)
        case .terminals: .symbol(.terminals)
        case .configure: .symbol(.configure)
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
