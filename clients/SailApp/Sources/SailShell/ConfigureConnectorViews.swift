import SailAPI
import SailControls
import SailDesign
import SailLook
import SailPanels
import SwiftUI

/// The accessibility identifiers the drive finds Connectors' pages by: never their place or their words.
package enum ConnectorIDs {
    package static let test = "configure.connector.test", edit = "configure.connector.edit", delete = "configure.connector.delete"
    package static let facts = "configure.connector.facts", tested = "configure.connector.tested", refusal = "configure.connector.refusal"
    package static let needsYou = "configure.connector.needsYou", signIn = "configure.connector.signIn", signInCancel = "configure.connector.signIn.cancel"
    package static let signInRefusal = "configure.connector.signIn.refusal", setUp = "configure.connector.setUp"
    package static let whose = "configure.connector.whose", channel = "configure.connector.channel", notice = "configure.connector.notice"
    package static let name = "configure.connector.name", address = "configure.connector.address", hosts = "configure.connector.hosts"
    package static let header = "configure.connector.header", scheme = "configure.connector.scheme", key = "configure.connector.key"
    package static let clientID = "configure.oauthApp.clientID", secret = "configure.oauthApp.secret", redirect = "configure.oauthApp.redirect"
    package static let deleteApp = "configure.oauthApp.delete"

    /// A tool's pick on a connector's page, and a plugin's row of the catalog.
    package static func tool(_ id: String) -> String {
        "configure.connector.tool.\(id)"
    }

    package static func plugin(_ id: String) -> String {
        "configure.connectors.catalog.\(id)"
    }
}

/// The crumb of a page opened over Connectors: Connectors, which goes back to its list.
@MainActor
func connectorsCrumb(_ configure: ConfigureModel) -> Kit.PlaceLine.Crumb {
    Kit.PlaceLine.Crumb(FoundationWords.connectors, identifier: ShellIDs.configureCrumb) { configure.backToList() }
}

/// What is opened over Connectors: a connector's page, the catalog, a new connector's sign-in or its form, a connector's form, a
/// provider's OAuth app.
struct ConnectorOpenedView: View {
    let opened: ConfigureOpened
    let pages: ConfigurePages
    let configure: ConfigureModel

    var body: some View {
        let connectors = pages.connectors
        switch opened {
        case .row: ConnectorPageView(connectors: connectors, pages: pages, configure: configure)
        case .new: ConnectorCatalogView(connectors: connectors, configure: configure)
        case .adding: ConnectorAddView(connectors: connectors, pages: pages, configure: configure)
        case .edit: ConnectorEditView(form: connectors.form, pages: pages, configure: configure)
        case .setup: OAuthAppPageView(app: connectors.app, configure: configure)
        }
    }
}

/// One connector's page over Connectors (``ConnectorPageModel``, the phone's): Connectors › its name in the header with whose it is
/// after it, and at the header's end, only for one who manages it, Test the connection, busy in place, Edit, and Delete, a destructive
/// that is never filled, asked first. Where its sign-in lapsed, a banner says it needs the person and why, with Sign in again, which
/// says Signing in with Cancel beside it while the provider's page is up, and why it did not take under it. Then what the connector
/// says of itself, a row a fact, the test's answer under them in place; what agents may do with each of its tools, each a pick sent at
/// once; and where its credential is kept. One who does not manage it sees the page with nothing to press; one deleted says so.
struct ConnectorPageView: View {
    let connectors: ConfigureConnectors
    let pages: ConfigurePages
    let configure: ConfigureModel
    @State private var arrived = false
    @Environment(\.look) private var look

    var body: some View {
        let page = connectors.connector
        PageFrame(page?.title.isEmpty == false ? page?.title ?? "" : FoundationWords.connectors, detail: page?.whose ?? "", crumb: connectorsCrumb(configure)) {
            if let page, page.state == .shown, page.manages, let id = page.connector?.id { acts(page, id: id) }
        } content: {
            switch page?.state {
            case .reading?, nil:
                Kit.Loader(Array(repeating: .page(glyph: false), count: 3), waitsOn: FoundationWords.waitingOn, said: FoundationWords.reading(FoundationWords.connectors), identifier: ShellIDs.configureLoader(.connectors)) { arrived = true }
            case let .failed(words, again)?:
                PageNotice(title: FoundationWords.unread(FoundationWords.connectors), words: words, failed: true, action: again ? FoundationWords.tryAgain : nil, press: pages.readAgain)
            case .gone?:
                PageNotice(title: ConnectorWords.gone, words: ConnectorWords.goneSaid)
            case .shown?:
                if let page { shown(page).transition(Kit.arrival(arrived)) }
            }
        }
        .openedPageKeys(configure)
        .accessibilityIdentifier(ShellIDs.configureOpened(.connectors))
    }

    @ViewBuilder private func acts(_ page: ConnectorPageModel, id: String) -> some View {
        let testing = page.test == .testing, deleting = connectors.deleting
        Kit.Button(testing ? ConnectorWords.testing : ConnectorWords.test, size: .small, busy: testing, action: connectors.runTest)
            .allowsHitTesting(!testing)
            .disabled(connectors.writing && !testing)
            .accessibilityIdentifier(ConnectorIDs.test)
        Kit.Button(ConnectorWords.edit, size: .small) { configure.open(.edit(id)) }
            .disabled(connectors.writing)
            .accessibilityIdentifier(ConnectorIDs.edit)
        Kit.Button(deleting ? ConnectorWords.deleting : ConnectorWords.delete, kind: .destructive, size: .small, busy: deleting, action: connectors.askDelete)
            .allowsHitTesting(!deleting)
            .disabled(connectors.writing && !deleting)
            .accessibilityIdentifier(ConnectorIDs.delete)
    }

    @ViewBuilder private func shown(_ page: ConnectorPageModel) -> some View {
        if page.needsYou { needsYou(page) }
        VStack(alignment: .leading, spacing: Look.Space.m) {
            PageSection {
                ForEach(page.facts) { fact in
                    ConnectorRow(title: fact.title, fact: true) {
                        Text(fact.value).font(.digits(.label)).foregroundStyle(Color(look.text)).truncationMode(.middle).tip(fact.value)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .accessibilityIdentifier(ConnectorIDs.facts)
            switch page.test {
            case let .worked(words):
                Text(words).font(.interface(.small)).foregroundStyle(Color(look.textSecondary)).accessibilityIdentifier(ConnectorIDs.tested)
            case let .failed(words):
                Kit.InlineError(words).accessibilityIdentifier(ConnectorIDs.tested)
            case .idle, .testing:
                EmptyView()
            }
            if let refusal = connectors.refusal {
                Kit.InlineError(refusal).accessibilityIdentifier(ConnectorIDs.refusal)
            }
        }
        if !page.tools.isEmpty || page.othersSaid != nil {
            VStack(alignment: .leading, spacing: Look.Space.s) {
                if page.tools.isEmpty {
                    Eyebrow(ConnectorWords.whatAgentsMay)
                } else {
                    PageSection(ConnectorWords.whatAgentsMay) {
                        ForEach(page.tools) { row in
                            ConnectorRow(title: row.title, failed: row.refusal) {
                                ToolPolicyPick(row: row, manages: page.manages, off: connectors.writing && !row.busy, opened: connectors.picks) { connectors.pick(row.id, to: $0) }
                            }
                        }
                    }
                }
                if let others = page.othersSaid { quiet(others, ink: Color(look.textSecondary)) }
            }
        }
        if let foot = page.foot { quiet(foot, ink: Color(look.textTertiary)) }
    }

    private func quiet(_ words: String, ink: Color) -> some View {
        Text(words).font(.interface(.small)).foregroundStyle(ink).fixedSize(horizontal: false, vertical: true)
    }

    /// That its sign-in ended, and for one who manages it Sign in again, where the sign-in stands said in place.
    @ViewBuilder private func needsYou(_ page: ConnectorPageModel) -> some View {
        let stage = connectors.stage
        VStack(alignment: .leading, spacing: Look.Space.s) {
            Kit.Banner(.warning, title: FoundationWords.needsYou, sentence: FoundationWords.signInEnded) {
                if page.signsInAgain {
                    if stage == .starting || stage == .inBrowser {
                        Kit.Button(FormWords.cancel, kind: .quiet, size: .small, action: connectors.cancelSignIn).accessibilityIdentifier(ConnectorIDs.signInCancel)
                    }
                    Kit.Button(stage.busy ? ConnectorWords.signingIn : ConnectorWords.signInAgain, size: .small, busy: stage.busy, action: connectors.signInAgain)
                        .allowsHitTesting(!stage.busy)
                        .disabled(!stage.busy && (connectors.writing || connectors.signsInElsewhere))
                        .accessibilityIdentifier(ConnectorIDs.signIn)
                }
            }
            if case let .refused(words) = stage {
                Kit.InlineError(words).accessibilityIdentifier(ConnectorIDs.signInRefusal)
            }
        }
        .accessibilityIdentifier(ConnectorIDs.needsYou)
    }
}

/// A one-line row of a connector's page, a machine's facts' measures: what it names (a fact's in the secondary ink, a tool's in the
/// ink) and at its end its value or its pick, cut in its middle where it is long (a list of hosts, an address); under it, why the
/// last thing asked of it was refused.
private struct ConnectorRow<Trailing: View>: View {
    let title: String
    var fact = false
    var failed: String?
    @ViewBuilder let trailing: Trailing
    @Environment(\.look) private var look

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Look.Space.m) {
                Text(title).font(.interface(.label)).foregroundStyle(Color(fact ? look.textSecondary : look.text)).layoutPriority(1)
                Spacer(minLength: 0)
                trailing
            }
            .lineLimit(1)
            .frame(minHeight: ListRowMeasure.mainOneLine)
            if let failed { Kit.InlineError(failed).padding(.bottom, Look.Space.s) }
        }
        .padding(.horizontal, ListRowMeasure.mainInset)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// What agents may do with one tool, at its row's end: for one who manages the connector a quiet button saying it, which opens the
/// kit's menu of what may be chosen, the one in force checked, busy while its pick is on its way; for anyone else its words alone.
private struct ToolPolicyPick: View {
    let row: ConnectorPageModel.ToolRow
    let manages: Bool
    let off: Bool
    let opened: @MainActor () -> Void
    let pick: @MainActor (ToolPolicy) -> Void
    @State private var open = false
    @Environment(\.look) private var look

    var body: some View {
        if manages {
            Kit.Button(row.said, kind: .quiet, size: .small, chevron: !row.busy, busy: row.busy, on: open) {
                opened()
                open = true
            }
            .kitMenu(isPresented: $open, from: .popUp, items: row.picks.map { .row(MenuChoice($0.rawValue, ConnectorWords.said($0), checked: $0 == row.policy)) }) { picked in
                if let policy = ToolPolicy(rawValue: picked) { pick(policy) }
            }
            .allowsHitTesting(!row.busy)
            .disabled(off)
            .accessibilityLabel(row.title)
            .accessibilityValue(row.busy ? ConnectorWords.saving : row.said)
            .accessibilityIdentifier(ConnectorIDs.tool(row.id))
        } else {
            Text(row.said).font(.interface(.label)).foregroundStyle(Color(look.textSecondary)).accessibilityIdentifier(ConnectorIDs.tool(row.id))
        }
    }
}

/// What can be connected (``ConnectorCatalogModel``, the phone's), from the list's add: Connectors › Add a connector, read as it
/// shows (its skeleton meanwhile, the server's words with Try again where it could not be), then those that sign in, those reached
/// with a key and the person's own, each row by its name and what it does, Not set up where its OAuth app is not; a row opens its
/// sign-in or its form. ↑ and ↓ walk the rows, Return opens the one the keys stand on, Escape goes back to Connectors.
struct ConnectorCatalogView: View {
    let connectors: ConfigureConnectors
    let configure: ConfigureModel
    @State private var arrived = false
    @State private var keyed: String?

    var body: some View {
        let rows = connectors.offers?.sections.flatMap(\.rows).map(\.id) ?? []
        PageFrame(ConnectorWords.addConnector, crumb: connectorsCrumb(configure)) {
            ConnectorCatalogRead(connectors: connectors, arrived: $arrived) {
                ForEach(connectors.offers?.sections ?? []) { section in
                    PageSection(section.title) {
                        ForEach(section.rows) { row in
                            Kit.ListRow(
                                row.title, detail: row.detail, glyph: .icon(ConfigurePage.connectors.icon), accessory: row.note.map(Kit.RowAccessory.word) ?? .none,
                                selected: keyed == row.id, main: true, press: { configure.open(.adding(row.id)) }
                            )
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel([row.title, row.detail, row.note].compactMap(\.self).joined(separator: ", "))
                            .accessibilityAddTraits(.isButton)
                            .accessibilityIdentifier(ConnectorIDs.plugin(row.id))
                        }
                    }
                }
            }
        }
        .openedPageKeys(configure, ids: rows, keyed: $keyed) { configure.open(.adding($0)) }
        .accessibilityIdentifier(ShellIDs.configureOpened(.connectors))
    }
}

/// What a page drawn from the catalog shows while it is read and where it could not be: its skeleton, then the server's words with
/// Try again; read, `content`, fading in where the skeleton showed.
struct ConnectorCatalogRead<Content: View>: View {
    let connectors: ConfigureConnectors
    @Binding var arrived: Bool
    @ViewBuilder let content: Content

    var body: some View {
        switch connectors.catalog {
        case .reading:
            PageSection {
                Kit.Loader(Array(repeating: .page(glyph: true), count: 4), waitsOn: FoundationWords.waitingOn, said: FoundationWords.reading(FoundationWords.connectors), identifier: ShellIDs.configureLoader(.connectors)) { arrived = true }
            }
        case let .failed(words, again):
            PageNotice(title: FoundationWords.unread(FoundationWords.connectors), words: words, failed: true, action: again ? FoundationWords.tryAgain : nil, press: connectors.readCatalog)
        case .read:
            content.transition(Kit.arrival(arrived))
        }
    }
}

/// A new connector of a plugin of the catalog, as a page over Connectors. One that signs in by OAuth (``ConnectorSignInSetup``, the
/// phone's) is a form whose primary is Sign in to …: what it connects, whose it will be (Company, A channel and which, Yours, as the
/// person may), and where its credential is kept; the primary says Signing in while the provider's page is up, and why the sign-in
/// did not take is said over the form. Where the server's OAuth app for it is not set up the page says so plainly, with Set it up for
/// an admin, and its primary is off. Signed in, the connector's page shows. Any other plugin is its form (``ConnectorFormView``).
struct ConnectorAddView: View {
    let connectors: ConfigureConnectors
    let pages: ConfigurePages
    let configure: ConfigureModel
    @State private var arrived = false
    @Environment(\.look) private var look

    var body: some View {
        if let setup = connectors.setup {
            signIn(setup)
        } else if let draft = connectors.form.draft, connectors.form.place == configure.opened {
            ConnectorFormView(form: connectors.form, draft: draft, pages: pages, configure: configure)
        } else {
            PageFrame(ConnectorWords.newConnector, crumb: connectorsCrumb(configure)) {
                if connectors.notOffered {
                    PageNotice(title: ConnectorWords.notOffered, words: ConnectorWords.notOfferedSaid)
                } else {
                    ConnectorCatalogRead(connectors: connectors, arrived: $arrived) { EmptyView() }
                }
            }
            .openedPageKeys(configure)
            .accessibilityIdentifier(ShellIDs.configureOpened(.connectors))
        }
    }

    private func signIn(_ setup: ConnectorSignInSetup) -> some View {
        let stage = connectors.stage
        let refusal: String? = if case let .refused(words) = stage { words } else { nil }
        let acts = FormActs(
            ConnectorWords.signIn(to: setup.plugin.name), busy: stage.busy ? ConnectorWords.signingIn : nil, enabled: setup.starts && !connectors.signsInElsewhere,
            cancel: FormWords.cancel, submit: connectors.signInNew, cancelled: { configure.backToList() }
        )
        let whose = Binding<ConnectorWhose>(get: { connectors.setup?.whose ?? setup.whose }, set: { connectors.setup?.whose = $0 })
        return FormPage(setup.plugin.name, crumb: connectorsCrumb(configure), acts: acts, refusal: refusal) {
            if let notSetUp = setup.notSetUpSaid {
                Kit.Banner(.info, title: notSetUp) {
                    if setup.setsUp {
                        Kit.Button(ConnectorWords.setUp, size: .small) {
                            if let page = connectors.setsUp() { configure.open(page) }
                        }
                        .accessibilityIdentifier(ConnectorIDs.setUp)
                    }
                }
            }
            ConnectorFormLead(words: setup.plugin.description)
            Kit.FormSection {
                if setup.asksWhose { ConnectorWhoseFields(offered: setup.offered, whose: whose, channels: pages.channels) }
                Text(ConnectorWords.keptOnServerSignIn)
                    .font(.interface(.small))
                    .foregroundStyle(Color(look.textTertiary))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .openedPageKeys(configure)
        .accessibilityIdentifier(ShellIDs.configureOpened(.connectors))
    }
}
