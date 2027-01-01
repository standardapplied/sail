import Foundation
import Observation
import SailAPI
import SailPanels

/// How Configure asks the person something first (``ConfigureAsk``): one of it, handed to every model of Configure as it is made,
/// and told once, by who shows the sheet, how it is shown (``shows``).
@MainActor
package final class ConfigureAsker {
    /// Shows `ask`, telling `answer` whether the person confirmed it; false where it could not be asked (a sheet is up).
    package var shows: @MainActor (ConfigureAsk, _ answer: @escaping @MainActor (Bool) -> Void) -> Bool = { _, _ in false }

    /// Takes back `ask`, where it is still asked, as its Cancel does: what it asks about no longer stands.
    package var withdraws: @MainActor (ConfigureAsk) -> Void = { _ in }

    package init() {}

    @discardableResult
    package func callAsFunction(_ ask: ConfigureAsk, _ answer: @escaping @MainActor (Bool) -> Void) -> Bool {
        shows(ask, answer)
    }
}

/// Whether an answer still on its way is its asker's: what a page or a form holds is marked as something is asked of it
/// (``mine()``), and the mark no longer stands once that was let go (``letGo()``: another person signed in, the form discarded,
/// another page shown). The one way Configure says an answer is no one's, whatever let it go.
@MainActor
package final class ConfigureHold {
    private var turn = 0

    package init() {}

    /// What is held is let go: every answer asked before now is no one's.
    func letGo() {
        turn += 1
    }

    /// True for as long as what is held now is held.
    func mine() -> @MainActor () -> Bool {
        let asked = turn
        return { [weak self] in self?.turn == asked }
    }
}

/// What a row's page destroys (a machine revoked, a connector deleted): asked first on a sheet whose purpose is to destroy, sent
/// once at a time, and answered only to the person who asked it. Destroyed, the page is told gone; refused, the server's words are
/// kept by the thing's id until it is asked again or its own page is left, never before that page showed them.
@Observable
@MainActor
package final class ConfigureDestroy {
    /// The destroy under way, what a test awaits.
    @ObservationIgnored package private(set) var sending: Task<Void, Never>?
    /// What is being destroyed now, by its id.
    private(set) var underWay: String?
    @ObservationIgnored private var refusals: [String: String] = [:]
    @ObservationIgnored private let asks: ConfigureAsker
    @ObservationIgnored private let hold = ConfigureHold()

    init(_ asks: ConfigureAsker) {
        self.asks = asks
    }

    /// A destroy is under way: no other is asked until it ends, so no page offers one meanwhile.
    package var busy: Bool {
        underWay != nil
    }

    /// Why the last destroy of `id` did not take, in the server's words.
    func refusal(of id: String) -> String? {
        refusals[id]
    }

    /// The page of `id` is left (nil: no thing's page was shown): why its destroy was refused, which that page showed, goes.
    /// What was refused of another is kept until its own page shows it.
    func pageLeft(_ id: String?) {
        guard let id else { return }
        refusals[id] = nil
    }

    /// Another person signed in, or none: nothing of the last one's is held, and an answer still on its way is no one's.
    func forget() {
        hold.letGo()
        (sending, underWay, refusals) = (nil, nil, [:])
    }

    /// Asks `ask`, then destroys `id` by `send`; its page is drawn again (`redraw`) as it starts and as it ends, and told `gone`
    /// where it took.
    func ask(
        _ ask: ConfigureAsk, of id: String, send: @escaping @MainActor () async -> Result<NoContent, SailError>?, gone: @escaping @MainActor () -> Void,
        redraw: @escaping @MainActor () -> Void
    ) {
        guard underWay == nil else { return }
        let mine = hold.mine()
        asks(ask) { [weak self] confirmed in
            guard confirmed, let self, mine(), underWay == nil else { return }
            refusals[id] = nil
            underWay = id
            sending = Task { [weak self] in
                let answer = await send()
                guard let self, mine() else { return }
                (sending, underWay) = (nil, nil)
                switch answer {
                case .success?: gone()
                case let .failure(error)?: refusals[id] = ConnectorWords.refusal(error)
                case nil: break
                }
                redraw()
            }
            redraw()
        }
    }
}
