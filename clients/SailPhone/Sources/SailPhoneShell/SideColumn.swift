import SailAPI
import SailDesign
import SailTouchLook
import SwiftUI

/// The side column of a regular width, top to bottom: the company, the destinations, the channels (the screens' own section), and at
/// the foot the person, who opens Settings, and Settings beside them. It is the sidebar.
struct SideColumn<Channels: View>: View {
    let model: PhoneShellModel
    let me: Me
    /// Puts the column away, where it is brought out over a page; nil where it is permanent beside one.
    let close: (@MainActor () -> Void)?
    @ViewBuilder let channels: Channels
    @Environment(\.look) private var look

    var body: some View {
        VStack(spacing: 0) {
            SideHeader(me: me, address: model.serverAddress, close: close)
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
        .escapes(close)
    }

    private func destinationRow(_ destination: PhoneDestination) -> some View {
        SideRow(
            destination.title, isSelected: model.tab.root == destination, identifier: "side-" + destination.title.lowercased(),
            action: { model.select(destination) },
            leading: { RowSymbol(name: destination.symbol.rawValue) },
            trailing: {
                if destination == .inbox {
                    InboxCount(open: me.inboxOpen, needsYou: me.inboxNeedsYou ?? 0)
                } else if destination == .terminals {
                    FlareCount(count: model.terminalsNeedYou, said: AttentionWords.want(model.terminalsNeedYou))
                }
            }
        )
    }

    private var footer: some View {
        HStack(spacing: 0) {
            Button { model.select(.account) } label: {
                PersonLabel(me: me)
                    .contentShape(RoundedRectangle(cornerRadius: Look.Corner.box))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Account, " + me.person.name)
            .accessibilityIdentifier("side-account")
            Button { model.select(.account) } label: {
                Image(systemName: "gearshape")
                    .sailSymbol(.xxl)
                    .foregroundStyle(Color(look.textSecondary))
                    .frame(width: Look.Size.bar + Look.Space.s, height: Look.Size.bar + Look.Space.s)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .tip("Settings")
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
        if needsYou > 0 {
            FlareCount(count: open, said: "\(open) open, \(needsYou) need you")
        } else if open > 0 {
            Text(open.formatted())
                .sailText(.small)
                .foregroundStyle(Color(look.textTertiary))
                .accessibilityLabel(ShellWords.open(open))
        }
    }
}
