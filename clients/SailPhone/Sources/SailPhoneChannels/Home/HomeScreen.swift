import Foundation
import SailAPI
import SailDesign
import SailPhoneSession
import SailPhoneShell
import SailSession
import SailTouchChat
import SailTouchLook
import SwiftUI

/// Home, the first tab: a row of tiles (Needs you, Working, Unread, Recent), each a count that opens its list, then the person's
/// channels, the company's agents and its newest artifacts, each a section the person may fold (``HomeFacts``). The bar holds the
/// menu, the company's name and, at its end, New thread and the person, who opens Settings. A tile or a row opens its page over
/// Home, pushed on the shell's path; Needs you continues in the Inbox, which answers. The stream keeps it live, so it has no pull
/// to refresh. Its feed listens only while Home is on screen, and holds the rows where they are while the person scrolls.
struct HomeScreen: View {
    let shell: PhoneShellModel
    let session: PhoneSession
    /// The list starts at its end, where the one who composes the app asks for it.
    var atEnd = false
    /// Every section starts folded, kept for this showing alone, where the one who composes the app asks for it.
    var folded = false
    /// New channel is up as Home first shows, as the one who composes the app asks.
    var newChannelLaunch: NewChannelLaunch?
    @State private var feed: HomeFeed?
    /// New channel is up, with what it opens with: the launch's, the one time Home first shows, else nothing typed.
    @State private var newChannel: NewChannelAsk?
    @State private var launched = false
    @Environment(\.look) private var look

    var body: some View {
        let facts = feed?.facts ?? .loading
        let folds = feed?.folds ?? HomeFolds()
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                content(facts, folds: folds)
            }
            .padding(.bottom, Look.Space.xxl)
            .easesSteps(on: facts.shape(folds: folds, everyChannel: feed?.everyChannel == true))
        }
        .scrollBounceBehavior(.basedOnSize)
        .defaultScrollAnchor(atEnd ? .bottom : .top)
        .onScrollPhaseChange { _, phase in feed?.hold(phase != .idle) }
        .background(Color(look.ground).ignoresSafeArea())
        .toolbar { bar }
        .task(id: ObjectIdentifier(session)) { begin() }
        .onChange(of: onScreen) { _, shown in feed?.show(shown) }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(Look.Timing.ages))
                feed?.scheduleDraw([.agents])
            }
        }
        .onChange(of: shell.recents) { _, _ in feed?.draw() }
        .sheet(item: $newChannel) { ask in
            NewChannelSheet(session: session, launch: ask.launch) { id in shell.push(.channel(id)) }
        }
        .onAppear {
            guard !launched else { return }
            launched = true
            if let newChannelLaunch { newChannel = NewChannelAsk(launch: newChannelLaunch) }
        }
        .accessibilityIdentifier("home")
    }

    @ToolbarContentBuilder
    private var bar: some ToolbarContent {
        if let me = shell.me {
            // Beside the menu, where a tab's root keeps no centred title: the company's name, with no glass under it.
            ToolbarItem(placement: .topBarLeading) {
                BarTitle(me.server.name ?? PhoneDestination.home.title).fixedSize().accessibilityAddTraits(.isHeader)
            }
            .sharedBackgroundVisibility(.hidden)
            ToolbarItem(placement: .topBarTrailing) {
                Button { shell.select(.newThread(channel: nil)) } label: { BarSymbol.newThread.image }
                    .tip("New thread")
                    .accessibilityIdentifier("home-new-thread")
            }
        }
    }

    /// Whether Home is what the person sees: its tab shown, nothing pushed over it, nothing presented over the app.
    private var onScreen: Bool {
        shell.tab == .home && shell.path(of: .home).isEmpty && shell.presented == nil
    }

    /// The screen's feed for this session: kept while the session is the same, made anew for another; listening while Home shows.
    private func begin() {
        if let feed, feed.serves(session) { return feed.show(onScreen) }
        feed?.stop()
        let made = HomeFeed(session: session, recents: { [shell] in shell.recents }, defaults: shell.keeping, folded: folded ? Set(HomeFacts.Section.allCases) : nil)
        feed = made
        made.show(onScreen)
    }

    @ViewBuilder
    private func content(_ facts: HomeFacts, folds: HomeFolds) -> some View {
        switch facts.phase {
        case .loading:
            tiles(facts)
            ForEach(HomeFacts.Section.allCases, id: \.self) { section in
                HomeSectionHead(section: section, folded: false, open: nil) {}
                    .disabled(true)
                HomeSkeletonRows(rows: section == .channels ? 3 : 2)
            }
        case let .failed(why, again):
            HomeMessage(title: HomeWords.cannotLoad, words: why, action: again ? Said.tryAgain : nil) { feed?.retry(.me) }
        case .noChannels:
            tiles(facts)
            HomeMessage(title: HomeWords.noChannels, words: HomeWords.noChannelsBody, action: ChannelWords.createAChannel) { newChannel = NewChannelAsk() }
        case .ready:
            tiles(facts)
            channels(facts, folded: folds.holds(.channels))
            agents(facts.agents, folded: folds.holds(.agents))
            artifacts(facts.artifacts, folded: folds.holds(.artifacts))
        }
    }

    /// The tiles, one row that scrolls sideways; their counts quiet bars until the person is read.
    private func tiles(_ facts: HomeFacts) -> some View {
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: HomeMeasure.tileGap) {
                ForEach(HomeFacts.Tile.allCases) { tile in
                    let line = facts.tiles.first { $0.tile == tile }
                    HomeTileView(tile: tile, count: line?.count, lit: line?.lit == true) { open(tile) }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, Look.Space.l)
            .padding(.top, Look.Space.xs)
            .padding(.bottom, Look.Space.s)
        }
        .scrollIndicators(.hidden)
        .scrollClipDisabled()
        .disabled(facts.phase == .loading)
    }

    private func open(_ tile: HomeFacts.Tile) {
        switch tile {
        case .needsYou: shell.showInboxOpenList()
        case .working: shell.push(.working)
        case .unread: shell.push(.unread)
        case .recent: shell.push(.recent)
        }
    }

    @ViewBuilder
    private func channels(_ facts: HomeFacts, folded: Bool) -> some View {
        HomeSectionHead(section: .channels, folded: folded, open: nil, add: { newChannel = NewChannelAsk() }) { feed?.toggle(.channels) }
        if !folded {
            let shown = facts.shownChannels(every: feed?.everyChannel == true)
            ForEach(shown.lines) { channel in
                Button { shell.push(.channel(channel.id)) } label: { HomeChannelRow(line: channel).equatable() }
                    .buttonStyle(.row(id: "home-channel-" + channel.name))
                    .accessibilityIdentifier("home-channel-" + channel.name)
            }
            if shown.more { HomeShowAllRow(words: HomeWords.showAll(facts.channels.count)) { feed?.showEveryChannel() } }
        }
    }

    @ViewBuilder
    private func agents(_ listing: HomeFacts.Listing<HomeFacts.AgentLine>, folded: Bool) -> some View {
        HomeSectionHead(section: .agents, folded: folded, open: { shell.push(.agents) }) { feed?.toggle(.agents) }
        if !folded {
            section(listing, empty: HomeWords.noAgents, retry: { feed?.retryAgents() }) { line in
                Button { shell.push(.agent(line.id)) } label: { HomeAgentRow(line: line).equatable() }
                    .buttonStyle(.row)
            }
        }
    }

    @ViewBuilder
    private func artifacts(_ listing: HomeFacts.Listing<HomeFacts.ArtifactLine>, folded: Bool) -> some View {
        HomeSectionHead(section: .artifacts, folded: folded, open: { shell.push(.artifacts(thread: nil)) }) { feed?.toggle(.artifacts) }
        if !folded {
            section(listing, empty: HomeWords.noArtifacts, retry: { feed?.retry(.artifacts(SessionStore.everyArtifact)) }) { line in
                Button { shell.push(.artifact(line.id)) } label: { HomeArtifactRow(line: line).equatable() }
                    .buttonStyle(.row)
            }
        }
    }

    /// A section read apart from the person, under its head: skeleton rows while it is read; why it could not be read and Try again;
    /// its rows; or the one quiet line that says it holds nothing. What happens in one section leaves the others as they are.
    @ViewBuilder
    private func section<Row: Equatable & Identifiable & Sendable, Drawn: View>(
        _ listing: HomeFacts.Listing<Row>, empty: String, retry: @escaping () -> Void, @ViewBuilder row: @escaping (Row) -> Drawn
    ) -> some View {
        switch listing.state {
        case .reading: HomeSkeletonRows(rows: 2)
        case let .failed(why, again): HomeFailedRow(words: why, action: again ? Said.tryAgain : nil, retry: retry)
        case .read where listing.rows.isEmpty: HomeQuietLine(words: empty)
        case .read: ForEach(listing.rows) { row($0) }
        }
    }
}

/// One showing of New channel over Home, and what it opens with.
private struct NewChannelAsk: Identifiable {
    let id = UUID()
    var launch = NewChannelLaunch()
}

extension HomeFacts {
    /// What Home eases on: where the page and each section stand, which are folded, and the rows in the order drawn, by id. A section
    /// folding or opening, its skeleton giving way to its rows, or a row that comes and goes moves what is under it calmly; a row
    /// that changes in place does not animate at all.
    struct Shape: Equatable {
        let phase: Phase
        let agents: Listing<AgentLine>.State
        let artifacts: Listing<ArtifactLine>.State
        let folded: Set<Section>
        let everyChannel: Bool
        let order: [String]
    }

    func shape(folds: HomeFolds, everyChannel: Bool) -> Shape {
        var order: [String] = channels.map(\.id)
        order.append("|")
        order.append(contentsOf: agents.rows.map(\.id))
        order.append("|")
        order.append(contentsOf: artifacts.rows.map(\.id))
        return Shape(phase: phase, agents: agents.state, artifacts: artifacts.state, folded: folds.folded, everyChannel: everyChannel, order: order)
    }
}
