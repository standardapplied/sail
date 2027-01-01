import Foundation
import Observation
import SailControls
import SailDesign
import SailLook
import SailPanels
import SailSession

/// Where Settings is: a page and what is opened over its list, a row's page or a form. It carries no words, as a window's place
/// (``WindowPlace``) carries none.
package struct ConfigurePlace: Hashable, Sendable {
    package let page: ConfigurePage
    package let opened: ConfigureOpened?

    package init(_ page: ConfigurePage, open opened: ConfigureOpened? = nil) {
        self.page = page
        self.opened = opened
    }

    /// It is a form, which something is made or changed in and which ends: not a list, a row's page or the connectors' catalog.
    var isForm: Bool {
        switch (page, opened) {
        case (_, nil), (_, .row?), (.connectors, .new?): false
        case (_, .new?), (_, .edit?), (_, .adding?), (_, .setup?): true
        }
    }

    /// Left for `next`, it stays a place: a new connector's page, whose OAuth app is set up over it and which that comes back to.
    func stays(under next: ConfigurePlace) -> Bool {
        if case (.adding?, .setup?) = (opened, next.opened) { true } else { false }
    }
}

/// A group of Settings' sidebar: the company's pages under its name, or the person's own under You.
package struct SettingsGroup: Equatable, Identifiable {
    package let title: String
    package let pages: [ConfigurePage]

    package var id: ConfigurePage? {
        pages.first
    }
}

/// Settings' window as a model, with no window: the pages in its sidebar and what is typed to find one, the places it showed
/// (``Visits``) with Back and Forward through them, and what its page holds while it is seen (open, and not in the Dock). Where it stands is Configure's own
/// (``ConfigureModel``), which every way of moving goes through, so a form with something to lose asks first whoever moves it; this
/// model hears each move once it is made.
///
/// Its history is its own, and none of the main window's. A form is a place only while it stands: done, cancelled or
/// left for another page, it is let go, and what it was left for takes its place, so neither Back nor Forward ever opens one afresh.
/// A row gone, destroyed from here or by someone else, leads to its list. Another person or another company starts it afresh.
@Observable
@MainActor
package final class SettingsModel {
    package let configure: ConfigureModel
    package let pages: ConfigurePages
    /// What is typed in the sidebar's search field.
    package var query = ""
    package private(set) var canGoBack = false
    package private(set) var canGoForward = false

    @ObservationIgnored package private(set) var history = Visits<ConfigurePlace>()
    /// The window is open, in the Dock or not: the Account page keeps what it says until it is left or the window closes.
    @ObservationIgnored package private(set) var isOpen = false
    /// It is open and not in the Dock. Only then do the pages hold what they show; covered by another window they hold it still, so
    /// nothing is read again as it is uncovered.
    @ObservationIgnored package private(set) var isSeen = false
    /// The Account page shows, or no longer does.
    @ObservationIgnored var onAccount: @MainActor (Bool) -> Void = { _ in }
    /// It moved, or what its place is called may have changed.
    @ObservationIgnored var onPlace: @MainActor () -> Void = {}
    /// The rows destroyed from here, gone whether or not their list was read since.
    @ObservationIgnored private var destroyed: Set<ConfigurePlace> = []
    /// Whose places the history holds.
    @ObservationIgnored private var whose: String?
    @ObservationIgnored private var accountShows = false
    /// The place asked for, and what to do once it shows: a form's question may stand between.
    @ObservationIgnored private var awaited: (place: ConfigurePlace, landed: @MainActor () -> Void)?

    package init(configure: ConfigureModel, pages: ConfigurePages) {
        self.configure = configure
        self.pages = pages
        configure.form = { [weak pages] page, opened in pages?.form(of: page, opened) }
        configure.onChoose = { [weak self] _ in self?.moved() }
        pages.compute.onRevoked = { [weak self] id in self?.wentAway(id, on: .compute) }
        pages.compute.enrollment.onDone = { [weak configure] in configure?.finish() }
        pages.agents.editing.onDone = { [weak self] agent in self?.agentDone(agent) }
        pages.skills.onDeleted = { [weak self] id in self?.wentAway(id, on: .skills) }
        pages.templates.onDeleted = { [weak self] slug in self?.wentAway(slug, on: .templates) }
        pages.templates.onDenied = { [weak configure] in
            if configure?.chosen == .templates { configure?.back() }
        }
        pages.templates.onCreated = { [weak configure, weak pages] slug in
            guard let configure, let pages, configure.chosen == .templates, configure.formShown === pages.templates.newForm else { return }
            configure.finish(showing: .row(slug))
        }
        pages.templates.onSaved = { [weak configure, weak pages] slug in
            guard let configure, let pages, configure.chosen == .templates, configure.formShown === pages.templates.changeForm else { return }
            configure.finish(showing: .row(slug))
        }
        pages.skills.editor.onSaved = { [weak configure, weak pages] id in
            guard let configure, let pages, configure.chosen == .skills, configure.formShown === pages.skills.editor else { return }
            configure.finish(showing: .row(id))
        }
        pages.connectors.goes = { [weak self] from, to in
            if case let .row(id) = from, to == nil { return self?.wentAway(id, on: .connectors) ?? () }
            self?.configure.moves(on: .connectors, from: from, to: to)
        }
    }

    /// Where it stands.
    package var place: ConfigurePlace {
        ConfigurePlace(configure.chosen, open: configure.opened)
    }

    // MARK: The sidebar

    /// The sidebar's groups for what is typed: the company's pages under its name, then the person's under You, each page whose
    /// name matches as the jump field matches one (``Jump/match(_:_:)``), in its order; a group with none is not listed.
    package func groups(company: String) -> [SettingsGroup] {
        let typed = Jump.typed(query), found = configure.pages.filter { typed.isEmpty || Jump.match($0.title, typed) != nil }
        return [SettingsGroup(title: company, pages: found.filter { !$0.yours }), SettingsGroup(title: SettingsWords.you, pages: found.filter(\.yours))]
            .filter { !$0.pages.isEmpty }
    }

    /// Return in the search field: the first page listed shown, what was typed let go and the list given the keys.
    package func chooseFirstFound() {
        guard !Jump.typed(query).isEmpty, let first = groups(company: "").first?.pages.first else { return }
        query = ""
        configure.choose(first)
        configure.takeKeys()
    }

    /// Escape in the search field: what is typed let go; with nothing typed, the list given the keys.
    package func leaveSearch() {
        if query.isEmpty { configure.takeKeys() } else { query = "" }
    }

    // MARK: Moving

    /// `place` shown, once a form with something to lose may be left, then `landed`; kept, or its write under way, nothing moves and
    /// `landed` is never told.
    package func go(to place: ConfigurePlace, landed: @escaping @MainActor () -> Void = {}) {
        awaited = (place, landed)
        configure.show(place.page, open: place.opened, otherwise: { [weak self] in self?.awaited = nil })
        moved()
    }

    package func goBack() {
        step(-1)
    }

    package func goForward() {
        step(1)
    }

    /// The nearest place `by` away it can still show; nothing while the form shown is asked about on the way to another.
    private func step(_ by: Int) {
        guard history.pending == nil, let place = history.go(by, restorable) else { return }
        let going = history.pending
        configure.show(place.page, open: place.opened, otherwise: { [weak self] in
            self?.history.cancelPending(going)
            self?.tell()
        })
        moved()
    }

    /// What of `place` it can show now: a row gone, destroyed from here or no longer in its list as the store read it, its list; one
    /// whose list is not read is offered, and its page says it is gone where it is.
    private func restorable(_ place: ConfigurePlace) -> ConfigurePlace? {
        guard case let .row(id)? = place.opened, destroyed.contains(place) || pages.gone(id, from: place.page) else { return place }
        return ConfigurePlace(place.page)
    }

    /// The row `id` of `page` was destroyed: its list shows where its page did.
    private func wentAway(_ id: String, on page: ConfigurePage) {
        destroyed.insert(ConfigurePlace(page, open: .row(id)))
        if place == ConfigurePlace(page, open: .row(id)) { configure.backToList() } else { tell() }
    }

    /// An agent's form did what it was for: the agent made or changed shows its page; one deleted, its list.
    private func agentDone(_ agent: String?) {
        if agent == nil, let id = configure.opened?.id { destroyed.insert(ConfigurePlace(.agents, open: .row(id))) }
        configure.finish(showing: agent.map(ConfigureOpened.row))
    }

    /// It stands where it was moved to: what its page shows is held, and the place visited. Read once what is held had its say, as
    /// a form that finished while its page was away moves on by itself as it shows.
    private func moved() {
        hold()
        let place = place
        if let last = history.current, last != place, last.isForm, !last.stays(under: place) {
            history.leave(for: place)
        } else {
            history.visit(place)
        }
        tell()
        guard let awaited, awaited.place == place else { return }
        self.awaited = nil
        awaited.landed()
    }

    private func tell() {
        let back = history.can(-1, restorable), forward = history.can(1, restorable)
        if back != canGoBack { canGoBack = back }
        if forward != canGoForward { canGoForward = forward }
        onPlace()
    }

    /// What it is called, outermost first, as its page's head says it: "Agents", "Deal desk".
    package var words: [String] {
        [configure.chosen.title] + [configure.opened.flatMap { pages.title(of: configure.chosen, open: $0) }].compactMap(\.self)
    }

    /// Back and Forward as each page's head carries them.
    package var places: PagePlaces {
        PagePlaces(
            back: PagePlaces.Step(goes: canGoBack ? { [weak self] in self?.goBack() } : nil, identifier: ShellIDs.settingsBack),
            forward: PagePlaces.Step(goes: canGoForward ? { [weak self] in self?.goForward() } : nil, identifier: ShellIDs.settingsForward)
        )
    }

    // MARK: Seen, and whose

    /// The window opened at `place`, else where it stood; `landed`, once it shows (``go(to:landed:)``).
    package func opened(at place: ConfigurePlace?, landed: @escaping @MainActor () -> Void = {}) {
        (isOpen, isSeen) = (true, true)
        if let place { go(to: place, landed: landed) } else { moved() }
    }

    /// The window closed: its pages hold nothing, what was typed to find a page is let go, and a form whose write is under way
    /// stands, for its answer to be read when Settings opens again.
    package func closed() {
        (isOpen, isSeen) = (false, false)
        query = ""
        hold()
    }

    /// The window put in the Dock, or back.
    package func seen(_ seen: Bool) {
        guard isOpen, seen != isSeen else { return }
        isSeen = seen
        if seen { moved() } else { hold() }
    }

    /// The pages hold what they show while it is seen, else nothing; the Account page shows while the window is open on it.
    private func hold() {
        pages.show(isSeen ? configure.chosen : nil, open: configure.opened)
        let shows = isOpen && configure.chosen == .account
        guard shows != accountShows else { return }
        accountShows = shows
        onAccount(shows)
    }

    /// The store of the person signed in, or none, and whose it is: the company switched, another person's sign-in, or theirs again
    /// with a new session. What was opened is closed and every page forgets what it held; the page chosen stays, read from the new
    /// store where it is seen. Another's places are not theirs.
    package func use(_ store: SessionStore?, of whose: String?) {
        awaited = nil
        configure.closeOpened()
        pages.use(store)
        if whose != self.whose || store == nil {
            self.whose = whose
            history.clear()
            destroyed = []
            query = ""
        }
        if isOpen, store != nil { moved() } else { tell() }
    }

    /// What the store told.
    package func told(_ changed: SessionStore.Changed) {
        if changed.contains(.me) { pages.told(pages.store?.me) }
        pages.told(changed)
        if changed.isDisjoint(with: [.runners, .skills, .connectors, .agents, .templates]) { onPlace() } else { tell() }
    }
}

/// What Settings says beyond its pages' own words, each once.
package enum SettingsWords {
    package static let settings = "Settings", you = "You", search = "Search"
    /// What the sidebar and its search field are called to VoiceOver.
    package static let sidebar = "Settings pages", searchSettings = "Search settings"
    /// Settings asked for with no one signed in.
    package static let signInFirst = "Sign in to open Settings."

    /// No page's name matches what is typed.
    package static func noMatch(_ typed: String) -> String {
        "No settings match “\(typed)”."
    }
}
