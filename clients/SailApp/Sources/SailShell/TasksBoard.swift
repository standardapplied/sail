import SailAPI
import SailControls
import SailDesign
import SailLook
import SwiftUI

/// Tasks' main surface across the whole card (``TasksModel``): a header bar saying Tasks, a hairline under it, and the board of every
/// channel, its columns side by side, each a share of the room between a column's least and most, scrolling sideways where they do
/// not fit; each column its head (its glyph, its name and, once every card of it is read, its count) over its cards, which scroll.
/// While it is first read, the heads alone; where a later read failed, why, with Try again, over the columns. Empty, or failed at
/// first, the columns are not drawn: the main surface says so in their place (``ChannelsView``). The board holds the keys: ↑ and ↓
/// walk a column, ← and → the columns, mirrored right to left, and Return opens the card they stand on.
package struct TasksBoard: View {
    let model: TasksModel
    @Environment(\.look) private var look

    package init(model: TasksModel) {
        self.model = model
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(BoardWords.tasks)
                .font(.interface(.labelStrong))
                .foregroundStyle(Color(look.text))
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, BoardMeasure.inset)
                .frame(maxWidth: .infinity, minHeight: Look.Size.bar, maxHeight: Look.Size.bar, alignment: .leading)
            Hairline(.across)
            switch model.shows {
            case let .reading(heads):
                Columns(columns: heads.map(Self.head), model: model)
            case let .columns(columns, failed):
                if let failed { ReadFailed(error: failed, model: model) }
                Columns(columns: columns, model: model)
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

/// Why a later read of the board failed, over the columns it holds, with what mends it where something does.
private struct ReadFailed: View {
    let error: SailError
    let model: TasksModel

    var body: some View {
        let mends = error.mends
        PanelNote(words: BoardWords.readFailed, failed: true, action: mends, id: ShellIDs.tasksNote, press: mends.map { _ in { model.tryAgain() } })
            .padding(.horizontal, BoardMeasure.inset)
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
            .onKeyPress(.upArrow) { walked(.up) }
            .onKeyPress(.downArrow) { walked(.down) }
            .onKeyPress(.leftArrow) { walked(direction == .leftToRight ? .before : .after) }
            .onKeyPress(.rightArrow) { walked(direction == .leftToRight ? .after : .before) }
            .onKeyPress(.return) {
                model.openKeyed()
                return .handled
            }
    }

    private func walked(_ walk: TasksModel.Walk) -> KeyPress.Result {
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
private struct Columns: View {
    let columns: [BoardColumnFacts]
    let model: TasksModel
    @Environment(\.drawsOffscreen) private var offscreen

    var body: some View {
        GeometryReader { room in
            let width = BoardMeasure.columnWidth(Double(room.size.width), count: columns.count)
            let row = HStack(alignment: .top, spacing: BoardMeasure.columnGap) {
                ForEach(columns, id: \.id) { ColumnView(column: $0, model: model).frame(width: width) }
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

/// A column: its head over its cards, which scroll, and at its foot Show more while the next page may hold more of it, read as it
/// comes into sight, or Not loaded yet while the pages read reach none of it.
private struct ColumnView: View {
    let column: BoardColumnFacts
    let model: TasksModel
    @Environment(\.look) private var look

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: RowStyle.gap) {
                if let glyph = column.glyph { GlyphView(glyph, side: StatusGlyph.side) }
                Text(column.title)
                    .font(.interface(BoardMeasure.headName))
                    .foregroundStyle(Color(look.text))
                    .lineLimit(1)
                    .truncationMode(.tail)
                if !column.more {
                    Text("\(column.tiles.count)")
                        .font(.digits(BoardMeasure.headCount))
                        .foregroundStyle(Color(look.textTertiary))
                }
            }
            .padding(.leading, BoardMeasure.headLeading)
            .frame(height: BoardMeasure.head)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            Scrolls {
                LazyVStack(alignment: .leading, spacing: BoardMeasure.cardGap) {
                    ForEach(column.tiles, id: \.id) { TaskCard(tile: $0, model: model) }
                    if column.asks {
                        PanelNote(words: BoardWords.showMore, failed: false, action: nil, id: ShellIDs.tasksMore, press: model.more)
                            .padding(.leading, BoardMeasure.headLeading)
                            .onScrollVisibilityChange { shown in
                                if shown { model.more() }
                            }
                    } else if column.more, column.tiles.isEmpty {
                        PanelNote(words: BoardWords.notLoadedYet, failed: false, action: nil, id: "", press: nil)
                            .padding(.leading, BoardMeasure.headLeading)
                    }
                }
                .padding(.bottom, BoardMeasure.inset)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(column.title)
    }
}

/// A task's card, as a channel's board draws its card (``BoardCardPaint``, ``BoardCardMeasure``): its title on up to two lines, its
/// agent's state's glyph at its trailing top where it has one, its word on hover, and at its foot its channel and its claim. A click
/// opens its thread; its menu, on a right-click and to VoiceOver, offers what the person may do with its task. Chosen where the keys
/// stand; dimmed and offering nothing while a write of it is under way; under it, a write that failed, with Discard or Ask again.
private struct TaskCard: View {
    let tile: BoardTileFacts
    let model: TasksModel

    var body: some View {
        VStack(alignment: .leading, spacing: BoardMeasure.cardGap) {
            Button { model.choose(tile.id) } label: { EmptyView() }
                .buttonStyle(CardStyle(tile: tile, chosen: tile.id == model.keyed))
                .disabled(tile.pending)
                .contextMenu { if !tile.pending { menu } }
                .accessibilityLabel(tile.voice)
                .accessibilityAddTraits(tile.id == model.keyed ? .isSelected : [])
                .accessibilityActions { if !tile.pending { menu } }
                .accessibilityIdentifier(ShellIDs.task(tile.id))
            switch tile.outcome {
            case let .refused(words)?:
                PanelNote(words: words, failed: true, action: ThreadWords.discard, id: ShellIDs.taskNote(tile.id)) { model.discard(tile.id) }
            case .unconfirmed?:
                PanelNote(words: "\(BoardWords.notConfirmed). \(BoardWords.notKnown)", failed: false, action: ThreadWords.askAgain, id: ShellIDs.taskNote(tile.id)) {
                    model.again(tile.id)
                }
            case nil:
                EmptyView()
            }
        }
    }

    /// What the person may do with its task, each group after a divider, those that take it away destructive.
    @ViewBuilder private var menu: some View {
        ForEach(Array(TaskOffer.actions(tile.offers) { model.act($0, on: tile.id) }.enumerated()), id: \.offset) { _, action in
            if action.startsGroup { Divider() }
            Button(action.title, role: action.destructive ? .destructive : nil) { action.run() }
        }
    }
}

/// A card's face in its state (``BoardCardPaint``): the hover fill under the pointer, the pressed fill while pressed, the chosen tile
/// where the keys stand, a box's corners and the strong hairline round it, its title at full weight chosen or under the pointer.
private struct CardStyle: ButtonStyle {
    let tile: BoardTileFacts
    let chosen: Bool

    func makeBody(configuration: Configuration) -> some View {
        CardFace(tile: tile, chosen: chosen, pressed: configuration.isPressed)
    }
}

private struct CardFace: View {
    let tile: BoardTileFacts
    let chosen: Bool
    let pressed: Bool
    @Environment(\.look) private var look
    @Environment(\.isEnabled) private var enabled
    @State private var hovering = false

    var body: some View {
        let paint = BoardCardPaint(BoardCardState(chosen: chosen, hovered: hovering, pressed: pressed, pending: !enabled), look: look)
        let shape = RoundedRectangle(cornerRadius: BoardCardMeasure.radius)
        VStack(alignment: .leading, spacing: BoardCardMeasure.between) {
            HStack(alignment: .top, spacing: BoardCardMeasure.glyphGap) {
                Text(tile.card.title)
                    .font(.interface(paint.strong ? BoardCardMeasure.title.weighted(.semibold) : BoardCardMeasure.title))
                    .foregroundStyle(Color(look.text))
                    .lineLimit(BoardCardMeasure.titleLines)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let status = tile.card.status {
                    GlyphView(status.glyph, side: StatusGlyph.side).help(status.said)
                }
            }
            foot
                .font(.interface(BoardCardMeasure.foot))
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .padding(BoardCardMeasure.padding + Look.hairline)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(shape.fill(paint.fill.map(Color.init) ?? .clear))
        .overlay(shape.strokeBorder(Color(paint.edge), lineWidth: Look.hairline))
        .contentShape(shape)
        .opacity(paint.opacity)
        .onHover { hovering = $0 }
    }

    /// Its foot: its channel in the tertiary ink, then its claim, in the secondary ink where someone holds it.
    private var foot: Text {
        let claim = Text(tile.card.claim).foregroundStyle(Color(tile.card.claimant == nil ? look.textTertiary : look.textSecondary))
        guard let channel = tile.channel else { return claim }
        let place = Text("\(BoardWords.channel(channel.name)) · ").foregroundStyle(Color(look.textTertiary))
        return Text("\(place)\(claim)")
    }
}
