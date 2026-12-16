import SailAPI
import SailControls
import SailLook
import SwiftUI

/// The rail (DESIGN-SYSTEM.md section 4), 52 pt at the window's leading side under the band, on the chrome with no line, icons
/// only, each named by its tooltip and to VoiceOver. At its top the company's tile, while someone is signed in; under it the
/// destinations offered, the chosen one on the chosen fill, the Inbox's open count in a badge at its icon's corner. At its foot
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
        VStack(spacing: Look.Space.s) {
            CompanyTile(shell: shell, actions: actions)
            Destinations(shell: shell, actions: actions)
            Spacer(minLength: 0)
            RailFoot(shell: shell, actions: actions)
        }
        .padding(.vertical, Look.Space.s)
        .frame(width: ShellMeasure.rail)
        .frame(maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(ShellWords.rail)
    }
}

/// A rail icon: a system symbol's outline, every one at the same size and weight so they read as one set, in the ink given. It is
/// not hidden from VoiceOver: a menu whose label is hidden is no element at all; the control it labels names it.
struct RailSymbol: View {
    let name: String
    let ink: Tint

    var body: some View {
        Image(systemName: name)
            .font(Font(NSFont.interface(.railSymbol) as CTFont))
            .symbolRenderingMode(.monochrome)
            .foregroundStyle(Color(ink))
            .frame(width: ShellMeasure.destination, height: ShellMeasure.destination)
    }
}

/// The company's tile: its logo, else its monogram turned over to ink, at the tile's corner, its name on hover; none while no one is
/// signed in.
private struct CompanyTile: View {
    let shell: ShellModel
    let actions: any ShellActions

    var body: some View {
        if let company = shell.railCompany {
            Button { actions.showCompany() } label: {
                CompanyFace(company: company, logo: shell.logo)
            }
            .buttonStyle(.plain)
            .tip(company.name, beside: true)
            .accessibilityLabel(company.name)
            .accessibilityIdentifier(ShellIDs.company)
            .padding(.bottom, Look.Space.xs)
        }
    }
}

/// The company's face, wherever it is shown (the rail's tile, Configure's Company): its logo, else its monogram turned over to ink, a
/// tile's side square at the tile's corner.
struct CompanyFace: View {
    let company: Company
    let logo: NSImage?
    @Environment(\.look) private var look

    var body: some View {
        Group {
            if let logo {
                Image(nsImage: logo)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fill)
            } else {
                Text(company.monogram)
                    .font(.interface(.labelStrong))
                    .foregroundStyle(Color(look.onInverse))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(look.inverse))
            }
        }
        .frame(width: ShellMeasure.tile, height: ShellMeasure.tile)
        .clipShape(RoundedRectangle(cornerRadius: Look.Corner.tile))
        .accessibilityHidden(true)
    }
}

private struct Destinations: View {
    let shell: ShellModel
    let actions: any ShellActions

    var body: some View {
        ForEach(shell.offered.filter { !$0.atFoot }, id: \.self) { destination in
            DestinationButton(destination: destination, chosen: shell.chosen == destination, count: destination == .inbox ? shell.inboxCount : 0) {
                actions.choose(destination: destination)
            }
        }
    }
}

/// A destination's icon button, on the chosen fill while chosen; the Inbox's open count in a badge turned over to ink at its corner.
private struct DestinationButton: View {
    let destination: Destination
    let chosen: Bool
    let count: Int
    let choose: () -> Void
    @Environment(\.look) private var look

    var body: some View {
        Button(action: choose) {
            RailSymbol(name: destination.symbol, ink: chosen ? look.text : look.textSecondary)
        }
        .buttonStyle(TileStyle(chosen: chosen))
        .overlay(alignment: .topTrailing) {
            if count > 0 {
                Text("\(count)")
                    .font(.digits(.railLabel))
                    .foregroundStyle(Color(look.onInverse))
                    .padding(.horizontal, Look.Space.xs)
                    .background(Capsule().fill(Color(look.inverse)))
                    .fixedSize()
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .tip(destination.title, beside: true)
        .accessibilityLabel(destination.title)
        .accessibilityValue(count > 0 ? ShellWords.open(count) : "")
        .accessibilityAddTraits(chosen ? .isSelected : [])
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
        Button { open = true } label: { Avatar(disc: content.disc) }
            .buttonStyle(TileStyle(chosen: open))
            .fixedSize()
            .kitMenu(isPresented: $open, from: .side, items: Self.items(content), head: AccountHead(shell: shell, actions: actions)) { id in
                guard let item = UserMenuContent.Item(rawValue: id) else { return }
                actions.account(item)
            }
            .tip(RailWords.account, beside: true)
            .accessibilityLabel(RailWords.account)
            .accessibilityValue(content.name)
            .accessibilityIdentifier(ShellIDs.account)
    }

    /// The menu's rows: the items that stay, a separator, then those that leave.
    static func items(_ content: UserMenuContent) -> [MenuItem] {
        let row = { (item: UserMenuContent.Item) in MenuItem.row(MenuChoice(item.rawValue, item.rawValue, shortcut: item.key.map { "⌘\($0)" })) }
        let leaving = content.items.filter(\.leaves).map(row)
        return content.items.filter { !$0.leaves }.map(row) + (leaving.isEmpty ? [] : [.separator] + leaving)
    }
}

/// The account menu's head: the avatar, the name, the handle and the control plane's address, then Theme as the kit's segmented
/// control.
private struct AccountHead: View {
    let shell: ShellModel
    let actions: any ShellActions
    @Environment(\.look) private var look

    var body: some View {
        let content = shell.account
        VStack(alignment: .leading, spacing: Look.Space.s) {
            HStack(spacing: Look.Space.s) {
                Avatar(disc: content.disc)
                VStack(alignment: .leading, spacing: 0) {
                    Text(content.name).font(.interface(.labelStrong)).foregroundStyle(Color(look.text))
                    ForEach([content.detail, content.server].compactMap(\.self), id: \.self) { line in
                        Text(line).font(.interface(.small)).foregroundStyle(Color(look.textTertiary)).lineLimit(1)
                    }
                }
            }
            HStack {
                Text(RailWords.theme).font(.interface(.label)).foregroundStyle(Color(look.text))
                Spacer(minLength: Look.Space.l)
                Kit.Segmented(RailWords.theme, Appearance.allCases.map { ($0, $0.said) }, chosen: Binding(get: { shell.theme }, set: { actions.theme($0) }))
            }
        }
        .padding(.horizontal, MenuMeasure.edge)
        .padding(.vertical, Look.Space.s)
        .accessibilityElement(children: .contain)
    }
}

/// The account's 28 pt avatar, the kit's: the person's initial on `well-2`; signed out, a person's outline in the strong line.
private struct Avatar: View {
    let disc: UserMenuContent.Disc?
    @Environment(\.look) private var look

    var body: some View {
        Group {
            switch disc {
            case let .initial(initial)?:
                Kit.Avatar(initial)
            case .person?, nil:
                Kit.Icon(.symbol(.person), side: ButtonSize.mark)
                    .foregroundStyle(Color(look.textSecondary))
                    .frame(width: ShellMeasure.avatar, height: ShellMeasure.avatar)
                    .overlay(Circle().stroke(Color(look.separatorStrong), lineWidth: Look.hairline))
            }
        }
        .frame(width: ShellMeasure.destination, height: ShellMeasure.destination)
        .contentShape(Rectangle())
    }
}

/// What the rail says beyond its destinations, each once.
enum RailWords {
    static let account = "Account", theme = "Theme"
}
