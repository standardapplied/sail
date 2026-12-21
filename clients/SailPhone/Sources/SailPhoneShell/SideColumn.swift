import SailAPI
import SailDesign
import SailTouchLook
import SwiftUI

/// The side column, top to bottom: the company, the destinations, the channels (the screens' own section), and at the foot the
/// person, who opens Account, and Settings beside them. In
/// a compact width it is the drawer; in a regular one it is the sidebar. The same view in both.
struct SideColumn<Channels: View>: View {
    let model: PhoneShellModel
    let me: Me
    @ViewBuilder let channels: Channels
    @Environment(\.look) private var look

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(PhoneDestination.listed, id: \.self) { destination in destinationRow(destination) }
                    channels
                }
                .padding(.horizontal, Look.Space.s)
                .padding(.bottom, Look.Space.m)
            }
            .scrollBounceBehavior(.basedOnSize)
            Rectangle().fill(Color(look.separator)).frame(height: Look.hairline)
            footer
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(look.panel).ignoresSafeArea())
    }

    private var header: some View {
        let company = Company.named(me.server.name)
        return HStack(spacing: Look.Space.m) {
            CompanyTile(company: company)
            Text(company.name)
                .sailText(.panelTitle)
                .foregroundStyle(Color(look.text))
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Look.Space.l)
        .padding(.top, Look.Space.m)
        .padding(.bottom, Look.Space.s)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private func destinationRow(_ destination: PhoneDestination) -> some View {
        SideRow(
            destination.title, isSelected: model.selection == destination, identifier: "side-" + destination.title.lowercased(),
            action: { model.select(destination) },
            leading: { RowSymbol(name: destination.symbol.rawValue) },
            trailing: {
                if destination == .inbox {
                    InboxCount(open: me.inboxOpen, needsYou: me.inboxNeedsYou ?? 0)
                } else if destination == .terminals {
                    TerminalsCount(needYou: model.terminalsNeedYou)
                }
            }
        )
    }

    private var footer: some View {
        let selected = model.selection == .account
        return HStack(spacing: 0) {
            Button { model.select(.account) } label: {
                HStack(spacing: Look.Space.m) {
                    PersonAvatar(name: me.person.name)
                    Text(me.person.name)
                        .sailText(.label)
                        .foregroundStyle(Color(look.text))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, Look.Space.m)
                .frame(minHeight: Look.Size.bar + Look.Space.s)
                .background(selected ? Color(look.fillChosen) : .clear, in: RoundedRectangle(cornerRadius: Look.Corner.box))
                .contentShape(RoundedRectangle(cornerRadius: Look.Corner.box))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Account, " + me.person.name)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityIdentifier("side-account")
            Button { model.select(.account) } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 18, weight: .regular))
                    .foregroundStyle(Color(look.textSecondary))
                    .frame(width: Look.Size.bar + Look.Space.s, height: Look.Size.bar + Look.Space.s)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Settings")
            .accessibilityIdentifier("side-settings")
        }
        .padding(.horizontal, Look.Space.s)
        .padding(.vertical, Look.Space.s)
    }
}

/// The Inbox's count: the flare on a pill while something needs the person, plain ink-3 otherwise, nothing at zero.
private struct InboxCount: View {
    let open: Int
    let needsYou: Int
    @Environment(\.look) private var look

    var body: some View {
        if open > 0 {
            if needsYou > 0 {
                Text(open.formatted())
                    .sailText(.railLabel.weighted(.semibold))
                    .foregroundStyle(Color(look.onAccent))
                    .padding(.horizontal, Look.Space.s)
                    .frame(minWidth: 22, minHeight: 22)
                    .background(Color(look.accent), in: Capsule())
                    .accessibilityLabel("\(open) open, \(needsYou) need you")
            } else {
                Text(open.formatted())
                    .sailText(.small)
                    .foregroundStyle(Color(look.textTertiary))
                    .accessibilityLabel(ShellWords.open(open))
            }
        }
    }
}

/// The Terminals' count: the flare on a pill while terminals want the person, nothing otherwise.
private struct TerminalsCount: View {
    let needYou: Int
    @Environment(\.look) private var look

    var body: some View {
        if needYou > 0 {
            Text(needYou.formatted())
                .sailText(.railLabel.weighted(.semibold))
                .foregroundStyle(Color(look.onAccent))
                .padding(.horizontal, Look.Space.s)
                .frame(minWidth: 22, minHeight: 22)
                .background(Color(look.accent), in: Capsule())
                .accessibilityLabel(AttentionWords.want(needYou))
        }
    }
}
