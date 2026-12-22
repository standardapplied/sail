import SailAPI
import SailDesign
import SailTouchLook
import SwiftUI

/// The drawer of a compact width, who and where rather than what: the company at the top, Recent (the threads and terminals the person
/// last opened, newest first), and the person at the foot, who opens Settings. Choosing a place of Recent shows it in its tab with nothing over it.
struct DrawerView: View {
    let model: PhoneShellModel
    let me: Me
    @Environment(\.look) private var look

    var body: some View {
        VStack(spacing: 0) {
            CompanyHeader(me: me, address: model.serverAddress)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) { recent }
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
    }

    @ViewBuilder private var recent: some View {
        Text("Recent")
            .sailText(.label)
            .foregroundStyle(Color(look.textSecondary))
            .padding(.horizontal, Look.Space.m)
            .padding(.top, Look.Space.s)
            .padding(.bottom, Look.Space.xs)
            .accessibilityAddTraits(.isHeader)
        if model.recents.isEmpty {
            Text("The threads and terminals you open show here.")
                .sailText(.small)
                .foregroundStyle(Color(look.textTertiary))
                .padding(.horizontal, Look.Space.m)
                .padding(.vertical, Look.Space.s)
        }
        ForEach(model.recents) { recent in
            SideRow(
                recent.title, subtitle: recent.subtitle, isSelected: false, identifier: "drawer-recent-" + recent.place,
                action: { model.select(recent.destination) },
                leading: { RowSymbol(name: (recent.kind == .thread ? Symbol.hash : Symbol.terminals).rawValue) }
            )
        }
    }
}
