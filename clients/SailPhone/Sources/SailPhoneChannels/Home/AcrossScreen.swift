import Foundation
import Observation
import SailAPI
import SailDesign
import SailPanels
import SailPhoneSession
import SailPhoneShell
import SailSession
import SailTouchLook
import SwiftUI

/// A list of threads across every channel that a tile of Home opens: those at work (an agent's turn open), or those unread.
enum AcrossList: Equatable, Sendable {
    case working, unread

    var destination: PhoneDestination {
        switch self {
        case .working: .working
        case .unread: .unread
        }
    }

    var title: String {
        switch self {
        case .working: HomeWords.working
        case .unread: HomeWords.unread
        }
    }

    /// The scopes of its first page and of its next.
    var scopes: (first: SessionStore.Scope, next: SessionStore.Scope) {
        switch self {
        case .working: (.running, .runningPage)
        case .unread: (.unread, .unreadPage)
        }
    }
}

/// What a list across channels shows, apart from how it draws: its rows in the server's order as the store holds them, and whether a
/// page is left (with its token, which a spinner at the foot reads by), or why the next could not be read; or that the first read
/// is on its way or failed.
struct AcrossFacts: Equatable {
    enum Phase: Equatable {
        case reading
        case failed(String, again: Bool)
        case rows
    }

    var phase: Phase
    var rows: [ChannelThreadLine]
    /// The token of the page to read next while it is left; nil after the last, and after a failure of it.
    var next: String?
    var pageFailed: Bool

    static let reading = AcrossFacts(phase: .reading, rows: [], next: nil, pageFailed: false)
    /// The list's shape while it is first read, and under its rows while the next page is: thread rows, each where its row will stand.
    static let skeleton = [TouchSkeletonRow](repeating: .unmarked, count: SkeletonMeasure.most)
    static let paging: [TouchSkeletonRow] = [.unmarked, .unmarked]

    @MainActor
    init(store: SessionStore, list: AcrossList, now: Date) {
        let (first, page) = list.scopes
        let names = Dictionary((store.me?.channels ?? []).map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let threads: [ChannelThread], token: String?
        switch list {
        case .working:
            guard let held = store.runningThreads, held.isRead else { self = Self.waiting(store.failed[first]); return }
            (threads, token) = (HomeFacts.atWork(store), held.next)
        case .unread:
            guard let held = store.unreadThreads, held.isRead else { self = Self.waiting(store.failed[first]); return }
            (threads, token) = (store.unread(), held.next)
        }
        let rows = threads.map { Self.line($0, store, list: list, channel: names[$0.channelID], now: now) }
        let pageFailed = store.failed[page] != nil
        self.init(phase: .rows, rows: rows, next: pageFailed ? nil : token, pageFailed: pageFailed)
    }

    init(phase: Phase, rows: [ChannelThreadLine], next: String?, pageFailed: Bool) {
        self.phase = phase
        self.rows = rows
        self.next = next
        self.pageFailed = pageFailed
    }

    /// The first read on its way, or why it failed.
    private static func waiting(_ failure: SailError?) -> Self {
        failure.map { Self(phase: .failed($0.description, again: $0.mayTryAgain), rows: [], next: nil, pageFailed: false) } ?? .reading
    }

    /// A thread's row as its channel's page says it, its channel named: at work, its time how long its turn has run.
    @MainActor
    private static func line(_ thread: ChannelThread, _ store: SessionStore, list: AcrossList, channel: String?, now: Date) -> ChannelThreadLine {
        let facts = store.row(of: thread, now: now)
        guard list == .working, let turn = thread.turn else { return ChannelThreadLine(facts, in: .recent, channel: channel, otherwise: facts.row.detail) }
        let row = facts.row
        let timed = ThreadRowFacts(
            key: facts.key, row: TwoLineRow(title: row.title, time: Ago.short(now.timeIntervalSince(turn.since)), detail: row.detail, new: row.new, status: row.status, keepsGlyphSlot: row.keepsGlyphSlot),
            offer: facts.offer, done: facts.done, marking: facts.marking, children: facts.children, agent: facts.agent, lead: facts.lead, routine: facts.routine,
            at: facts.at
        )
        return ChannelThreadLine(timed, in: .working, channel: channel)
    }
}

/// The list's model: ``AcrossFacts`` from the store, told to the screen only when they differ, listening only while the list is on
/// screen and holding its rows still while the person scrolls, as Home's feed does. The threads at work stay held by the store as Home
/// holds them; the unread threads are read again each time the list shows, what is held painted meanwhile.
@MainActor @Observable
final class AcrossFeed {
    private(set) var facts = AcrossFacts.reading
    @ObservationIgnored let list: AcrossList
    @ObservationIgnored private let session: PhoneSession
    @ObservationIgnored private var subscription: Subscription?
    @ObservationIgnored private var scheduled = false
    @ObservationIgnored private var held = false

    init(session: PhoneSession, list: AcrossList) {
        self.session = session
        self.list = list
    }

    isolated deinit {
        guard subscription != nil else { return }
        subscription?.cancel()
        if list == .unread { session.store.unlistUnread() }
    }

    func show(_ shown: Bool) {
        let store = session.store
        if shown, subscription == nil {
            subscription = session.subscribe(to: [.running, .me, .threads, .thread, .connection]) { [weak self] _ in self?.scheduleDraw() }
            switch list {
            case .working: store.watchRunning()
            case .unread: store.listUnread()
            }
            draw()
        } else if !shown, subscription != nil {
            subscription?.cancel()
            subscription = nil
            held = false
            if list == .unread { store.unlistUnread() }
        }
    }

    func hold(_ down: Bool) {
        guard down != held else { return }
        held = down
        if !down { draw() }
    }

    private func scheduleDraw() {
        guard !scheduled else { return }
        scheduled = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            scheduled = false
            draw()
        }
    }

    func draw() {
        guard subscription != nil, !held else { return }
        let next = AcrossFacts(store: session.store, list: list, now: Date())
        if next != facts { facts = next }
    }

    func more() {
        switch list {
        case .working: session.store.moreRunning()
        case .unread: session.store.moreUnread()
        }
    }

    func retry(_ scope: SessionStore.Scope) {
        session.store.retry(scope)
        scheduleDraw()
    }
}

/// Every thread at work, or every unread thread, across the person's channels, from Home's tiles: each row as its channel's page draws
/// it with its channel named, in a lazy list that reads the next page as the person reaches its end, so hundreds cost only the rows
/// in sight. A row opens its thread over the page.
struct AcrossScreen: View {
    let session: PhoneSession
    let list: AcrossList
    @State private var feed: AcrossFeed?
    /// The loader of the first read showed, so what takes its place fades in.
    @State private var arrived = false
    @Environment(\.look) private var look
    @Environment(\.phoneShell) private var shell

    init(session: PhoneSession, list: AcrossList) {
        self.session = session
        self.list = list
    }

    var body: some View {
        content(feed?.facts ?? .reading)
            .background(Color(look.ground).ignoresSafeArea())
            .barTitle(list.title)
            .task {
                if feed == nil { feed = AcrossFeed(session: session, list: list) }
                feed?.show(onScreen)
            }
            .onChange(of: onScreen) { _, shown in feed?.show(shown) }
            .task {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(Look.Timing.ages))
                    feed?.draw()
                }
            }
            .accessibilityIdentifier(list == .working ? "working-screen" : "unread-screen")
    }

    private var onScreen: Bool {
        shell?.isOnTop(list.destination, in: .home) == true && shell?.presented == nil
    }

    @ViewBuilder
    private func content(_ facts: AcrossFacts) -> some View {
        switch facts.phase {
        case .reading:
            ScrollView {
                TouchLoader(rows: AcrossFacts.skeleton, waitsOn: PanelWords.waitingForServer, said: ChannelPageWords.reading) { arrived = true }
                    .padding(.top, Look.Space.s)
            }
        case let .failed(why, again):
            HomeMessage(title: HomeWords.cannotLoad, words: why, action: again ? Said.tryAgain : nil) { feed?.retry(list.scopes.first) }
                .transition(TouchLoader.arrival(arrived))
        case .rows:
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(facts.rows) { line in
                        Button { shell?.push(.thread(line.id)) } label: { ThreadListRow(line: line).equatable() }
                            .buttonStyle(.row)
                    }
                    if facts.pageFailed {
                        HomeFailedRow(words: PanelWords.readFailed, action: Said.tryAgain) { feed?.retry(list.scopes.next) }
                    } else if let next = facts.next {
                        TouchSkeletonRows(rows: AcrossFacts.paging)
                            .task(id: next) { feed?.more() }
                    }
                    if facts.rows.isEmpty, facts.next == nil, !facts.pageFailed {
                        HomeQuietLine(words: list == .working ? AcrossWords.nothingAtWork : AcrossWords.nothingUnread)
                    }
                }
                .padding(.vertical, Look.Space.s)
            }
            .onScrollPhaseChange { _, phase in feed?.hold(phase != .idle) }
            .transition(TouchLoader.arrival(arrived))
        }
    }
}

enum AcrossWords {
    static let nothingAtWork = "Nothing is at work."
    static let nothingUnread = "Nothing unread."
}
