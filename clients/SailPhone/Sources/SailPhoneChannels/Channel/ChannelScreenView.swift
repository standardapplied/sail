import SailAPI
import SailDesign
import SailPanels
import SailPhoneSession
import SailPhoneShell
import SailSession
import SailTouchLook
import SwiftUI

/// What a channel's page is made of, apart from how it draws: its rows (those the person started and the server has not answered
/// first, then newest activity first) laid out in their groups (``ChannelLayout``), whether older are left to read, why a read
/// failed, and how many people are in it.
struct ChannelPage: Equatable {
    enum Phase: Equatable {
        case loading
        case failed(String, again: Bool)
        case empty
        case rows
    }

    let name: String
    let rows: [ThreadRowFacts]
    let layout: ChannelLayout
    let more: Bool
    let people: Int
    let phase: Phase
    /// A read of a further page failed: said under the rows, with the way to ask again.
    let pageFailed: Bool
    /// The next page to ask while the spinner under Earlier stands: it moves on with every page read, so a page that draws nothing
    /// new (its rows held already, or landing in other groups) asks the next at once; none after a failure, which waits on the
    /// person's Try again.
    let paging: String?

    init(rows: [ThreadRowFacts]?, failed: SailError?, next: String?, people: Int, name: String, now: Date = Date()) {
        self.name = name
        self.rows = rows ?? []
        more = next != nil
        layout = ChannelLayout(self.rows, more: more, now: now)
        self.people = people
        pageFailed = rows != nil && failed != nil
        paging = pageFailed ? nil : next
        switch (rows, failed) {
        case (nil, let error?): phase = .failed(error.description, again: error.mayTryAgain)
        case (nil, nil): phase = .loading
        case let (rows?, _): phase = rows.isEmpty && !more ? .empty : .rows
        }
    }

    init(_ screen: ChannelScreen?, name: String, now: Date = Date()) {
        self.init(rows: screen?.rows, failed: screen?.failed, next: screen?.next, people: screen?.people ?? 0, name: name, now: now)
    }

    /// The page's shape while its first page of threads is read: a group's head over thread rows, each where its row will stand.
    static let skeleton: [TouchSkeletonRow] = [.head, .thread, .thread, .thread, .thread]
    /// The rows that stand under Earlier while the next page is read.
    static let paging: [TouchSkeletonRow] = [.thread, .thread]
}

/// What a channel's page says of its own.
enum ChannelPageWords {
    /// What VoiceOver hears while the first page of threads is read.
    static let reading = "Reading the threads"
    /// The view of its threads, as the bar's head says it under the channel's name.
    static let threads = "Threads"
}

/// A channel's page, where its name is chosen in the drawer: a routine's desk pinned first, then its threads in the groups of what they
/// ask of the person (Needs you, Working, Recent), the read ones of before folded behind Earlier, which opens them in place and reads
/// older ones as the person reaches the end; and the pencil that starts a new thread in it. A thread that moves between groups moves
/// calmly, and the line the person is reading stays where it is. A row opens the thread over the page, pushed on the shell's path.
/// The pile of its people and agents in the bar opens People and agents.
///
/// Its title, the view shown under it, opens the channel's menu card (owner, 26 Dec, after Slack's: no tab strip): Add and Search,
/// its views (Threads, its Board, its Knowledge once wired), its People and agents and its Environment. The Board is the page's second
/// view (``ChannelBoardView``), its bar the same title and a plus that starts a thread, which its menu then puts on the board.
public struct ChannelScreenView: View {
    let session: PhoneSession
    let channel: Channel
    /// People and agents is up.
    @State private var people = false
    @State private var earlierOpen = false
    @State private var anchor: String?
    /// The skeleton showed while the threads were first read: the rows fade in where it stood.
    @State private var arrived = false
    /// The day the rows' times are said on, moved on as it turns (``DayTurn``).
    @State private var day = DayTurn.today()
    @Environment(\.look) private var look
    @Environment(\.phoneShell) private var shell
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// People and agents opens at its large height: the launch asked for it.
    private let peopleLarge: Bool
    /// The page opens its search as it first shows: the launch asked for it.
    @State private var searchOpens = false
    /// The view shown: its threads or its board.
    @State private var shown: ChannelMenuFacts.Shown
    /// The menu card is up.
    @State private var menu: Bool
    /// What a row of the menu card opens once the card is gone: a sheet or a page waits for it.
    @State private var afterMenu: AfterMenu?
    /// People and agents opens on Add people.
    @State private var adding: Bool
    /// The channel's Knowledge is pushed over the page.
    @State private var knowledgeOpen = false

    /// What the menu card's choice opens once the card is gone.
    private enum AfterMenu {
        case people(adding: Bool), search, environment, knowledge
    }

    public init(session: PhoneSession, channel: Channel, earlierOpen: Bool = false) {
        self.init(session: session, channel: channel, launch: ChannelsLaunch(earlierOpen: earlierOpen))
    }

    init(session: PhoneSession, channel: Channel, launch: ChannelsLaunch) {
        self.session = session
        self.channel = channel
        _earlierOpen = State(initialValue: launch.earlierOpen)
        _people = State(initialValue: launch.members)
        peopleLarge = launch.membersLarge
        _adding = State(initialValue: launch.membersAdding)
        _searchOpens = State(initialValue: launch.searchOpens)
        _shown = State(initialValue: launch.board ? .board : .threads)
        _menu = State(initialValue: launch.channelMenu)
    }

    public var body: some View {
        let _ = day
        Group {
            switch shown {
            case .threads:
                Watching(session, [.threads, .me, .connection]) { store in
                    let page = ChannelPage(store.channelScreen(channel.id, now: Date()), name: channel.name)
                    content(page)
                }
            case .board:
                ChannelBoardView(session: session, channel: channel.id)
            }
        }
        .background(Color(look.surface))
        .navigationTitle("# " + channel.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { bar }
        .touchMenuCard(isPresented: $menu, onDismiss: openAfterMenu) {
            Watching(session, [.threads, .me]) { store in
                let facts = ChannelMenuFacts(name: channel.name, members: store.members[channel.id], shown: shown, knowledge: ChannelView.knowledge != nil)
                TouchMenuCard(title: facts.title, detail: facts.detail, actions: facts.actions, groups: facts.groups, close: { menu = false }, act: choose, pick: choose)
            }
        }
        .sheet(isPresented: $people, onDismiss: { adding = false }) {
            PeopleSheet(session: session, place: .channel(channel.id), large: peopleLarge || adding, adding: adding) { id in
                people = false
                shell?.push(.thread(id))
            }
        }
        .navigationDestination(isPresented: $knowledgeOpen) {
            if let knowledge = ChannelView.knowledge { knowledge(session, channel.id) }
        }
        .onAppear {
            guard searchOpens else { return }
            searchOpens = false
            shell?.push(.search(channel: channel.id))
        }
        .onChange(of: shown) { _, now in
            if now == .threads { session.store.closeBoard() }
        }
        .turnsWithTheDay($day)
        .task(id: channel.id) { session.store.open(channel: channel.id, active: true) }
        .onDisappear {
            session.store.unsort(channel: channel.id)
            closeBoardIfLeft()
        }
        .accessibilityIdentifier("channel-screen")
    }

    @ToolbarContentBuilder
    private var bar: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            Button { menu = true } label: { ChannelHead(name: channel.name, view: shown == .board ? TaskWords.board : ChannelPageWords.threads) }
                .buttonStyle(ChannelHeadPress())
                .accessibilityLabel("# " + channel.name)
                .accessibilityValue(shown == .board ? TaskWords.board : ChannelPageWords.threads)
                .accessibilityHint("Shows the channel’s menu")
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("channel-title")
        }
        .sharedBackgroundVisibility(.hidden)
        switch shown {
        case .threads:
            ToolbarItem(placement: .topBarTrailing) {
                Button { people = true } label: { Watching(session, [.threads, .me]) { PeoplePileLabel(pile: Self.pile(channel.id, in: $0)).equatable() } }
                    .tip(PeopleWords.title)
                    .accessibilityIdentifier("channel-people")
            }
            ToolbarSpacer(.fixed, placement: .topBarTrailing)
            ToolbarItem(placement: .topBarTrailing) {
                Button { shell?.push(.search(channel: channel.id)) } label: { BarSymbol.search.image }
                    .tip("Search in # " + channel.name)
                    .accessibilityLabel("Search in " + channel.name)
                    .accessibilityIdentifier("channel-search")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button { shell?.push(.newThread(channel: channel.id)) } label: { BarSymbol.newThread.image }
                    .tip("New thread")
                    .accessibilityIdentifier("channel-new-thread")
            }
        case .board:
            ToolbarItem(placement: .topBarTrailing) {
                Button { shell?.push(.newThread(channel: channel.id)) } label: { LineIconView(icon: .plus, size: TouchIcon.barLine) }
                    .tip("New thread")
                    .accessibilityLabel("New thread")
                    .accessibilityIdentifier("board-new-thread")
            }
        }
    }

    /// A choice on the menu card: a view of the channel shown at once; anything else opened once the card is gone.
    private func choose(_ id: String) {
        typealias ID = ChannelMenuFacts.ID
        switch id {
        case ID.threads: shown = .threads
        case ID.board: shown = .board
        case ID.add: afterMenu = .people(adding: true)
        case ID.search: afterMenu = .search
        case ID.people: afterMenu = .people(adding: false)
        case ID.environment: afterMenu = .environment
        case ID.knowledge: afterMenu = .knowledge
        default: break
        }
        menu = false
    }

    /// The channel's board is let go once its page is gone back from, not while a thread opened from it is over it: the shell's paths
    /// no longer hold the page.
    private func closeBoardIfLeft() {
        guard shown == .board, session.store.board?.scope == .channel(channel.id), shell?.holds(.channel(channel.id)) != true else { return }
        session.store.closeBoard()
    }

    private func openAfterMenu() {
        guard let then = afterMenu else { return }
        afterMenu = nil
        switch then {
        case let .people(adds):
            adding = adds
            people = true
        case .search: shell?.push(.search(channel: channel.id))
        case .environment: shell?.push(.environment(channel.id))
        case .knowledge: knowledgeOpen = true
        }
    }

    /// The bar's pile: the channel's members as held; none counted until they are read.
    private static func pile(_ channel: String, in store: SessionStore) -> PeoplePile {
        store.members[channel].map { PeoplePile(channel: $0, me: store.me?.person.id) } ?? .waiting()
    }

    @ViewBuilder
    private func content(_ page: ChannelPage) -> some View {
        switch page.phase {
        case .loading:
            ScrollView {
                TouchLoader(rows: ChannelPage.skeleton, waitsOn: PanelWords.waitingForServer, said: ChannelPageWords.reading) { arrived = true }
            }
        case let .failed(why, again):
            message(PanelWords.cannotList, why, action: again ? Said.tryAgain : nil) { session.store.retry(.channel(channel.id)) }
                .transition(TouchLoader.arrival(arrived))
        case .empty:
            message(PanelWords.noThreads, "Start one with the pencil.", action: "New thread") { shell?.push(.newThread(channel: channel.id)) }
                .transition(TouchLoader.arrival(arrived))
        case .rows:
            list(page)
                .transition(TouchLoader.arrival(arrived))
        }
    }

    private func list(_ page: ChannelPage) -> some View {
        let items = page.layout.items(earlierOpen: earlierOpen)
        return ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(items) { item($0) }
                if page.pageFailed {
                    footer(PanelWords.readFailed, action: Said.tryAgain)
                } else if page.more, earlierOpen {
                    TouchSkeletonRows(rows: ChannelPage.paging)
                        .task(id: page.paging) { session.store.more(channel: channel.id) }
                }
            }
            .padding(.bottom, Look.Space.xl)
            .scrollTargetLayout()
            .animation(reduceMotion ? nil : .easeInOut(duration: Look.Timing.fold), value: items)
        }
        .scrollPosition(id: $anchor, anchor: .top)
        .refreshable { session.store.retry(.channel(channel.id)) }
    }

    @ViewBuilder
    private func item(_ item: ChannelLayout.Item) -> some View {
        switch item {
        case let .head(group, count):
            ChannelGroupHead(group: group, count: count).equatable()
        case let .thread(line):
            row(line)
        case let .earlier(count, open):
            EarlierRow(count: count, open: open) { earlierOpen.toggle() }.equatable()
        }
    }

    @ViewBuilder
    private func row(_ line: ChannelThreadLine) -> some View {
        switch line.facts.key {
        case let .thread(id):
            Button { shell?.push(.thread(id)) } label: { ThreadListRow(line: line).equatable() }
                .buttonStyle(.plain)
        case let .starting(client):
            ThreadListRow(line: line).equatable()
                .opacity(Look.dim)
                .contextMenu {
                    if line.facts.offer == .askAgain { Button("Ask again", systemImage: "arrow.clockwise") { session.store.retry(client) } }
                    Button("Discard", systemImage: "trash", role: .destructive) { session.store.discard(client) }
                }
        }
    }

    private func footer(_ words: String, action: String) -> some View {
        Button { session.store.retry(.channel(channel.id)) } label: {
            HStack {
                Text(words).sailText(.small).foregroundStyle(Color(look.error))
                Text(action).sailText(.small.weighted(.semibold)).foregroundStyle(Color(look.text))
            }
            .frame(maxWidth: .infinity, minHeight: Look.Size.bar)
        }
        .buttonStyle(.plain)
    }

    private func message(_ title: String, _ words: String, action: String?, perform: @escaping () -> Void) -> some View {
        VStack(spacing: Look.Space.m) {
            Text(title).sailTitle(.heading).foregroundStyle(Color(look.text))
            Text(words).sailText(.small).foregroundStyle(Color(look.textSecondary)).multilineTextAlignment(.center)
            if let action {
                Button(action: perform) {
                    Text(action)
                        .sailText(.labelStrong)
                        .foregroundStyle(Color(look.onInverse))
                        .padding(.horizontal, Look.Space.l)
                        .frame(minHeight: Look.Size.bar)
                        .background(Color(look.inverse), in: RoundedRectangle(cornerRadius: Look.Corner.box))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(Look.Space.xxl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The bar's head: the channel's name with the small chevron that says it opens the channel's menu, and under it the view shown, each
/// one line; a finger's height at the least, pressed anywhere in it.
private struct ChannelHead: View {
    let name: String
    let view: String
    @Environment(\.look) private var look

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Look.Space.xs) {
                BarTitle("# " + name)
                Image(systemName: Symbol.chevronDown.rawValue)
                    .sailSymbol(.xs, weight: .semibold)
                    .foregroundStyle(Color(look.textSecondary))
            }
            Text(view)
                .sailText(.small)
                .foregroundStyle(Color(look.textSecondary))
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, minHeight: Look.Size.bar, alignment: .leading)
        .contentShape(Rectangle())
    }
}

/// The head pressed: dimmed while held, as the system's bar items are.
private struct ChannelHeadPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? Look.dim : 1)
    }
}
