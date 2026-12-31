import Foundation
import Observation
import SailAPI
import SailPanels
import SailSession

/// A connector's form as Configure's (``ConnectorDraft``, the phone's): made new from a plugin of the catalog, or one edited, read
/// from the store and taking in someone else's change while it is open (said where the person changed the same thing, and a save then
/// asks before it replaces theirs). Its save is sent once at a time to the store it was asked of; while it is on its way the form is
/// not left. Made or saved, the connector's page shows. A key typed is held by the draft alone, sent in its request, and gone as the
/// form is.
@Observable
@MainActor
package final class ConnectorFormModel: ConfigureForm {
    /// What is asked: the page's fields are bound to it; nil until what it is made from is read.
    package var draft: ConnectorDraft?
    /// What it makes or edits, as it is opened over Connectors; nil while it holds nothing.
    package private(set) var place: ConfigureOpened?
    /// The plugin a new one is made from.
    package private(set) var preset: Plugin?
    /// Where the read of the connector edited stands: read while its lists are, gone once they hold it no longer.
    package private(set) var reads = OpenedPageState.reading
    /// The save under way, what a test awaits.
    @ObservationIgnored package private(set) var sending: Task<Void, Never>?
    @ObservationIgnored var standing: @MainActor () -> AgentsStanding = { AgentsStanding(nil) }
    @ObservationIgnored var goes: @MainActor (_ from: ConfigureOpened, _ to: ConfigureOpened?) -> Void = { _, _ in }
    @ObservationIgnored private var store: SessionStore?
    @ObservationIgnored private let hold = ConfigureHold()
    @ObservationIgnored private let asks: ConfigureAsker

    init(asks: ConfigureAsker) {
        self.asks = asks
    }

    /// The store of the person signed in: nothing of the last one's is held, and an answer still on its way is no one's.
    func use(_ store: SessionStore?) {
        self.store = store
        discard()
    }

    /// A new connector of `provider` from `preset`, opened as `place`: made for what the person may add now, unless the form holds
    /// that place already, with what they typed. `home`: the channel it is added from, whose it starts as.
    func begin(_ place: ConfigureOpened, provider: Connector.Provider, preset: Plugin, home: String?) {
        guard self.place != place || draft == nil else { return }
        discard()
        self.place = place
        self.preset = preset
        reads = .shown
        draft = ConnectorDraft(new: provider, preset: preset, standing: standing(), home: home)
    }

    /// Connector `id` edited: read from the store as soon as it holds it, unless the form edits it already.
    func begin(editing id: String) {
        if place != .edit(id) {
            discard()
            place = .edit(id)
        }
        arrive()
    }

    /// The connector edited as the store holds it now: the form opens from it, and, open, takes in someone else's change.
    func arrive() {
        guard case let .edit(id)? = place, let store else { return }
        let page = ConnectorPageModel(id, read: store.foundations.connectors, personal: store.foundations.personalConnectors, standing: standing())
        if page.state != reads { reads = page.state }
        guard let connector = page.connector else { return }
        var fresh = draft ?? ConnectorDraft(editing: connector, standing: standing())
        fresh.me = Myself(store, standing: standing())
        fresh.arrived(connector)
        if fresh != draft { draft = fresh }
    }

    package var busy: Bool {
        draft?.step == .saving
    }

    package var leaving: FormLeaving? {
        draft?.holdsUnsaved == true ? .unsaved : nil
    }

    /// Back from a connector's edit is its page; from a new one's form, the list.
    package var back: ConfigureOpened? {
        if case let .edit(id)? = place { .row(id) } else { nil }
    }

    /// Save: sent as the form says it; past someone else's change it is asked first, and sent only where their change still stands as
    /// it was asked over: one that moved meanwhile is asked again.
    package func submit() {
        guard let draft, draft.saves else { return }
        guard let notice = draft.notice else { return send(replacing: nil) }
        let mine = hold.mine()
        let ask = ConfigureAsk(title: ConnectorWords.replaceAsk, body: notice.words + " " + ConnectorWords.replaceSaid, confirm: ConnectorWords.replace, weight: .discards)
        asks(ask) { [weak self] confirmed in
            guard confirmed, let self, mine() else { return }
            if self.draft?.notice == notice { send(replacing: notice) } else { submit() }
        }
    }

    /// Use theirs: asked first, then the form holds the connector as it was last read, what was typed gone.
    package func askUseTheirs() {
        guard let draft, draft.usesTheirs else { return }
        let mine = hold.mine()
        let ask = ConfigureAsk(title: ConnectorWords.useTheirs + "?", body: ConnectorWords.useTheirsNote, confirm: ConnectorWords.useTheirs, weight: .discards)
        asks(ask) { [weak self] confirmed in
            guard confirmed, let self, mine() else { return }
            self.draft?.useTheirs()
        }
    }

    private func send(replacing notice: ConnectorNotice?) {
        guard var asked = draft, let store, let place, let write = asked.save(replacing: notice) else { return }
        draft = asked
        let mine = hold.mine()
        sending = Task { [weak self] in
            let answer: Result<Connector, SailError>?
            switch write {
            case let .create(create, personal): answer = await store.createConnector(create, personal: personal)
            case let .change(id, change, personal): answer = await store.changeConnector(id, change, personal: personal)
            }
            guard let self, mine() else { return }
            switch answer {
            case let .success(connector)?:
                draft?.saved(connector)
                goes(place, .row(connector.id))
            case let .failure(error)?: draft?.refused(error)
            case nil: draft?.unsent()
            }
        }
    }

    package func discard() {
        hold.letGo()
        draft = nil
        place = nil
        preset = nil
        reads = .reading
    }
}

/// A provider's OAuth app as Configure's form (``OAuthAppDraft``, the phone's; an admin's alone): read as its page shows, its client
/// ID, its secret (write-only) and the server's address saved once at a time, and Delete, asked first on a sheet whose purpose is to
/// destroy. Saved, the page it was set up from shows again, where the person can now sign in. A secret typed is held by the draft
/// alone, sent in its request, and gone as the form is.
@Observable
@MainActor
package final class OAuthAppFormModel: ConfigureForm {
    /// What is asked: the page's fields are bound to it; nil while no provider's page shows.
    package var draft: OAuthAppDraft?
    /// The page it was opened from, which shows again once the app is set; nil, the catalog does.
    @ObservationIgnored var from: ConfigureOpened?
    /// The read, the save and the delete under way, what a test awaits.
    @ObservationIgnored package private(set) var reading: Task<Void, Never>?
    @ObservationIgnored package private(set) var sending: Task<Void, Never>?
    @ObservationIgnored var standing: @MainActor () -> AgentsStanding = { AgentsStanding(nil) }
    @ObservationIgnored var goes: @MainActor (_ from: ConfigureOpened, _ to: ConfigureOpened?) -> Void = { _, _ in }
    @ObservationIgnored private var store: SessionStore?
    @ObservationIgnored private let hold = ConfigureHold()
    @ObservationIgnored private let asks: ConfigureAsker

    init(asks: ConfigureAsker) {
        self.asks = asks
    }

    /// The store of the person signed in: nothing of the last one's is held, and an answer still on its way is no one's.
    func use(_ store: SessionStore?) {
        self.store = store
        from = nil
        discard()
    }

    /// The page of `provider`'s app shows: read, unless the form holds it already, with what the person typed.
    func begin(_ provider: Connector.Provider) {
        guard draft?.provider != provider else { return }
        discard()
        draft = OAuthAppDraft(provider: provider, standing: standing())
        read()
    }

    /// The apps read, as the page shows and on Try again.
    package func read() {
        guard let store, draft != nil else { return }
        let mine = hold.mine()
        reading = Task { [weak self] in
            let answer = await store.readOAuthApps()
            guard let self, mine(), let answer else { return }
            draft?.read(answer)
        }
    }

    package var busy: Bool {
        draft?.step == .saving || draft?.step == .deleting
    }

    package var leaving: FormLeaving? {
        draft?.holdsUnsaved == true ? .unsaved : nil
    }

    /// Save: set, the page it was set up from shows again.
    package func submit() {
        guard var asked = draft, let store, let change = asked.save() else { return }
        draft = asked
        let mine = hold.mine(), provider = asked.provider
        sending = Task { [weak self] in
            let answer = await store.setOAuthApp(provider, change)
            guard let self, mine() else { return }
            switch answer {
            case .success?:
                goes(.setup(provider), from ?? .new)
            case let .failure(error)?:
                draft?.saved(.failure(error))
            case nil:
                draft?.unsent()
            }
        }
    }

    /// Delete: asked first, saying what stops working, then sent to the store it was asked of.
    package func askDelete() {
        guard let draft, draft.deletes else { return }
        let mine = hold.mine()
        let ask = ConfigureAsk(title: ConnectorWords.deleteAppAsk, body: ConnectorWords.deleteAppSaid, confirm: ConnectorWords.deleteApp, weight: .destroys)
        asks(ask) { [weak self] confirmed in
            guard confirmed, let self, mine(), let store, var asked = self.draft, asked.delete() else { return }
            self.draft = asked
            let provider = asked.provider
            sending = Task { [weak self] in
                let answer = await store.deleteOAuthApp(provider)
                guard let self, mine() else { return }
                if let answer { self.draft?.deleted(answer) } else { self.draft?.unsent() }
            }
        }
    }

    package func discard() {
        hold.letGo()
        draft = nil
    }
}
