import Foundation
import Observation
import SailPhoneSession
import SailPhoneShell
import SailSession

/// What Home draws from: ``HomeFacts`` worked out from the store, told to the screen only when they differ from what it shows.
///
/// It has the store hold Home's two reads across every channel (what needs the person, the threads at work) once the person is
/// read; each is read once and then kept true by the stream, so Home shown again paints from the store with no request first. It
/// listens to the kinds its rows are made of (`me`, `inbox`, `running`, `threads`, `thread`, `connection`) and to no other: an agent's
/// words streaming in redraw nothing here. Many changes in one turn of the main queue are one draw; the rows' times are said again
/// each minute.
@MainActor @Observable
final class HomeFeed {
    static let kinds: SessionStore.Changed = [.me, .inbox, .running, .threads, .thread, .connection]

    private(set) var facts = HomeFacts.loading
    /// How many times the facts were worked out, and how many times the screen was told new ones, which a test reads.
    @ObservationIgnored private(set) var drawn = 0
    @ObservationIgnored private(set) var shown = 0
    @ObservationIgnored private let session: PhoneSession
    @ObservationIgnored private let recents: @MainActor () -> [Recent]
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private var subscription: Subscription?
    @ObservationIgnored private var scheduled = false
    /// The reads were asked since ``start()``: once a showing, so a read that failed waits for Try again, never asked again by the
    /// draw its own failure starts.
    @ObservationIgnored private var asked = false

    init(session: PhoneSession, recents: @escaping @MainActor () -> [Recent], now: @escaping @MainActor () -> Date = { Date() }) {
        self.session = session
        self.recents = recents
        self.now = now
    }

    isolated deinit {
        subscription?.cancel()
    }

    /// Whether this feed reads `session`.
    func serves(_ session: PhoneSession) -> Bool {
        self.session === session
    }

    /// Starts listening and shows what the store holds now. Once; ``stop()`` ends it.
    func start() {
        guard subscription == nil else { return }
        subscription = session.subscribe(to: Self.kinds) { [weak self] _ in self?.scheduleDraw() }
        draw()
    }

    func stop() {
        subscription?.cancel()
        subscription = nil
        asked = false
    }

    /// A draw at the end of this turn of the main queue: a thread event for each of hundreds of working agents is one draw.
    func scheduleDraw() {
        guard !scheduled else { return }
        scheduled = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            scheduled = false
            draw()
        }
    }

    /// The facts worked out again from the store, and told to the screen where they differ; the reads asked once a showing, when the
    /// person is read.
    func draw() {
        let store = session.store
        if store.me != nil, !asked {
            asked = true
            store.watchNeeding()
            store.watchRunning()
        }
        drawn += 1
        let next = HomeFacts(store: store, recents: recents(), now: now())
        guard next != facts else { return }
        facts = next
        shown += 1
    }

    // MARK: What the person does

    /// Try again on a section that could not be read, or on the person.
    func retry(_ scope: SessionStore.Scope) {
        session.store.retry(scope)
        scheduleDraw()
    }
}
