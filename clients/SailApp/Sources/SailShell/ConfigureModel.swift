import Foundation
import Observation
import SailAPI
import SailDesign
import SailControls
import SailSession

/// A page of Configure (DESIGN-SYSTEM.md section 4: "Only the pages the server can back are listed"): the company, and each of its
/// foundations the server lists today (WIRE.md 4n, 4o, 4p) or the app holds (a channel's Environment), in the design's order.
package enum ConfigurePage: String, CaseIterable, Sendable {
    case company, agents, routines, skills, integrations, environments, computers

    /// Its row's icon in the side panel.
    package var icon: KitIcon {
        switch self {
        case .company: .symbol(.company)
        case .agents: .symbol(.agent)
        case .routines: .symbol(.routine)
        case .skills: .symbol(.skill)
        case .integrations: .symbol(.integration)
        case .environments: .symbol(.environment)
        case .computers: .symbol(.computer)
        }
    }

    /// Its name, its row's in the side panel and its page's title.
    package var title: String {
        switch self {
        case .company: ConfigureWords.company
        case .agents: ConfigureWords.agents
        case .routines: ConfigureWords.routines
        case .skills: ConfigureWords.skills
        case .integrations: ConfigureWords.integrations
        case .environments: ConfigureWords.environments
        case .computers: ConfigureWords.computers
        }
    }
}

/// Configure's side panel (DESIGN-SYSTEM.md section 4): its pages, the one chosen, which shows in the main surface and is kept on
/// this Mac, so Configure opens on the page last chosen. ↑ and ↓ walk the pages, each chosen as the keys reach it; entering Configure
/// gives its list the keys (``takeKeys()``).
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
    /// How many times the list was given the keys: each time its list takes them.
    package private(set) var keysAsked = 0

    /// A page chosen by the person, in the side panel.
    @ObservationIgnored var onChoose: @MainActor (ConfigurePage) -> Void = { _ in }
    @ObservationIgnored private let defaults: UserDefaults

    /// The defaults key the page chosen last is kept under.
    package static let pageKey = "sail.configure.page"

    package init(defaults: UserDefaults) {
        self.defaults = defaults
        chosen = defaults.string(forKey: Self.pageKey).flatMap(ConfigurePage.init(rawValue:)) ?? .company
    }

    /// A row clicked, or reached by ↑ and ↓: its page shown and kept.
    package func choose(_ page: ConfigurePage) {
        show(page)
        onChoose(page)
    }

    /// Page `page` the one chosen, and kept on this Mac: what Back, Forward and the jump field show it by.
    package func show(_ page: ConfigurePage) {
        guard page != chosen else { return }
        chosen = page
        defaults.set(page.rawValue, forKey: Self.pageKey)
    }

    /// Configure entered by the person: its list takes the keys.
    package func takeKeys() {
        keysAsked += 1
    }
}

/// One of the company's lists read for a page of Configure (`GET` of `endpoint`): read each time its page shows, and again while it
/// shows when the stream tells it changed (``changed()``); what it held kept while it is read again, and a later read's failure said
/// over it.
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

/// What Configure's pages show, each its own model: the company and its people, and each list read from the server; the person's
/// channels, which Environments lists and a routine's row names. A page is read when it shows; another person signed in forgets them
/// all.
@Observable
@MainActor
package final class ConfigurePages {
    package let company: CompanyPageModel
    package let people = ConfigureRead(Endpoint.people)
    package let agents = ConfigureRead(Endpoint.companyAgents)
    package let routines = ConfigureRead(Endpoint.routines)
    package let skills = ConfigureRead(Endpoint.skills)
    package let integrations = ConfigureRead(Endpoint.integrations)
    package let computers = ConfigureRead(Endpoint.runners)
    /// The person's channels, in their order.
    package private(set) var channels: [Channel] = []

    /// A channel's Environment chosen on Environments: shown in its channel.
    @ObservationIgnored var onEnvironment: @MainActor (String) -> Void = { _ in }

    package init(company: CompanyPageModel) {
        self.company = company
    }

    /// The API as the person signed in, for every list's read.
    @ObservationIgnored package var reach: @MainActor () -> SailClient? = { nil } {
        didSet {
            people.reach = reach
            agents.reach = reach
            routines.reach = reach
            skills.reach = reach
            integrations.reach = reach
            computers.reach = reach
        }
    }

    /// Page `page` shows: its list read again.
    package func shown(_ page: ConfigurePage) {
        switch page {
        case .routines: routines.read()
        case .skills: skills.read()
        case .integrations: integrations.read()
        case .computers: computers.read()
        case .company: people.read()
        case .agents: agents.read()
        case .environments: break
        }
    }

    /// What the store told while page `page` shows: its list changed (its own event), or the connection (the stream back after a
    /// break, which may have missed a change), read again.
    package func told(_ changed: SessionStore.Changed, shown page: ConfigurePage) {
        guard let (changes, readAgain) = list(page), !changed.isDisjoint(with: changes.union(.connection)) else { return }
        readAgain()
    }

    /// What tells that the list page `page` shows changed, and its read again; none for a page that lists nothing of the server's.
    private func list(_ page: ConfigurePage) -> (SessionStore.Changed, () -> Void)? {
        switch page {
        case .routines: (.routines, routines.changed)
        case .skills: (.skills, skills.changed)
        case .integrations: (.integrations, integrations.changed)
        case .computers: (.runners, computers.changed)
        case .company: (.people, people.changed)
        case .agents: (.agents, agents.changed)
        case .environments: nil
        }
    }

    /// The person's channels as the store reads them now.
    package func told(_ me: Me?) {
        let channels = me?.channels ?? []
        if channels != self.channels { self.channels = channels }
    }

    /// Another person signed in, or none: every page forgets what it held.
    func forget() {
        company.forget()
        people.forget()
        agents.forget()
        routines.forget()
        skills.forget()
        integrations.forget()
        computers.forget()
        told(nil)
    }

    /// Channel `id`'s name, by the person's channels; nil for one not theirs.
    package func channelName(_ id: String) -> String? {
        channels.first { $0.id == id }?.name
    }
}

/// What Configure says, each once.
package enum ConfigureWords {
    package static let configure = "Configure", company = "Company", agents = "Agents", routines = "Routines", skills = "Skills", integrations = "Integrations"
    package static let environments = "Environments", computers = "Computers"
}
