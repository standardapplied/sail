import SailAPI
import SailDesign
import SailTouchLook
import SwiftUI

/// The side column of a regular width, top to bottom: the company, the destinations, the channels (the screens' own section), and at
/// the foot the person, who opens Settings. It is the sidebar.
struct SideColumn<Channels: View>: View {
    let model: PhoneShellModel
    let me: Me
    /// Puts the column away, where it is brought out over a page; nil where it is permanent beside one.
    let close: (@MainActor () -> Void)?
    @ViewBuilder let channels: Channels
    @Environment(\.look) private var look

    var body: some View {
        VStack(spacing: 0) {
            CompanyHeader(me: me, address: model.serverAddress)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: TouchMeasure.rowGap) {
                    ForEach(PhoneDestination.listed, id: \.self) { destination in destinationRow(destination) }
                    channels
                }
                .padding(.horizontal, Look.Space.s)
                .padding(.bottom, Look.Space.m)
            }
            .scrollBounceBehavior(.basedOnSize)
            PersonRow(me: me) { model.openSettings() }
                .padding(.horizontal, Look.Space.s)
                .padding(.bottom, Look.Space.s)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(look.panel).ignoresSafeArea())
        .escapes(close)
    }

    private func destinationRow(_ destination: PhoneDestination) -> some View {
        SideRow(
            destination.title, isSelected: model.isListed(destination), identifier: "side-" + destination.title.lowercased(),
            action: { model.select(destination) },
            leading: { RowSymbol(symbol: destination.symbol) },
            trailing: {
                if destination == .inbox {
                    InboxCount(open: me.inboxOpen, needsYou: me.inboxNeedsYou ?? 0)
                } else if destination == .terminals {
                    FlareCount(count: model.terminalsNeedYou, said: AttentionWords.want(model.terminalsNeedYou))
                }
            }
        )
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
