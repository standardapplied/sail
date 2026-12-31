import SailAPI
import SailDesign
import SailPanels
import SailPhoneConfigure
import SailPhoneSession
import SailPhoneShell
import SailSession
import SailTouchChat
import SailTouchLook
import SwiftUI

/// What can be connected (``ConnectorCatalogModel``), from Connectors' "+" or a channel's Setup: read once as it shows (its skeleton meanwhile, the server's
/// words with Try again where it could not be), then in three cards, each row by its name and what it does, Not set up where its OAuth
/// app is not; a row opens its sign-in or its form.
struct ConnectorCatalogScreen: View {
    let session: PhoneSession
    let hub: ConnectorsHub
    /// The channel a connector is added to from its Setup; nil from the company's list.
    let home: String?
    let standing: @MainActor () -> AgentsStanding
    @State private var failure: SailError?
    @Environment(\.look) private var look
    @Environment(\.phoneShell) private var shell

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Group {
                    if let catalog = hub.catalog {
                        listed(ConnectorCatalogModel(catalog, standing: standing()))
                    } else if let failure {
                        ConfigureLack(title: FoundationWords.unread(FoundationWords.connectors), words: ConnectorWords.refusal(failure), retry: failure.mayTryAgain ? { Task { await read() } } : nil)
                    }
                }
                .configureLoader(reading: hub.catalog == nil && failure == nil, rows: 6, said: FoundationWords.reading(FoundationWords.connectors))
            }
            .padding(.bottom, Look.Space.xxl)
        }
        .background(Color(look.ground).ignoresSafeArea())
        .barTitle(ConnectorWords.addConnector)
        .task { await read() }
        .accessibilityIdentifier("connector-catalog")
    }

    /// Where a row goes: a new connector of its plugin, by the plugin's id.
    func adds(_ plugin: String) -> PhoneDestination {
        .configure(.addConnector(plugin, channel: home))
    }

    private func listed(_ model: ConnectorCatalogModel) -> some View {
        ForEach(model.sections) { section in
            TouchCardHead(section.title).padding(.horizontal, TouchCard.side)
            TouchCardGroup(ruleInset: TouchCard.lead) {
                ForEach(section.rows) { row in
                    Button { shell?.push(adds(row.id)) } label: {
                        TouchCardRow(row.title, detail: row.detail, value: row.note, valueTone: .quiet, opens: true)
                    }
                    .buttonStyle(.row(.card))
                    .accessibilityIdentifier("connector-catalog-" + row.id)
                }
            }
            .padding(.horizontal, TouchCard.side)
        }
    }

    private func read() async {
        failure = nil
        switch await session.store.readCatalog() {
        case let .success(catalog)?: hub.hold(catalog)
        case let .failure(error)?: if hub.catalog == nil { failure = error }
        case nil: break
        }
    }
}

/// A new connector of a plugin of the catalog: one that signs in by OAuth (drawing `ConnectorPage`'s flow) shows whose it will be
/// (Company, A channel and which, Yours, as the person may), says plainly where the server's OAuth app is not set up (with Set it up
/// for an admin, a line to ask one for anyone else), and its ink Sign in to …, busy in place while the sign-in runs, the server's or
/// the provider's words under it; done, the page becomes the connector's page. Any other plugin opens its form (``ConnectorEditScreen``).
struct ConnectorAddScreen: View {
    let session: PhoneSession
    let hub: ConnectorsHub
    let plugin: String
    /// The channel it is added from, whose it starts as.
    let home: String?
    let standing: @MainActor () -> AgentsStanding
    let launch: ConnectorsLaunch
    @State private var signIn: ConnectorSignIn
    @State private var setup: ConnectorSignInSetup?
    @State private var choosing: ConnectorEditScreen.Choosing?
    @State private var failure: SailError?
    @State private var launched = false
    /// The skeleton of the catalog's read showed, so what takes its place fades in.
    @State private var arrived = false
    @Environment(\.look) private var look
    @Environment(\.phoneShell) private var shell

    init(
        session: PhoneSession, hub: ConnectorsHub, plugin: String, home: String?, standing: @escaping @MainActor () -> AgentsStanding,
        presenter: @MainActor () -> any WebSignInPresenter, launch: ConnectorsLaunch
    ) {
        self.session = session
        self.hub = hub
        self.plugin = plugin
        self.home = home
        self.standing = standing
        self.launch = launch
        _signIn = State(initialValue: ConnectorSignIn(door: .store(session.store), presenter: presenter()))
    }

    var body: some View {
        Group {
            if let found = hub.catalog?.plugins.first(where: { $0.id == plugin }) {
                Group {
                    if found.oauth {
                        signInPage(found)
                    } else if case let .known(provider) = found.provider {
                        ConnectorEditScreen(session: session, mode: .new(provider, preset: plugin, home: home), standing: standing, launch: launch, preset: found)
                    }
                }
                .transition(TouchLoader.arrival(arrived))
            } else {
                ScrollView {
                    if let failure {
                        ConfigureLack(title: FoundationWords.unread(FoundationWords.connectors), words: ConnectorWords.refusal(failure), retry: { Task { await read() } })
                            .transition(TouchLoader.arrival(arrived))
                    } else {
                        ConfigureLoader(rows: 3, said: FoundationWords.reading(FoundationWords.connectors)) { arrived = true }
                    }
                }
                .background(Color(look.ground).ignoresSafeArea())
                .barTitle(ConfigurePlace.addConnector(plugin).title)
                .task { await read() }
            }
        }
        .onDisappear { signIn.pageWentAway() }
    }

    private func read() async {
        failure = nil
        switch await session.store.readCatalog() {
        case let .success(catalog)?: hub.hold(catalog)
        case let .failure(error)?: failure = error
        case nil: break
        }
    }

    private func signInPage(_ plugin: Plugin) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if let setup { form(setup) }
            }
            .padding(.bottom, Look.Space.xxl)
            .easesSteps(on: signIn.stage)
        }
        .background(Color(look.ground).ignoresSafeArea())
        .barTitle(plugin.name, detail: ConnectorWords.newConnector)
        .sheet(item: $choosing) { choosing in sheet(choosing) }
        .onAppear {
            if setup == nil, let catalog = hub.catalog { setup = ConnectorSignInSetup(plugin, in: catalog, standing: standing(), home: home) }
        }
        .onChange(of: signIn.stage) { _, stage in
            if case let .done(connector) = stage { shell?.replace(.configure(.addConnector(self.plugin, channel: home)), with: .configure(.connector(connector.id))) }
        }
        .feels(signIn.stage)
        .onChange(of: setup?.starts == true, initial: true) { _, starts in
            guard starts, launch.signsIn, !launched else { return }
            launched = true
            begin()
        }
        .accessibilityIdentifier("connector-add")
    }

    @ViewBuilder private func form(_ setup: ConnectorSignInSetup) -> some View {
        Text(setup.plugin.description)
            .sailText(.body)
            .foregroundStyle(Color(look.textSecondary))
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, TouchCard.side + TouchCard.lead)
            .padding(.top, Look.Space.m)
        if setup.asksWhose {
            TouchCardGroup(ruleInset: TouchCard.lead) {
                Button { choosing = .whose } label: { TouchCardRow(ConnectorWords.whose, value: setup.whose.said, opens: setup.offered.count > 1) }
                    .buttonStyle(.row(.card))
                    .disabled(setup.offered.count < 2 || signIn.stage.busy)
                    .accessibilityIdentifier("connector-add-whose")
                if case let .channel(id) = setup.whose {
                    let channels = session.store.me?.channels ?? []
                    Button { choosing = .channel } label: {
                        TouchCardRow(ConnectorWords.channel, value: id.flatMap { id in channels.first { $0.id == id }.map { FoundationWords.channel($0.name) } } ?? ConnectorWords.pickChannel, opens: true)
                    }
                    .buttonStyle(.row(.card))
                    .disabled(signIn.stage.busy)
                    .accessibilityIdentifier("connector-add-channel")
                }
            }
            .onPage(top: Look.Space.xl)
        }
        if let notSetUp = setup.notSetUpSaid {
            TouchCardGroup(ruleInset: TouchCard.lead) { notSetUpContent(notSetUp, setup: setup) }
                .onPage(top: Look.Space.xl)
                .accessibilityIdentifier("connector-add-not-set-up")
        } else {
            PagePrimary(
                words: ConnectorWords.signIn(to: setup.plugin.name), busy: signIn.stage.busy, busyWords: ConnectorWords.signingIn, enabled: setup.starts, id: "connector-add-sign-in",
                action: begin
            )
            .onPage(top: Look.Space.xl)
            if case let .refused(words) = signIn.stage { PageNote(words: words, error: true).accessibilityIdentifier("connector-add-refused") }
            PageNote(words: ConnectorWords.keptOnServerSignIn)
        }
    }

    /// That the provider's OAuth app is not set up, and for an admin its page.
    private func notSetUpContent(_ notSetUp: String, setup: ConnectorSignInSetup) -> some View {
        VStack(alignment: .leading, spacing: Look.Space.m) {
            Text(notSetUp).sailText(.body).foregroundStyle(Color(look.text)).fixedSize(horizontal: false, vertical: true)
            if setup.setsUp, case let .known(provider) = setup.plugin.provider {
                RowButton(ConnectorWords.setUp) { shell?.push(.configure(.oauthApp(provider.rawValue))) }
                    .accessibilityIdentifier("connector-add-set-up")
            }
        }
        .padding(TouchCard.lead)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func begin() {
        guard let setup, let start = setup.start else { return }
        Task { await signIn.begin(start, personal: setup.whose.personal) }
    }

    @ViewBuilder private func sheet(_ choosing: ConnectorEditScreen.Choosing) -> some View {
        switch choosing {
        case .whose:
            ChoiceSheet(title: ConnectorWords.whose, options: (setup?.offered ?? []).map { .init(choice: $0.kind, title: $0.said) }, chosen: setup?.whose.kind, id: "connector-whose") {
                picked in setup?.whose = picked
            }
        case .channel:
            let channels = session.store.me?.channels ?? []
            ChoiceSheet(title: ConnectorWords.pickChannel, options: channels.map { .init(choice: $0.id, title: FoundationWords.channel($0.name)) }, chosen: ConnectorEditScreen.channel(setup?.whose), id: "connector-channel") {
                picked in setup?.whose = .channel(picked)
            }
        }
    }
}
