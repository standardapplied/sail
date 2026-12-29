import SailAPI
import SailDesign
import SailPanels
import SailPhoneSession
import SailPhoneShell
import SailSession
import SailTouchChat
import SailTouchLook
import SwiftUI

/// What a channel's board shows of the store, apart from how it draws: being read (the board not held for this channel, or held
/// with no card yet and no failure), its first read failed, empty, or its list (``BoardList``), with whether a later read failed.
struct BoardScreen {
    enum Phase: Equatable {
        case loading
        case failed(String, again: Bool)
        case empty
        case list
    }

    let phase: Phase
    let list: BoardList
    /// A read of a further page failed: said at the list's foot, with Try again.
    let pageFailed: Bool
    /// The next page to ask as the list's foot shows, by the server's token: it moves on with every page read, whatever the page
    /// brought.
    let paging: String?

    @MainActor
    init(_ store: SessionStore, channel: String, doneOpen: Bool) {
        let scope = BoardScope.channel(channel)
        guard let board = store.board, board.scope == scope, let me = store.me?.person.id else {
            (phase, list, pageFailed, paging) = (.loading, BoardList(cards: [], more: true, doneOpen: doneOpen, said: Self.said(store, channel, [])), false, nil)
            return
        }
        let cards = board.cards
        let failed = store.failed[.board(scope)] ?? store.failed[.cards(scope)]
        list = BoardList(cards: cards, more: board.more, doneOpen: doneOpen, said: Self.said(store, channel, cards, me: me))
        pageFailed = board.isRead && failed != nil && board.more
        paging = pageFailed || !list.pages ? nil : board.nextPage
        if cards.isEmpty, !board.isRead {
            phase = failed.map { .failed($0.description, again: $0.mayTryAgain) } ?? .loading
        } else {
            phase = list.isEmpty ? .empty : .list
        }
    }

    /// How the board's people and threads are said: the channel's members name them; a thread a task waits for (only those of
    /// `waited`, so nothing is read for a task no row names) is called by its card, or by its row in the channel's list, where either
    /// is held.
    @MainActor
    static func said(_ store: SessionStore, _ channel: String, _ cards: [BoardCard], me: String = "", waited: Set<String>? = nil) -> TaskSaid {
        let wanted = waited ?? Set(cards.flatMap(\.blockedBy))
        var titles: [String: String] = [:]
        if !wanted.isEmpty {
            for card in cards where wanted.contains(card.thread.id) { titles[card.thread.id] = ThreadWords.title(card.thread.title) }
            for thread in store.threads[channel] ?? [] where wanted.contains(thread.id) && titles[thread.id] == nil { titles[thread.id] = ThreadWords.title(thread.title) }
        }
        let members = store.members[channel] ?? []
        let agents = Set(members.filter { $0.kind == .known(.agent) || $0.kind == .known(.companyAgent) }.map(\.id))
        let named = Dictionary(members.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        return TaskSaid(
            me: me, name: { (id: String) -> String in named[id] ?? SessionStore.someone }, isAgent: { (id: String) -> Bool in agents.contains(id) },
            title: { (id: String) -> String? in titles[id] }
        )
    }

    /// The board's shape while its first page is read: a stage's head over rows, each where its row will stand.
    static let skeleton: [TouchSkeletonRow] = [.head, .thread, .thread, .head, .thread, .thread]
    /// The rows that stand at the list's foot while the next page is read.
    static let paging: [TouchSkeletonRow] = [.thread, .thread]
}

/// A channel's board, its second view: one list of its tasks under the heads of their stages in the server's order (Ready, In
/// progress, In review, then Done folded behind its count), a stage with no task not drawn; each row the task's thread, which it opens.
/// It reads the board as it shows and the next page as its foot shows, and the stream keeps it true through the store. Pulled, it reads
/// its first page again, the cards standing until it answers.
struct ChannelBoardView: View {
    let session: PhoneSession
    let channel: String
    @State private var doneOpen = false
    /// The skeleton showed while the board was first read: the rows fade in where it stood.
    @State private var arrived = false
    @Environment(\.look) private var look
    @Environment(\.phoneShell) private var shell
    @ScaledMetric(relativeTo: .body) private var slot = ThreadRowMeasure.markSlot

    var body: some View {
        Watching(session, [.board, .threads, .me, .connection]) { store in
            content(BoardScreen(store, channel: channel, doneOpen: doneOpen))
        }
        .task(id: channel) { session.store.open(board: .channel(channel)) }
        .accessibilityIdentifier("board-screen")
    }

    @ViewBuilder
    private func content(_ page: BoardScreen) -> some View {
        switch page.phase {
        case .loading:
            ScrollView {
                TouchLoader(rows: BoardScreen.skeleton, waitsOn: PanelWords.waitingForServer, said: TaskWords.reading) { arrived = true }
            }
        case let .failed(why, again):
            BoardMessage(title: PanelWords.cannotList, words: why, action: again ? Said.tryAgain : nil) { retry() }
                .transition(TouchLoader.arrival(arrived))
        case .empty:
            BoardMessage(title: TaskWords.empty, words: TaskWords.emptyBody, action: nil) {}
                .transition(TouchLoader.arrival(arrived))
        case .list:
            list(page)
                .transition(TouchLoader.arrival(arrived))
        }
    }

    private func list(_ page: BoardScreen) -> some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(page.list.items) { item($0) }
                if page.pageFailed {
                    Button { retry() } label: {
                        HStack {
                            Text(PanelWords.readFailed).sailText(.small).foregroundStyle(Color(look.error))
                            Text(Said.tryAgain).sailText(.small.weighted(.semibold)).foregroundStyle(Color(look.text))
                        }
                        .frame(maxWidth: .infinity, minHeight: Look.Size.bar)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.row)
                } else if let token = page.paging {
                    TouchSkeletonRows(rows: BoardScreen.paging)
                        .task(id: token) { session.store.moreCards() }
                }
            }
            .padding(.bottom, Look.Space.xl)
            .easesSteps(on: ListPlaces(folds: [doneOpen], rows: page.list.items.map(\.id)))
        }
        .refreshable { await readAgain() }
    }

    /// Pulled: the board's first page is read again, and the pull waits until it is held or its read has failed.
    private func readAgain() async {
        let store = session.store, scope = BoardScope.channel(channel)
        await PulledRead.wait(on: session, for: [.board, .connection], ask: { store.readBoardAgain() }, answered: {
            guard let board = store.board, board.scope == scope else { return true }
            return board.isRead || store.failed[.board(scope)] != nil
        })
    }

    @ViewBuilder
    private func item(_ item: BoardList.Item) -> some View {
        switch item {
        case let .head(stage, count, open):
            if let open {
                Button { doneOpen.toggle() } label: { BoardStageHead(stage: stage, count: count) }
                    .buttonStyle(.row)
                    .accessibilityValue(open ? "Shown" : "Folded")
                    .accessibilityIdentifier("board-done")
            } else {
                BoardStageHead(stage: stage, count: count)
            }
        case let .card(row):
            Button { shell?.push(.thread(row.id)) } label: { BoardRow(row: row).equatable() }
                .buttonStyle(.row)
                .accessibilityIdentifier("board-row")
        case let .fold(count):
            Button { doneOpen = true } label: {
                Text(TaskWords.showDone(count))
                    .sailText(.label)
                    .foregroundStyle(Color(look.textSecondary))
                    .padding(.leading, ThreadRowMeasure.inset + slot + ThreadRowMeasure.markGap)
                    .frame(maxWidth: .infinity, minHeight: Look.Size.bar, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.row)
            .accessibilityIdentifier("board-show-done")
        }
    }

    /// Try again: the first page where that failed, else the next.
    private func retry() {
        let scope = BoardScope.channel(channel)
        session.store.retry(session.store.failed[.board(scope)] == nil ? .cards(scope) : .board(scope))
    }
}

/// A stage's head: its glyph in the rows' mark slot, its name strong and, where it is known, its count, in the secondary ink, a
/// section's air above it. A header to VoiceOver.
private struct BoardStageHead: View {
    let stage: TaskStage
    let count: Int?
    @Environment(\.look) private var look
    @ScaledMetric(relativeTo: .body) private var slot = ThreadRowMeasure.markSlot

    var body: some View {
        HStack(spacing: ThreadRowMeasure.markGap) {
            StatusGlyphView(glyph: StatusGlyph(stage)).frame(width: slot, height: slot)
            HStack(alignment: .firstTextBaseline, spacing: Look.Space.s) {
                Text(stage.said).sailText(ThreadRowMeasure.headStyle)
                if let count { Text(String(count)).sailText(.small).monospacedDigit().foregroundStyle(Color(look.textTertiary)) }
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(Color(look.textSecondary))
        .padding(.horizontal, ThreadRowMeasure.inset)
        .padding(.top, ThreadRowMeasure.headTop)
        .padding(.bottom, ThreadRowMeasure.headBottom)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(count.map { "\(stage.said), \($0)" } ?? stage.said)
        .accessibilityAddTraits(.isHeader)
    }
}

/// A task's row: its title, strong where it waits on the person, and under it its line where it has one, both lined up with the
/// stage's name; at its end "Needs you" in flare where it waits on the person (words, never a dot), then the mark of who holds it. One line stands a bar high, two a row of two lines. One element to VoiceOver.
struct BoardRow: View, Equatable {
    let row: BoardRowFacts
    @Environment(\.look) private var look
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .body) private var slot = ThreadRowMeasure.markSlot

    var body: some View {
        let stacked = typeSize.isAccessibilitySize
        HStack(spacing: Look.Space.m) {
            VStack(alignment: .leading, spacing: ThreadRowMeasure.between) {
                Text(row.title)
                    .sailText(row.needsYou ? .labelStrong : .label)
                    .foregroundStyle(Color(look.text))
                    .lineLimit(stacked ? 3 : 1)
                if let detail = row.detail {
                    Text(detail)
                        .sailText(.small)
                        .foregroundStyle(Color(look.textSecondary))
                        .lineLimit(stacked ? 3 : 1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if row.needsYou { NeedsYouWords() }
            if let mark = row.mark { TaskMark(mark: mark) }
        }
        .padding(.leading, ThreadRowMeasure.inset + slot + ThreadRowMeasure.markGap)
        .padding(.trailing, ThreadRowMeasure.inset)
        .padding(.vertical, ThreadRowMeasure.vertical)
        .frame(minHeight: row.detail == nil ? Look.Size.bar : Look.Size.rowTwoLine)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.spoken)
        .accessibilityAddTraits(.isButton)
    }

    nonisolated static func == (lhs: BoardRow, rhs: BoardRow) -> Bool {
        lhs.row == rhs.row
    }
}

/// Who holds a task, as a row's end and a sheet's row draw them: a person's disc or an agent's square, no edge round either.
struct TaskMark: View {
    let mark: BoardRowFacts.Mark
    var side = Look.Size.touchRowAvatar

    var body: some View {
        switch mark {
        case let .person(name): PersonDisc(name: name, side: side)
        case let .agent(name): AgentMark(name: name, side: side)
        }
    }
}

/// The board with nothing to list: what is so, why, and the way on where there is one, centred where the list would stand.
private struct BoardMessage: View {
    let title: String
    let words: String
    let action: String?
    let perform: () -> Void
    @Environment(\.look) private var look

    var body: some View {
        VStack(spacing: Look.Space.m) {
            Text(title).sailTitle(.heading).foregroundStyle(Color(look.text))
            Text(words).sailText(.small).foregroundStyle(Color(look.textSecondary)).multilineTextAlignment(.center)
            if let action {
                Button(action, action: perform)
                    .buttonStyle(CardButtonStyle(kind: .primary, look: look))
                    .fixedSize()
            }
        }
        .padding(Look.Space.xxl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("board-message")
    }
}
