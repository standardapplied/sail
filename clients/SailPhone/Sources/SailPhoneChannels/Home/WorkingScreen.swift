import Foundation
import Observation
import SailAPI
import SailPanels
import SailPhoneSession
import SailPhoneShell
import SailSession
import SailTouchLook
import SwiftUI

/// What the list of every thread at work shows, apart from how it draws: its rows in the server's order as the store holds them, and
/// whether a page is left (with its token, which a spinner at the foot reads by), or why the next could not be read; or that the
/// first read is on its way or failed.
struct WorkingFacts: Equatable {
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

    static let reading = WorkingFacts(phase: .reading, rows: [], next: nil, pageFailed: false)

    @MainActor
    init(store: SessionStore, now: Date) {
        guard let held = store.runningThreads, held.isRead else {
            let failure = store.failed[.running]
            self = failure.map { Self(phase: .failed($0.description, again: $0.mayTryAgain), rows: [], next: nil, pageFailed: false) } ?? .reading
            return
        }
        let names = Dictionary((store.me?.channels ?? []).map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let rows = HomeFacts.atWork(store).map { HomeFacts.working($0, store, channel: names[$0.channelID], now: now) }
        let pageFailed = store.failed[.runningPage] != nil
        self.init(phase: .rows, rows: rows, next: pageFailed ? nil : held.next, pageFailed: pageFailed)
    }

    init(phase: Phase, rows: [ChannelThreadLine], next: String?, pageFailed: Bool) {
        self.phase = phase
        self.rows = rows
        self.next = next
        self.pageFailed = pageFailed
    }
}

/// The list's model: ``WorkingFacts`` from the store, told to the screen only when they differ, listening only while the list is on
/// screen and holding its rows still while the person scrolls, as Home's feed does.
@MainActor @Observable
final class WorkingFeed {
    private(set) var facts = WorkingFacts.reading
    @ObservationIgnored private let session: PhoneSession
    @ObservationIgnored private var subscription: Subscription?
    @ObservationIgnored private var scheduled = false
    @ObservationIgnored private var held = false

    init(session: PhoneSession) {
        self.session = session
    }

    isolated deinit {
        subscription?.cancel()
    }

    func show(_ shown: Bool) {
        if shown, subscription == nil {
            subscription = session.subscribe(to: [.running, .me, .threads, .connection]) { [weak self] _ in self?.scheduleDraw() }
            session.store.watchRunning()
            draw()
        } else if !shown {
            subscription?.cancel()
            subscription = nil
            held = false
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
        let next = WorkingFacts(store: session.store, now: Date())
        if next != facts { facts = next }
    }

    func more() {
        session.store.moreRunning()
    }

    func retry(_ scope: SessionStore.Scope) {
        session.store.retry(scope)
        scheduleDraw()
    }
}

/// Every thread at work across the person's channels, from Home's Show all under Working: the same rows in the same order, in a lazy
/// list that reads the next page as the person reaches its end, so hundreds at work cost only the rows in sight. A row opens its
/// thread over the page.
public struct WorkingScreen: View {
    let session: PhoneSession
    @State private var feed: WorkingFeed?
    @Environment(\.look) private var look
    @Environment(\.phoneShell) private var shell

    public init(session: PhoneSession) {
        self.session = session
    }

    public var body: some View {
        content(feed?.facts ?? .reading)
            .background(Color(look.surface).ignoresSafeArea())
            .barTitle(HomeWords.working)
            .task {
                if feed == nil { feed = WorkingFeed(session: session) }
                feed?.show(onScreen)
            }
            .onChange(of: onScreen) { _, shown in feed?.show(shown) }
            .task {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(Look.Timing.ages))
                    feed?.draw()
                }
            }
            .accessibilityIdentifier("working-screen")
    }

    private var onScreen: Bool {
        shell?.isOnTop(.working, in: .home) == true && shell?.presented == nil
    }

    @ViewBuilder
    private func content(_ facts: WorkingFacts) -> some View {
        switch facts.phase {
        case .reading:
            ScrollView { HomeSkeleton(rows: 6, sections: 1) }
        case let .failed(why, again):
            HomeMessage(title: HomeWords.cannotLoad, words: why, action: again ? Said.tryAgain : nil) { feed?.retry(.running) }
        case .rows:
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(facts.rows) { line in
                        Button { shell?.push(.thread(line.id)) } label: { ThreadListRow(line: line).equatable() }
                            .buttonStyle(.plain)
                    }
                    if facts.pageFailed {
                        HomeFailedRow(words: PanelWords.readFailed, action: Said.tryAgain) { feed?.retry(.runningPage) }
                    } else if let next = facts.next {
                        ProgressView()
                            .frame(maxWidth: .infinity, minHeight: Look.Size.bar)
                            .task(id: next) { feed?.more() }
                    }
                    if facts.rows.isEmpty, facts.next == nil, !facts.pageFailed {
                        HomeQuietLine(words: WorkingWords.nothing)
                    }
                }
                .padding(.vertical, Look.Space.s)
            }
            .onScrollPhaseChange { _, phase in feed?.hold(phase != .idle) }
        }
    }
}

enum WorkingWords {
    static let nothing = "Nothing is at work."
}
