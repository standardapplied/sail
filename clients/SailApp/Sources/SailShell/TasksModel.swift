import Observation
import SailAPI
import SailControls
import SailDesign
import SailSession

/// Tasks (DESIGN-SYSTEM.md section 4: no side panel, the board across channels takes the full card): the board of every channel
/// as the store holds it open (``SessionStore/open(board:)`` with ``BoardScope/everyChannel``), said as a channel's board is
/// (``BoardFacts``), each card naming its channel; while the sign-in the server ended, why it cannot be read. The card the keys
/// stand on (``keyed``) is the one chosen: ↑ and ↓ walk its column's cards, the column before and after are reached by
/// ``walk(_:)``'s ``Walk/before`` and ``Walk/after`` (← and →, mirrored right to left by its view), and Return opens its thread in
/// its channel, as a click on a card does (``onOpen``). A card's menu sends what it offers as the channel's board sends it, and Ask
/// again or Discard a write of it that failed; the column the pages read end in reads the next page, and Try again reads again
/// what failed. It reads nothing itself: the store's stream keeps it live.
@Observable
@MainActor
package final class TasksModel {
    /// A move of the keys across the board: to the card above or below in its column, or to the column before or after, in the
    /// reading direction.
    package enum Walk: Sendable {
        case up, down, before, after
    }

    package private(set) var shows = BoardShows.reading(BoardColumns.order.map(Status.init))
    /// The card the keys stand on, by its thread's id: the one chosen.
    package private(set) var keyed: String?
    /// Whether the keys have been used on the board since the person came to it or last clicked there: only then is ``keyed`` marked.
    private var byKeys = false
    /// The card that carries the focus ring: the one the keys stand on, once the person has used them.
    package var ringed: String? { byKeys ? keyed : nil }
    /// How many times the board was given the keys (``takeKeys()``): each time it takes them.
    package private(set) var keysAsked = 0

    /// The store of the person signed in, whose board it shows and acts on.
    @ObservationIgnored var store: SessionStore?
    /// A card chosen: its thread, by its channel and its id, to be opened.
    @ObservationIgnored var onOpen: @MainActor (_ channel: String, _ thread: String) -> Void = { _, _ in }
    /// Sign in again pressed where the server ended the sign-in.
    @ObservationIgnored var onSignInAgain: @MainActor () -> Void = {}

    package init() {}

    /// The board drawn again as the store holds it now.
    func draw() {
        show(Self.shows(of: store))
    }

    /// The board as `shows` says.
    package func show(_ shows: BoardShows) {
        if shows != self.shows { self.shows = shows }
    }

    /// What the board shows of `store`: why it cannot be read while the sign-in ended; else the board of every channel.
    static func shows(of store: SessionStore?) -> BoardShows {
        if store?.connection == .signedOut { return .failed(.signIn(.ended)) }
        return BoardFacts.shows(of: store, .everyChannel)
    }

    /// The columns shown, none while the board is read, empty or failed.
    package var columns: [BoardColumnFacts] {
        if case let .columns(columns, _) = shows { columns } else { [] }
    }

    /// The card of thread `id`, wherever it stands.
    package func tile(_ id: String) -> BoardTileFacts? {
        columns.lazy.flatMap(\.tiles).first { $0.id == id }
    }

    /// A card clicked: chosen and its thread opened, and no ring drawn.
    package func choose(_ id: String) {
        pointed()
        open(id)
    }

    /// The board clicked: the ring goes until a key is pressed again. The keys still stand where they did.
    package func pointed() {
        byKeys = false
    }

    /// Tab reached card `id`: the keys stand on it.
    package func stand(on id: String) {
        keyed = id
        byKeys = true
    }

    /// The card's thread opened in its channel, unless a write of it is under way.
    private func open(_ id: String) {
        guard let tile = tile(id), !tile.pending, let channel = tile.channel else { return }
        keyed = id
        onOpen(channel.id, id)
    }

    /// Tasks entered by the person (the rail, the jump field, Back and Forward): the board takes the keys, with no ring until one
    /// is pressed.
    package func takeKeys() {
        pointed()
        keysAsked += 1
    }

    /// The keys moved `walk` from the card they stand on; to the first card of the first column that holds one where they stand on
    /// none (or on a card no longer shown). They stop at the board's edges; a column with no card is passed over, and the card
    /// reached in another column is the one at the same place in it, or its last. The first key after a click or on coming to the
    /// board only marks the card they stand on, so the person sees where they are before they move.
    package func walk(_ walk: Walk) {
        let marked = byKeys
        byKeys = true
        let held = columns.map { $0.tiles.map(\.id) }.filter { !$0.isEmpty }
        guard let column = held.firstIndex(where: { $0.contains { $0 == keyed } }), let row = held[column].firstIndex(where: { $0 == keyed }) else {
            keyed = held.first?.first
            return
        }
        guard marked else { return }
        switch walk {
        case .up: keyed = held[column][max(row - 1, 0)]
        case .down: keyed = held[column][min(row + 1, held[column].count - 1)]
        case .before, .after:
            let next = column + (walk == .before ? -1 : 1)
            guard held.indices.contains(next) else { return }
            keyed = held[next][min(row, held[next].count - 1)]
        }
    }

    /// Return: the card that carries the ring opened; nothing where none does, so a card the person cannot see marked is not opened.
    package func openKeyed() {
        guard let keyed = ringed else { return }
        open(keyed)
    }

    /// An item of thread `id`'s card's menu chosen: sent as the channel's board sends it.
    package func act(_ offer: TaskOffer, on id: String) {
        store?.act(offer, on: id)
    }

    /// Ask again, under a card whose write is not known to have been taken.
    package func again(_ id: String) {
        store?.retry(task: id)
    }

    /// Discard, under a card whose write was refused.
    package func discard(_ id: String) {
        store?.discard(task: id)
    }

    /// The column the pages read end in scrolled to its end, or its Show more pressed: the next page asked, unless the last read of
    /// one failed, which Try again asks.
    package func more() {
        store?.moreCards(of: .everyChannel)
    }

    /// Try again where a read of the board failed, or Sign in again where the server ended the sign-in.
    package func tryAgain() {
        guard store?.connection != .signedOut else { return onSignInAgain() }
        store?.retry(board: .everyChannel)
    }

    /// What the board says, as the drive reads it: each column's name, its count once every card of it is read, and its cards
    /// (``BoardTileFacts/said``); or the one line it says in place of columns.
    /// The header's quiet line: how many cards across how many channels, once every column is read whole; nothing before.
    package var summary: String {
        guard case let .columns(columns, _) = shows, !columns.contains(where: \.more) else { return "" }
        let tiles = columns.flatMap(\.tiles)
        return BoardWords.across(tiles.count, channels: Set(tiles.compactMap(\.channel?.id)).count)
    }

    package var said: [String] {
        switch shows {
        case .reading: [BoardWords.reading]
        case .empty: [BoardWords.empty]
        case .failed: [BoardWords.failed]
        case let .columns(columns, _):
            columns.map { column in
                let head = column.title + (column.more ? "" : " \(column.tiles.count)")
                return column.tiles.isEmpty ? head : head + ": " + column.tiles.map(\.said).joined(separator: "; ")
            }
        }
    }
}
