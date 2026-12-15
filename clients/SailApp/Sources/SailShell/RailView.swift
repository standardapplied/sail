import SailAPI
import SailControls
import SailLook
import SwiftUI

/// The rail (DESIGN-SYSTEM.md section 4), 52 pt at the window's leading side under the band, on the chrome with no line, icons
/// only, each named by its tooltip and to VoiceOver. At its top the company's tile, while someone is signed in; under it the
/// destinations offered, the chosen one on the chosen fill, the Inbox's open count in a badge at its icon's corner. At its foot
/// Configure, signed in, then the account's avatar, whose menu holds who is signed in, the control plane's address, Theme,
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
    @Environment(\.look) private var look

    var body: some View {
        if let company = shell.railCompany {
            Button { actions.showCompany() } label: {
                Group {
                    if let logo = shell.logo {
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
            }
            .buttonStyle(.plain)
            .help(company.name)
            .accessibilityLabel(company.name)
            .accessibilityIdentifier(ShellIDs.company)
            .padding(.bottom, Look.Space.xs)
        }
    }
}

private struct Destinations: View {
    let shell: ShellModel
    let actions: any ShellActions

    var body: some View {
        ForEach(shell.offered, id: \.self) { destination in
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
        .help(destination.title)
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
    @Environment(\.look) private var look

    var body: some View {
        if shell.signedIn {
            Menu {
                Button(ChannelPart.environment.said) { actions.configureEnvironment() }
                    .disabled(!shell.channelChosen)
            } label: {
                RailSymbol(name: RailWords.configureSymbol, ink: look.textSecondary)
            }
            .menuStyle(.button)
            .buttonStyle(TileStyle())
            .menuIndicator(.hidden)
            .fixedSize()
            .help(RailWords.configure)
            .accessibilityLabel(RailWords.configure)
            .accessibilityIdentifier(ShellIDs.configure)
        }
        AccountMenu(shell: shell, actions: actions)
    }
}

/// The account's avatar and its menu: who is signed in and where, the items that stay, Theme (the chosen one ticked), then those
/// that leave the control plane; signed out, Not signed in, Sign in and Theme.
private struct AccountMenu: View {
    let shell: ShellModel
    let actions: any ShellActions

    var body: some View {
        let content = shell.account
        Menu {
            Section {
                Text(content.name)
                if let detail = content.detail { Text(detail) }
                if let server = content.server { Text(server) }
            }
            ForEach(content.items.filter { !$0.leaves }, id: \.self) { item in
                Button(item.rawValue) { actions.account(item) }
            }
            Picker(RailWords.theme, selection: Binding(get: { shell.theme }, set: { actions.theme($0) })) {
                ForEach(Appearance.allCases, id: \.self) { Text($0.said).tag($0) }
            }
            .pickerStyle(.inline)
            Section {
                ForEach(content.items.filter(\.leaves), id: \.self) { item in
                    Button(item.rawValue) { actions.account(item) }
                }
            }
        } label: {
            Avatar(disc: content.disc)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(RailWords.account)
        .accessibilityLabel(RailWords.account)
        .accessibilityValue(content.name)
        .accessibilityIdentifier(ShellIDs.account)
    }
}

/// The account's 28 pt avatar: the person's initial turned over to ink; signed out, a person's outline in the strong line.
private struct Avatar: View {
    let disc: UserMenuContent.Disc?
    @Environment(\.look) private var look

    var body: some View {
        Group {
            switch disc {
            case let .initial(initial)?:
                Text(initial)
                    .font(.interface(.labelStrong))
                    .foregroundStyle(Color(look.onInverse))
                    .frame(width: ShellMeasure.avatar, height: ShellMeasure.avatar)
                    .background(Circle().fill(Color(look.inverse)))
            case .person?, nil:
                Image(systemName: RailWords.personSymbol)
                    .font(.interface(.small))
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
    static let configure = "Configure", account = "Account", theme = "Theme"
    static let configureSymbol = "slider.horizontal.3", personSymbol = "person"
}
