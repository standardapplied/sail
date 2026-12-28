import SailAPI
import SailDesign
import SailTouchLook
import SwiftUI

/// The drawer of a compact width, who and where rather than what, plain on the page's ground as the Claude app's (owner, 27 Dec: the
/// cards are for Settings and Account, not the main drawer): the company's name as the title at the top; Recents (``DrawerRecents``,
/// the threads and terminals the person last opened); More, the company's places (Agents, Knowledge, Configure), each a row led by
/// its outline glyph; and at the foot the person, who opens Settings, and the ink circle that starts a new thread as Home's bar does.
/// No card, no rule: rows and heads alone. The list scrolls under the head and the foot, which the system's soft edge sets off.
/// Choosing a place shows it with nothing over it.
struct DrawerView<Recents: View>: View {
    let model: PhoneShellModel
    let me: Me
    @ViewBuilder let recents: Recents
    @Environment(\.look) private var look

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                recents
                DrawerHeading(DrawerWords.more)
                ForEach(Self.places, id: \.self) { place in
                    DrawerPlace(destination: place) { model.select(place) }
                }
            }
            .padding(.top, Look.Space.s)
            .padding(.bottom, Look.Space.xxl)
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollEdgeEffectStyle(.soft, for: .vertical)
        .safeAreaBar(edge: .top, spacing: 0) { DrawerHead(me: me) }
        .safeAreaBar(edge: .bottom, spacing: 0) {
            DrawerFoot(me: me, settings: { model.openSettings() }, newThread: { model.select(.newThread(channel: nil)) })
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(look.ground).ignoresSafeArea())
    }

    /// The company's places the drawer leads to, in order.
    static var places: [PhoneDestination] {
        [.agents, .knowledge(.top(.company)), .configure(.home)]
    }
}

/// The company at the head of the drawer: its name, plain, in the serif at the phone's display step (``TouchScale/display``), on the line of the page's bar (so it stands level
/// with the menu button that brought the drawer out). The server's address is Settings' to say.
private struct DrawerHead: View {
    let me: Me
    @Environment(\.look) private var look

    var body: some View {
        Text(Company.named(me.server.name).name)
            .sailDisplay()
            .foregroundStyle(Color(look.text))
            .lineLimit(1)
            .frame(maxWidth: .infinity, minHeight: Look.Size.bar, alignment: .leading)
            .padding(.horizontal, DrawerMeasure.side)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A place of the company's under More: its outline glyph in the secondary ink, in the card rows' glyph box, and its name in the
/// body's ink; the whole row the target.
private struct DrawerPlace: View {
    let destination: PhoneDestination
    let action: () -> Void
    @Environment(\.look) private var look
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Button(action: action) {
            HStack(spacing: Look.Space.m) {
                TouchCardGlyph(destination.symbol)
                    .symbolInk(destination.symbol, Color(look.textSecondary))
                    .frame(width: TouchCard.glyphBox, height: TouchCard.glyphBox)
                    .accessibilityHidden(true)
                Text(destination.title)
                    .sailText(.body)
                    .foregroundStyle(Color(look.text))
                    .lineLimit(typeSize.drawerLines)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, DrawerMeasure.side)
            .padding(.vertical, Look.Space.s)
            .frame(maxWidth: .infinity, minHeight: TouchCard.line, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.row(id: "drawer-" + destination.title.lowercased()))
        .accessibilityLabel(destination.title)
        .accessibilityIdentifier("drawer-" + destination.title.lowercased())
    }
}

/// The foot of the drawer: the person, their initials on a disc of the bar's glass and their name, the way into Settings; and at the
/// trailing edge the ink circle with the new-thread glyph, the drawer's one primary, which starts a new thread as Home's bar does.
/// It sits down into the home indicator's band as the system's own bottom bars do.
private struct DrawerFoot: View {
    let me: Me
    let settings: () -> Void
    let newThread: () -> Void
    @Environment(\.look) private var look

    var body: some View {
        HStack(spacing: Look.Space.s) {
            Button(action: settings) {
                HStack(spacing: Look.Space.m) {
                    Text(Initials.of(me.person.name))
                        .font(Initials.font(side: TouchIcon.tile))
                        .foregroundStyle(Color(look.text))
                        .frame(width: Look.Size.bar, height: Look.Size.bar)
                        .glassEffect(.regular, in: .circle)
                        .accessibilityHidden(true)
                    Text(me.person.name)
                        .sailText(.label)
                        .foregroundStyle(Color(look.textSecondary))
                        .lineLimit(1)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(me.person.name)
            .accessibilityHint(DrawerWords.opensSettings)
            .accessibilityIdentifier("side-account")
            Spacer(minLength: 0)
            Button(action: newThread) {
                Image(systemName: BarSymbol.newThread.rawValue)
                    .font(TouchFont.symbol(points: BarSymbol.newThread.shape.points, weight: BarSymbol.newThread.shape.weight))
                    .imageScale(.large)
                    .foregroundStyle(Color(look.onInverse))
                    .frame(width: DrawerFootMeasure.disc, height: DrawerFootMeasure.disc)
                    .contentShape(Circle())
            }
            .buttonStyle(InkDiscPress())
            .tip(DrawerWords.newThread)
            .accessibilityLabel(DrawerWords.newThread)
            .accessibilityIdentifier("drawer-new-thread")
        }
        .padding(.leading, Look.Space.l)
        .padding(.trailing, Look.Space.xxl)
        .padding(.top, Look.Space.s)
        .padding(.bottom, -Look.Space.xs)
    }
}

/// The foot's ink circle: a bar high and a step more, as the person's glass is beside it.
private enum DrawerFootMeasure {
    static let disc = Look.Size.bar + Look.Space.xs
}

/// The ink disc pressed: `inverse` at rest, `inverse-pressed` while a finger is down, as every primary.
private struct InkDiscPress: ButtonStyle {
    @Environment(\.look) private var look

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(Color(configuration.isPressed ? look.inversePressed : Tint(look.inverse)), in: Circle())
    }
}
