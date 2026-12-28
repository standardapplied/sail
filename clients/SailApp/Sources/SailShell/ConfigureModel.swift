import Foundation
import Observation
import SailAPI
import SailControls
import SailDesign
import SailLook
import SailPanels
import SailSession

/// A page of Configure (GREENFIELD-UNIFICATION section 2): the company, its agents, its skills, its connectors, each channel's
/// Environment and the compute its sandboxes run on, in the phone's order and by the kit's words, so the two apps say the same.
package enum ConfigurePage: String, CaseIterable, Sendable {
    case company, agents, skills, connectors, environments, compute

    /// Its row's icon in the side panel.
    package var icon: KitIcon {
        switch self {
        case .company: .symbol(.company)
        case .agents: .symbol(.agent)
        case .skills: .symbol(.skill)
        case .connectors: .symbol(.connector)
        case .environments: .symbol(.environment)
        case .compute: .symbol(.computer)
        }
    }

    /// Its name, its row's in the side panel and its page's title.
    package var title: String {
        switch self {
        case .company: FoundationWords.company
        case .agents: FoundationWords.agents
        case .skills: FoundationWords.skills
        case .connectors: FoundationWords.connectors
        case .environments: FoundationWords.environments
        case .compute: FoundationWords.compute
        }
    }

    /// The kit's page of the company's foundations it draws (``FoundationPage``); nil for one that lists none.
    package var foundation: ConfigurePanelModel.Page? {
        switch self {
        case .skills: .skills
        case .connectors: .connectors
        case .compute: .compute
        case .company, .agents, .environments: nil
        }
    }

    /// A row of it opens a page of its own over its list: an agent's, a skill's.
    package var opens: Bool {
        self == .agents || self == .skills
    }
}

/// Configure's side panel (DESIGN-SYSTEM.md section 4): its pages, the one chosen, which shows in the main surface and is kept on
/// this Mac, so Configure opens on the page last chosen, and the row of it opened over its list, an agent's or a skill's page, until
/// the person goes back to the list. ↑ and ↓ walk the pages, each chosen as the keys reach it; entering Configure gives its list the
/// keys (``takeKeys()``), and Escape there gives them to the page (``pageKeysAsked``).
@Observable
@MainActor
package final class ConfigureModel {
    /// The pages listed, in the side panel's order.
    package let pages = ConfigurePage.allCases
    /// Each page by its title, which typing chooses by.
    package var titles: [String: String] {
        Dictionary(uniqueKeysWithValues: pages.map { ($0.rawValue, $0.title) })
    }

    /// Escape in the list: the keys given to the page shown.
    @ObservationIgnored var onLeave: @MainActor () -> Void = {}
    /// The page chosen, which the main surface shows.
    package private(set) var chosen: ConfigurePage
    /// The row of the page chosen opened over its list, by its id: an agent's page, a skill's; nil while the list shows.
    package private(set) var opened: String?
    /// How many times the list was given the keys: each time its list takes them.
    package private(set) var keysAsked = 0
    /// How many times the page shown was given the keys: each time its list or its page takes them.
    package private(set) var pageKeysAsked = 0

    /// A page chosen by the person, in the side panel, or a row of it opened or gone back from.
    @ObservationIgnored var onChoose: @MainActor (ConfigurePage) -> Void = { _ in }
    @ObservationIgnored private let defaults: UserDefaults

    /// The defaults key the page chosen last is kept under.
    package static let pageKey = "sail.configure.page"

    package init(defaults: UserDefaults) {
        self.defaults = defaults
        chosen = defaults.string(forKey: Self.pageKey).flatMap(ConfigurePage.init(rawValue:)) ?? .company
    }

    /// A row clicked, or reached by ↑ and ↓: its page shown, its list, and kept.
    package func choose(_ page: ConfigurePage) {
        show(page)
        onChoose(page)
    }

    /// Page `page` the one chosen, and kept on this Mac, the row `open` of it opened over its list where a row of it opens: what Back,
    /// Forward and the jump field show it by.
    package func show(_ page: ConfigurePage, open: String? = nil) {
        let open = page.opens ? open : nil
        guard page != chosen || open != opened else { return }
        if page != chosen {
            chosen = page
            defaults.set(page.rawValue, forKey: Self.pageKey)
        }
        opened = open
    }

    /// A row of the page chosen opened over its list (Return, a click): its page shown.
    package func open(_ id: String) {
        guard chosen.opens, id != opened else { return }
        opened = id
        onChoose(chosen)
    }

    /// Another person signed in, or another company: the row opened is closed, so nothing of the last one's opens again; its page shows
    /// its list.
    package func closeOpened() {
        opened = nil
    }

    /// Back to the page's list from the row opened over it (Escape, its crumb); false where its list shows already.
    @discardableResult
    package func backToList() -> Bool {
        guard opened != nil else { return false }
        opened = nil
        onChoose(chosen)
        pageKeysAsked += 1
        return true
    }

    /// Configure entered by the person: its list takes the keys.
    package func takeKeys() {
        keysAsked += 1
    }

    /// Escape in the side panel's list: the page shown takes the keys.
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
/// (``FoundationPage``, drawn from ``SessionStore/foundations``, held while it shows), a skill's page (``SkillPageModel``), the agents'
/// pages (``ConfigureAgents``), and the person's channels, which Environments lists. Each page's hold is taken as it shows and given
/// back as it goes or Configure is left (``show(_:open:)``); what the store tells it draws again, the kinds its page is drawn from
/// alone. Another person signed in forgets everything.
@Observable
@MainActor
package final class ConfigurePages {
    package let company: CompanyPageModel
    package let people = ConfigureRead(Endpoint.people)
    package let agents: ConfigureAgents
    /// The person's channels, in their order.
    package private(set) var channels: [Channel] = []
    /// The page of the company's foundations shown, drawn from the store; nil while none shows.
    package private(set) var foundation: FoundationPage?
    /// The skill whose page shows, drawn from the store; nil while none does.
    package private(set) var skill: SkillPageModel?
    /// The page shown and the row of it opened, as the hold stands; nil while Configure is not shown.
    package private(set) var shown: (page: ConfigurePage, open: String?)?

    /// A channel's Environment chosen on Environments: shown in its channel.
    @ObservationIgnored var onEnvironment: @MainActor (String) -> Void = { _ in }
    /// The app's bundled mono face, which a skill's Markdown is drawn in; none where the fonts are not read.
    @ObservationIgnored package var labels: LabelFont?
    /// The time a skill's last change is said as of.
    @ObservationIgnored package var now: @MainActor () -> Date = { Date() }
    /// The store's hold of the foundations the page shown lists.
    @ObservationIgnored private var token: Int?
    @ObservationIgnored package private(set) var store: SessionStore?

    package init(company: CompanyPageModel, agents: ConfigureAgents = ConfigureAgents()) {
        self.company = company
        self.agents = agents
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
        told(store?.me)
    }

    /// Page `page` shows, row `open` of it opened over its list; nil, Configure is no longer shown. The holds of what showed and no
    /// longer does are given back before what now shows is held; what shows already holds what it held.
    package func show(_ page: ConfigurePage?, open: String? = nil) {
        let next = page.map { (page: $0, open: $0.opens ? open : nil) }
        guard next?.page != shown?.page || next?.open != shown?.open else { return }
        let before = shown
        shown = next
        let kinds = next.flatMap { Self.kinds($0.page) }
        if before.flatMap({ Self.kinds($0.page) }) != kinds {
            store?.hideFoundations(token)
            token = kinds.flatMap { store?.showFoundations($0) }
        }
        if next?.page == .agents { agents.show(agent: next?.open) } else { agents.hide() }
        if next?.page == .company, before?.page != .company { people.read() }
        draw()
    }

    /// The foundations page `page` holds while it shows; nil for one that holds none.
    static func kinds(_ page: ConfigurePage) -> Set<Foundation>? {
        page.foundation?.foundations
    }

    /// What the store told while Configure shows: the page shown drawn again where it is drawn from what changed; the people read
    /// again on Company when they changed, or when the stream came back after a break, which may have missed a change.
    package func told(_ changed: SessionStore.Changed) {
        guard let shown else { return }
        if shown.page == .company, !changed.isDisjoint(with: [.people, .connection]) { people.changed() }
        if let page = shown.page.foundation, !changed.isDisjoint(with: page.changed.union(.me)) { draw() }
        if shown.page == .agents { agents.told(changed) }
    }

    /// The page of the foundations shown, and the skill opened, drawn again from the store; each kept where nothing it shows changed.
    private func draw() {
        let foundations = store?.foundations ?? Foundations()
        let drawn: FoundationPage? = switch shown?.page {
        case .compute?: FoundationPage.compute(foundations.runners)
        case .skills?: FoundationPage.skills(foundations.skills, personal: foundations.personalSkills)
        case .connectors?: FoundationPage.connectors(foundations.connectors, personal: foundations.personalConnectors, channelNames: channelNames)
        default: nil
        }
        if drawn != foundation { foundation = drawn }
        let opened = shown?.page == .skills ? shown?.open : nil
        let page = opened.map { SkillPageModel($0, read: foundations.skills, personal: foundations.personalSkills, now: now()) }
        if page != skill { skill = page }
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

    /// What the row `open` of page `page` is called, where it is held: an agent's name, a skill's.
    package func title(of page: ConfigurePage, open: String) -> String? {
        switch page {
        case .agents:
            return store?.companyAgents?.list?.companyAgents?.first { $0.id == open }?.name
        case .skills:
            let foundations = store?.foundations
            let skills = (foundations?.skills?.value ?? []) + (foundations?.personalSkills?.value ?? [])
            return skills.first { $0.id == open }?.name
        case .company, .connectors, .environments, .compute:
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
