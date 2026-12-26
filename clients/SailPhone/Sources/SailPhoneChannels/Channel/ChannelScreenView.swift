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

    /// The page's shape while its first page of threads is read: thread rows, as Working and Unread draw theirs.
    static let skeleton = [SkeletonRow](repeating: .page(glyph: true), count: SkeletonMeasure.most)
    /// The rows that stand under Earlier while the next page is read.
    static let paging = [SkeletonRow](repeating: .page(glyph: true), count: 2)
}

/// What a channel's page says of its own.
enum ChannelPageWords {
    /// What VoiceOver hears while the first page of threads is read.
    static let reading = "Reading the threads"
}

/// A channel's page, where its name is chosen in the drawer: a routine's desk pinned first, then its threads in the groups of what they
/// ask of the person (Needs you, Working, Recent), the read ones of before folded behind Earlier, which opens them in place and reads
/// older ones as the person reaches the end; and the pencil that starts a new thread in it. A thread that moves between groups moves
/// calmly, and the line the person is reading stays where it is. A row opens the thread over the page, pushed on the shell's path.
/// The pile of its people and agents in the bar opens People and agents.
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
    private let peopleAdding: Bool
    /// The page opens its search as it first shows: the launch asked for it.
    @State private var searchOpens = false

    public init(session: PhoneSession, channel: Channel, earlierOpen: Bool = false) {
        self.init(session: session, channel: channel, launch: ChannelsLaunch(earlierOpen: earlierOpen))
    }

    init(session: PhoneSession, channel: Channel, launch: ChannelsLaunch) {
        self.session = session
        self.channel = channel
        _earlierOpen = State(initialValue: launch.earlierOpen)
        _people = State(initialValue: launch.members)
        peopleLarge = launch.membersLarge
        peopleAdding = launch.membersAdding
        _searchOpens = State(initialValue: launch.searchOpens)
    }

    public var body: some View {
        let _ = day
        Watching(session, [.threads, .me, .connection]) { store in
            let page = ChannelPage(store.channelScreen(channel.id, now: Date()), name: channel.name)
            content(page)
        }
        .background(Color(look.surface))
        .navigationTitle("# " + channel.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ChannelTitleMenu(name: channel.name) { shell?.push(.environment(channel.id)) }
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
        }
        .sheet(isPresented: $people) {
            PeopleSheet(session: session, place: .channel(channel.id), large: peopleLarge, adding: peopleAdding) { id in
                people = false
                shell?.push(.thread(id))
            }
        }
        .onAppear {
            guard searchOpens else { return }
            searchOpens = false
            shell?.push(.search(channel: channel.id))
        }
        .turnsWithTheDay($day)
        .task(id: channel.id) { session.store.open(channel: channel.id, active: true) }
        .onDisappear { session.store.unsort(channel: channel.id) }
        .accessibilityIdentifier("channel-screen")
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
                TouchLoader(ChannelPage.skeleton, waitsOn: PanelWords.waitingForServer, said: ChannelPageWords.reading) { arrived = true }
                    .padding(.horizontal, Look.Space.xl)
                    .padding(.top, Look.Space.s)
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
                    TouchSkeletonRows(ChannelPage.paging)
                        .padding(.horizontal, Look.Space.xl)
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

/// The channel's name in the bar, where the system puts a page's title, drawn as ``BarTitle`` with a small chevron after it: pressed,
/// the channel's menu, which holds what is the channel's own and too rare for the bar (its Environment, read here, changed on the Mac).
private struct ChannelTitleMenu: ToolbarContent {
    let name: String
    let environment: () -> Void

    var body: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            ChannelTitleButton(name: name, environment: environment)
        }
        .sharedBackgroundVisibility(.hidden)
    }
}

/// The title's menu as a view of its own: a menu that is a toolbar item's whole content the system turns into a bar button, which
/// sets its label in its own font and tints every part of it; inside a view, its label keeps the title's ink and the chevron's quiet one.
private struct ChannelTitleButton: View {
    let name: String
    let environment: () -> Void

    var body: some View {
        Menu {
            Button("Environment", systemImage: Symbol.environment.rawValue, action: environment)
                .accessibilityIdentifier("channel-environment")
        } label: {
            ChannelTitle(name: name)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .accessibilityLabel("# " + name)
        .accessibilityHint("Shows the channel’s menu")
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("channel-title")
    }
}

/// The bar's title with the chevron that says it opens a menu, a finger's height.
private struct ChannelTitle: View {
    let name: String
    @Environment(\.look) private var look

    var body: some View {
        HStack(spacing: Look.Space.xs) {
            BarTitle("# " + name)
            Image(systemName: Symbol.chevronDown.rawValue)
                .sailSymbol(.xs, weight: .semibold)
                .foregroundStyle(Color(look.textSecondary))
        }
        .frame(minHeight: Look.Size.bar)
        .contentShape(Rectangle())
    }
}
