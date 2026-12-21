import SailAPI
import SailTouchLook
import SwiftUI

/// The company at the head of the drawer and of the side column: its tile, its name and, where it is known, the address of the server
/// under it.
struct CompanyHeader: View {
    let me: Me
    let address: String?
    @Environment(\.look) private var look

    var body: some View {
        let company = Company.named(me.server.name)
        return HStack(spacing: Look.Space.m) {
            CompanyTile(company: company)
            VStack(alignment: .leading, spacing: 0) {
                Text(company.name)
                    .sailText(.panelTitle)
                    .foregroundStyle(Color(look.text))
                    .lineLimit(1)
                if let address {
                    Text(address)
                        .sailText(.small)
                        .foregroundStyle(Color(look.textSecondary))
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Look.Space.l)
        .padding(.top, Look.Space.m)
        .padding(.bottom, Look.Space.s)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// The person: their avatar and name, the one line at the foot of the drawer and of the side column.
struct PersonLabel: View {
    let me: Me
    @Environment(\.look) private var look

    var body: some View {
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
    }
}

/// A count in the flare on a pill: what needs the person, where a row shows one. Nothing at zero.
struct FlareCount: View {
    let count: Int
    let said: String
    @Environment(\.look) private var look

    var body: some View {
        if count > 0 {
            Text(count.formatted())
                .sailText(.railLabel.weighted(.semibold))
                .foregroundStyle(Color(look.onAccent))
                .padding(.horizontal, Look.Space.s)
                .frame(minWidth: 22, minHeight: 22)
                .background(Color(look.accent), in: Capsule())
                .accessibilityLabel(said)
        }
    }
}

/// The head of the drawer and of the side column brought out over a page: the company, and the way to put it away that VoiceOver
/// reaches (the screen over it is hidden to it). Where the column is permanent there is nothing to put away.
struct SideHeader: View {
    let me: Me
    let address: String?
    let close: (@MainActor () -> Void)?
    @Environment(\.look) private var look

    var body: some View {
        HStack(spacing: 0) {
            CompanyHeader(me: me, address: address)
            if let close {
                Button { close() } label: {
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
        }
    }
}

extension View {
    /// Puts away what this view is (the drawer, the side column brought out) on VoiceOver's escape, where there is a way to.
    @ViewBuilder
    func escapes(_ close: (@MainActor () -> Void)?) -> some View {
        if let close { accessibilityAction(.escape) { close() } } else { self }
    }
}
