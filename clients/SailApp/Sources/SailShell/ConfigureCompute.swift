import Foundation
import Observation
import SailAPI
import SailPanels
import SailSession

/// Configure ▸ Compute's writes, the phone's shared models over the Mac's store: whether the person is offered to enroll a machine
/// (``RunnerEnrollDraft``'s `offered`), the enrolment's form (``RunnerEnrollment``), and one machine's page (``RunnerPageModel``) with
/// Revoke, asked first on a sheet whose purpose is to destroy and sent only to the store it was asked of. The machines themselves are
/// the store's, held by Configure while Compute shows; what the store tells draws the page again.
@Observable
@MainActor
package final class ConfigureCompute {
    /// The machine whose page shows, drawn from the store; nil while none does.
    package private(set) var machine: RunnerPageModel?
    /// The person may enroll a machine of some kind: the list offers it.
    package private(set) var enrolls = false
    package let enrollment = RunnerEnrollment()
    /// The revoke under way, what a test awaits.
    @ObservationIgnored package private(set) var revoking: Task<Void, Never>?

    /// The store of the person signed in; nil, no one is. Another store forgets what the last one's pages held.
    @ObservationIgnored var store: SessionStore? {
        didSet {
            guard store !== oldValue else { return }
            enrollment.use(store)
            refusals = [:]
            redraw()
        }
    }

    /// What the person may do, as their sign-in says it, read each time the page draws.
    @ObservationIgnored package var standing: @MainActor () -> AgentsStanding = { AgentsStanding(nil) } {
        didSet { enrollment.standing = standing }
    }

    @ObservationIgnored package var now: @MainActor () -> Date = { Date() }
    /// Asks the person `ask`, telling `answer` whether they confirmed it; false where it could not be asked (a sheet is up).
    @ObservationIgnored var asks: @MainActor (ConfigureAsk, _ answer: @escaping @MainActor (Bool) -> Void) -> Bool = { _, _ in false }
    /// Machine `id` was revoked: its page has nothing left to show.
    @ObservationIgnored var onRevoked: @MainActor (_ id: String) -> Void = { _ in }
    /// The machine whose page shows, by its id.
    @ObservationIgnored private var page: String?
    /// Why the last revoke of a machine did not take, in the server's words, by the machine's id.
    @ObservationIgnored private var refusals: [String: String] = [:]

    package init() {}

    /// Compute shows `opened` over its list, or its list (nil): a machine's page drawn, the enrolment's form made ready.
    func show(_ opened: ConfigureOpened?) {
        let shown: String? = if case let .row(id)? = opened { id } else { nil }
        if shown != page { refusals = [:] }
        page = shown
        if opened == .new { enrollment.begin() }
        redraw()
    }

    /// The machine's page and what is offered drawn again from the store, as of now; each kept where nothing it shows changed.
    package func redraw() {
        let standing = standing()
        let offered = !RunnerEnrollDraft(standing: standing).offered.isEmpty
        if offered != enrolls { enrolls = offered }
        let drawn = page.flatMap { id in
            store.map { store in
                RunnerPageModel(
                    id, read: store.foundations.runners, standing: standing, me: store.me?.person.id, revoking: store.writing(runner: id), refusal: refusals[id], now: now()
                )
            }
        }
        if drawn != machine { machine = drawn }
    }

    /// Revoke on the machine's page: asked first, saying what it cuts off, then sent to the store it was asked of, and to no other.
    /// Revoked, the page is told gone (``onRevoked``); refused, the server's words stand on the page until the next ask.
    package func askRevoke() {
        guard let machine, machine.revocable, !machine.revoking, let id = page else { return }
        let asking = store
        let ask = ConfigureAsk(title: machine.revokeAsk, body: ConnectorWords.revokeSaid, confirm: ConnectorWords.revoke, weight: .destroys)
        _ = asks(ask) { [weak self] confirmed in
            guard confirmed, let self, let store, store === asking else { return }
            refusals[id] = nil
            revoking = Task { [weak self] in
                let answer = await store.revokeRunner(id)
                guard let self else { return }
                revoking = nil
                guard self.store === store else { return }
                switch answer {
                case .success?: onRevoked(id)
                case let .failure(error)?: refusals[id] = ConnectorWords.refusal(error)
                case nil: break
                }
                redraw()
            }
            redraw()
        }
    }
}

/// Enrolling a machine as Configure's form (``RunnerEnrollDraft``, the phone's): which kind and its name, sent once at a time; the
/// answer's token held here alone, to show once on the form's own page, until the person says Done or leaves, asked first either way
/// it would be lost. While the enrolment is on its way the form is not left: its token is shown only here.
@Observable
@MainActor
package final class RunnerEnrollment: ConfigureForm {
    /// What is asked: the page's fields are bound to it.
    package var draft = RunnerEnrollDraft(standing: AgentsStanding(nil))
    /// The machine's token, once enrolled, until Done.
    package private(set) var token: RunnerTokenShown?
    /// The enrolment under way, what a test awaits.
    @ObservationIgnored package private(set) var sending: Task<Void, Never>?
    @ObservationIgnored var standing: @MainActor () -> AgentsStanding = { AgentsStanding(nil) }
    /// Done, on the page that shows the token: the form did what it was for (``ConfigureModel/finish(showing:)``).
    @ObservationIgnored var onDone: @MainActor () -> Void = {}
    @ObservationIgnored private var store: SessionStore?

    /// The store of the person signed in: nothing of the last one's is held, and an answer still on its way is no one's.
    func use(_ store: SessionStore?) {
        self.store = store
        sending = nil
        discard()
    }

    /// The form shows: made for what the person may enroll now, unless it holds what they typed or a token.
    func begin() {
        let fresh = RunnerEnrollDraft(standing: standing())
        guard token == nil, !draft.holdsUnsaved, draft != fresh else { return }
        draft = fresh
    }

    package var busy: Bool {
        draft.step == .enrolling
    }

    package var leaving: FormLeaving? {
        if token != nil { return ConnectorWords.tokenLeave }
        return draft.holdsUnsaved ? .unsaved : nil
    }

    /// Enroll, while the form shows. Once its token shows no key presses anything: only ``done()`` lets the token go.
    package func submit() {
        guard token == nil, let store, let enroll = draft.enroll() else { return }
        sending = Task { [weak self] in
            let answer = await store.enrollRunner(enroll)
            guard let self, self.store === store else { return }
            sending = nil
            guard let answer else { return draft.unsent() }
            token = draft.enrolled(answer)
        }
    }

    /// Done, on the page that shows the token: the person's word that they have it.
    package func done() {
        guard token != nil else { return }
        onDone()
    }

    package func discard() {
        token = nil
        draft = RunnerEnrollDraft(standing: standing())
    }
}
