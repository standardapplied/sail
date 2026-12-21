import SailAPI
import SailDesign
import SailPanels
import SailPhoneSession
import SailSession
import SailTouchLook
import SwiftUI

/// What a channel's page is made of, apart from how it draws: its rows (those the person started and the server has not answered
/// first, then newest activity first), whether older are left to read, why a read failed, and how many people are in it.
struct ChannelPage: Equatable {
    enum Phase: Equatable {
        case loading
        case failed(String, again: Bool)
        case empty
        case rows
    }

    let name: String
    let rows: [ThreadRowFacts]
    let more: Bool
    let people: Int
    let phase: Phase
    /// A read of a further page failed: said under the rows, with the way to ask again.
    let pageFailed: Bool

    init(rows: [ThreadRowFacts]?, failed: SailError?, more: Bool, people: Int, name: String) {
        self.name = name
        self.rows = rows ?? []
        self.more = more
        self.people = people
        pageFailed = rows != nil && failed != nil
        switch (rows, failed) {
        case (nil, let error?): phase = .failed(error.description, again: error.mayTryAgain)
        case (nil, nil): phase = .loading
        case let (rows?, _): phase = rows.isEmpty && !more ? .empty : .rows
        }
    }

    init(_ screen: ChannelScreen?, name: String) {
        self.init(rows: screen?.rows, failed: screen?.failed, more: screen?.more ?? false, people: screen?.people ?? 0, name: name)
    }
}

/// A channel's page, where its name is chosen in the drawer: its threads as rows (the same state glyphs as the drawer's), the
/// newest activity first, older ones read as the person reaches the end, and the pencil that starts a new thread in it. A row opens
/// the thread over the page.
public struct ChannelScreenView: View {
    private struct Route: Hashable {
        let thread: String
    }

    let session: PhoneSession
    let channel: Channel
    @State private var opened: Route?
    @State private var composing = false
    @Environment(\.look) private var look

    public init(session: PhoneSession, channel: Channel) {
        self.session = session
        self.channel = channel
    }

    public var body: some View {
        Watching(session, [.threads, .me, .connection]) { store in
            let page = ChannelPage(store.channelScreen(channel.id, now: Date()), name: channel.name)
            content(page)
        }
        .background(Color(look.surface))
        .navigationTitle("# " + channel.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { composing = true } label: { Image(systemName: "square.and.pencil") }
                    .accessibilityLabel("New thread")
                    .accessibilityIdentifier("channel-new-thread")
            }
        }
        .navigationDestination(item: $opened) { route in ThreadScreenView(session: session, thread: route.thread) }
        .sheet(isPresented: $composing) {
            NewThreadView(session: session, channel: channel.id, onStarted: { id in
                composing = false
                opened = Route(thread: id)
            }, onCancel: { composing = false })
        }
        .task(id: channel.id) { session.store.open(channel: channel.id) }
        .accessibilityIdentifier("channel-screen")
    }

    @ViewBuilder
    private func content(_ page: ChannelPage) -> some View {
        switch page.phase {
        case .loading:
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity).accessibilityLabel("Loading threads")
        case let .failed(why, again):
            message(PanelWords.cannotList, why, action: again ? Said.tryAgain : nil) { session.store.retry(.channel(channel.id)) }
        case .empty:
            message(PanelWords.noThreads, "Start one with the pencil.", action: "New thread") { composing = true }
        case .rows:
            list(page)
        }
    }

    private func list(_ page: ChannelPage) -> some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(page.rows, id: \.id) { facts in
                    row(facts)
                    Rectangle().fill(Color(look.separator)).frame(height: Look.hairline).padding(.leading, Look.Space.l)
                }
                if page.pageFailed {
                    footer(PanelWords.readFailed, action: Said.tryAgain)
                } else if page.more {
                    ProgressView()
                        .frame(maxWidth: .infinity, minHeight: Look.Size.bar)
                        .onAppear { session.store.more(channel: channel.id) }
                }
            }
        }
        .refreshable { session.store.retry(.channel(channel.id)) }
    }

    @ViewBuilder
    private func row(_ facts: ThreadRowFacts) -> some View {
        switch facts.key {
        case let .thread(id):
            Button { opened = Route(thread: id) } label: { ThreadListRow(facts: facts).equatable() }
                .buttonStyle(.plain)
        case let .starting(client):
            ThreadListRow(facts: facts).equatable()
                .opacity(0.7)
                .contextMenu {
                    if facts.offer == .askAgain { Button("Ask again", systemImage: "arrow.clockwise") { session.store.retry(client) } }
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
                        .foregroundStyle(Color(look.onAccent))
                        .padding(.horizontal, Look.Space.l)
                        .frame(minHeight: Look.Size.bar)
                        .background(Color(look.accent), in: RoundedRectangle(cornerRadius: Look.Corner.box))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(Look.Space.xxl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
