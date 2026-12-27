import Foundation
import SailAPI

/// Which tasks a board holds: one channel's (its Board view), or those of every channel the person is in (the Tasks destination,
/// `GET /v1/tasks`), in the same order.
public enum BoardScope: Hashable, Sendable {
    case channel(String)
    case everyChannel

    /// Whether a task of `channel` is on a board of this scope.
    public func covers(_ channel: String) -> Bool {
        switch self {
        case let .channel(id): id == channel
        case .everyChannel: true
        }
    }
}

/// A board as the store holds it, of one channel or of every channel the person is in (``BoardScope``): its cards in the server's
/// order, Ready, In progress, In review, then Done, each stage the one that entered it last first and two that entered it in the same
/// millisecond by their thread's id, greatest first, whatever their channel; a dropped task is on no board. Every card is placed by
/// its own task, so one whose stage changes moves at once to the top of its new column.
///
/// The pages read hold every card at or before the place of the last card of the last page read, `boundary`, and none after it:
/// those come with a later page, so a card that moves past the boundary is let go and one that moves above it is read alone and held.
/// Once no page is left there is no boundary, and the board holds every task of its scope the person sees. It is true at a cursor, as
/// every piece the store holds is, and at none while its first read is on its way or its read again failed.
///
/// What each card waits for is kept current as tasks change: a task is done or not as the newest event or read that told it said,
/// whether its card is held or not, and a card is blocked by each task it waits for that is not done, or that nothing has told of
/// yet. A read of a card says it of every task the card waits for (its `blocked_by`), and a `task.changed` of any task of the
/// channel says it of that task, so the server's events keep it whole; only a task newly waited for that no read or event has told
/// of is not known, and its thread is read alone for it.
public struct Board: Equatable, Sendable {
    /// Whether a task is done, as the event or read at `at` told it.
    struct Told: Equatable, Sendable {
        let done: Bool
        let at: Cursor
    }

    /// Where a card stands on the board: its stage's column (Ready's first), when it entered the stage to the millisecond, its
    /// thread's id.
    struct Place: Equatable, Sendable {
        let column: Int
        let stageAt: Int64
        let id: String

        /// The place of thread `id`'s `task`; none for a task on no board (dropped) or of a stage this app does not know.
        init?(_ task: ChannelThread.BoardTask?, of id: String) {
            guard let task, case let .known(stage) = task.stage, let column = BoardColumns.order.firstIndex(of: stage) else { return nil }
            self.column = column
            stageAt = Int64((task.stageAt.timeIntervalSince1970 * 1000).rounded())
            self.id = id
        }

        /// Whether this place comes before `other` on the board.
        func precedes(_ other: Place) -> Bool {
            if column != other.column { return column < other.column }
            if stageAt != other.stageAt { return stageAt > other.stageAt }
            return other.id.utf8.lexicographicallyPrecedes(id.utf8)
        }
    }

    /// How many times a thread read alone for what it says of its task may fail before the board asks it no more, until it is read
    /// again.
    static let readsOfAThread = 3

    public let scope: BoardScope
    var threads: [ChannelThread] = []
    /// The token of the page after those held, as the server gave it; none after the last.
    var next: String?
    /// The place of the last card of the last page read, while a page is left after it.
    var boundary: Place?
    var at: Cursor?
    var told: [String: Told] = [:]
    /// The newest cursor at which the person joined a channel, on the board of every channel: a read from below it misses that
    /// channel's tasks.
    var joinedAt: Cursor?
    /// How many reads of each thread read alone for its task failed since the board was last read.
    var failedReads: [String: Int] = [:]
    /// Each person a page of every channel's tasks or a `task.changed` named, by id: a name stays once told, as the server names one
    /// who left too.
    var names: [String: String] = [:]

    init(scope: BoardScope) {
        self.scope = scope
    }

    /// Whether the cards are held at a cursor: read, and not failed since.
    public var isRead: Bool {
        at != nil
    }

    /// Whether a page of cards is left to read (``SessionStore/moreCards()``).
    public var more: Bool {
        next != nil
    }

    /// The token of the page after those held, as the server gave it; none after the last. A screen asks for the next page each time
    /// it changes, so a page that brings no card it shows still moves the list on.
    public var nextPage: String? {
        next
    }

    /// The cards held, in the board's order, each with the tasks it waits for that are not done.
    public var cards: [BoardCard] {
        threads.map { BoardCard(thread: $0, blockedBy: blockers(of: $0.task)) }
    }

    /// The board as its screen draws it for `person`: what waits on them, then a column a stage.
    public func columns(for person: String) -> BoardColumns {
        let mine = cards.filter { $0.thread.task?.waitsOn == person }
        let others = cards.filter { $0.thread.task?.waitsOn != person }
        return BoardColumns(
            needsYou: mine,
            stages: BoardColumns.order.map { stage in BoardColumns.Column(stage: stage, cards: others.filter { $0.thread.task?.stage == .known(stage) }) }
        )
    }

    /// What the server named person `id` on this board; nil when it named them nowhere (a channel's board names no one: its members
    /// do).
    public func name(of id: String) -> String? {
        names[id]
    }

    /// The people a page or an event named, kept by id.
    mutating func learn(_ people: [Me.Person]?) {
        for person in people ?? [] { names[person.id] = person.name }
    }

    /// The tasks `task` waits for that are not done, or that nothing has told of.
    func blockers(of task: ChannelThread.BoardTask?) -> [String] {
        (task?.waitsFor ?? []).filter { told[$0]?.done != true }
    }

    /// The tasks `task` waits for that nothing has told of and whose reads have not failed too often to ask again.
    func untold(_ task: ChannelThread.BoardTask) -> [String] {
        task.waitsFor.filter { told[$0] == nil && failedReads[$0, default: 0] < Self.readsOfAThread }
    }

    /// Whether a card at `place` is among those the pages read list: at or before the boundary, or anywhere once none is left.
    func holds(_ place: Place) -> Bool {
        boundary.map { !$0.precedes(place) } ?? true
    }

    /// Thread `id`'s task as told at `cursor`, unless a later read or event told of it already.
    mutating func hear(_ task: ChannelThread.BoardTask, of id: String, at cursor: Cursor) {
        tell(id, done: task.stage == .known(.done), at: cursor)
    }

    /// What a page read at `cursor` says of `card`: its own task, and whether each task it waits for is done.
    mutating func learn(_ card: BoardCard, at cursor: Cursor) {
        guard let task = card.thread.task else { return }
        hear(task, of: card.thread.id, at: cursor)
        for waited in task.waitsFor { tell(waited, done: !card.blockedBy.contains(waited), at: cursor) }
    }

    /// `thread` as its card, in its place: let go when its task is on no board, or when its place is past the boundary.
    mutating func place(_ thread: ChannelThread) {
        threads.removeAll { $0.id == thread.id }
        guard let place = Place(thread.task, of: thread.id), holds(place) else { return }
        threads.insert(thread, at: threads.firstIndex { other in Place(other.task, of: other.id).map { place.precedes($0) } ?? true } ?? threads.count)
    }

    mutating func remove(_ id: String) {
        threads.removeAll { $0.id == id }
    }

    /// Every card of `channel` let go: the person is no longer in it.
    mutating func remove(channel: String) {
        threads.removeAll { $0.channelID == channel }
    }

    /// The page that ends the pages held: what is left after it, and where the last of its cards this app can place stands. A page
    /// with none it can place (each of a stage it does not know) leaves the boundary as it was: it is never taken away while a page is
    /// left, which would hold cards past the pages read.
    mutating func ends(with page: BoardPage) {
        next = page.next
        guard page.next != nil else { return boundary = nil }
        boundary = page.cards.lazy.reversed().compactMap { Place($0.thread.task, of: $0.thread.id) }.first ?? boundary
    }

    private mutating func tell(_ id: String, done: Bool, at cursor: Cursor) {
        guard told[id].map({ $0.at <= cursor }) ?? true else { return }
        told[id] = Told(done: done, at: cursor)
    }
}

/// A board as its screen draws it: the tasks that wait on the person (Needs you, a field of a task and not a stage: each keeps its
/// stage and its claim, and is shown there alone), then a column for each stage a task moves through, Ready, In progress, In review
/// and Done, each in the board's order.
public struct BoardColumns: Equatable, Sendable {
    public struct Column: Equatable, Sendable {
        public let stage: TaskStage
        public let cards: [BoardCard]
    }

    /// The stages a column is drawn for, in order.
    public static let order: [TaskStage] = [.ready, .inProgress, .inReview, .done]

    public let needsYou: [BoardCard]
    public let stages: [Column]
}
