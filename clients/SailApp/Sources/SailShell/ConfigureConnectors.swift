import Foundation
import Observation
import SailAPI
import SailPanels
import SailSession

/// Configure ▸ Connectors' writes, the phone's shared models over the Mac's store: whether the person is offered to add one
/// (``ConnectorWhose``), what can be added (``ConnectorCatalogModel``, read each time its page shows and kept meanwhile), a new OAuth
/// connector before its sign-in (``ConnectorSignInSetup``), one connector's page (``ConnectorPageModel``) with its test, its tools'
/// picks, Delete, asked first on a sheet whose purpose is to destroy, and Sign in again (``ConnectorSignIn``), and the forms
/// (``ConnectorFormModel``, ``OAuthAppFormModel``). The connectors themselves are the store's, held by Configure while Connectors
/// shows; what the store tells draws the page again. Every write is answered only to the person and the page that asked it
/// (``ConfigureHold``): another person signed in, or another page shown, hears nothing of it.
@Observable
@MainActor
package final class ConfigureConnectors {
    /// Where the catalog's read stands.
    package enum Catalog: Equatable {
        case reading
        case failed(String, mayTryAgain: Bool)
        case read(PluginCatalog)

        var held: PluginCatalog? {
            if case let .read(catalog) = self { catalog } else { nil }
        }
    }

    /// The connector whose page shows, drawn from the store; nil while none does.
    package private(set) var connector: ConnectorPageModel?
    /// The person may add a connector somewhere: the list offers it.
    package private(set) var adds = false
    package private(set) var catalog = Catalog.reading
    /// What the catalog offers the person, as its page lists it; nil until it is read.
    package private(set) var offers: ConnectorCatalogModel?
    /// A new OAuth connector before its sign-in, while its page shows.
    package var setup: ConnectorSignInSetup?
    /// The plugin a new connector's page is of is not in the catalog read.
    package private(set) var notOffered = false
    /// A write of the connector whose page shows is under way: nothing else of it may be asked.
    package private(set) var writing = false
    package private(set) var deleting = false
    /// Why the last delete of the connector whose page shows did not take, in the server's words.
    package private(set) var refusal: String?
    package let form: ConnectorFormModel
    package let app: OAuthAppFormModel
    /// Delete on the connector's page.
    package let remove: ConfigureDestroy
    /// The sign-in of the store's person, made as one is first asked.
    package private(set) var signIn: ConnectorSignIn?
    /// The page the sign-in was started on: its stages are said there alone.
    package private(set) var signInAt: ConfigureOpened?
    /// What is opened over Connectors; nil while its list shows, or another page of Configure does.
    package private(set) var shown: ConfigureOpened?

    /// The last test, pick and sign-in asked and the catalog's read under way, what a test awaits.
    @ObservationIgnored package private(set) var testing: Task<Void, Never>?
    @ObservationIgnored package private(set) var picking: Task<Void, Never>?
    @ObservationIgnored package private(set) var signingIn: Task<Void, Never>?
    @ObservationIgnored package private(set) var readingCatalog: Task<Void, Never>?

    /// The store of the person signed in; nil, no one is. Another store forgets what the last one's pages held, and its sign-in.
    @ObservationIgnored var store: SessionStore? {
        didSet {
            guard store !== oldValue else { return }
            signIn?.cancel()
            signIn = nil
            signInAt = nil
            catalog = .reading
            offers = nil
            setup = nil
            home = nil
            (readingCatalog, catalogStale) = (nil, false)
            person.letGo()
            remove.forget()
            leftPage()
            form.use(store)
            app.use(store)
            redraw()
        }
    }

    /// What the person may do, as their sign-in says it, read each time the page draws.
    @ObservationIgnored package var standing: @MainActor () -> AgentsStanding = { AgentsStanding(nil) } {
        didSet {
            form.standing = standing
            app.standing = standing
        }
    }

    /// The person's channels, which a channel's connector is named by and chosen among.
    @ObservationIgnored package var channels: @MainActor () -> [Channel] = { [] }
    /// The channel the catalog was opened to add a connector to, chosen in what it opens until the person goes elsewhere.
    @ObservationIgnored private var home: String?
    /// The time a sign-in's state is judged ended by.
    @ObservationIgnored package var now: @MainActor () -> Date = { Date() }
    /// What shows a provider's sign-in page; none, no sign-in is offered.
    @ObservationIgnored package var presenter: (any WebSignInPresenter)?
    /// What shows `from` over Connectors shows `to` in its place (nil, the list), where `from` still shows: a connector made or
    /// signed in to shows its page, one edited its page, one deleted the list, an OAuth app set the page it was set up from.
    @ObservationIgnored var goes: @MainActor (_ from: ConfigureOpened, _ to: ConfigureOpened?) -> Void = { _, _ in } {
        didSet {
            form.goes = goes
            app.goes = goes
        }
    }

    @ObservationIgnored private var test = ConnectorTestState.idle
    @ObservationIgnored private var policyWrite: ToolPolicyWrite?
    /// The page as it was drawn when a tool's menu opened: what someone else changed since is judged against it.
    @ObservationIgnored private var pickedFrom: ConnectorPageModel?
    /// The catalog was asked for while its read was under way, which may have been answered before what asked: read again once
    /// it answers.
    @ObservationIgnored private var catalogStale = false
    /// What the person signed in holds, and what the page shown does: an answer for another person, or for a page left, is no one's.
    @ObservationIgnored private let person = ConfigureHold()
    @ObservationIgnored private let place = ConfigureHold()
    @ObservationIgnored private let asks: ConfigureAsker

    package init(asks: ConfigureAsker = ConfigureAsker()) {
        self.asks = asks
        form = ConnectorFormModel(asks: asks)
        app = OAuthAppFormModel(asks: asks)
        remove = ConfigureDestroy(asks)
    }

    /// Connectors shows `opened` over its list, or its list (nil): what the page left held of its own is let go, a sign-in still
    /// starting on it is put away, and what the page shown needs is read or made ready. What was said of a sign-in that ended is
    /// let go as its own page is left, never before that page showed it: one refused while the person was in the browser is there
    /// to read when they come back. A new connector's setup is kept for its plugin until another plugin's page shows.
    func show(_ opened: ConfigureOpened?) {
        if opened != shown {
            let own = shown == signInAt
            if own { signIn?.pageWentAway() }
            if let signIn, !signIn.stage.busy, own || !Self.refused(signIn.stage) {
                signIn.letGo()
                signInAt = nil
            }
            leftPage()
        }
        shown = opened
        switch opened {
        case let .adding(id)?:
            if setup?.plugin.id != id { setup = nil }
            arrange()
            readCatalog()
        case .new?:
            readCatalog()
        case let .edit(id)?: form.begin(editing: id)
        case let .setup(provider)?: app.begin(provider)
        case .row?, nil: break
        }
        switch opened {
        case .new?, .adding?, .setup?: break
        case .row?, .edit?, nil: home = nil
        }
        redraw()
    }

    /// The catalog shown adds a connector to `channel`: what it opens starts as that channel's, where one may be a channel's.
    func begin(in channel: String) {
        guard shown == .new else { return }
        (home, setup) = (channel, nil)
    }

    /// Whose a new connector starts as, among what is `offered`, where the catalog was opened for a channel.
    private func starts(_ offered: [ConnectorWhose]) -> ConnectorWhose? {
        home.flatMap { offered.contains(.channel(nil)) ? .channel($0) : nil }
    }

    private static func refused(_ stage: ConnectorSignIn.Stage) -> Bool {
        if case .refused = stage { true } else { false }
    }

    /// What one page held of its own: its test, its pick, why its delete was refused, and every answer still on its way to it.
    private func leftPage() {
        place.letGo()
        test = .idle
        policyWrite = nil
        pickedFrom = nil
        remove.pageLeft(pageID)
        notOffered = false
    }

    /// What the store told while Connectors shows: its page drawn again where the connectors or the person changed.
    func told(_ changed: SessionStore.Changed) {
        guard !changed.isDisjoint(with: [.connectors, .me]) else { return }
        redraw()
    }

    /// The connector's page, what is offered and the form's connector drawn again from the store; each kept where nothing it shows
    /// changed.
    package func redraw() {
        let standing = standing()
        let offered = !ConnectorWhose.offered(standing: standing).isEmpty
        if offered != adds { adds = offered }
        let id = pageID
        let drawn = id.flatMap { id in
            store.map { store in
                ConnectorPageModel(
                    id, read: store.foundations.connectors, personal: store.foundations.personalConnectors, standing: standing, channelNames: channelNames,
                    policyWrite: policyWrite, test: test
                )
            }
        }
        if drawn != connector { connector = drawn }
        let busy = id.map { store?.writing(connector: $0) ?? false } ?? false
        if busy != writing { writing = busy }
        let beingDeleted = id != nil && id == remove.underWay
        if beingDeleted != deleting { deleting = beingDeleted }
        let refused = id.flatMap(remove.refusal(of:))
        if refused != refusal { refusal = refused }
        let listed = catalog.held.map { ConnectorCatalogModel($0, standing: standing) }
        if listed != offers { offers = listed }
        form.arrive()
    }

    /// The connector whose page shows, by its id.
    private var pageID: String? {
        if case let .row(id)? = shown { id } else { nil }
    }

    private var channelNames: [String: String] {
        Dictionary(channels().map { (channel: Channel) in (channel.id, channel.name) }, uniquingKeysWith: { first, _ in first })
    }

    /// Connector `id` as the store holds it now.
    private func held(_ id: String) -> Connector? {
        guard let foundations = store?.foundations else { return nil }
        return foundations.connectors?.value?.first { $0.id == id } ?? foundations.personalConnectors?.value?.first { $0.id == id }
    }

    /// What `open` over Connectors is called: a connector's name, the catalog, a plugin's name, a form by what it does.
    func title(of open: ConfigureOpened) -> String? {
        switch open {
        case let .row(id): held(id)?.name
        case .new: ConnectorWords.addConnector
        case let .adding(plugin): catalog.held?.plugins.first { $0.id == plugin }?.name ?? ConnectorWords.newConnector
        case let .edit(id): held(id).map { ConnectorWords.editing($0.name) } ?? ConnectorWords.edit
        case let .setup(provider): ConnectorWords.oauthApp(of: FoundationWords.provider(.known(provider)))
        }
    }

    /// The form `opened` over Connectors is, where it is one: a connector's while it holds that place, an OAuth app's.
    func form(_ opened: ConfigureOpened) -> (any ConfigureForm)? {
        switch opened {
        case .edit, .adding: form.place == opened ? form : nil
        case .setup: app
        case .row, .new: nil
        }
    }

    /// The catalog read again, once at a time, what was read kept meanwhile and where the read fails; asked for while a read is
    /// under way, it is read once more when that one answers. Its answer is the person's who asked.
    package func readCatalog() {
        guard let store else { return }
        guard readingCatalog == nil else { return catalogStale = true }
        if catalog.held == nil { catalog = .reading }
        let mine = person.mine()
        readingCatalog = Task { [weak self] in
            let answer = await store.readCatalog()
            guard let self, mine() else { return }
            readingCatalog = nil
            switch answer {
            case let .success(read)?: catalog = .read(read)
            case let .failure(error)?: if catalog.held == nil { catalog = .failed(ConnectorWords.refusal(error), mayTryAgain: error.mayTryAgain) }
            case nil: break
            }
            arrange()
            redraw()
            if catalogStale {
                catalogStale = false
                readCatalog()
            }
        }
    }

    /// The page of a new connector made ready from the catalog read: an OAuth plugin's setup, whose kept where the person chose it and
    /// may still, a channel they are no longer in let go; any other plugin's form; and that the catalog does not list it, where it does not.
    private func arrange() {
        guard case let .adding(id)? = shown, let catalog = catalog.held else { return }
        guard let plugin = catalog.plugins.first(where: { $0.id == id }), case let .known(provider) = plugin.provider else { return notOffered = true }
        notOffered = false
        guard plugin.oauth else { return form.begin(.adding(id), provider: provider, preset: plugin, starts: starts) }
        var fresh = ConnectorSignInSetup(plugin, in: catalog, standing: standing())
        if let whose = starts(fresh.offered) { fresh.whose = whose }
        if let chosen = setup?.whose, setup?.plugin.id == id, fresh.offered.contains(chosen.kind) {
            if case let .channel(named?) = chosen, !channels().contains(where: { $0.id == named }) { fresh.whose = .channel(nil) } else { fresh.whose = chosen }
        }
        if fresh != setup { setup = fresh }
    }

    /// Test the connection on the connector's page: one at a time, its answer said in place on the page that asked it.
    package func runTest() {
        guard let page = connector, page.manages, let connector = page.connector, let store, test != .testing, !store.writing(connector: connector.id) else { return }
        let id = connector.id
        test = .testing
        let mine = place.mine()
        testing = Task { [weak self] in
            let answer = await store.testConnector(id, personal: connector.personal)
            guard let self, mine(), test == .testing else { return }
            test = answer.map(ConnectorTestState.landed) ?? .idle
            redraw()
        }
        redraw()
    }

    /// Delete on the connector's page: asked first, saying what is lost (``ConfigureDestroy``). Deleted, its list shows; refused,
    /// the server's words stand on the page until the next ask.
    package func askDelete() {
        guard let page = connector, page.manages, let connector = page.connector, let store, !store.writing(connector: connector.id) else { return }
        let id = connector.id
        let ask = ConfigureAsk(title: ConnectorWords.deleteAsk, body: ConnectorWords.deleteSaid, confirm: ConnectorWords.delete, weight: .destroys)
        remove.ask(
            ask, of: id, send: { await store.deleteConnector(id, personal: connector.personal) }, gone: { [weak self] in self?.goes(.row(id), nil) },
            redraw: { [weak self] in self?.redraw() }
        )
    }

    /// A tool's menu opened: its pick is judged against the page as it is drawn now.
    package func picks() {
        pickedFrom = connector
    }

    /// A pick of `policy` for `tool`, one at a time: sent at once, or, where someone else changed that tool since its menu opened,
    /// once the person says to replace their change.
    package func pick(_ tool: String, to policy: ToolPolicy) {
        guard let page = pickedFrom ?? connector, let id = page.connector?.id, shown == .row(id), let store else { return }
        pickedFrom = nil
        guard policyWrite == nil || policyWrite?.refusal != nil else { return }
        let mine = place.mine()
        switch page.pick(tool, to: policy, writing: store.writing(connector: id), fresh: held(id)) {
        case let .send(change)?: send(tool, policy, change, to: id)
        case let .asks(who, change)?:
            let ask = ConfigureAsk(title: ConnectorWords.replaceAsk, body: who + " " + ConnectorWords.replaceSaid, confirm: ConnectorWords.replace, weight: .discards)
            asks(ask) { [weak self] confirmed in
                guard confirmed, let self, mine() else { return }
                send(tool, policy, change, to: id)
            }
        case nil: break
        }
    }

    private func send(_ tool: String, _ policy: ToolPolicy, _ change: ConnectorChange, to id: String) {
        guard let store, let connector = held(id) else { return }
        let write = ToolPolicyWrite(tool: tool, policy: policy)
        policyWrite = write
        let mine = place.mine()
        picking = Task { [weak self] in
            let answer = await store.changeConnector(id, change, personal: connector.personal)
            guard let self, mine(), policyWrite == write else { return }
            if case let .failure(error)? = answer { policyWrite?.refusal = ConnectorWords.refusal(error) } else { policyWrite = nil }
            redraw()
        }
        redraw()
    }

    /// Where the sign-in stands on the page shown: idle on every page but the one it was started on.
    package var stage: ConnectorSignIn.Stage {
        signInAt != nil && signInAt == shown ? signIn?.stage ?? .idle : .idle
    }

    /// A sign-in started on another page is under way: none may start here until it ends.
    package var signsInElsewhere: Bool {
        signIn?.stage.busy == true && signInAt != shown
    }

    /// Sign in again on the connector's page, where its sign-in lapsed and the person manages it.
    package func signInAgain() {
        guard let page = connector, page.signsInAgain, let connector = page.connector, case let .known(provider) = connector.provider else { return }
        begin(.again(connector.id, provider: provider), personal: connector.personal)
    }

    /// Sign in on a new OAuth connector's page, as its setup says it may start.
    package func signInNew() {
        guard let setup, let start = setup.start else { return }
        begin(start, personal: setup.whose.personal)
    }

    /// The sign-in under way put away by the person: its page closes, and nothing is said of it.
    package func cancelSignIn() {
        signIn?.cancel()
    }

    /// Starts `start` on the page shown, unless one is under way anywhere. Done, a new connector's page shows where the page that
    /// started it still does; a connector signed in to again says so itself, as the store holds it.
    private func begin(_ start: OAuthStart, personal: Bool) {
        guard let at = shown, let store, let presenter, signIn?.stage.busy != true else { return }
        let signIn = signIn ?? ConnectorSignIn(door: .store(store), presenter: presenter, now: now)
        self.signIn = signIn
        signIn.letGo()
        signInAt = at
        let mine = person.mine()
        signingIn = Task { [weak self] in
            await signIn.begin(start, personal: personal)
            guard let self, mine() else { return }
            if case let .done(made) = signIn.stage {
                signIn.letGo()
                signInAt = nil
                if case let .adding(id) = at {
                    if setup?.plugin.id == id { setup = nil }
                    goes(at, .row(made.id))
                }
            }
            redraw()
        }
    }

    /// Set it up, on a new OAuth connector's page: its provider's OAuth app's page, which comes back here once set.
    package func setsUp() -> ConfigureOpened? {
        guard let setup, setup.setsUp, case let .known(provider) = setup.plugin.provider else { return nil }
        app.from = shown
        return .setup(provider)
    }
}

extension ConfigureModel {
    /// What shows `from` over `page`'s list shows `to` in its place (nil, its list), where `from` still shows: a form that did what
    /// it was for is let go with nothing asked; a page that is no form opens what follows it.
    func moves(on page: ConfigurePage, from: ConfigureOpened, to: ConfigureOpened?) {
        guard chosen == page, opened == from else { return }
        if formShown != nil {
            finish(showing: to)
        } else if let to {
            open(to)
        } else {
            backToList()
        }
    }
}
