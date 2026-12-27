import Foundation
import SailDesign
import SailSession

/// How a channel's page lays its threads out, from what it holds and nothing else: a pure function of its rows, run once each time
/// they change and never while the page scrolls.
///
/// - A routine's desk (``ThreadRowFacts/desk``) is pinned above everything, whatever it asks; it says that on its own row, and at
///   rest where its routine stands (``RoutineWords``), said as of the layout's `now`.
/// - Then the groups, in order, each thread in exactly one: **Needs you** (an ask or a task waits on the person; it wins over a turn),
///   **Working** (an agent's turn is open and nothing ranks above it), and **Recent**, everything else, the threads the person is
///   starting first, then newest activity first. No group has a head (owner, 27 Dec): each row says its own state on its line, so
///   the groups are an order and nothing more.
/// - Recent folds behind **Earlier**: it keeps every thread the person has not read and the first ``keptRead`` read ones whose
///   newest message is of the last ``recentDays`` days; every other read thread folds, as does one that holds no message. A thread
///   being started never folds. While older pages are left to read, Earlier stands at Recent's foot though nothing held folds
///   yet: they are behind it.
struct ChannelLayout: Equatable {
    enum Group: String, Equatable, CaseIterable, Sendable {
        case needsYou, working, recent

    }

    /// One line of the page, by an id that stays the thread's whichever group it moves to, so a move is a move.
    enum Item: Equatable, Identifiable {
        case thread(ChannelThreadLine)
        /// The fold at Recent's foot, open or not, with how many threads it holds where every page is read.
        case earlier(count: Int?, open: Bool)

        var id: String {
            switch self {
            case let .thread(line): line.id
            case .earlier: "earlier"
            }
        }
    }

    /// The read threads Recent keeps out of the fold, the newest first.
    static let keptRead = 5
    /// How many days back a read thread may stand in Recent unfolded.
    static let recentDays = 7.0

    let pinned: [ThreadRowFacts]
    /// Where each pinned desk's routine stands, in words, by the desk's id; none where nothing of it is known.
    let routines: [String: String]
    let needsYou: [ThreadRowFacts]
    let working: [ThreadRowFacts]
    let recent: [ThreadRowFacts]
    /// The threads Recent folds behind Earlier, newest activity first.
    let earlier: [ThreadRowFacts]
    /// Older pages are left to read: they stand behind Earlier too, so it shows no count.
    let more: Bool
    /// The person's name, whose mark leads a thread they are starting.
    let you: String?

    /// `rows` as a channel's page holds them (the threads being started first, then newest activity first), as of `now` read by
    /// `calendar`, with whether older pages are left to read.
    init(_ rows: [ThreadRowFacts], more: Bool, now: Date, calendar: Calendar = .current, you: String? = nil) {
        self.you = you
        var pinned: [ThreadRowFacts] = [], needsYou: [ThreadRowFacts] = [], working: [ThreadRowFacts] = []
        var recent: [ThreadRowFacts] = [], earlier: [ThreadRowFacts] = []
        let since = now.addingTimeInterval(-Self.recentDays * 86_400)
        var kept = 0
        for row in rows {
            switch (row.key, row.lead) {
            case (.thread, _) where row.desk != nil: pinned.append(row)
            case (_, .needsYou?): needsYou.append(row)
            case (_, .working?): working.append(row)
            case (.starting, nil): recent.append(row)
            case (.thread, nil) where row.row.new: recent.append(row)
            case (.thread, nil):
                guard kept < Self.keptRead, let at = row.at, at >= since else { earlier.append(row); continue }
                kept += 1
                recent.append(row)
            }
        }
        (self.pinned, self.needsYou, self.working, self.recent, self.earlier, self.more) = (pinned, needsYou, working, recent, earlier, more)
        routines = pinned.reduce(into: [:]) { words, desk in
            words[desk.id] = desk.routine.flatMap { RoutineWords.state(of: $0, now: now, calendar: calendar) }
        }
    }

    /// Whether Earlier stands at Recent's foot.
    var folds: Bool {
        !earlier.isEmpty || more
    }

    /// The page's lines, top to bottom, with Earlier open or not.
    func items(earlierOpen open: Bool) -> [Item] {
        var items = pinned.map { Item.thread(ChannelThreadLine($0, in: nil, routine: routines[$0.id], you: you)) }
        for (group, rows) in [(Group.needsYou, needsYou), (.working, working), (.recent, recent)] {
            items += rows.map { .thread(ChannelThreadLine($0, in: group, you: you)) }
        }
        guard folds else { return items }
        items.append(.earlier(count: more ? nil : earlier.count, open: open))
        if open { items += earlier.map { .thread(ChannelThreadLine($0, in: .recent, you: you)) } }
        return items
    }
}
