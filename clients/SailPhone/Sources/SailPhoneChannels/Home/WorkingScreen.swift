import SailAPI
import SailPanels
import SailPhoneSession
import SailPhoneShell
import SailSession
import SailTouchLook
import SwiftUI

/// Every thread at work across the person's channels, from Home's Show all under Working: the same rows, the turn begun last first,
/// in a lazy list that reads the next page as the person reaches its end, so hundreds at work cost only the rows in sight. A row opens
/// its thread over the page. The threads are the store's, read once and kept true by the stream (``SessionStore/watchRunning()``).
public struct WorkingScreen: View {
    let session: PhoneSession
    @Environment(\.look) private var look
    @Environment(\.phoneShell) private var shell
    @State private var day = DayTurn.today()
    /// Moved on every so often, so each row's time says how long its turn has run.
    @State private var tick = 0

    public init(session: PhoneSession) {
        self.session = session
    }

    public var body: some View {
        let _ = (day, tick)
        Watching(session, [.running, .me, .threads, .thread, .connection]) { store in
            content(store, now: Date())
        }
        .background(Color(look.surface).ignoresSafeArea())
        .barTitle(HomeWords.working)
        .turnsWithTheDay($day)
        .task { session.store.watchRunning() }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(Look.Timing.ages))
                tick += 1
            }
        }
        .accessibilityIdentifier("working-screen")
    }

    @ViewBuilder
    private func content(_ store: SessionStore, now: Date) -> some View {
        if let held = store.runningThreads, held.isRead {
            let names = Dictionary((store.me?.channels ?? []).map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
            let threads = HomeFacts.atWork(store)
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(threads, id: \.id) { thread in
                        let line = HomeFacts.working(thread, store, channel: names[thread.channelID], now: now)
                        Button { shell?.push(.thread(thread.id)) } label: { ThreadListRow(line: line).equatable() }
                            .buttonStyle(.plain)
                    }
                    if store.failed[.runningPage] != nil {
                        HomeFailedRow(words: PanelWords.readFailed, action: Said.tryAgain) { store.retry(.runningPage) }
                    } else if held.more {
                        ProgressView()
                            .frame(maxWidth: .infinity, minHeight: Look.Size.bar)
                            .task(id: held.threads.count) { store.moreRunning() }
                    }
                    if threads.isEmpty, !held.more {
                        HomeQuietLine(words: WorkingWords.nothing)
                    }
                }
                .padding(.vertical, Look.Space.s)
            }
        } else if let failure = store.failed[.running] {
            HomeMessage(title: HomeWords.cannotLoad, words: failure.description, action: failure.mayTryAgain ? Said.tryAgain : nil) { store.retry(.running) }
        } else {
            ScrollView { HomeSkeleton(rows: 6, sections: 1) }
        }
    }
}

enum WorkingWords {
    static let nothing = "Nothing is at work."
}
