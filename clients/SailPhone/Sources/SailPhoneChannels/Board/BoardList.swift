import SailAPI
import SailDesign
import SailSession

/// One task on the phone's board, as its row says it: its thread's title; a second line only where there is something to say (whom
/// it waits on, what it waits for that is not done); the mark of who holds it (the claimant while in progress, the accountable person
/// in review, none else); and whether it waits on the person, which alone draws the flare.
struct BoardRowFacts: Equatable, Identifiable {
    enum Mark: Equatable {
        case person(String)
        case agent(String)
    }

    let id: String
    let title: String
    let detail: String?
    let mark: Mark?
    let needsYou: Bool
    /// What VoiceOver reads of the row: its title, its line's parts, who holds it, and that it needs the person.
    let spoken: String

    init(_ card: BoardCard, said: TaskSaid) {
        let thread = card.thread, task = thread.task
        let stage: TaskStage? = if case let .known(stage)? = task?.stage { stage } else { nil }
        id = thread.id
        title = ThreadWords.title(thread.title)
        let waits = task?.waitsOn.map { TaskWords.waitingOn(said.short($0)) }
        let blocked = stage == .done ? nil : said.waited(card.blockedBy).map(TaskWords.waitsFor)
        let parts = [waits, blocked].compactMap(\.self)
        detail = parts.isEmpty ? nil : parts.joined(separator: " · ")
        let holder: String? = switch stage {
        case .inProgress?: task?.claimant
        case .inReview?: task?.accountable
        default: nil
        }
        mark = holder.map(said.mark)
        needsYou = task?.waitsOn == said.me
        let holds: String? = holder.map { id in
            let who = id == said.me ? TaskWords.you : said.named(id)
            return stage == .inReview ? TaskWords.reviews(who, me: id == said.me) : TaskWords.holds(who, me: id == said.me)
        }
        spoken = ([title] + parts + [holds, needsYou ? TaskWords.needsYou : nil].compactMap(\.self)).joined(separator: ", ")
    }
}

/// A channel's board on the phone as one list, a pure function of the cards the store holds (in the server's order): a stage's head
/// with its count, then its cards, each stage drawn only where it holds one; Done folded behind "Show 14 done" until it is opened (its
/// head then says no count, which the fold says). While
/// pages are left a stage's count is known only once a card of a later stage is held (the board's order), and Done's not at all; the
/// next page is asked as the list's foot shows, but not while what it would bring stands behind Done's fold.
struct BoardList: Equatable {
    enum Item: Equatable, Identifiable {
        /// A stage's head: its count where it is known, and, for Done, whether it is open.
        case head(TaskStage, count: Int?, open: Bool?)
        case card(BoardRowFacts)
        /// Done's fold, with how many it holds where that is known.
        case fold(count: Int?)

        var id: String {
            switch self {
            case let .head(stage, _, _): "head." + stage.rawValue
            case let .card(row): row.id
            case .fold: "fold"
            }
        }
    }

    let items: [Item]
    /// The next page is asked as the list's foot shows.
    let pages: Bool
    /// No card is held and none is left to read.
    let isEmpty: Bool

    init(cards: [BoardCard], more: Bool, doneOpen: Bool, said: TaskSaid) {
        let order = BoardColumns.order
        var byStage: [TaskStage: [BoardCard]] = [:]
        for card in cards {
            guard case let .known(stage)? = card.thread.task?.stage, order.contains(stage) else { continue }
            byStage[stage, default: []].append(card)
        }
        let held = order.filter { byStage[$0] != nil }
        let last = held.last
        var items: [Item] = []
        for stage in held {
            let shown = byStage[stage] ?? []
            let later = order.drop { $0 != stage }.dropFirst().contains { byStage[$0] != nil }
            let count: Int? = !more || later ? shown.count : nil
            if stage == .done {
                items.append(.head(stage, count: doneOpen ? count : nil, open: doneOpen))
                if doneOpen {
                    items += shown.map { .card(BoardRowFacts($0, said: said)) }
                } else {
                    items.append(.fold(count: count))
                }
            } else {
                items.append(.head(stage, count: count, open: nil))
                items += shown.map { .card(BoardRowFacts($0, said: said)) }
            }
        }
        self.items = items
        pages = more && (doneOpen || last != .done)
        isEmpty = items.isEmpty && !more
    }
}
