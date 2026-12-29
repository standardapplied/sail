import Foundation
import SailAPI
import SailDesign
import SailPanels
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
    /// The sections whose loader shows now, past its quiet: what takes its place fades in.
    @State private var arrived: Set<HomeFacts.Section> = []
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
        case let .failed(why, again):
            HomeMessage(title: HomeWords.cannotLoad, words: why, action: again ? Said.tryAgain : nil) { feed?.retry(.me) }
        case .noChannels:
            tiles(facts)
            HomeMessage(title: HomeWords.noChannels, words: HomeWords.noChannelsBody, action: ChannelWords.createAChannel) { newChannel = NewChannelAsk() }
        case .loading, .ready:
            let reading = facts.phase == .loading
            tiles(facts)
            channels(facts, folded: !reading && folds.holds(.channels), reading: reading)
            agents(reading ? .init(state: .reading, rows: []) : facts.agents, folded: !reading && folds.holds(.agents), reading: reading)
            artifacts(reading ? .init(state: .reading, rows: []) : facts.artifacts, folded: !reading && folds.holds(.artifacts), reading: reading)
        }
    }

    /// A section's wait, under its head: the kit's loader in the shape of its rows.
    private func loader(_ section: HomeFacts.Section) -> some View {
        TouchLoader(rows: Array(repeating: .line, count: section == .channels ? 3 : 2), waitsOn: PanelWords.waitingForServer, said: HomeWords.loading) {
            arrived.insert(section)
        }
        .onDisappear { arrived.remove(section) }
    }

    /// How a section's rows come and go: by the loader's fade as they take the place of one that showed; after that, and where
    /// the read was fast, with the section's fold as the list eases it (``HomeFacts/Shape``), and at once where nothing eases.
    private func arrival(_ section: HomeFacts.Section) -> AnyTransition {
        arrived.contains(section) ? TouchLoader.arrival(true) : .opacity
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
    private func channels(_ facts: HomeFacts, folded: Bool, reading: Bool) -> some View {
        HomeSectionHead(section: .channels, folded: folded, open: nil, add: reading ? nil : { newChannel = NewChannelAsk() }) { feed?.toggle(.channels) }
            .disabled(reading)
        if reading {
            loader(.channels)
        } else if !folded {
            let shown = facts.shownChannels(every: feed?.everyChannel == true)
            ForEach(shown.lines) { channel in
                Button { shell.push(.channel(channel.id)) } label: { HomeChannelRow(line: channel).equatable() }
                    .buttonStyle(.row(id: "home-channel-" + channel.name))
                    .accessibilityIdentifier("home-channel-" + channel.name)
                    .transition(arrival(.channels))
            }
            if shown.more {
                HomeShowAllRow(words: HomeWords.showAll(facts.channels.count)) { feed?.showEveryChannel() }.transition(arrival(.channels))
            }
        }
    }

    @ViewBuilder
    private func agents(_ listing: HomeFacts.Listing<HomeFacts.AgentLine>, folded: Bool, reading: Bool) -> some View {
        HomeSectionHead(section: .agents, folded: folded, open: reading ? nil : { shell.push(.agents) }) { feed?.toggle(.agents) }
            .disabled(reading)
        if !folded {
            section(.agents, listing, empty: HomeWords.noAgents, retry: { feed?.retryAgents() }) { line in
                Button { shell.push(.agent(line.id)) } label: { HomeAgentRow(line: line).equatable() }
                    .buttonStyle(.row)
            }
        }
    }

    @ViewBuilder
    private func artifacts(_ listing: HomeFacts.Listing<HomeFacts.ArtifactLine>, folded: Bool, reading: Bool) -> some View {
        HomeSectionHead(section: .artifacts, folded: folded, open: reading ? nil : { shell.push(.artifacts(thread: nil)) }) { feed?.toggle(.artifacts) }
            .disabled(reading)
        if !folded {
            section(.artifacts, listing, empty: HomeWords.noArtifacts, retry: { feed?.retry(.artifacts(SessionStore.everyArtifact)) }) { line in
                Button { shell.push(.artifact(line.id)) } label: { HomeArtifactRow(line: line).equatable() }
                    .buttonStyle(.row)
            }
        }
    }

    /// A section read apart from the person, under its head: the kit's loader while it is read (and while the person is); why it
    /// could not be read and Try again; its rows; or the one quiet line that says it holds nothing, each taking the loader's place by
    /// its fade. What happens in one section leaves the others as they are.
    @ViewBuilder
    private func section<Row: Equatable & Identifiable & Sendable, Drawn: View>(
        _ section: HomeFacts.Section, _ listing: HomeFacts.Listing<Row>, empty: String, retry: @escaping () -> Void, @ViewBuilder row: @escaping (Row) -> Drawn
    ) -> some View {
        switch listing.state {
        case .reading: loader(section)
        case let .failed(why, again): HomeFailedRow(words: why, action: again ? Said.tryAgain : nil, retry: retry).transition(arrival(section))
        case .read where listing.rows.isEmpty: HomeQuietLine(words: empty).transition(arrival(section))
        case .read: ForEach(listing.rows) { row($0).transition(arrival(section)) }
        }
    }
}

/// One showing of New channel over Home, and what it opens with.
private struct NewChannelAsk: Identifiable {
    let id = UUID()
    var launch = NewChannelLaunch()
}

extension HomeFacts {
    /// What Home eases on: which sections are folded, whether every channel shows, and each section's rows in the order drawn, by
    /// id (``ListPlaces``). A section folding or opening, or a row that comes in over others, leaves or changes place moves what
    /// is under it calmly; a section's rows taking its loader's place arrive by the loader's fade, and a row that changes in
    /// place does not animate at all.
    struct Shape: Equatable {
        let folded: Set<Section>
        let everyChannel: Bool
        let sections: [ListPlaces]
    }

    func shape(folds: HomeFolds, everyChannel: Bool) -> Shape {
        let sections = [channels.map(\.id), agents.rows.map(\.id), artifacts.rows.map(\.id)].map { ListPlaces(rows: $0) }
        return Shape(folded: folds.folded, everyChannel: everyChannel, sections: sections)
    }
}
