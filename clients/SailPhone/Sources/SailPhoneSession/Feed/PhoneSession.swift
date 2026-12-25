import Observation
import SailAPI
import SailSession
import SwiftUI

public extension SessionStore.Changed {
    /// Every kind of change on its own, one bit each: what ``PhoneSession`` keeps a revision of. Thirty-two, so a kind SailKit adds
    /// later is already told (the tests pin that the named kinds are all inside).
    static let kinds: [Self] = (0 ..< 32).map { Self(rawValue: 1 << $0) }
}

/// One kind of change, as a view observes it: a counter that goes up each time the store says the kind changed. A view that reads
/// one topic's revision is redrawn by that kind and by no other, because Observation tracks each object's property apart.
@MainActor @Observable
final class Topic {
    private(set) var revision = 0

    func bump() {
        revision &+= 1
    }
}

/// What a screen holds on to when it wants to hear of changes outside a view's body (a model, a terminal's driver); ends with
/// ``cancel()``.
@MainActor
public final class Subscription {
    private var end: (@MainActor () -> Void)?

    init(_ end: @escaping @MainActor () -> Void) {
        self.end = end
    }

    public func cancel() {
        end?()
        end = nil
    }
}

/// The phone's one feed over a ``SessionStore``: the signed-in person's channels, threads, messages, inbox and terminals, held while
/// they stay. The store tells every change through one callback; this type owns that callback (nothing else sets it) and fans it out
/// by kind, so a screen sees only what it shows:
///
/// - A **view** observes narrowly. Read ``watch(_:)`` for the kinds it draws from, in its `body`, or wrap its content in
///   ``Watching``; then the store's own properties are current for that kinds' changes and no others. An Inbox that reads
///   `watch(.inbox)` is not redrawn when an agent's words arrive (`.spoken`, every 50 ms) or a terminal changes.
/// - A **model** subscribes: ``subscribe(to:_:)`` calls it on the main actor after each change that touches its kinds.
///
/// A change is told to the screens only after the store has applied it, so what a handler reads is already true. Nothing here copies
/// the store's data: a revision is a count, and the data is read from ``store``, which feature screens use for everything else
/// (`open(channel:)`, `open(thread:)`, the writes).
@MainActor @Observable
public final class PhoneSession {
    public typealias Changed = SessionStore.Changed

    public let store: SessionStore
    /// What the person has typed and not sent, for every screen of this session: kept for them at their server, let go at sign-out.
    public let drafts: SessionDrafts
    /// The new threads started from a New thread page, held for the session so a page drawn again or gone finds or settles its start.
    public let starts: NewThreadStarts
    @ObservationIgnored private let topics: [Topic] = Changed.kinds.map { _ in Topic() }
    @ObservationIgnored private var listeners: [Listener] = []
    private struct Listener {
        let id: Int
        let kinds: Changed
        let handler: @MainActor (Changed) -> Void
    }

    @ObservationIgnored private var issued = 0
    @ObservationIgnored private var stopped = false

    /// A feed over `store`, which it does not start: ``start()`` does.
    public init(store: SessionStore, drafts: SessionDrafts? = nil) {
        self.store = store
        let drafts = drafts ?? SessionDrafts { [unowned store] in Self.scope(of: store) }
        self.drafts = drafts
        starts = NewThreadStarts(store: store, drafts: drafts)
        store.onChange = { [weak self] changed in self?.told(changed) }
    }

    /// Whose this session is, the server and the person: what everything kept on the device for them (drafts, which channels were
    /// decided about) is keyed by. Nil until the person is read.
    public var scope: String? {
        Self.scope(of: store)
    }

    private static func scope(of store: SessionStore) -> String? {
        store.me.map { $0.server.id + "." + $0.person.id }
    }

    /// A feed over a new store that asks the server as `client`.
    public convenience init(client: SailClient) {
        self.init(store: SessionStore(client: client))
    }

    /// Starts the store: the person is read, then the stream kept, until ``stop()``. What artifact files an earlier launch's store
    /// left (one the system ended) are removed first.
    public func start() {
        SessionStore.sweepArtifactFiles()
        store.start()
    }

    /// Ends the store for good and lets every listener go. What it held stays readable; nothing more is told.
    public func stop() {
        stopped = true
        listeners = []
        store.stop()
    }

    /// A number that changes whenever any of `kinds` changed. Read it in a view's `body` (the result may be ignored) to have the
    /// view redrawn by those kinds alone; it is also fit for `.id(_:)` or `.task(id:)` where a screen reads again when they change.
    @discardableResult
    public func watch(_ kinds: Changed) -> Int {
        var (bits, sum) = (kinds.rawValue, 0)
        while bits != 0 {
            let place = bits.trailingZeroBitCount
            bits &= bits - 1
            if place < topics.count { sum &+= topics[place].revision }
        }
        return sum
    }

    /// `handler` is called, on the main actor, after each change that touches any of `kinds`, with the kinds of that change that
    /// are among them.
    public func subscribe(to kinds: Changed, _ handler: @escaping @MainActor (Changed) -> Void) -> Subscription {
        issued += 1
        let id = issued
        listeners.append(Listener(id: id, kinds: kinds, handler: handler))
        return Subscription { [weak self] in self?.listeners.removeAll { $0.id == id } }
    }

    /// How many listeners are held, which a test reads.
    var listening: Int {
        listeners.count
    }

    private func told(_ changed: Changed) {
        guard !stopped else { return }
        // Before the screens hear of it, so a page reads its start as settled.
        if !changed.isDisjoint(with: [.threads, .connection]) { starts.settle() }
        var bits = changed.rawValue
        while bits != 0 {
            let place = bits.trailingZeroBitCount
            bits &= bits - 1
            if place < topics.count { topics[place].bump() }
        }
        // In the order they subscribed, and one cancelled by an earlier handler of this round is not called.
        for listener in listeners where !listener.kinds.isDisjoint(with: changed) {
            guard listeners.contains(where: { $0.id == listener.id }) else { continue }
            listener.handler(listener.kinds.intersection(changed))
        }
    }
}

public extension PhoneSession {
    /// The person's own row and channels as the side column draws them: the sidebar's order (pinned first) and its channels as the
    /// person's own writes show them (a rename or a read-all on its way is already so), under the person and the company as the
    /// server names them. Nil until the person is read.
    var drawer: Me? {
        guard let me = store.me else { return nil }
        let held = Dictionary(me.channels.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let channels = store.sidebar().compactMap { entry -> Channel? in
            guard case let .channel(shown) = entry, let channel = held[shown.id] else { return nil }
            return Channel(
                id: shown.id, name: shown.name, agentsPaused: shown.agentsPaused, defaultAgent: channel.defaultAgent, unread: shown.unread,
                readUpTo: channel.readUpTo, needsYou: shown.needsYou, notifications: .known(shown.notifications), pinned: shown.pinned
            )
        }
        return Me(
            person: me.person, server: me.server, channels: channels, inboxOpen: me.inboxOpen, tasksOpen: me.tasksOpen, running: me.running,
            inboxNeedsYou: me.inboxNeedsYou, badgeCount: me.badgeCount
        )
    }
}

/// A view of what the store holds, redrawn by the kinds it names alone: `content` is given the store and is read again whenever any of
/// `kinds` changes, and when its parent is.
///
///     Watching(session, .inbox) { store in InboxList(items: store.inbox?.items ?? []) }
public struct Watching<Content: View>: View {
    private let session: PhoneSession
    private let kinds: SessionStore.Changed
    private let content: (SessionStore) -> Content

    public init(_ session: PhoneSession, _ kinds: SessionStore.Changed, @ViewBuilder content: @escaping (SessionStore) -> Content) {
        self.session = session
        self.kinds = kinds
        self.content = content
    }

    public var body: some View {
        let _ = session.watch(kinds)
        content(session.store)
    }
}
