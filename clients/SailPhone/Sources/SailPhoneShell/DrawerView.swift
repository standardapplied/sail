import SailAPI
import SailDesign
import SailTouchLook
import SwiftUI

/// The drawer of a compact width, who and where rather than what: the company at the top, its agents (one row, the Agents page),
/// Recent (the threads and terminals the person last opened, newest first), one line each, and the person floating on glass at the foot, who opens Settings. The list scrolls under
/// the head and the person, which the system's soft edge sets off. Choosing a place of Recent shows it in its tab with nothing over it.
struct DrawerView: View {
    let model: PhoneShellModel
    let me: Me
    @Environment(\.look) private var look

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                DrawerPlace(title: PhoneDestination.agents.title, symbol: PhoneDestination.agents.symbol, identifier: "drawer-agents") {
                    model.select(.agents)
                }
                .padding(.top, Look.Space.l)
                DrawerPlace(title: PhoneDestination.configure(.home).title, symbol: PhoneDestination.configure(.home).symbol, identifier: "drawer-configure") {
                    model.select(.configure(.home))
                }
                recent
            }
                .padding(.horizontal, Look.Space.m)
                .padding(.bottom, Look.Space.xxl)
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollEdgeEffectStyle(.soft, for: .vertical)
        .safeAreaBar(edge: .top, spacing: 0) { DrawerHead(me: me, address: model.serverAddress) }
        .safeAreaBar(edge: .bottom, spacing: 0) { DrawerPerson(me: me) { model.openSettings() } }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(look.panel).ignoresSafeArea())
    }

    @ViewBuilder private var recent: some View {
        Text("Recent")
            .sailText(.small.weighted(.semibold))
            .foregroundStyle(Color(look.textSecondary))
            .padding(.horizontal, Look.Space.m)
            .padding(.top, Look.Space.xl)
            .padding(.bottom, Look.Space.l)
            .accessibilityAddTraits(.isHeader)
        if model.recents.isEmpty {
            Text("The threads and terminals you open show here.")
                .sailText(.body)
                .foregroundStyle(Color(look.textTertiary))
                .padding(.horizontal, Look.Space.m)
                .padding(.vertical, Look.Space.m)
        }
        ForEach(model.recents) { recent in
            DrawerRow(line: DrawerLine(recent), identifier: "drawer-recent-" + recent.place) { model.select(recent.destination) }
        }
    }
}

/// The company at the head of the drawer: its tile and its name in the title's serif, on the line of the page's bar (so the name
/// stands level with the menu button that brought the drawer out), and the server's address under the name.
private struct DrawerHead: View {
    let me: Me
    let address: String?
    @Environment(\.look) private var look

    var body: some View {
        let company = Company.named(me.server.name)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Look.Space.m) {
                CompanyTile(company: company)
                Text(company.name)
                    .sailTitle(.title)
                    .foregroundStyle(Color(look.text))
                    .lineLimit(1)
            }
            .frame(minHeight: Look.Size.bar)
            if let address {
                Text(address)
                    .sailText(.small)
                    .foregroundStyle(Color(look.textSecondary))
                    .lineLimit(1)
                    .padding(.leading, TouchIcon.tile + Look.Space.m)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Look.Space.xxl)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// A place of Recent as the drawer lists it: one line, its title in the body's ink and where it is after it in the tertiary ink, the
/// where giving way first where the line is short; a terminal's glyph quiet at the trailing edge. The whole row is the target.
private struct DrawerRow: View {
    let line: DrawerLine
    let identifier: String
    let action: () -> Void
    @Environment(\.look) private var look

    var body: some View {
        Button(action: action) {
            HStack(spacing: Look.Space.m) {
                HStack(spacing: Look.Space.s) {
                    Text(line.title)
                        .foregroundStyle(Color(look.text))
                        .layoutPriority(1)
                    if let context = line.context {
                        Text(context)
                            .foregroundStyle(Color(look.textTertiary))
                    }
                }
                .sailText(.body)
                .lineLimit(1)
                Spacer(minLength: 0)
                if let glyph = line.glyph {
                    Image(systemName: glyph.rawValue)
                        .sailSymbol(.l)
                        .foregroundStyle(Color(look.textTertiary))
                        .accessibilityHidden(true)
                }
            }
            .padding(.leading, Look.Space.m)
            .padding(.trailing, Look.Space.l)
            .frame(minHeight: Look.Size.bar + Look.Space.xs)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(RoundedRectangle(cornerRadius: Look.Corner.box))
        }
        .buttonStyle(SidePressStyle())
        .accessibilityLabel(line.said)
        .accessibilityIdentifier(identifier)
    }
}

/// A place of the company's the drawer leads to, over Recent: its glyph in the secondary ink, its name in the body's ink; the whole
/// row the target, as a Recent row is.
private struct DrawerPlace: View {
    let title: String
    let symbol: Symbol
    let identifier: String
    let action: () -> Void
    @Environment(\.look) private var look

    var body: some View {
        Button(action: action) {
            HStack(spacing: Look.Space.m) {
                Image(systemName: symbol.rawValue)
                    .sailSymbol(.l)
                    .foregroundStyle(Color(look.textSecondary))
                    .frame(width: TouchIcon.tile)
                    .accessibilityHidden(true)
                Text(title)
                    .sailText(.body)
                    .foregroundStyle(Color(look.text))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Look.Space.m)
            .frame(minHeight: Look.Size.bar + Look.Space.xs)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(RoundedRectangle(cornerRadius: Look.Corner.box))
        }
        .buttonStyle(SidePressStyle())
        .accessibilityLabel(title)
        .accessibilityIdentifier(identifier)
    }
}

/// The person at the foot of the drawer, floating on glass over the list: their avatar and name, the way into Settings.
private struct DrawerPerson: View {
    let me: Me
    let open: () -> Void
    @Environment(\.look) private var look

    var body: some View {
        HStack {
            Button(action: open) {
                HStack(spacing: Look.Space.s) {
                    PersonAvatar(name: me.person.name)
                    Text(me.person.name)
                        .sailText(.label)
                        .foregroundStyle(Color(look.text))
                        .lineLimit(1)
                }
                .padding(.leading, Look.Space.s)
                .padding(.trailing, Look.Space.l)
                .frame(minHeight: Look.Size.bar + Look.Space.xs)
                .contentShape(.capsule)
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .capsule)
            .accessibilityLabel(me.person.name)
            .accessibilityHint("Opens settings")
            .accessibilityIdentifier("side-account")
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Look.Space.xxl)
        .padding(.top, Look.Space.s)
        // Down into the home indicator's band as the system's own bottom bars sit, the capsule's foot level with theirs.
        .padding(.bottom, -Look.Space.xs)
    }
}

/// What a row of the drawer's Recent says, from the place kept: a title always, where it is (a thread's channel, a terminal's
/// computer) where that is known, and the glyph that marks a terminal. A thread's channel says it is a thread; a terminal's kind is
/// its glyph, so its computer is named alone.
struct DrawerLine: Equatable {
    let title: String
    let context: String?
    let glyph: Symbol?
    /// What VoiceOver reads for the row, the glyph's kind in words.
    let said: String

    /// How a terminal's line under its title was kept (`Terminal · computer`), which the drawer names by its glyph instead.
    static let terminalLead = "Terminal · "

    init(_ recent: Recent) {
        var context = recent.subtitle.trimmingCharacters(in: .whitespaces)
        if recent.kind == .terminal, context.hasPrefix(Self.terminalLead) {
            context = String(context.dropFirst(Self.terminalLead.count)).trimmingCharacters(in: .whitespaces)
        }
        let named = recent.title.trimmingCharacters(in: .whitespaces)
        let kind = recent.kind == .terminal ? "Terminal" : "Thread"
        switch (named.isEmpty, context.isEmpty) {
        case (false, false): (title, self.context) = (named, context)
        case (false, true): (title, self.context) = (named, nil)
        case (true, false): (title, self.context) = (context, nil)
        case (true, true): (title, self.context) = (kind, nil)
        }
        glyph = recent.kind == .terminal ? .terminals : nil
        let words = [title, self.context].compactMap(\.self)
        said = (recent.kind == .terminal && title != kind ? words + [kind] : words).joined(separator: ", ")
    }
}
