import Foundation
import SailAPI
import SailDesign
import SailPhoneShell
import SailSession

/// What Home shows, apart from how it draws: what needs the person, what is at work and where they were, across every channel, then
/// their channels. A pure function of the store, the places the person last opened and the time, worked out once each time one of
/// them changes and never while the page scrolls.
///
/// - **Needs you**: each thread something in the person's open inbox waits on them in (an ask, an approval, a task that waits on
///   them, a mention, an agent paused: the Inbox's own Needs you, so the count is the icon's), once each, newest first. A review
///   is the Inbox's alone. Home routes: a row opens its thread, and the Inbox answers.
/// - **Working**: each thread an agent's turn is open in, the first of the threads at work across channels in the server's own order
///   (the newest activity first): a step the agent moves to changes its row in place; a message moves its thread up, as the server
///   moves it. A thread that needs the person stands in Needs you alone.
/// - **Recent**: the threads the person last opened, as the drawer keeps them, but those above and those the store learned are gone;
///   said as the store holds them where it does (two lines: its state's or its newest message's), else their title over their
///   channel as they were last read.
///
/// Neither of the first two says it is empty while pages are left: it reads on (``reads``) until it has its handful or none is left.
/// - **Channels**: the person's channels, each with its needs-you dot, its unread weight and how many threads of it are at work.
///
/// Each section shows at most ``shown`` rows, and Show all where it holds more.
struct HomeFacts: Equatable {
    /// How many rows a section shows before Show all.
    static let shown = 5
    /// The most pages a section reads past its first to find its handful: past them it says how many the server counts, or "N+".
    static let pagesReadOn = 4
    /// The most a section holds before it stops reading on: its first page and ``pagesReadOn`` more.
    @MainActor static var mostHeld: Int { (1 + pagesReadOn) * SessionStore.page }
    /// The largest count said in full; above it, "99+".
    static let mostCounted = 99

    enum Phase: Equatable {
        /// The person is not read yet.
        case loading
        /// The person could not be read: why, in the store's words, and whether Try again may help.
        case failed(String, again: Bool)
        /// The person is in no channel: nothing can need them or be at work.
        case noChannels
        case ready
    }

    /// One of the two sections read across every channel.
    struct Part: Equatable {
        enum State: Equatable {
            case reading
            case failed(String, again: Bool)
            case read
        }

        var state: State
        /// The rows shown, at most ``HomeFacts/shown``.
        var rows: [ChannelThreadLine]
        /// How many it holds, said in its head; "50+" where pages are left, "99+" past ``HomeFacts/mostCounted``.
        var count: String?
        /// Whether Show all follows the rows.
        var more: Bool
        /// What Try again asks again, while it failed: the first page, or the next.
        var retry: SessionStore.Scope?

        static let reading = Part(state: .reading, rows: [], count: nil, more: false, retry: nil)

        /// Nothing in it, and nothing left to read.
        var isEmpty: Bool {
            state == .read && rows.isEmpty && !more
        }
    }

    /// A channel as Home lists it.
    struct ChannelLine: Equatable, Identifiable {
        let id: String
        let name: String
        let unread: Bool
        let needsYou: Bool
        /// How many of its threads are at work, of those read.
        let working: Int

        /// One element's words.
        var said: String {
            let state = [needsYou ? "Needs you" : nil, unread ? "Unread" : nil, working > 0 ? "\(working) working" : nil].compactMap(\.self)
            return ([ChannelRow.sign + " " + name] + state).joined(separator: ", ")
        }
    }

    var phase: Phase
    var needsYou: Part
    var working: Part
    var recent: [ChannelThreadLine]
    var channels: [ChannelLine]
    /// Which of the two sections reads its next page: it shows fewer than its handful while pages are left.
    var reads = Reads()

    struct Reads: Equatable {
        var needing = false
        var running = false
    }

    static let loading = HomeFacts(phase: .loading, needsYou: .reading, working: .reading, recent: [], channels: [])

    /// Home as `store` holds it at `now`, with the places the person last opened.
    @MainActor
    init(store: SessionStore, recents: [Recent], now: Date, calendar: Calendar = .current) {
        guard let me = store.me else {
            let failure: SailError? = store.connection == .signedOut ? .signIn(.ended) : store.failed[.me]
            self = failure.map { Self(phase: .failed($0.description, again: $0.mayTryAgain), needsYou: .reading, working: .reading, recent: [], channels: []) } ?? .loading
            return
        }
        let names = Dictionary(me.channels.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let (needing, readsNeeding) = Self.needing(store, names: names, now: now)
        let shownNeeds = Set(needing.rows.map(\.id))
        let (working, atWork, readsRunning) = Self.working(store, names: names, without: shownNeeds, now: now)
        let above = shownNeeds.union(atWork.map(\.id))
        let ids = Dictionary(me.channels.map { ($0.name, $0.id) }, uniquingKeysWith: { first, _ in first })
        let recent = recents.lazy.filter { $0.kind == .thread && !above.contains($0.place) && !store.forgot(thread: $0.place) }
            .prefix(Self.shown).map { Self.recent($0, store, ids: ids, names: names, now: now, calendar: calendar) }
        let counts = Dictionary(grouping: atWork, by: \.channelID).mapValues(\.count)
        let channels = store.sidebar().compactMap { entry -> ChannelLine? in
            guard case let .channel(channel) = entry else { return nil }
            return ChannelLine(id: channel.id, name: channel.name, unread: channel.unread, needsYou: channel.needsYou, working: counts[channel.id] ?? 0)
        }
        self.init(phase: channels.isEmpty ? .noChannels : .ready, needsYou: needing, working: working, recent: Array(recent), channels: channels)
        reads = Reads(needing: readsNeeding, running: readsRunning)
    }

    init(phase: Phase, needsYou: Part, working: Part, recent: [ChannelThreadLine], channels: [ChannelLine]) {
        self.phase = phase
        self.needsYou = needsYou
        self.working = working
        self.recent = recent
        self.channels = channels
    }

    /// `count` as a head says it: "99+" past ``mostCounted``, and with a "+" where pages are left to read.
    static func counted(_ count: Int, more: Bool = false) -> String {
        count > mostCounted ? "\(mostCounted)+" : more ? "\(count)+" : "\(count)"
    }

    // MARK: Needs you

    /// The kinds that need the person, as the Inbox's Needs you lists them: every kind but a review.
    static func needs(_ item: InboxItem) -> Bool {
        guard item.state == .known(.open), case let .known(kind) = item.kind else { return false }
        return kind != .review
    }

    /// Needs you, and whether it reads its next page: each thread once (a thread may hold two items, an ask and a mention). The server's
    /// own count of what needs the person (`inbox_needs_you`, reviews left out) says how many while pages are left; it reads on only
    /// while it holds fewer than a handful, fewer than that count, and fewer than ``mostHeld`` items (reviews among them, which it
    /// leaves out), so a list of reviews costs one read.
    @MainActor
    private static func needing(_ store: SessionStore, names: [String: String], now: Date) -> (Part, Bool) {
        guard let held = store.needing, held.isRead else { return (failedOrReading(store.failed[.needing], .needing), false) }
        var seen = Set<String>(), items: [InboxItem] = []
        for item in held.items where needs(item) && seen.insert(item.threadID).inserted {
            items.append(item)
        }
        let told = store.me?.inboxNeedsYou ?? 0
        let reads = held.more && items.count < shown && items.count < told && held.items.count < mostHeld
        if items.isEmpty, reads { return (failedOrReading(store.failed[.needingPage], .needingPage), reads) }
        let unheld = held.more && told > items.count
        let rows = items.prefix(shown).map { line(of: $0, store, channel: names[$0.channelID], now: now) }
        return (Part(state: .read, rows: rows, count: counted(unheld ? told : items.count), more: items.count > rows.count || unheld, retry: nil), reads)
    }

    /// A section with no rows yet: why the read of `scope` failed, or reading.
    private static func failedOrReading(_ failure: SailError?, _ scope: SessionStore.Scope) -> Part {
        failure.map { Part(state: .failed($0.description, again: $0.mayTryAgain), rows: [], count: nil, more: false, retry: scope) } ?? .reading
    }

    /// The row of the thread `item` is about: as the store holds the thread where it does and it needs the person there (so it says
    /// what the channel's page says: the agent and what it asks), else as the item says it.
    @MainActor
    private static func line(of item: InboxItem, _ store: SessionStore, channel: String?, now: Date) -> ChannelThreadLine {
        let time = Ago.short(now.timeIntervalSince(item.at))
        if let thread = held(item.threadID, in: item.channelID, store) {
            let facts = store.row(of: thread, now: now)
            if case let .needsYou(by, asks)? = facts.lead, by != nil || asks != nil {
                return ChannelThreadLine(timed(facts, time, new: item.unread == true), in: .needsYou, channel: channel)
            }
        }
        let kind: InboxKind? = if case let .known(kind) = item.kind { kind } else { nil }
        let words = TwoLineRow.oneLine(store.preview(item.text, in: item.channelID))
        let lead: ThreadRowFacts.Lead = switch kind {
        case .ask?, .approval?: .needsYou(by: item.approval.flatMap(agent), asks: words)
        case .agentPaused?: .needsYou(by: item.paused?.routineName, asks: item.paused?.reason.map { HomeWords.paused + $0 } ?? words)
        case .mention?: .needsYou(by: nil, asks: words)
        case .waits?, .limit?, .review?, nil: .needsYou(by: nil)
        }
        let title = item.threadTitle.map(ThreadWords.title) ?? words
        let row = TwoLineRow(title: title, time: time, detail: "", new: item.unread == true, status: Status(.needsYou, said: HomeWords.needsYou), keepsGlyphSlot: true)
        return ChannelThreadLine(ThreadRowFacts(key: .thread(item.threadID), row: row, lead: lead), in: .needsYou, channel: channel)
    }

    /// Who asks for leave, as an approval names them: the company agent, else the harness.
    private static func agent(_ approval: Approval) -> String? {
        approval.routineName ?? approval.agent.map(EnvironmentWords.agent)
    }

    // MARK: Working

    /// The threads at work that an agent's turn is open in, in the server's order as the store holds it, but those that need the
    /// person.
    @MainActor
    static func atWork(_ store: SessionStore, without: Set<String> = []) -> [ChannelThread] {
        (store.runningThreads?.threads ?? []).filter { $0.turn != nil && !without.contains($0.id) }
    }

    /// Thread `id` of `channel` where the store holds it for free: among the threads at work, or in its channel's list; never a scan of
    /// every channel.
    @MainActor
    private static func held(_ id: String, in channel: String?, _ store: SessionStore) -> ChannelThread? {
        store.runningThreads?.threads.first { $0.id == id } ?? channel.flatMap { store.threads[$0]?.first { $0.id == id } }
            ?? (store.thread?.id == id ? store.thread : nil)
    }

    /// A thread at work's row: as its channel's page says it, its time how long its turn has run.
    @MainActor
    static func working(_ thread: ChannelThread, _ store: SessionStore, channel: String?, now: Date) -> ChannelThreadLine {
        let facts = store.row(of: thread, now: now)
        let since = thread.turn.map { Ago.short(now.timeIntervalSince($0.since)) } ?? facts.row.time
        return ChannelThreadLine(timed(facts, since, new: facts.row.new), in: .working, channel: channel)
    }

    /// Working, the threads at work it counts, and whether it reads its next page. Its count is exact once every page is read; while
    /// pages are left it says how many are held with a "+" (the server's own count, `me.running`, counts computers too).
    @MainActor
    private static func working(_ store: SessionStore, names: [String: String], without: Set<String>, now: Date) -> (Part, [ChannelThread], Bool) {
        guard let held = store.runningThreads, held.isRead else { return (failedOrReading(store.failed[.running], .running), [], false) }
        let threads = atWork(store, without: without)
        let reads = held.more && threads.count < shown && held.threads.count < mostHeld
        if threads.isEmpty, reads { return (failedOrReading(store.failed[.runningPage], .runningPage), threads, reads) }
        let rows = threads.prefix(shown).map { working($0, store, channel: names[$0.channelID], now: now) }
        return (Part(state: .read, rows: rows, count: threads.isEmpty ? nil : counted(threads.count, more: held.more), more: threads.count > rows.count || held.more, retry: nil), threads, reads)
    }

    // MARK: Recent

    /// A place the person last opened: as the store holds its thread where it does (its state, its unread weight, a desk's quiet
    /// checks), else its title and channel as they were last read.
    @MainActor
    private static func recent(_ recent: Recent, _ store: SessionStore, ids: [String: String], names: [String: String], now: Date, calendar: Calendar) -> ChannelThreadLine {
        let named = recent.subtitle.hasPrefix(ChannelRow.sign + " ") ? String(recent.subtitle.dropFirst(2)) : nil
        guard let thread = held(recent.place, in: named.flatMap { ids[$0] }, store) else {
            let row = TwoLineRow(title: recent.title.isEmpty ? ThreadWords.untitled : recent.title, time: "", detail: "", keepsGlyphSlot: true)
            return ChannelThreadLine(ThreadRowFacts(key: .thread(recent.place), row: row), in: .recent, otherwise: recent.subtitle.isEmpty ? nil : recent.subtitle)
        }
        let facts = store.row(of: thread, now: now)
        let desk = facts.routine.flatMap { RoutineWords.state(of: $0, now: now, calendar: calendar) }
        return ChannelThreadLine(facts, in: desk == nil ? .recent : nil, routine: desk, channel: names[thread.channelID], otherwise: facts.row.detail)
    }

    /// `facts` with its row's time `time` and its weight `new`.
    private static func timed(_ facts: ThreadRowFacts, _ time: String, new: Bool) -> ThreadRowFacts {
        let row = facts.row
        return ThreadRowFacts(
            key: facts.key, row: TwoLineRow(title: row.title, time: time, detail: row.detail, new: new, status: row.status, keepsGlyphSlot: row.keepsGlyphSlot),
            offer: facts.offer, done: facts.done, marking: facts.marking, children: facts.children, agent: facts.agent, lead: facts.lead, routine: facts.routine,
            at: facts.at
        )
    }
}
