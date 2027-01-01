import Foundation
import Observation
import SailAPI
import SailControls
import SailDesign
import SailLook
import SailPanels
import SailSession

/// A page of Configure (GREENFIELD-UNIFICATION section 2): the company, its agents, its skills, its connectors, each channel's
/// Environment and the compute its sandboxes run on, in the phone's order and by the kit's words, so the two apps say the same; then
/// what is the person's own, their Account.
package enum ConfigurePage: String, CaseIterable, Sendable {
    case company, agents, skills, connectors, templates, environments, compute
    case account

    /// It is the person's own, listed under You, apart from the company's.
    package var yours: Bool {
        self == .account
    }

    /// Its row's icon in the sidebar.
    package var icon: KitIcon {
        switch self {
        case .company: .symbol(.company)
        case .agents: .symbol(.agent)
        case .skills: .symbol(.skill)
        case .connectors: .symbol(.connector)
        case .templates: .symbol(.slides)
        case .environments: .symbol(.environment)
        case .compute: .symbol(.computer)
        case .account: .symbol(.person)
        }
    }

    /// Its name, its row's in the sidebar and its page's title.
    package var title: String {
        switch self {
        case .company: FoundationWords.company
        case .agents: FoundationWords.agents
        case .skills: FoundationWords.skills
        case .connectors: FoundationWords.connectors
        case .templates: NamedTemplateWords.templates
        case .environments: FoundationWords.environments
        case .compute: FoundationWords.compute
        case .account: AccountWords.account
        }
    }

    /// The kit's page of the company's foundations it draws (``FoundationPage``); nil for one that lists none.
    package var foundation: ConfigurePanelModel.Page? {
        switch self {
        case .skills: .skills
        case .connectors: .connectors
        case .compute: .compute
        case .company, .agents, .templates, .environments, .account: nil
        }
    }

    /// What of it opens as a page over its list: a row's page and the forms that make and edit one, on Agents and Skills; a
    /// machine's page and the form that enrolls one, on Compute; everything of Connectors (a connector's page, the catalog, a new
    /// one's page, an edit, a provider's OAuth app).
    package func opens(_ opened: ConfigureOpened) -> Bool {
        switch (self, opened) {
        case (.agents, .row), (.skills, .row), (.compute, .row), (.compute, .new): true
        case (.agents, .new), (.agents, .edit): true
        case (.skills, .new), (.skills, .edit): true
        case (.connectors, _): true
        case (.templates, .row), (.templates, .new), (.templates, .edit): true
        default: false
        }
    }
}

/// What is opened over a Configure page's list, as a page of its own with its list as its crumb: a row's page, the form that makes a
/// new thing of the page's kind, or the form that edits a row.
package enum ConfigureOpened: Hashable, Sendable {
    case row(String)
    case new
    case edit(String)
    /// The form that makes a new thing of what a catalog names (a connector of a plugin), by that name's id.
    case adding(String)
    /// What is set up once for every connector of a provider: its OAuth app.
    case setup(Connector.Provider)

    /// The row it is about, by its id; none for a new thing.
    package var id: String? {
        switch self {
        case let .row(id), let .edit(id): id
        case .new, .adding, .setup: nil
        }
    }
}

/// A question Configure asks on a sheet before something that costs, holds, discards or destroys: its title, what it means, its
/// confirm's words and Cancel's, and whether its purpose is to destroy (then its confirm is the destructive primary and Cancel takes
/// Return) or its confirm discards what was typed (a destructive that is never filled).
package struct ConfigureAsk: Equatable, Sendable {
    package enum Weight: Equatable, Sendable {
        case plain, discards, destroys
    }

    package let title: String
    package let body: String
    package let confirm: String
    package let cancel: String
    package let weight: Weight

    package init(title: String, body: String, confirm: String, cancel: String = FormWords.cancel, weight: Weight = .plain) {
        self.title = title
        self.body = body
        self.confirm = confirm
        self.cancel = cancel
        self.weight = weight
    }

    /// Leaving a form, or a page that shows something once, with `leaving` to lose.
    package init(_ leaving: FormLeaving) {
        self.init(title: leaving.title, body: leaving.said, confirm: leaving.leave, cancel: leaving.stay, weight: .discards)
    }
}

/// A form of Configure as its page's keys and the guard on leaving it see it, whatever it makes or edits: an agent's, a skill's, a
/// connector's, an enrolment's. ``ConfigurePages/form`` names the one shown.
@MainActor
package protocol ConfigureForm: AnyObject {
    /// Its write is under way: it is not left until the server answers, since only its page says what comes back.
    var busy: Bool { get }
    /// What leaving it now would lose, asked first (``ConfigureModel``); nil where it holds nothing to lose.
    var leaving: FormLeaving? { get }
    /// Its one primary pressed: its head's button, the registry's keys for it (``KeyAction/submitForm``, ``KeyAction/save``), Return
    /// in a one-line field. It does nothing where the form may not be sent.
    func submit()
    /// It was left: what it held is let go, so it opens empty next time.
    func discard()
    /// Where back from it is, for Escape, its Cancel and its crumb alike: the page of the row it edits; nil for a new thing's
    /// form, whose list it is.
    var back: ConfigureOpened? { get }
}

extension ConfigureForm {
    package var back: ConfigureOpened? {
        nil
    }
}

/// Where Settings stands (``SettingsModel``), the one place Configure's is kept: its pages, the one chosen, which shows in the main surface and is kept on
/// this Mac, so Settings opens on the page last chosen, and what is opened over its list (``ConfigureOpened``: a row's page, a form)
/// until the person goes back to the list. ↑ and ↓ walk the pages, each chosen as the keys reach it; opening Settings gives its list
/// the keys (``takeKeys()``), and Escape there gives them to the page (``pageKeysAsked``). A form that holds something to lose is left
/// only once the person says so (``asks``, the one asker every model of Configure is made with): every way of showing anything else of Configure goes through that one question, and one
/// kept leaves everything where it was. Leaving Configure itself (its window closed, the person signing out, the app quitting) asks the same
/// question (``leave(then:otherwise:)``).
@Observable
@MainActor
package final class ConfigureModel {
    /// The pages listed, in the sidebar's order.
    package let pages = ConfigurePage.allCases
    /// Each page by its title, which typing chooses by.
    package var titles: [String: String] {
        Dictionary(uniqueKeysWithValues: pages.map { ($0.rawValue, $0.title) })
    }

    /// Escape in the list: the keys given to the page shown.
    @ObservationIgnored var onLeave: @MainActor () -> Void = {}
    /// The page chosen, which the main surface shows.
    package private(set) var chosen: ConfigurePage
    /// What is opened over the list of the page chosen; nil while the list shows.
    package private(set) var opened: ConfigureOpened?
    /// How many times the list was given the keys: each time its list takes them.
    package private(set) var keysAsked = 0
    /// How many times the page shown was given the keys: each time its list or its page takes them.
    package private(set) var pageKeysAsked = 0

    /// A page chosen by the person, in the sidebar, or something of it opened or gone back from.
    @ObservationIgnored var onChoose: @MainActor (ConfigurePage) -> Void = { _ in }
    /// The form `opened` over `page`'s list is, where it is one (``ConfigurePages/form(of:_:)``).
    @ObservationIgnored package var form: @MainActor (ConfigurePage, ConfigureOpened) -> (any ConfigureForm)? = { _, _ in nil }
    @ObservationIgnored package let asks: ConfigureAsker
    @ObservationIgnored private let defaults: UserDefaults

    /// The defaults key the page chosen last is kept under.
    package static let pageKey = "sail.configure.page"

    package init(defaults: UserDefaults, asks: ConfigureAsker = ConfigureAsker()) {
        self.defaults = defaults
        self.asks = asks
        chosen = defaults.string(forKey: Self.pageKey).flatMap(ConfigurePage.init(rawValue:)) ?? .company
    }

    /// A row clicked, or reached by ↑ and ↓: its page shown, its list, and kept.
    package func choose(_ page: ConfigurePage) {
        leaving(for: page, nil) { [self] _ in
            place(page, nil)
            onChoose(page)
        }
    }

    /// Page `page` the one chosen, and kept on this Mac, with `open` opened over its list where it opens such a thing: what Back,
    /// Forward and the jump field show it by, who then hold what it shows themselves; shown only once a form's question was
    /// answered, it is told as a choice is. A form kept by its question shows nothing new, and tells `kept`.
    package func show(_ page: ConfigurePage, open: ConfigureOpened? = nil, otherwise kept: @escaping @MainActor () -> Void = {}) {
        let open = open.flatMap { page.opens($0) ? $0 : nil }
        leaving(for: page, open, { [self] asked in
            place(page, open)
            guard asked else { return }
            onChoose(page)
            pageKeysAsked += 1
        }, otherwise: kept)
    }

    /// Something of the page chosen opened over its list (Return or a click on a row, a list's add button, a page's Edit).
    package func open(_ opened: ConfigureOpened) {
        guard chosen.opens(opened), opened != self.opened else { return }
        leaving(for: chosen, opened) { [self] _ in
            place(chosen, opened)
            onChoose(chosen)
        }
    }

    /// Another person signed in, or another company: what is opened is closed with nothing asked, so nothing of the last one's opens
    /// again; its page shows its list.
    package func closeOpened() {
        opened = nil
    }

    /// Back from what is opened over the list, by Escape, a form's Cancel and its crumb alike: to where the form shown says back
    /// is (the page of the row it edits), else to the list; false where the list shows already.
    @discardableResult
    package func back() -> Bool {
        guard opened != nil else { return false }
        guard let back = formShown?.back, chosen.opens(back) else { return backToList() }
        open(back)
        return true
    }

    /// Back to the page's list from what is opened over it (the page's crumb, a row's page left, a form sent), once a form with
    /// something to lose may be left; false where its list shows already.
    @discardableResult
    package func backToList() -> Bool {
        guard opened != nil else { return false }
        leaving(for: chosen, nil) { [self] _ in
            place(chosen, nil)
            onChoose(chosen)
            pageKeysAsked += 1
        }
        return true
    }

    /// `go`, which shows `page` with `open` over its list, at once where that is what shows or no form with something to lose does;
    /// else once the person says to leave the form (`go` is told it was asked), which is then let go. Kept, not asked (a sheet is
    /// up), or its write under way, `kept` is told and nothing moves.
    private func leaving(
        for page: ConfigurePage, _ open: ConfigureOpened?, _ go: @escaping @MainActor (_ asked: Bool) -> Void, otherwise kept: @escaping @MainActor () -> Void = {}
    ) {
        guard page != chosen || open != opened, let opened, let form = form(chosen, opened) else { return go(false) }
        guard !form.busy else { return kept() }
        guard let leaving = form.leaving else {
            form.discard()
            return go(false)
        }
        let asked = asks(ConfigureAsk(leaving)) { confirmed in
            guard confirmed else { return kept() }
            form.discard()
            go(true)
        }
        if !asked { kept() }
    }

    /// `go`, which leaves Configure itself: at once where nothing typed or shown once would be lost, else once the person says so, by
    /// the question leaving the form for another page asks. The form is let go first, and where back from it is shows in its place,
    /// so it opens empty next time. Kept, or not asked (a sheet is up), `kept` is told and the form stands. Its write under way is no
    /// reason to keep the person: what they typed is on its way, and is asked about as before it was sent.
    package func leave(then go: @escaping @MainActor () -> Void, otherwise kept: @escaping @MainActor () -> Void = {}) {
        guard let form = formShown else { return go() }
        let letGo = { [self] in
            guard formShown === form else { return go() }
            let back = form.back
            form.discard()
            place(chosen, back.flatMap { chosen.opens($0) ? $0 : nil })
            onChoose(chosen)
            go()
        }
        guard let leaving = form.leaving else { return letGo() }
        let asked = asks(ConfigureAsk(leaving)) { confirmed in
            if confirmed { letGo() } else { kept() }
        }
        if !asked { kept() }
    }

    private func place(_ page: ConfigurePage, _ open: ConfigureOpened?) {
        if page != chosen {
            chosen = page
            defaults.set(page.rawValue, forKey: Self.pageKey)
        }
        if open != opened { opened = open }
    }

    /// The form shown did what it was for (it was saved, or its page's Done was pressed): it is let go with nothing asked, and its
    /// list shows, or `next` over it (the page of the row it made or edited).
    package func finish(showing next: ConfigureOpened? = nil) {
        guard let form = formShown else { return }
        form.discard()
        if let next, chosen.opens(next) { open(next) } else { backToList() }
    }

    /// The form that shows over the list now; nil while a list or a row's page does.
    package var formShown: (any ConfigureForm)? {
        opened.flatMap { form(chosen, $0) }
    }

    /// Configure entered by the person: its list takes the keys.
    package func takeKeys() {
        keysAsked += 1
    }

    /// Escape in the sidebar's list: the page shown takes the keys.
    package func givePageKeys() {
        pageKeysAsked += 1
    }
}

/// The company's people, read for Configure ▸ Company (`GET /v1/people`): read each time its page shows, and again while it shows when
/// the stream tells them changed (``changed()``); what it held kept while it is read again, and a later read's failure said over it.
/// The phone lists no company people, so the store holds none: this page alone reads them.
@Observable
@MainActor
package final class ConfigureRead<Body: Decodable & Equatable & Sendable> {
    package enum Shows: Equatable {
        case reading
        case read(Body, failed: SailError?)
        case failed(SailError)
    }

    package private(set) var shows = Shows.reading
    /// The read under way, what a test awaits.
    @ObservationIgnored package private(set) var reading: Task<Void, Never>?
    /// The API as the person signed in; nil, no one is.
    @ObservationIgnored var reach: @MainActor () -> SailClient? = { nil }
    @ObservationIgnored private let endpoint: Endpoint<Body>
    /// The list changed while a read was under way, which the server may have answered before the change: read again once it
    /// answers.
    @ObservationIgnored private var stale = false

    package init(_ endpoint: Endpoint<Body>) {
        self.endpoint = endpoint
    }

    /// The list read again, once at a time.
    package func read() {
        guard reading == nil else { return }
        guard let client = reach() else { return answered(.failure(.signIn(.signedOut))) }
        reading = Task { [weak self, endpoint] in
            let answer: Result<Body, SailError>
            do throws(SailError) {
                answer = .success(try await client.send(endpoint))
            } catch {
                answer = .failure(error)
            }
            guard let self, !Task.isCancelled else { return }
            reading = nil
            answered(answer)
            if stale {
                stale = false
                read()
            }
        }
    }

    /// What the list holds changed on the server: read again, after the read under way where one is.
    package func changed() {
        guard reading == nil else { return stale = true }
        read()
    }

    /// Another person signed in, or none: nothing held of the last one's.
    func forget() {
        reading?.cancel()
        reading = nil
        stale = false
        shows = .reading
    }

    private func answered(_ answer: Result<Body, SailError>) {
        switch (answer, shows) {
        case let (.success(body), _): shows = .read(body, failed: nil)
        case let (.failure(error), .read(body, _)): shows = .read(body, failed: error)
        case let (.failure(error), _): shows = .failed(error)
        }
    }
}

/// What Configure's pages show, all of it the store's but the company's people: the page of the company's foundations shown
/// (``FoundationPage``, drawn from ``SessionStore/foundations``, held while it shows), the agents' pages and an agent's form
/// (``ConfigureAgents``), a skill's page, its versions and its form (``SkillPageModel``, ``ConfigureSkills``), a connector's page,
/// the catalog and the connectors' forms (``ConfigureConnectors``), a machine's page and the form that enrolls one
/// (``ConfigureCompute``), and the person's channels, which Environments lists. Every one of them asks the person through the one
/// asker it is made with (``asks``). Each page's hold is taken as it shows and given
/// back as it goes or Configure is left (``show(_:open:)``); what the store tells it draws again, the kinds its page is drawn from
/// alone. Another person signed in forgets everything.
@Observable
@MainActor
package final class ConfigurePages {
    package let company: CompanyPageModel
    package let people = ConfigureRead(Endpoint.people)
    package let agents: ConfigureAgents
    package let compute: ConfigureCompute
    package let skills: ConfigureSkills
    package let connectors: ConfigureConnectors
    package let templates: ConfigureTemplates
    /// How every page and form of Configure asks the person something first.
    @ObservationIgnored package let asks: ConfigureAsker
    /// The person's channels, in their order.
    package private(set) var channels: [Channel] = []
    /// The page of the company's foundations shown, drawn from the store; nil while none shows.
    package private(set) var foundation: FoundationPage?
    /// The skill whose page shows, drawn from the store; nil while none does.
    package private(set) var skill: SkillPageModel?
    /// The page shown and what is opened over its list, as the hold stands; nil while Configure is not shown.
    package private(set) var shown: (page: ConfigurePage, open: ConfigureOpened?)?

    /// A channel's Environment chosen on Environments: shown in its channel.
    @ObservationIgnored var onEnvironment: @MainActor (String) -> Void = { _ in }
    /// The app's bundled mono face, which a skill's Markdown is drawn in; none where the fonts are not read.
    @ObservationIgnored package var labels: LabelFont?
    /// The time a skill's last change, and when a machine was last heard from, are said as of.
    @ObservationIgnored package var now: @MainActor () -> Date = { Date() } {
        didSet {
            compute.now = now
            skills.now = now
            templates.now = now
        }
    }

    /// What the person may do, as their sign-in says it, which the agents' pages and Compute read each time they draw.
    @ObservationIgnored package var standing: @MainActor () -> AgentsStanding = { AgentsStanding(nil) } {
        didSet {
            agents.standing = standing
            compute.standing = standing
            skills.standing = standing
            connectors.standing = standing
            templates.standing = standing
        }
    }
    /// The store's hold of the foundations the page shown lists.
    @ObservationIgnored private var token: Int?
    @ObservationIgnored package private(set) var store: SessionStore?

    package init(company: CompanyPageModel, asks: ConfigureAsker = ConfigureAsker()) {
        self.company = company
        self.asks = asks
        agents = ConfigureAgents(asks: asks)
        compute = ConfigureCompute(asks: asks)
        skills = ConfigureSkills(asks: asks)
        connectors = ConfigureConnectors(asks: asks)
        templates = ConfigureTemplates(asks: asks)
        connectors.channels = { [weak self] in self?.channels ?? [] }
        connectors.now = { [weak self] in self?.now() ?? Date() }
    }

    /// The API as the person signed in, for the people's read.
    @ObservationIgnored package var reach: @MainActor () -> SailClient? = { nil } {
        didSet { people.reach = reach }
    }

    /// The store of the person signed in, or none: every hold of the last one's given back, and every page forgets what it held. What
    /// shows next is shown again by the one who shows Configure (``show(_:open:)``), on the new store.
    package func use(_ store: SessionStore?) {
        show(nil)
        company.forget()
        people.forget()
        self.store = store
        agents.store = store
        compute.store = store
        skills.store = store
        connectors.store = store
        templates.store = store
        told(store?.me)
    }

    /// Page `page` shows, `open` opened over its list; nil, Configure is no longer shown. The holds of what showed and no longer does
    /// are given back before what now shows is held; what shows already holds what it held. Each page is told what shows as it
    /// stands when it is told (``shown``), not what this call was asked: a page told may itself show something else (a form that
    /// finished while it was away sends the window to the row it made), and the pages after it then hear that.
    package func show(_ page: ConfigurePage?, open: ConfigureOpened? = nil) {
        let next = page.map { page in (page: page, open: open.flatMap { page.opens($0) ? $0 : nil }) }
        guard next?.page != shown?.page || next?.open != shown?.open else { return }
        let before = shown
        shown = next
        let kinds = next.flatMap { Self.kinds($0.page) }
        if before.flatMap({ Self.kinds($0.page) }) != kinds {
            store?.hideFoundations(token)
            token = kinds.flatMap { store?.showFoundations($0) }
        }
        if shown?.page == .agents { agents.show(agent: shown?.open?.id) } else { agents.hide() }
        compute.show(opened(on: .compute))
        agents.editing.show(opened(on: .agents))
        skills.show(opened(on: .skills))
        connectors.show(opened(on: .connectors))
        templates.show(shown?.page == .templates, opened: opened(on: .templates))
        if shown?.page == .company, before?.page != .company { people.read() }
        draw()
    }

    /// What is opened over `page`'s list now; nil while its list shows, or another page does.
    private func opened(on page: ConfigurePage) -> ConfigureOpened? {
        shown?.page == page ? shown?.open : nil
    }

    /// The foundations page `page` holds while it shows; nil for one that holds none.
    static func kinds(_ page: ConfigurePage) -> Set<Foundation>? {
        page.foundation?.foundations
    }

    /// What the store told while Configure shows: the page shown drawn again where it is drawn from what changed; the people read
    /// again on Company when they changed, or when the stream came back after a break, which may have missed a change.
    package func told(_ changed: SessionStore.Changed) {
        // Away too: a create or a change on its way is answered whether or not its page shows.
        if !changed.isDisjoint(with: TemplatesListModel.kinds) { templates.heard() }
        guard let shown else { return }
        if shown.page == .company, !changed.isDisjoint(with: [.people, .connection]) { people.changed() }
        if let page = shown.page.foundation, !changed.isDisjoint(with: page.changed.union(.me)) { draw() }
        if shown.page == .agents { agents.told(changed) }
        if shown.page == .skills { skills.told(changed) }
        if shown.page == .connectors { connectors.told(changed) }
    }

    /// The page of the foundations shown, and the skill opened, drawn again from the store; each kept where nothing it shows changed.
    private func draw() {
        let foundations = store?.foundations ?? Foundations()
        let drawn: FoundationPage? = switch shown?.page {
        case .compute?: FoundationPage.compute(foundations.runners, opens: true)
        case .skills?: FoundationPage.skills(foundations.skills, personal: foundations.personalSkills)
        case .connectors?: FoundationPage.connectors(foundations.connectors, personal: foundations.personalConnectors, channelNames: channelNames, opens: true)
        default: nil
        }
        if drawn != foundation { foundation = drawn }
        let opened = shown?.page == .skills ? shown?.open?.id : nil
        let page = opened.map { SkillPageModel($0, read: foundations.skills, personal: foundations.personalSkills, now: now()) }
        if page != skill { skill = page }
        if shown?.page == .compute { compute.redraw() }
    }

    /// The person's sign-in was read again: what each page offers them is drawn again.
    package func standingChanged() {
        if agents.shows { agents.redraw() }
        compute.enrollment.begin()
        compute.redraw()
        skills.standingChanged()
        connectors.redraw()
        templates.heard()
    }

    /// What `page`'s list offers to add, in the kit's words, where the person may add one: its head's one button, which opens the
    /// page's form for a new thing (``ConfigureOpened/new``).
    package func adds(_ page: ConfigurePage) -> String? {
        switch page {
        case .compute: compute.enrolls ? ConnectorWords.enrollMachine : nil
        case .agents: agents.adds
        case .skills: skills.makes ? SkillFormWords.newSkill : nil
        case .connectors: connectors.adds ? ConnectorWords.addConnector : nil
        case .templates: templates.list?.mayCreate == true ? NamedTemplateWords.newTemplate : nil
        case .company, .environments, .account: nil
        }
    }

    /// What makes a new one of `page` shows for `channel`, from its setup: an agent at home there, a connector of its own.
    func begin(_ page: ConfigurePage, in channel: String) {
        switch page {
        case .agents: agents.editing.begin(in: channel)
        case .connectors: connectors.begin(in: channel)
        case .company, .skills, .templates, .environments, .compute, .account: break
        }
    }

    /// The form `opened` over `page`'s list is, where it is one: what Configure's guard on leaving and the form's keys act on.
    package func form(of page: ConfigurePage, _ opened: ConfigureOpened) -> (any ConfigureForm)? {
        switch (page, opened) {
        case (.compute, .new): compute.enrollment
        case (.agents, .new), (.agents, .edit): agents.editing
        case (.skills, .new), (.skills, .edit): skills.editor
        case let (.connectors, opened): connectors.form(opened)
        case (.templates, .new): templates.newForm
        case (.templates, .edit): templates.changeForm
        default: nil
        }
    }

    /// Try again, where a page of the foundations could not be read.
    package func readAgain() {
        store?.readFoundationsAgain()
    }

    /// The person's channels as the store reads them now.
    package func told(_ me: Me?) {
        let channels = me?.channels ?? []
        if channels != self.channels { self.channels = channels }
    }

    /// The person's channels' names, by id.
    package var channelNames: [String: String] {
        Dictionary(channels.map { (channel: Channel) in (channel.id, channel.name) }, uniquingKeysWith: { first, _ in first })
    }

    /// Whether row `id` of `page` is known gone: its list, both of them where the page has the person's own too, is read without it.
    package func gone(_ id: String, from page: ConfigurePage) -> Bool {
        let foundations = store?.foundations
        let lists: [[String]?] = switch page {
        case .agents: [store?.companyAgents?.list?.companyAgents?.map(\.id)]
        case .skills: [foundations?.skills?.value?.map(\.id), foundations?.personalSkills?.value?.map(\.id)]
        case .connectors: [foundations?.connectors?.value?.map(\.id), foundations?.personalConnectors?.value?.map(\.id)]
        case .compute: [foundations?.runners?.value?.map(\.id)]
        case .templates: [store?.namedTemplates.list.value?.map(\.slug)]
        case .company, .environments, .account: [nil]
        }
        return lists.allSatisfy { $0?.contains(id) == false }
    }

    /// What `open` over page `page`'s list is called, where it is held: an agent's name, a skill's, a machine's; a form by what it
    /// does.
    package func title(of page: ConfigurePage, open: ConfigureOpened) -> String? {
        switch (page, open) {
        case let (.agents, .row(id)):
            return store?.companyAgents?.list?.companyAgents?.first { $0.id == id }?.name
        case let (.skills, .row(id)):
            let foundations = store?.foundations
            let skills = (foundations?.skills?.value ?? []) + (foundations?.personalSkills?.value ?? [])
            return skills.first { $0.id == id }?.name
        case let (.compute, .row(id)):
            return store?.foundations.runners?.value?.first { $0.id == id }?.name
        case (.compute, .new):
            return ConnectorWords.enrollMachine
        case (.agents, .new):
            return AgentFormWords.newAgent
        case let (.agents, .edit(id)):
            return (store?.companyAgents?.list?.companyAgents?.first { $0.id == id }?.name).map(AgentFormWords.editing)
        case (.skills, .new):
            return SkillFormWords.newSkill
        case let (.templates, .row(slug)):
            return store?.namedTemplates.template(slug)?.name
        case (.templates, .new):
            return NamedTemplateWords.newTemplate
        case let (.templates, .edit(slug)):
            return title(of: .templates, open: .row(slug)).map { "\(NamedTemplateWords.change) \($0)" }
        case let (.skills, .edit(id)):
            return title(of: .skills, open: .row(id)).map(SkillFormWords.editing)
        case let (.connectors, open):
            return connectors.title(of: open)
        default:
            return nil
        }
    }
}

/// What Configure's pages the kit does not say say, each once: Environments and the company's people, which only the Mac's Configure
/// lists.
package enum ConfigureWords {
    package static let environmentsNote = "Each channel’s sandboxes are set up in its Environment."
    package static let noEnvironments = (title: "No channels yet", words: "Each channel has its own Environment. Create a channel in Home first.")
    package static let people = "People"
    package static let noPeople = (title: "No one here yet", words: "Everyone signed in to this company shows here.")

    /// A role as a person's row says it, whatever the server calls it: one word, capitalised ("admin", "VIEWER": Admin, Viewer).
    package static func role(_ word: String) -> String {
        word.prefix(1).uppercased() + word.dropFirst().lowercased()
    }

    /// The company's people could not be read: "People could not be read".
    package static func cannotRead(_ what: String) -> String {
        "\(what) could not be read"
    }
}
