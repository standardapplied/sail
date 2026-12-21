import SailAPI
import SailDesign
import SailTouchLook
import SwiftUI

/// The drawer of a compact width, who and where rather than what: the company at the top, Recent (the threads and terminals the person
/// last opened, newest first), Settings, and the person at the foot. Choosing a place of Recent shows it in its tab with nothing over it.
struct DrawerView: View {
    let model: PhoneShellModel
    let me: Me
    @Environment(\.look) private var look

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                CompanyHeader(me: me, address: model.serverAddress)
                Button { model.closeDrawer() } label: {
                    Image(systemName: "xmark")
                        .sailSymbol(.xl)
                        .foregroundStyle(Color(look.textSecondary))
                        .frame(width: Look.Size.bar, height: Look.Size.bar)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.trailing, Look.Space.s)
                .tip("Close menu")
                .accessibilityIdentifier("drawer-close")
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) { recent }
                    .padding(.horizontal, Look.Space.s)
                    .padding(.bottom, Look.Space.m)
            }
            .scrollBounceBehavior(.basedOnSize)
            Rectangle().fill(Color(look.separator)).frame(height: Look.hairline)
            VStack(spacing: 0) {
                SideRow(
                    "Settings", isSelected: false, identifier: "side-settings", action: { model.select(.account) },
                    leading: { RowSymbol(name: "gearshape") }
                )
                PersonLabel(me: me)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("drawer-person")
            }
            .padding(.horizontal, Look.Space.s)
            .padding(.vertical, Look.Space.s)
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
