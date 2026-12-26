import Foundation
import SailAPI
import SailPhoneSession
import SailPhoneShell
import SailSession
import SailTouchLook
import SwiftUI

/// The threads the person last opened on this device, newest first, from Home's Recent tile: each said as the store holds it where
/// it does (its state, its unread weight, a desk's quiet checks), else its title over its channel as it was last read, so a place
/// opened in an earlier launch is named before the app reads it again. It reads nothing: the places are the device's, the rows the
/// store's. A thread the store learned is gone is not listed.
struct RecentScreen: View {
    let shell: PhoneShellModel
    let session: PhoneSession
    @Environment(\.look) private var look

    var body: some View {
        Watching(session, [.threads, .thread, .running, .me]) { store in
            let rows = RecentFacts.rows(shell.recents, store, now: Date())
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(rows) { line in
                        Button { shell.push(.thread(line.id)) } label: { ThreadListRow(line: line).equatable() }
                            .buttonStyle(.plain)
                    }
                    if rows.isEmpty { HomeQuietLine(words: RecentFacts.none) }
                }
                .padding(.vertical, Look.Space.s)
            }
        }
        .background(Color(look.surface).ignoresSafeArea())
        .barTitle(HomeWords.recent)
        .accessibilityIdentifier("recent-screen")
    }
}

/// What the Recent list shows, apart from how it draws.
enum RecentFacts {
    static let none = "Threads you open show here."

    /// The threads of `recents`, as the store holds them where it does.
    @MainActor
    static func rows(_ recents: [Recent], _ store: SessionStore, now: Date, calendar: Calendar = .current) -> [ChannelThreadLine] {
        let channels = store.me?.channels ?? []
        let names = Dictionary(channels.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        return recents.filter { $0.kind == .thread && !store.forgot(thread: $0.place) }.map { line($0, store, names: names, now: now, calendar: calendar) }
    }

    @MainActor
    private static func line(_ recent: Recent, _ store: SessionStore, names: [String: String], now: Date, calendar: Calendar) -> ChannelThreadLine {
        guard let thread = store.held(thread: recent.place) ?? store.runningThreads?.threads.first(where: { $0.id == recent.place }) else {
            let row = TwoLineRow(title: recent.title.isEmpty ? ThreadWords.untitled : recent.title, time: "", detail: "", keepsGlyphSlot: true)
            return ChannelThreadLine(ThreadRowFacts(key: .thread(recent.place), row: row), in: .recent, otherwise: recent.subtitle.isEmpty ? nil : recent.subtitle)
        }
        let facts = store.row(of: thread, now: now)
        let desk = facts.routine.flatMap { RoutineWords.state(of: $0, now: now, calendar: calendar) }
        return ChannelThreadLine(facts, in: desk == nil ? .recent : nil, routine: desk, channel: names[thread.channelID], otherwise: facts.row.detail)
    }
}
