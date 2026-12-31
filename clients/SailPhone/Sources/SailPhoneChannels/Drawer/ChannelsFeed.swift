import Foundation
import Observation
import SailAPI
import SailDesign
import SailPanels
import SailPhoneSession
import SailPhoneShell
import SailSession

/// What the drawer's channels section draws from: the shared ``ChannelsPanelModel`` (the Mac's side panel's own model) fed from the
/// store as the Mac feeds it, and told where the person is so the channel and the thread open stand chosen.
///
/// It listens to the kinds its rows are made of (`me`, `threads`, `children`, `thread`, `connection`) and to no other: an agent's
/// words (`spoken`) and a thread's messages never reach it, so a streaming message redraws nothing here. Each change is read into
/// what the panel is shown (``Fed``) and the panel is told only when that differs from what it was last shown, so a change that
/// leaves the rows as they were redraws none of them.
@MainActor
public final class ChannelsFeed {
    /// The kinds of change the section's rows are made of.
    public static let kinds: SessionStore.Changed = [.me, .threads, .children, .thread, .connection]

    /// How many channels are shown open the first time they are seen: those with something for the person, then the first of the
    /// rest, so the drawer shows threads at first and not a bare list; the person's own folding is kept after.
    static let openAtFirst = 6
    /// The defaults key the channels already decided about are kept under, for the person `scope` names at their server.
    static func seededKey(scope: String) -> String {
        "phone.channels.seeded\u{1F}" + scope
    }

    /// Everything the panel is shown.
    struct Fed: Equatable {
        var entries: [SidebarEntry]
        var chosen: String?
        var open: String?
        var threads: [String: ChannelThreads]
        var children: [String: ThreadChildren]
        var notice: ChannelsPanelModel.Note?
    }

    public let panel: ChannelsPanelModel
    private let session: PhoneSession
    private let defaults: UserDefaults?
    private let select: @MainActor (PhoneDestination) -> Void
    private let now: @MainActor () -> Date
    private var destination: PhoneDestination
    private var subscription: Subscription?
    private var ticker: Task<Void, Never>?
    /// The channels already decided about, read from the defaults once and kept here.
    private var seeded: Set<String>?
    private(set) var fed: Fed?
    /// How many times the panel was shown something new, which a test reads.
    private(set) var shown = 0

    public init(
        session: PhoneSession, defaults: UserDefaults? = .standard, destination: PhoneDestination = .home, now: @escaping @MainActor () -> Date = { Date() },
        select: @escaping @MainActor (PhoneDestination) -> Void
    ) {
        self.session = session
        self.defaults = defaults
        self.destination = destination
        self.now = now
        self.select = select
        panel = ChannelsPanelModel(defaults: defaults)
    }

    isolated deinit {
        subscription?.cancel()
        ticker?.cancel()
    }

    /// Whether this feed reads `session`.
    func serves(_ session: PhoneSession) -> Bool {
        self.session === session
    }

    /// Starts listening and shows what the store holds now. Once; ``stop()`` ends it.
    public func start() {
        guard subscription == nil else { return }
        wire()
        subscription = session.subscribe(to: Self.kinds) { [weak self] _ in self?.scheduleDraw() }
        ticker = Task { [weak self] in
            // The rows say how long ago a thread spoke: said again each minute while the section lives.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(Look.Timing.minute))
                self?.draw(force: true)
            }
        }
        draw()
    }

    public func stop() {
        subscription?.cancel()
        subscription = nil
        ticker?.cancel()
        ticker = nil
    }

    /// The person is at `destination`: its channel and thread stand chosen.
    public func place(_ destination: PhoneDestination) {
        guard destination != self.destination else { return }
        self.destination = destination
        draw()
    }

    // MARK: What is shown

    /// The channel chosen and the row of the thread open that a place stands for.
    static func chosen(for destination: PhoneDestination, in store: SessionStore) -> (channel: String?, open: String?) {
        switch destination {
        case let .channel(id), let .channelSetup(id), let .environment(id): (id, nil)
        case let .thread(id), let .subthread(id), let .artifacts(thread: id?): (store.held(thread: id)?.channelID, id)
        case .home, .inbox, .terminals, .terminal, .newWorkspace, .settings, .account, .newThread, .search, .working, .artifact, .agents, .agent, .configure: (nil, nil)
        case .unread, .recent, .artifacts(thread: nil), .knowledge: (nil, nil)
        case .agentEdit, .newAgent: (nil, nil)
        case let .sandbox(thread: id), let .threadFiles(thread: id, _), let .threadFile(thread: id, _): (store.held(thread: id)?.channelID, id)
        case let .kept(thread: id), let .threadDiff(thread: id, _, _), let .keptChanges(thread: id, _): (store.held(thread: id)?.channelID, id)
        }
    }

    /// How many times the panel's rows were worked out, which a test reads.
    private(set) var drawn = 0
    private var scheduled = false

    /// A draw at the end of this turn of the main queue: a thread event for each of hundreds of working agents is one draw, not one
    /// each. What a draw works out is compared with what the panel was last shown, and the panel is told only if it differs.
    func scheduleDraw() {
        guard !scheduled else { return }
        scheduled = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            scheduled = false
            draw()
        }
    }

    func draw(force: Bool = false) {
        drawn += 1
        let store = session.store
        let entries = store.sidebar()
        seed(entries)
        let (chosen, open) = Self.chosen(for: destination, in: store)
        let showing = panel.opened.union([chosen].compactMap(\.self))
        let held = Dictionary(entries.compactMap { entry -> (String, ChannelThreads)? in
            guard case let .channel(channel) = entry, showing.contains(channel.id) || store.threads[channel.id] != nil else { return nil }
            return (channel.id, threads(of: channel.id))
        }, uniquingKeysWith: { first, _ in first })
        let parents = panel.showsChildren.union(store.children.keys)
        let children = Dictionary(uniqueKeysWithValues: parents.map { ($0, store.childRows(of: $0, now: now())) })
        let next = Fed(entries: entries, chosen: chosen, open: open, threads: held, children: children, notice: notice(store))
        if force || next != fed {
            fed = next
            shown += 1
            panel.show(entries, chosen: chosen, open: open, threads: held, children: children, notice: next.notice)
        }
        offer(store)
        listOpened()
        listChildren()
    }

    private func threads(of id: String) -> ChannelThreads {
        guard let screen = session.store.channelScreen(id, now: now()) else { return .loading }
        guard let rows = screen.rows else { return screen.failed.map(ChannelThreads.failed) ?? .loading }
        return .rows(rows, more: screen.more, failed: screen.failed)
    }

    /// What the panel says in place of every channel's threads while the person cannot be read.
    private func notice(_ store: SessionStore) -> ChannelsPanelModel.Note? {
        let failure: SailError? = store.connection == .signedOut ? .signIn(.ended) : store.me == nil ? store.failed[.me] : nil
        return failure.map { error in
            let press: ChannelsPanelModel.Note.Press? = error == .signIn(.ended) ? .signInAgain : error.mayTryAgain ? .tryAgain : nil
            let action = press.map { $0 == .signInAgain ? Said.signInAgain : Said.tryAgain }
            return ChannelsPanelModel.Note(ChannelsPanelModel.noticeID, PanelWords.cannotList, failed: true, press: press, action: action)
        }
    }

    private func offer(_ store: SessionStore) {
        let why: String? = store.asks ? nil : PanelWords.notReached
        panel.offer(newThreadOff: why, createsChannels: store.asks)
    }

    /// The channels shown open the first time they are seen, as ``openAtFirst`` says; seen once, never decided again.
    private func seed(_ entries: [SidebarEntry]) {
        // Before the person is read there is no knowing whose decisions these are.
        guard let defaults, let scope = session.scope else { return }
        let key = Self.seededKey(scope: scope)
        var seen = seeded ?? Set(defaults.stringArray(forKey: key) ?? [])
        seeded = seen
        let fresh = entries.compactMap { entry -> SidebarChannel? in
            guard case let .channel(channel) = entry, !seen.contains(channel.id) else { return nil }
            return channel
        }
        guard !fresh.isEmpty else { return }
        let urgent = fresh.filter { $0.needsYou || $0.unread }
        let calm = fresh.filter { !$0.needsYou && !$0.unread }
        for channel in (urgent + calm).prefix(Self.openAtFirst) { panel.setOpen(channel.id, true) }
        seen.formUnion(fresh.map(\.id))
        seeded = seen
        defaults.set(seen.sorted(), forKey: key)
    }

    /// The channels shown open listed in the store beside the one open, which reads their threads.
    private func listOpened() {
        let store = session.store
        let listed = panel.opened.subtracting([store.openChannel].compactMap(\.self))
        if listed != store.listed { store.list(channels: listed) }
    }

    /// The threads whose sub-threads show listed in the store, which reads them.
    private func listChildren() {
        let store = session.store
        guard panel.listing != store.listedChildren else { return }
        store.list(childrenOf: panel.listing)
    }

    // MARK: What the person does

    private func wire() {
        let store = session.store
        panel.onChoose = { [weak self] id in self?.select(.channel(id)) }
        panel.onOpen = { [weak self] key, _ in
            guard case let .thread(id) = key else { return }
            self?.select(.thread(id))
        }
        panel.onOffer = { [weak self] sent, offer in
            switch offer {
            case .askAgain: store.retry(sent)
            case .discard: store.discard(sent)
            }
            self?.scheduleDraw()
        }
        panel.onMore = { [weak self] id in
            if store.failed[.channel(id)] != nil { store.retry(.channel(id)) } else { store.more(channel: id) }
            self?.scheduleDraw()
        }
        panel.onAgain = { press in
            switch press {
            case .signInAgain: break
            case .tryAgain: store.retry(.me)
            case let .again(id): store.retry(.channel(id))
            case let .writeAgain(id): store.retry(channel: id)
            case let .letGo(id): store.discard(channel: id)
            case let .markAgain(id): store.retry(done: id)
            case let .letGoMark(id): store.discard(done: id)
            case let .moreChildren(id): if store.failed[.children(id)] != nil { store.retry(.children(id)) } else { store.moreChildren(of: id) }
            case .more: break
            }
        }
        panel.onWrite = { kind, id in store.write(kind, channel: id) }
        panel.onMark = { id, done in store.mark(thread: id, done: done) }
        panel.onOpened = { [weak self] in self?.scheduleDraw() }
        panel.onListing = { [weak self] in self?.listChildren() }
        panel.onNewThread = { [weak self] in self?.select(.newThread(channel: nil)) }
        panel.onNewThreadIn = { [weak self] id in self?.select(.newThread(channel: id)) }
    }
}
