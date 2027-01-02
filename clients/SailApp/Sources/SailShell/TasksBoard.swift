import SailAPI
import SailControls
import SailDesign
import SailLook
import SailPanels
import SwiftUI

/// Tasks' main surface across the whole card (``TasksModel``): a header bar saying Tasks, a hairline under it, and the board of every
/// channel, its columns side by side, each a share of the room between a column's least and most, scrolling sideways where they do
/// not fit; each column its head (its glyph, its name and, once every card of it is read, its count) over its cards, which scroll.
/// While it is first read, the heads over a skeleton of their cards (DESIGN-SYSTEM.md section 3.6, "Every wait": Tasks), which
/// VoiceOver hears as Reading tasks, the cards fading in where it showed; where a later read failed, why, with Try again, over the columns. Empty, or failed at
/// first, the columns are not drawn: the main surface says so in their place (``ChannelsView``). The board holds the keys: ↑ and ↓
/// walk a column, ← and → the columns, mirrored right to left, and Return opens the card they stand on, which carries the focus
/// ring once the keys are used and never after a click.
package struct TasksBoard: View {
    let model: TasksModel
    /// Whether the first read's skeleton showed: its cards then fade in where it stood (``Kit/arrival(_:)``).
    @State private var arrived = false
    @Environment(\.look) private var look

    package init(model: TasksModel) {
        self.model = model
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PageHead(BoardWords.tasks, detail: model.summary)
            switch model.shows {
            case let .reading(heads):
                Columns(columns: heads.map(Self.head), model: model, reading: $arrived)
            case let .columns(columns, failed):
                if let failed { ReadFailed(error: failed, model: model) }
                Columns(columns: columns, model: model).transition(Kit.arrival(arrived))
            case .empty, .failed:
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(look.surface))
        .modifier(BoardKeys(model: model))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(ShellIDs.tasks)
    }

    /// A column's head while the board is first read: its stage's glyph and name, and no count.
    private static func head(_ stage: Status) -> BoardColumnFacts {
        BoardColumnFacts(id: stage.said, title: stage.said, glyph: stage.glyph, tiles: [], more: true)
    }
}

/// Why a later read of the board failed, the kit's banner over the columns it holds, with what mends it where something does.
private struct ReadFailed: View {
    let error: SailError
    let model: TasksModel

    var body: some View {
        Kit.Banner(.error, title: BoardWords.readFailed, sentence: error.description) {
            if let mends = error.mends { Kit.Button(mends, size: .small) { model.tryAgain() } }
        }
        .accessibilityIdentifier(ShellIDs.tasksNote)
        .padding(.horizontal, BoardMeasure.inset)
        .padding(.top, Look.Space.m)
    }
}

/// The board's keys: given them each time the model asks, ↑ and ↓ walk a column, ← and → the columns, mirrored right to left, and
/// Return opens the card they stand on.
private struct BoardKeys: ViewModifier {
    let model: TasksModel
    @Environment(\.layoutDirection) private var direction
    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        content
            .focusable()
            .focusEffectDisabled()
            .focused($focused)
            .onChange(of: model.keysAsked) { focused = true }
            .simultaneousGesture(TapGesture().onEnded { model.pointed() })
            .onKeyPress(.upArrow) { walked(.up) }
            .onKeyPress(.downArrow) { walked(.down) }
            .onKeyPress(.leftArrow) { walked(direction == .leftToRight ? .before : .after) }
            .onKeyPress(.rightArrow) { walked(direction == .leftToRight ? .after : .before) }
            .onKeyPress(.return) {
                model.openKeyed()
                return .handled
            }
    }

    /// A card Tab reached gives the keys back to the board, so one card alone carries the ring as they walk on.
    private func walked(_ walk: TasksModel.Walk) -> KeyPress.Result {
        focused = true
        model.walk(walk)
        return .handled
    }
}

/// Tasks' board in the look the window is drawn in: what ``ChannelsView`` hosts.
struct TasksSurface: View {
    let shell: ShellModel
    let model: TasksModel

    var body: some View {
        TasksBoard(model: model).environment(\.look, shell.look)
    }
}

/// The columns side by side, each a share of the room inside the board's inset between a column's least and most; sideways they
/// scroll where they take more than the room, and drawn offscreen, where no AppKit-backed scroller draws, they stand in a row.
/// `reading`: the board is first read, each column a skeleton of its cards, told whether that skeleton showed.
private struct Columns: View {
    let columns: [BoardColumnFacts]
    let model: TasksModel
    var reading: Binding<Bool>?
    @Environment(\.drawsOffscreen) private var offscreen

    var body: some View {
        GeometryReader { room in
            let width = BoardMeasure.columnWidth(Double(room.size.width), count: columns.count)
            let row = HStack(alignment: .top, spacing: BoardMeasure.columnGap) {
                ForEach(Array(columns.enumerated()), id: \.element.id) { index, column in
                    ColumnView(column: column, model: model, reading: reading.map { (first: index == 0, shown: $0) }).frame(width: width)
                }
            }
            .padding(.horizontal, BoardMeasure.inset)
            .frame(minWidth: Double(room.size.width), maxHeight: .infinity, alignment: .topLeading)
            if offscreen {
                row
            } else {
                ScrollView(.horizontal) { row.frame(height: Double(room.size.height)) }.scrollIndicators(.automatic)
            }
        }
    }
}

/// A column: its head (its name as an eyebrow and, once every card of it is read, its count) over its cards, which scroll, and at
/// its foot Show more while the next page may hold more of it, read as it comes into sight, or Not loaded yet while the pages read
/// reach none of it. While the board is first read, a skeleton of its cards under its head: the board is one region, so one
/// loader, the first column's, keeps the wait (nothing for ``Look/Timing/skeletonDelay``, VoiceOver's Reading tasks, the one
/// slow line) and the other columns' bars show with it.
private struct ColumnView: View {
    /// A card's shape, three to a column: its glyph, its title, and its claim's line under it.
    static let skeleton = Array(repeating: SkeletonRow.twoLine, count: 3)

    let column: BoardColumnFacts
    let model: TasksModel
    var reading: (first: Bool, shown: Binding<Bool>)?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Look.Space.s) {
                Eyebrow(column.title)
                if !column.more { Kit.Count(column.tiles.count) }
            }
            .frame(height: BoardMeasure.head)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            if let reading {
                if reading.first {
                    Kit.Loader(Self.skeleton, waitsOn: PanelWords.waitingForServer, said: BoardWords.reading, identifier: ShellIDs.tasksLoader) { reading.shown.wrappedValue = true }
                        .onAppear { reading.shown.wrappedValue = false }
                } else {
                    Kit.SkeletonRows(Self.skeleton, pulses: reading.shown.wrappedValue)
                        .opacity(reading.shown.wrappedValue ? 1 : 0)
                        .animation(KitMotion.leave(Look.Timing.fade), value: reading.shown.wrappedValue)
                }
            } else {
                cards
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(column.title)
    }

    /// The cards, scrolling, and scrolled to the one the keys walk to. A scroll view cuts off what is past its edges, so it is
    /// wider and taller than the column by the focus ring's reach, and each row holds that much room above and below it, out of the
    /// gap between cards: the cards stand where they would without either, the ring is whole on every side, and a row scrolled to
    /// brings its ring with it.
    private var cards: some View {
        ScrollViewReader { scroll in
            scrolled
                .onChange(of: model.ringed) { _, id in
                    if let id, column.tiles.contains(where: { $0.id == id }) { scroll.scrollTo(id) }
                }
        }
        .padding([.top, .horizontal], -Halo.reach)
    }

    private var scrolled: some View {
        Scrolls {
            LazyVStack(alignment: .leading, spacing: BoardMeasure.cardGap - 2 * Halo.reach) {
                ForEach(column.tiles, id: \.id) { TaskCard(tile: $0, model: model).padding(.vertical, Halo.reach) }
                if column.asks {
                    Kit.RowNote(BoardWords.showMore, level: 0, identifier: ShellIDs.tasksMore, press: model.more)
                        .padding(.vertical, Halo.reach)
                        .onScrollVisibilityChange { shown in
                            if shown { model.more() }
                        }
                } else if column.more, column.tiles.isEmpty {
                    Kit.RowNote(BoardWords.notLoadedYet, level: 0, identifier: "").padding(.vertical, Halo.reach)
                }
            }
            .padding(.horizontal, Halo.reach)
            .padding(.bottom, BoardMeasure.inset - Halo.reach)
        }
    }
}

/// A task's card, the kit's (``Kit/Card``): its agent's state's glyph and its title on up to two lines, then `# channel` and its claim
/// (whom an ask waits on too), and who claimed it at its foot. A click opens its thread; its ⋯ under the pointer or with the keys,
/// its right-click menu and VoiceOver offer what the person may do with its task. The keys' card carries the focus ring; dimmed and
/// offering nothing while a write of it is under way; under it, a write that failed, with Discard or Ask again.
private struct TaskCard: View {
    let tile: BoardTileFacts
    let model: TasksModel

    var body: some View {
        VStack(alignment: .leading, spacing: BoardMeasure.cardGap) {
            Kit.Card(
                glyph: tile.card.status?.glyph, said: tile.card.status?.said ?? "", title: tile.card.title, claim: claim, assignee: tile.card.claimant,
                more: tile.offers.isEmpty ? nil : .more(TaskOffer.items(tile.offers), tip: BoardWords.taskActions) { id in
                    if let offer = tile.offers.first(where: { $0.id == id }) { model.act(offer, on: tile.id) }
                },
                keyed: tile.id == model.ringed, off: tile.pending, press: { model.choose(tile.id) },
                tabbed: { model.stand(on: tile.id) }
            )
            .accessibilityLabel(tile.voice)
            .accessibilityAddTraits(tile.id == model.ringed ? .isSelected : [])
            .accessibilityActions {
                if !tile.pending {
                    ForEach(tile.offers, id: \.self) { offer in SwiftUI.Button(offer.title) { model.act(offer, on: tile.id) } }
                }
            }
            .accessibilityIdentifier(ShellIDs.task(tile.id))
            switch tile.outcome {
            case let .refused(words)?:
                Kit.RowNote(words, level: 0, failed: true, action: ThreadWords.discard, identifier: ShellIDs.taskNote(tile.id)) { model.discard(tile.id) }
            case .unconfirmed?:
                Kit.RowNote("\(BoardWords.notConfirmed). \(BoardWords.notKnown)", level: 0, action: ThreadWords.askAgain, identifier: ShellIDs.taskNote(tile.id)) {
                    model.again(tile.id)
                }
            case nil:
                EmptyView()
            }
        }
    }

    /// Its second line: its channel, then its claim.
    private var claim: String {
        [tile.channel.map { BoardWords.channel($0.name) }, tile.card.claim].compactMap(\.self).joined(separator: " · ")
    }
}
