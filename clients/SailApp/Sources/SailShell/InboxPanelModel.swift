import Foundation
import Observation
import SailAPI
import SailControls
import SailDesign
import SailSession

/// Which of the person's items the Inbox's side panel lists (DESIGN-SYSTEM.md section 4, `Open | Snoozed | Done`): the open ones and
/// the snoozed ones, both of the inbox's active list, or those marked done, a list of their own (WIRE.md 4h).
package enum InboxTab: String, CaseIterable, Sendable {
    case open, snoozed, done

    package var title: String {
        switch self {
        case .open: InboxWords.open
        case .snoozed: InboxWords.snoozed
        case .done: InboxWords.done
        }
    }

    /// The list of the store's its items are read from.
    package var list: InboxList {
        self == .done ? .done : .active
    }

    /// What the panel and the main surface say while it lists nothing.
    package var empty: (title: String, body: String) {
        switch self {
        case .open: (InboxWords.empty, InboxWords.emptyBody)
        case .snoozed: (InboxWords.noneSnoozed, InboxWords.noneSnoozedBody)
        case .done: (InboxWords.noneDone, InboxWords.noneDoneBody)
        }
    }
}

/// An item of the inbox as its row says it: its thread and channel, its kind (nil for one this app does not know), what its line
/// says, whether it is snoozed or done, whether its thread holds something the person has not read, the ways it may be snoozed now,
/// whether a write of it is under way, and what became of one that failed.
package struct InboxRowFacts: Equatable, Sendable {
    package let id: String
    package let channel: String
    package let thread: String
    package let kind: InboxKind?
    package let line: InboxLine
    package let snoozed: Bool
    package let done: Bool
    package let unread: Bool
    package let snoozes: [Snooze]
    package let pending: Bool
    package let outcome: WriteOutcome?

    package init(
        id: String, channel: String, thread: String, kind: InboxKind?, line: InboxLine, snoozed: Bool = false, done: Bool = false, unread: Bool = false,
        snoozes: [Snooze], pending: Bool = false, outcome: WriteOutcome? = nil
    ) {
        self.id = id
        self.channel = channel
        self.thread = thread
        self.kind = kind
        self.line = line
        self.snoozed = snoozed
        self.done = done
        self.unread = unread
        self.snoozes = snoozes
        self.pending = pending
        self.outcome = outcome
    }

    /// Whether it may be marked done: not done already, and not an agent's question or approval, which is answered in its thread
    /// (``InboxKind/canBeMarkedDone``).
    package var marksDone: Bool {
        !done && (kind?.canBeMarkedDone ?? true)
    }

    /// Whether it may be put back in the inbox: it was marked done.
    package var reopens: Bool {
        done
    }

    /// Under For review on the Open list: a task ready for the person's review; every other open item needs them.
    package var forReview: Bool {
        kind == .review
    }

    /// What the row says (``InboxLine/said``: its title, its words, its channel, its kind's word, until when it is snoozed), then
    /// ", pending" while a write of it is under way, ", says" and the server's words after one was refused, or ", not confirmed".
    package var said: String {
        let after = switch outcome {
        case let .refused(words)?: ", says " + words
        case .unconfirmed?: ", not confirmed"
        case nil: pending ? ", pending" : ""
        }
        return line.said + after
    }

    /// What VoiceOver hears of its row: what it says, new where its thread holds something unread, and how long ago it came.
    package var voice: String {
        said + (unread ? ", \(PanelWords.new)" : "") + ", " + line.time
    }

    /// What may be done with it now (DESIGN-SYSTEM.md section 6, Inbox): Mark done where it may be, Reopen where it was, then each
    /// way it may be snoozed; nothing while a write of it is under way.
    package var acts: [InboxAct] {
        guard !pending else { return [] }
        return (marksDone ? [.done] : []) + (reopens ? [.reopen] : []) + snoozes.map(InboxAct.snooze)
    }

    /// Its acts as a menu's rows: Mark done or Reopen, then the snoozes apart.
    package var menu: [MenuItem] {
        let rows = { (acts: [InboxAct]) in acts.map { MenuItem.row(MenuChoice($0.id, $0.title, icon: $0.icon)) } }
        let firm = acts.filter { $0.snooze == nil }, later = acts.filter { $0.snooze != nil }
        return rows(firm) + (firm.isEmpty || later.isEmpty ? [] : [.separator]) + rows(later)
    }

    /// The thread it opens in the main surface.
    package var opens: InboxThread {
        InboxThread(item: id, channel: channel, thread: thread)
    }
}

/// What may be done with an inbox item from its row: marked done, reopened, or snoozed one of the ways.
package enum InboxAct: Equatable, Sendable {
    case done, reopen, snooze(Snooze)

    /// The id its row in a menu goes by.
    package var id: String {
        switch self {
        case .done: "done"
        case .reopen: "reopen"
        case let .snooze(way): "snooze.\(way)"
        }
    }

    package var title: String {
        switch self {
        case .done: InboxWords.markDone
        case .reopen: InboxWords.reopen
        case let .snooze(way): way.title
        }
    }

    package var icon: KitIcon {
        switch self {
        case .done: .symbol(.check)
        case .reopen: .symbol(.chevronBack)
        case .snooze: .symbol(.clock)
        }
    }

    package var snooze: Snooze? {
        if case let .snooze(way) = self { way } else { nil }
    }
}

/// The Inbox's side panel (DESIGN-SYSTEM.md section 4): its `Open | Snoozed | Done` switch (``tab``), and the items of the list chosen
/// as the store holds it open, in the inbox's order (the open items those that need the person, then those for their review), with
/// the person's count of open items, the rail's; and the item whose thread the main surface shows (``open``), which stays while the
/// Inbox is left, or another list is chosen, and comes back with it. ↑ and ↓ walk the rows (``keyed``) and Return opens the one the
/// keys stand on, as a click does. When the item open leaves the list (marked done, reopened, answered, its task moved on), the row
/// that takes its place opens, or none where the list is empty; a mention its thread's reading took out stays open, as reading it
/// was what opening it was for. Its acts on an item go to the store: Mark done, each snooze, Reopen of one done, and Ask again or
/// Discard of a write that failed; Show more and Try again read the list further or again.
@Observable
@MainActor
package final class InboxPanelModel {
    /// What the panel shows: the list being read; its rows, whether a page is left after them, and why a later read failed while
    /// they are held; that nothing is in it; or why its read failed.
    package enum Shows: Equatable, Sendable {
        case reading
        case items([InboxRowFacts], more: Bool, failed: SailError?)
        case empty
        case failed(SailError)
    }

    /// A run of the rows listed under one head (none on the Snoozed and Done lists).
    package struct Section: Equatable, Sendable {
        package let head: String?
        package let rows: [InboxRowFacts]
    }

    package private(set) var shows = Shows.reading
    /// Which of the person's items are listed.
    package private(set) var tab = InboxTab.open
    /// The person's count of open items, the rail's badge's.
    package private(set) var count = 0
    /// The item whose thread the main surface shows; it stays after its item leaves the list where reading it took it out.
    package private(set) var open: InboxThread?
    /// The row the keys stand on: the one open until ↑ or ↓ moves them.
    package private(set) var keyed: String?
    /// How many times the list was given the keys (``takeKeys()``): each time its list takes them.
    package private(set) var keysAsked = 0

    /// The store of the person signed in, whose inbox it shows and acts on.
    @ObservationIgnored var store: SessionStore?
    /// An item chosen, or the item that takes the place of the one open as it leaves (`byItself`, no choice of the person's): its
    /// thread to be opened, none to show.
    @ObservationIgnored var onChoose: @MainActor (InboxThread?, _ byItself: Bool) -> Void = { _, _ in }
    /// Whether the thread open holds what the person has not saved: the item open leaving then moves nothing, as no question about
    /// it is asked that the person did not start.
    @ObservationIgnored var holdsUnsaved: @MainActor () -> Bool = { false }
    /// Another list chosen: what the main surface says while no item is open is said again.
    @ObservationIgnored var onList: @MainActor () -> Void = {}
    /// The time the rows' times are said as of, and a snooze measured from.
    @ObservationIgnored var now: @MainActor () -> Date = { Date() }
    /// Where the person is: the calendar a snooze until tomorrow and a snooze's time are told in.
    @ObservationIgnored package var calendar = Calendar.autoupdatingCurrent
    /// The items the person marked done or reopened here, until their rows leave.
    @ObservationIgnored private var takenOut: Set<String> = []

    package init() {}

    /// The rows listed, in the order they show.
    package var rows: [InboxRowFacts] {
        if case let .items(rows, _, _) = shows { rows } else { [] }
    }

    /// The rows as they show, each run under its head: on the Open list Needs you, then For review; the other lists' under none.
    package var sections: [Section] {
        guard case let .items(rows, _, _) = shows else { return [] }
        guard tab == .open else { return [Section(head: nil, rows: rows)] }
        let needs = rows.filter { !$0.forReview }, review = rows.filter(\.forReview)
        return [Section(head: InboxWords.needsYou, rows: needs), Section(head: InboxWords.forReview, rows: review)].filter { !$0.rows.isEmpty }
    }

    /// The row of the item open, while it is listed.
    package var chosen: String? {
        open.flatMap { open in rows.contains { $0.id == open.item } ? open.item : nil }
    }

    /// Each row the keys walk by its words, which typing chooses by.
    package var titles: [String: String] {
        Dictionary(rows.map { ($0.id, $0.line.title) }, uniquingKeysWith: { first, _ in first })
    }

    /// Escape in the list: the keys given back to the main surface.
    @ObservationIgnored var onLeave: @MainActor () -> Void = {}

    /// The rows the keys walk: every item but one whose write is under way.
    package var walked: [String] {
        rows.filter { !$0.pending }.map(\.id)
    }

    /// The inbox drawn again as the store holds it now.
    func draw() {
        show(Self.shows(of: store, tab: tab, now: now(), calendar: calendar), count: store?.me?.inboxOpen ?? 0)
    }

    /// The panel as `shows` and `count` say; the item open, where it left the list, followed.
    package func show(_ shows: Shows, count: Int) {
        let before = rows
        self.count = count
        if shows != self.shows { self.shows = shows }
        follow(from: before)
        takenOut.formIntersection(rows.map(\.id))
    }

    /// A list chosen on the switch: its items shown, read where the store holds the other list; the item open stays open.
    package func choose(_ tab: InboxTab) {
        guard tab != self.tab else { return }
        self.tab = tab
        keyed = open?.item
        if let store, store.inbox?.list != tab.list { store.openInbox(tab.list) }
        let shows = Self.shows(of: store, tab: tab, now: now(), calendar: calendar)
        if shows != self.shows { self.shows = shows }
        onList()
    }

    /// The thread the main surface shows now, opened from the Inbox, or none.
    package func opened(_ thread: InboxThread?) {
        open = thread
        keyed = thread?.item
    }

    /// A row clicked, or Return on the row the keys stand on: its thread opened.
    package func choose(_ id: String) {
        guard let row = rows.first(where: { $0.id == id }), !row.pending else { return }
        onChoose(row.opens, false)
    }

    /// The Inbox entered by the person (the rail, View ▸ Show Inbox, the jump field, Back and Forward): its list takes the keys.
    package func takeKeys() {
        keysAsked += 1
    }

    /// ↑ or ↓: the keys stand on row `id`.
    package func key(_ id: String) {
        keyed = id
    }

    /// Return: the row the keys stand on opened.
    package func openKeyed() {
        guard let keyed else { return }
        choose(keyed)
    }

    package func done(_ id: String) {
        takenOut.insert(id)
        store?.done(item: id)
    }

    package func snooze(_ id: String, _ way: Snooze) {
        store?.snooze(item: id, until: way.until(now: now(), calendar: calendar))
    }

    /// Reopen, on a row of the Done list: the item put back in the inbox, open.
    /// Act `id` (``InboxAct/id``) of item `item`'s chosen, from its row's actions or its menu.
    package func act(_ id: String, on item: String) {
        guard let act = rows.first(where: { $0.id == item })?.acts.first(where: { $0.id == id }) else { return }
        switch act {
        case .done: done(item)
        case .reopen: reopen(item)
        case let .snooze(way): snooze(item, way)
        }
    }

    package func reopen(_ id: String) {
        takenOut.insert(id)
        store?.reopen(item: id)
    }

    /// Ask again, under a row whose write is not known to have been taken.
    package func again(_ id: String) {
        store?.retry(item: id)
    }

    /// Discard, under a row whose write was refused.
    package func discard(_ id: String) {
        store?.discard(item: id)
    }

    /// Show more pressed, or scrolled into sight: the next page asked, unless the last read of one failed, which Try again asks. The
    /// store reads each page once (``SessionStore/moreInbox()``): asked again while it is under way, nothing more is read.
    package func more() {
        guard let store, store.failed[.inboxPage(tab.list)] == nil else { return }
        store.moreInbox()
    }

    /// Try again: the read of the list that failed, or of its next page, asked again.
    package func tryAgain() {
        guard let store else { return }
        let list = tab.list
        store.retry(store.failed[.inbox(list)] == nil ? .inboxPage(list) : .inbox(list))
    }

    /// The item open left the rows listed `before` (``Shows/items(_:more:failed:)`` or ``Shows/empty``, never a read under way) and
    /// the list the store holds, not only moved between Open and Snoozed: the first row from its place on whose write is not under
    /// way opened, else the last before it, or none; a mention the person did not mark done stays open, as its thread's reading took
    /// it out, and so does a thread holding what the person has not saved.
    private func follow(from before: [InboxRowFacts]) {
        switch shows {
        case .items, .empty: break
        case .reading, .failed: return
        }
        guard let open, let at = before.firstIndex(where: { $0.id == open.item }), !rows.contains(where: { $0.id == open.item }) else { return }
        if store?.inboxItems()?.contains(where: { $0.id == open.item }) == true { return }
        if before[at].kind == .mention && !takenOut.contains(open.item) || holdsUnsaved() { return }
        let next = rows.dropFirst(at).first { !$0.pending } ?? rows.prefix(at).last { !$0.pending }
        onChoose(next?.opens, true)
    }

    /// What the panel says of the list chosen, line by line, as the drive reads it: its title and count, each head (its count once
    /// every page is read) and each row (``InboxRowFacts/said``) under it, and Show more; or the one line it says in place of rows.
    package var said: [String] {
        let title = count > 0 ? "\(InboxWords.inbox) \(count)" : InboxWords.inbox
        switch shows {
        case .reading: return [title, PanelWords.loading]
        case .empty: return [title, tab.empty.title]
        case .failed: return [title, InboxWords.failed]
        case let .items(_, more, failed):
            let foot = failed != nil ? [InboxWords.readFailed] : more ? [InboxWords.showMore] : []
            let heads = sections.map { section in section.head.map { more ? $0 : "\($0) \(section.rows.count)" } }
            return [title] + zip(heads, sections).flatMap { [$0].compactMap(\.self) + $1.rows.map(\.said) } + foot
        }
    }

    /// What the panel shows of `store`'s `tab` at `now`: why it cannot be read while the sign-in ended; the list being read; its first
    /// read failed; empty; or its rows, the open ones that need the person before those for their review (the snoozed come after every
    /// open item in the pages, so Snoozed may say only Show more until those are read: the wire reads no snoozed list apart), each saying its channel by
    /// the person's channels, its times said as of `now` in `calendar`.
    static func shows(of store: SessionStore?, tab: InboxTab, now: Date, calendar: Calendar) -> Shows {
        guard let store else { return .reading }
        if store.connection == .signedOut { return .failed(.signIn(.ended)) }
        guard let held = store.inbox, held.list == tab.list, let items = store.inboxItems(), let me = store.me else { return .reading }
        let failed = store.failed[.inbox(tab.list)] ?? store.failed[.inboxPage(tab.list)]
        let listed = tab == .done ? items : items.filter { ($0.state == .known(.snoozed)) == (tab == .snoozed) }
        if listed.isEmpty, !held.isRead { return failed.map(Shows.failed) ?? .reading }
        if listed.isEmpty, !held.more { return .empty }
        let channels = Dictionary(me.channels.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let rows = listed.map { item in
            row(item, words: store.preview(item.text, in: item.channelID), channel: channels[item.channelID] ?? InboxWords.someChannel, now: now, calendar: calendar, outcome: store.outcome(ofItem: item.id))
        }
        return .items(tab == .open ? rows.filter { !$0.forReview } + rows.filter(\.forReview) : rows, more: held.more, failed: failed)
    }

    /// `item`'s row in `channel`, saying `words` (its own, a mention in them by name: ``SessionStore/preview(_:in:)``), its times
    /// said as of `now` (one done, since it was done), its write as `outcome` says.
    private static func row(_ item: InboxItem, words: String, channel: String, now: Date, calendar: Calendar, outcome: CommandOutcome?) -> InboxRowFacts {
        let snoozed = item.snoozedUntil.map { InboxLine.Snoozed($0, now: now, calendar: calendar) }
        let kind: InboxKind? = if case let .known(kind) = item.kind { kind } else { nil }
        let done = item.state == .known(.done)
        let since = done ? item.doneAt ?? item.at : item.at
        let line = InboxLine(kind: kind, thread: item.threadTitle, text: words, channel: channel, snoozed: snoozed, time: Ago.short(now.timeIntervalSince(since)))
        return InboxRowFacts(
            id: item.id, channel: item.channelID, thread: item.threadID, kind: kind, line: line, snoozed: item.state == .known(.snoozed), done: done,
            unread: item.unread == true, snoozes: done ? [] : Snooze.allCases.filter { $0 != .nextReply || item.snoozedUntil != .nextReply },
            pending: outcome == .underWay, outcome: outcome.flatMap(WriteOutcome.init)
        )
    }
}

extension Snooze {
    /// The hour of the day a snooze until tomorrow ends at, where the person is.
    static let morning = 9

    /// Until when this snooze, chosen at `now`, puts an item away: an hour on; the next day at ``morning`` in `calendar`; or the next
    /// reply in its thread.
    func until(now: Date, calendar: Calendar) -> InboxItem.Until {
        switch self {
        case .hour:
            return .instant(calendar.date(byAdding: .hour, value: 1, to: now) ?? now)
        case .tomorrow:
            let day = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) ?? now
            return .instant(calendar.date(bySettingHour: Self.morning, minute: 0, second: 0, of: day) ?? day)
        case .nextReply:
            return .nextReply
        }
    }
}

extension InboxLine.Snoozed {
    /// Until when an item is snoozed, as its row says it at `now` in `calendar`: the next reply; or a time, by itself today, after
    /// "tomorrow at" tomorrow, and after its day at a later one.
    init(_ until: InboxItem.Until, now: Date, calendar: Calendar) {
        guard case let .instant(date) = until else {
            self = .nextReply
            return
        }
        let locale = calendar.locale ?? .current
        let time = date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: locale, calendar: calendar, timeZone: calendar.timeZone))
        if calendar.isDate(date, inSameDayAs: now) {
            self = .until(time)
        } else if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(date, inSameDayAs: tomorrow) {
            self = .until("tomorrow at \(time)")
        } else {
            let day = date.formatted(Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone).weekday(.abbreviated).day().month(.abbreviated))
            self = .until("\(day) at \(time)")
        }
    }
}
