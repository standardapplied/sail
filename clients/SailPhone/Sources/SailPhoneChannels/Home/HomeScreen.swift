import SailAPI
import SailPhoneSession
import SailPhoneShell
import SailSession
import SailTouchLook
import SwiftUI

/// Home, the first tab: what needs the person, what is at work and where they were, across every channel, then their channels; one
/// calm scroll under a quiet Search field (``HomeFacts``). A row opens its thread over Home, pushed on the shell's path; Show all
/// under Needs you goes to the Inbox, which answers, and under Working opens every thread at work. The shell gives it the bar (the
/// menu button); New thread is at its trailing side. The stream keeps it live, so it has no pull to refresh. Its feed listens only while
/// Home is on screen, and holds the rows where they are while the person scrolls.
struct HomeScreen: View {
    let shell: PhoneShellModel
    let session: PhoneSession
    /// The list starts at its end, where the one who composes the app asks for it.
    var atEnd = false
    @State private var feed: HomeFeed?
    @Environment(\.look) private var look
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let facts = feed?.facts ?? .loading
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                HomeSearchField { shell.push(.search(channel: nil)) }
                content(facts)
            }
            .padding(.bottom, Look.Space.xxl)
            .animation(reduceMotion ? nil : .easeInOut(duration: Look.Timing.fold), value: facts.shape)
        }
        .scrollBounceBehavior(.basedOnSize)
        .defaultScrollAnchor(atEnd ? .bottom : .top)
        .onScrollPhaseChange { _, phase in feed?.hold(phase != .idle) }
        .background(Color(look.surface).ignoresSafeArea())
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { shell.select(.newThread(channel: nil)) } label: { BarSymbol.newThread.image }
                    .tip("New thread")
                    .accessibilityIdentifier("home-new-thread")
            }
        }
        .task(id: ObjectIdentifier(session)) { begin() }
        .onChange(of: onScreen) { _, shown in feed?.show(shown) }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(Look.Timing.ages))
                feed?.draw()
            }
        }
        .onChange(of: shell.recents) { _, _ in feed?.draw() }
        .accessibilityIdentifier("home")
    }

    /// Whether Home is what the person sees: its tab shown, nothing pushed over it, nothing presented over the app.
    private var onScreen: Bool {
        shell.tab == .home && shell.path(of: .home).isEmpty && shell.presented == nil
    }

    /// The screen's feed for this session: kept while the session is the same, made anew for another; listening while Home shows.
    private func begin() {
        if let feed, feed.serves(session) { return feed.show(onScreen) }
        feed?.stop()
        let made = HomeFeed(session: session, recents: { [shell] in shell.recents })
        feed = made
        made.show(onScreen)
    }

    @ViewBuilder
    private func content(_ facts: HomeFacts) -> some View {
        switch facts.phase {
        case .loading:
            HomeSkeleton()
        case let .failed(why, again):
            HomeMessage(title: HomeWords.cannotLoad, words: why, action: again ? Said.tryAgain : nil) { feed?.retry(.me) }
        case .noChannels:
            HomeMessage(title: HomeWords.noChannels, words: HomeWords.noChannelsBody, action: nil) {}
        case .ready:
            sections(facts)
        }
    }

    @ViewBuilder
    private func sections(_ facts: HomeFacts) -> some View {
        needsYou(facts.needsYou)
        part(facts.working, title: HomeWords.working) { shell.push(.working) }
        if !facts.recent.isEmpty {
            ChannelGroupHead(title: HomeWords.recent, count: nil).equatable()
            ForEach(facts.recent) { row($0, in: HomeWords.recent) }
        }
        ChannelGroupHead(title: HomeWords.channels, count: nil).equatable()
        ForEach(facts.channels) { channel in
            Button { shell.push(.channel(channel.id)) } label: { HomeChannelRow(line: channel).equatable() }
                .buttonStyle(.plain)
                .accessibilityIdentifier("home-channel-" + channel.name)
        }
    }

    /// Needs you, or the one quiet line that says nothing does.
    @ViewBuilder
    private func needsYou(_ part: HomeFacts.Part) -> some View {
        if part.isEmpty {
            HomeQuietLine(words: HomeWords.nothingNeedsYou)
        } else {
            self.part(part, title: HomeWords.needsYou) { shell.showInboxOpenList() }
        }
    }

    /// A section read across channels: skeleton rows while it is read; its head, why it could not be read and Try again; or its head,
    /// its rows and Show all. Empty, it is absent.
    @ViewBuilder
    private func part(_ part: HomeFacts.Part, title: String, showAll: @escaping () -> Void) -> some View {
        switch part.state {
        case .reading:
            HomeSkeleton(rows: 2, sections: 1)
        case let .failed(why, again):
            ChannelGroupHead(title: title, count: nil).equatable()
            HomeFailedRow(words: why, action: again ? Said.tryAgain : nil) { if let retry = part.retry { feed?.retry(retry) } }
        case .read where part.rows.isEmpty && !part.more:
            EmptyView()
        case .read:
            ChannelGroupHead(title: title, count: part.count).equatable()
            ForEach(part.rows) { row($0, in: title) }
            if part.more { HomeShowAllRow(words: HomeWords.showAll(part.count), action: showAll) }
        }
    }

    /// A thread's row in `section`: its identity is the section's and the thread's, so a thread that moves to another section (its
    /// turn opened, its ask answered) is a row of that section, never the one it was drawn as in the other.
    private func row(_ line: ChannelThreadLine, in section: String) -> some View {
        Button { shell.push(.thread(line.id)) } label: { ThreadListRow(line: line).equatable() }
            .buttonStyle(.plain)
            .id(section + "\u{1F}" + line.id)
            .accessibilityIdentifier("home-thread-" + line.id)
    }
}

extension HomeFacts {
    /// What Home eases on: where the page and each section read across channels stand, and the rows in the order drawn, by id. A
    /// section's skeleton giving way to its rows, or to nothing where it was read empty, moves what is under it calmly, as does a row
    /// that moves between sections or comes and goes; a row that changes in place does not animate at all.
    struct Shape: Equatable {
        let phase: Phase
        let needsYou: Part.State
        let working: Part.State
        let order: [String]
    }

    var shape: Shape {
        var order: [String] = needsYou.rows.map(\.id)
        order.append("|")
        order.append(contentsOf: working.rows.map(\.id))
        order.append("|")
        order.append(contentsOf: recent.map(\.id))
        order.append("|")
        order.append(contentsOf: channels.map(\.id))
        return Shape(phase: phase, needsYou: needsYou.state, working: working.state, order: order)
    }
}
