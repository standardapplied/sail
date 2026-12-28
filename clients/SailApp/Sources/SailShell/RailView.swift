import SailAPI
import SailControls
import SailLook
import SwiftUI

/// The rail (DESIGN-SYSTEM.md section 4), 52 pt at the window's leading side under the band, on the chrome with no line, icons
/// only, each named by its tooltip and to VoiceOver. At its top the company's tile, while someone is signed in; under it the
/// destinations offered, the chosen one on the chosen fill, the Inbox's open count in a badge at its icon's corner, and in a quiet
/// one at Terminals' how many terminals want the person. At its foot
/// Configure, a destination too, signed in, then the account's avatar, whose menu holds who is signed in, the control plane's address, Theme,
/// Account, Change server and Sign out.
package struct RailView: View {
    let shell: ShellModel
    let actions: any ShellActions

    package init(shell: ShellModel, actions: any ShellActions) {
        self.shell = shell
        self.actions = actions
    }

    package var body: some View {
        VStack(spacing: RailMeasure.gap) {
            CompanyTile(shell: shell, actions: actions)
            Destinations(shell: shell, actions: actions)
            Spacer(minLength: 0)
            RailFoot(shell: shell, actions: actions)
        }
        .padding(.top, RailMeasure.top)
        .padding(.bottom, RailMeasure.bottom)
        .frame(width: ShellMeasure.rail)
        .frame(maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(ShellWords.rail)
    }
}

/// The company's tile, the kit's: its logo, else its monogram on `inverse`, its name on hover beside it; a press shows the work.
/// None while no one is signed in.
private struct CompanyTile: View {
    let shell: ShellModel
    let actions: any ShellActions

    var body: some View {
        if let company = shell.railCompany {
            Kit.Pressed(tip: company.name, beside: true, press: { actions.showCompany() }) {
                Kit.CompanyTile(company.name, logo: shell.logo.map(LogoFace.init))
            }
            .accessibilityIdentifier(ShellIDs.company)
        }
    }
}

/// A company's logo inside its tile, filling it.
private struct LogoFace: View {
    let logo: NSImage

    var body: some View {
        Image(nsImage: logo).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
    }
}

/// The company's face where Configure's Company shows it: the rail's tile, still.
struct CompanyFace: View {
    let company: Company
    let logo: NSImage?

    var body: some View {
        Kit.CompanyTile(company.name, logo: logo.map(LogoFace.init)).accessibilityHidden(true)
    }
}

private struct Destinations: View {
    let shell: ShellModel
    let actions: any ShellActions

    /// What a destination's badge counts: the Inbox's open items, the terminals that want the person; nothing for any other.
    private func count(of destination: Destination) -> Int {
        switch destination {
        case .inbox: shell.inboxCount
        case .terminals: shell.terminalsWanting
        default: 0
        }
    }

    var body: some View {
        ForEach(shell.offered.filter { !$0.atFoot }, id: \.self) { destination in
            DestinationButton(destination: destination, chosen: shell.chosen == destination, count: count(of: destination)) {
                actions.choose(destination: destination)
            }
        }
    }
}

/// A destination's rail IconButton, the kit's: on its `selected` fill while chosen, its name on its tooltip beside it (its key joins it
/// with the shortcut registry); the
/// Inbox's count in the kit's badge at its corner, and Terminals' in the quiet one.
private struct DestinationButton: View {
    let destination: Destination
    let chosen: Bool
    let count: Int
    let choose: () -> Void

    var body: some View {
        Kit.IconButton(destination.icon, tip: destination.title, shortcut: Keys.said(destination.key), size: .rail, on: chosen, action: choose)
            .kitBadge(count, quiet: destination == .terminals)
            .accessibilityValue(count == 0 ? "" : destination == .terminals ? AttentionWords.want(count) : ShellWords.open(count))
            .accessibilityIdentifier(ShellIDs.destination(destination))
    }
}

/// The rail's foot: Configure, signed in, then the account's avatar and its menu.
private struct RailFoot: View {
    let shell: ShellModel
    let actions: any ShellActions

    var body: some View {
        ForEach(shell.offered.filter(\.atFoot), id: \.self) { destination in
            DestinationButton(destination: destination, chosen: shell.chosen == destination, count: 0) {
                actions.choose(destination: destination)
            }
        }
        AccountMenu(shell: shell, actions: actions)
    }
}

/// The account's avatar and its menu, the kit's (DESIGN-SYSTEM.md section 4, Rail, Foot): opening beside the avatar and growing up
/// by room; its head who is signed in, where, and the Theme switch; then the items that stay, and apart those that leave the control
/// plane; signed out, Not signed in, Sign in and Theme. The avatar shows On while its menu is open.
private struct AccountMenu: View {
    let shell: ShellModel
    let actions: any ShellActions
    @State private var open = false

    var body: some View {
        let content = shell.account
        Kit.Pressed(tip: RailWords.account, beside: true, press: { open.toggle() }) {
            Kit.Avatar(content.face, opens: true, on: open).frame(width: ShellMeasure.destination, height: ShellMeasure.destination)
        }
        .kitMenu(isPresented: $open, from: .side, items: Self.items(content), head: AccountHead(shell: shell, actions: actions)) { id in
            guard let item = UserMenuContent.Item(rawValue: id) else { return }
            actions.account(item)
        }
        .accessibilityValue(content.name)
        .accessibilityIdentifier(ShellIDs.account)
    }

    /// The menu's rows: the items that stay, a separator, then those that leave.
    static func items(_ content: UserMenuContent) -> [MenuItem] {
        let row = { (item: UserMenuContent.Item) in MenuItem.row(MenuChoice(item.rawValue, item.rawValue, shortcut: item == .account ? Keys.said(.account) : nil)) }
        let leaving = content.items.filter(\.leaves).map(row)
        return content.items.filter { !$0.leaves }.map(row) + (leaving.isEmpty ? [] : [.separator] + leaving)
    }
}

/// The account menu's head: the avatar, the name and the role under it, then the theme as the kit's segmented control across the
/// menu's width, which names itself to VoiceOver (no label beside it: its values say what it is). The control is found by the
/// group that holds it, whose frame is the track's: the radio group VoiceOver reads it as has a frame of its own on macOS 27, a
/// small box under the track, where a click finds no segment.
private struct AccountHead: View {
    let shell: ShellModel
    let actions: any ShellActions
    @Environment(\.look) private var look

    var body: some View {
        let content = shell.account
        VStack(alignment: .leading, spacing: Look.Space.s) {
            HStack(spacing: Look.Space.s) {
                Kit.Avatar(content.face)
                VStack(alignment: .leading, spacing: 0) {
                    Text(content.name).font(.interface(.labelStrong)).foregroundStyle(Color(look.text))
                    if let role = content.role {
                        Text(role).font(.interface(.small)).foregroundStyle(Color(look.textTertiary)).lineLimit(1)
                    }
                }
            }
            Kit.Segmented(
                RailWords.theme, Appearance.allCases.map { ($0, $0.said) }, chosen: Binding(get: { shell.theme }, set: { actions.theme($0) }), fills: true
            )
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(ShellIDs.menuTheme)
        }
        .padding(.horizontal, MenuMeasure.edge)
        .padding(.vertical, Look.Space.s)
        .accessibilityElement(children: .contain)
    }
}

/// What the rail says beyond its destinations, each once.
enum RailWords {
    static let account = "Account", theme = "Theme"
}

extension UserMenuContent {
    /// The name the avatar draws the initials of; nil while no one is signed in, whose avatar is a person's outline.
    var face: String? {
        if case .initial = disc { name } else { nil }
    }
}
