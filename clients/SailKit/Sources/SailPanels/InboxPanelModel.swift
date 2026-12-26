import Foundation
import Observation
import SailAPI
import SailChat
import SailDesign
import SailSession

/// Which of the person's items the Inbox's side panel lists (DESIGN-SYSTEM.md section 4, `Open | Snoozed | Done`): the open ones and
/// the snoozed ones, both of the inbox's active list, or those marked done, a list of their own (WIRE.md 4h).
public enum InboxTab: String, CaseIterable, Sendable {
    case open, snoozed, done

    public var title: String {
        switch self {
        case .open: InboxWords.open
        case .snoozed: InboxWords.snoozed
        case .done: InboxWords.done
        }
    }

    /// The list of the store's its items are read from.
    public var list: InboxList {
        self == .done ? .done : .active
    }

    /// What the panel and the main surface say while it lists nothing.
    public var empty: (title: String, body: String) {
        switch self {
        case .open: (InboxWords.empty, InboxWords.emptyBody)
        case .snoozed: (InboxWords.noneSnoozed, InboxWords.noneSnoozedBody)
        case .done: (InboxWords.noneDone, InboxWords.noneDoneBody)
        }
    }
}

/// One way an agent's ask can be answered from its row: the words the ask's card gives its button (``ChatWords``) and the answer it
/// sends. Offered only for few, short choices that need no words of the person's own (a permission's Allow, Always allow and Don’t
/// allow); an ask with more, longer or open ones is answered in its thread.
public struct InboxAnswer: Equatable, Sendable, Identifiable {
    public let decision: ChatDecision
    public let title: String
    public let answer: ChatAnswer

    public var id: String {
        decision.rawValue
    }

    /// The most choices a row offers, and the longest a choice's words may be.
    public static let most = 3, longest = 12

    init?(_ decision: ChatDecision) {
        switch decision {
        case .allow: (title, answer) = (ChatWords.allow, .allow)
        case .allowAlways: (title, answer) = (ChatWords.alwaysAllow, .allowAlways)
        case .deny: (title, answer) = (ChatWords.dontAllow, .deny(nil))
        case .answer: return nil
        }
        self.decision = decision
    }

    /// What a row of an item of `kind` with `options` offers: each choice in order, none unless it is an ask or an approval whose
    /// choices are two or three, each a button's words, and each one that is known and needs no words of the person's.
    public static func offered(kind: InboxKind?, options: [Open<ChatDecision>]?) -> [InboxAnswer] {
        guard kind == .ask || kind == .approval, let options else { return [] }
        let offered = options.compactMap { option -> InboxAnswer? in
            guard case let .known(decision) = option else { return nil }
            return InboxAnswer(decision)
        }
        guard offered.count == options.count, (2 ... most).contains(offered.count), offered.allSatisfy({ $0.title.count <= longest }) else { return [] }
        return offered
    }
}

/// An item of the inbox as its row says it: its thread and channel, its kind (nil for one this app does not know), what its line
/// says, whether it is snoozed or done, whether its thread holds something the person has not read, the ways it may be snoozed now,
/// whether a write of it is under way, and what became of one that failed.
public struct InboxRowFacts: Equatable, Sendable {
    public let id: String
    public let channel: String
    public let thread: String
    public let kind: InboxKind?
    public let line: InboxLine
    public let snoozed: Bool
    public let done: Bool
    public let unread: Bool
    public let snoozes: [Snooze]
    public let pending: Bool
    public let outcome: WriteOutcome?
    /// What it asks that its row settles itself, said whole: a company agent's ask for leave, or an agent the server paused.
    public let ask: InboxAsk?
    /// The write under way, or taken and waiting for the item's end, that settles what it asks: which of its actions is on its way.
    public let settling: InboxWrite.Kind?
    /// The answers of the ask it is for that its row may give itself (``InboxAnswer/offered(kind:options:)``), while no write of it is under way.
    public var answers: [InboxAnswer] {
        pending ? [] : offeredAnswers
    }

    /// Those answers whether or not a write of it is under way: a row that holds its buttons in place draws them through one, each
    /// off, the one on its way busy (``settling``).
    public let offeredAnswers: [InboxAnswer]

    public init(
        id: String, channel: String, thread: String, kind: InboxKind?, line: InboxLine, snoozed: Bool = false, done: Bool = false, unread: Bool = false,
        snoozes: [Snooze], pending: Bool = false, outcome: WriteOutcome? = nil, answers: [InboxAnswer] = [], ask: InboxAsk? = nil,
        settling: InboxWrite.Kind? = nil
    ) {
        offeredAnswers = answers
        self.ask = ask
        self.settling = settling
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
    public var marksDone: Bool {
        !done && (kind?.canBeMarkedDone ?? true)
    }

    /// Whether it may be put back in the inbox: it was marked done.
    public var reopens: Bool {
        done
    }

    /// Under For review on the Open list: a task ready for the person's review; every other open item needs them.
    public var forReview: Bool {
        kind == .review
    }

    /// What the row says (``InboxLine/said``: its title, its words, its channel, its kind's word, until when it is snoozed), then
    /// ", pending" while a write of it is under way, ", says" and the server's words after one was refused, or ", not confirmed".
    public var said: String {
        line.said + standing
    }

    /// Where a write of it stands, as said after its words: ", pending", ", says" and the server's words, ", not confirmed", or nothing.
    public var standing: String {
        switch outcome {
        case let .refused(words)?: ", says " + words
        case .unconfirmed?: ", not confirmed"
        case nil: pending ? ", pending" : ""
        }
    }

    /// What VoiceOver hears of its row: what it says (what it asks, where its row settles it), new where its thread holds something
    /// unread, and how long ago it came.
    public var voice: String {
        (ask.map { [$0.question, $0.byline, $0.words].joined(separator: ", ") + standing } ?? said) + (unread ? ", \(PanelWords.new)" : "") + ", " + line.time
    }

    /// What may be done with it now (DESIGN-SYSTEM.md section 6, Inbox): Mark done where it may be, Reopen where it was, then each
    /// way it may be snoozed; nothing while a write of it is under way.
    public var acts: [InboxAct] {
        pending ? [] : offeredActs
    }

    /// Those acts whether or not a write of it is under way, for a row that holds its buttons in place through one.
    public var offeredActs: [InboxAct] {
        (marksDone ? [.done] : []) + (reopens ? [.reopen] : []) + snoozes.map(InboxAct.snooze)
    }

    /// Its acts as a menu's rows: Mark done or Reopen, then the snoozes apart.
    public var menu: [MenuItem] {
        let rows = { (acts: [InboxAct]) in acts.map { MenuItem.row(MenuChoice($0.id, $0.title, icon: $0.icon)) } }
        let firm = acts.filter { $0.snooze == nil }, later = acts.filter { $0.snooze != nil }
        return rows(firm) + (firm.isEmpty || later.isEmpty ? [] : [.separator]) + rows(later)
    }

    /// The thread it opens in the main surface.
    public var opens: InboxThread {
        InboxThread(item: id, channel: channel, thread: thread)
    }
}

/// What may be done with an inbox item from its row: marked done, reopened, or snoozed one of the ways.
public enum InboxAct: Equatable, Sendable {
    case done, reopen, snooze(Snooze)

    /// The id its row in a menu goes by.
    public var id: String {
        switch self {
        case .done: "done"
        case .reopen: "reopen"
        case let .snooze(way): "snooze.\(way)"
        }
    }

    public var title: String {
        switch self {
        case .done: InboxWords.markDone
        case .reopen: InboxWords.reopen
        case let .snooze(way): way.title
        }
    }

    public var icon: KitIcon {
        switch self {
        case .done: .symbol(.check)
        case .reopen: .symbol(.chevronBack)
        case .snooze: .symbol(.clock)
        }
    }

    public var snooze: Snooze? {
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
public final class InboxPanelModel {
    /// What the panel shows: the list being read; its rows, whether a page is left after them, and why a later read failed while
    /// they are held; that nothing is in it; or why its read failed.
    public enum Shows: Equatable, Sendable {
        case reading
        case items([InboxRowFacts], more: Bool, failed: SailError?)
        case empty
        case failed(SailError)
    }

    /// A run of the rows listed under one head (none on the Snoozed and Done lists).
    public struct Section: Equatable, Sendable {
        public let head: String?
        public let rows: [InboxRowFacts]
    }

    public private(set) var shows = Shows.reading
    /// Which of the person's items are listed.
    public private(set) var tab = InboxTab.open
    /// The person's count of open items, the rail's badge's.
    public private(set) var count = 0
    /// The item whose thread the main surface shows; it stays after its item leaves the list where reading it took it out.
    public private(set) var open: InboxThread?
    /// The row the keys stand on: the one open until ↑ or ↓ moves them.
    public private(set) var keyed: String?
    /// How many times the list was given the keys (``takeKeys()``): each time its list takes them.
    public private(set) var keysAsked = 0

    /// The store of the person signed in, whose inbox it shows and acts on.
    @ObservationIgnored public var store: SessionStore?
    /// An item chosen, or the item that takes the place of the one open as it leaves (`byItself`, no choice of the person's): its
    /// thread to be opened, none to show.
    @ObservationIgnored public var onChoose: @MainActor (InboxThread?, _ byItself: Bool) -> Void = { _, _ in }
    /// Whether the thread open holds what the person has not saved: the item open leaving then moves nothing, as no question about
    /// it is asked that the person did not start.
    @ObservationIgnored public var holdsUnsaved: @MainActor () -> Bool = { false }
    /// Another list chosen: what the main surface says while no item is open is said again.
    @ObservationIgnored public var onList: @MainActor () -> Void = {}
    /// The time the rows' times are said as of, and a snooze measured from.
    @ObservationIgnored public var now: @MainActor () -> Date = { Date() }
    /// Where the person is: the calendar a snooze until tomorrow and a snooze's time are told in.
    @ObservationIgnored public var calendar = Calendar.autoupdatingCurrent
    /// The items the person marked done or reopened here, until their rows leave.
    @ObservationIgnored private var takenOut: Set<String> = []

    public init() {}

    /// The rows listed, in the order they show.
    public var rows: [InboxRowFacts] {
        if case let .items(rows, _, _) = shows { rows } else { [] }
    }

    /// The rows as they show, each run under its head: on the Open list Needs you, then For review; the other lists' under none.
    public var sections: [Section] {
        guard case let .items(rows, _, _) = shows else { return [] }
        guard tab == .open else { return [Section(head: nil, rows: rows)] }
        let needs = rows.filter { !$0.forReview }, review = rows.filter(\.forReview)
        return [Section(head: InboxWords.needsYou, rows: needs), Section(head: InboxWords.forReview, rows: review)].filter { !$0.rows.isEmpty }
    }

    /// The row of the item open, while it is listed.
    public var chosen: String? {
        open.flatMap { open in rows.contains { $0.id == open.item } ? open.item : nil }
    }

    /// Each row the keys walk by its words, which typing chooses by.
    public var titles: [String: String] {
        Dictionary(rows.map { ($0.id, $0.line.title) }, uniquingKeysWith: { first, _ in first })
    }

    /// Escape in the list: the keys given back to the main surface.
    @ObservationIgnored public var onLeave: @MainActor () -> Void = {}

    /// The rows the keys walk: every item but one whose write is under way.
    public var walked: [String] {
        rows.filter { !$0.pending }.map(\.id)
    }

    /// The inbox drawn again as the store holds it now.
    public func draw() {
        show(Self.shows(of: store, tab: tab, now: now(), calendar: calendar), count: store?.me?.inboxOpen ?? 0)
    }

    /// The panel as `shows` and `count` say; the item open, where it left the list, followed.
    public func show(_ shows: Shows, count: Int) {
        let before = rows
        self.count = count
        if shows != self.shows { self.shows = shows }
        follow(from: before)
        takenOut.formIntersection(rows.map(\.id))
    }

    /// A list chosen on the switch: its items shown, read where the store holds the other list; the item open stays open.
    public func choose(_ tab: InboxTab) {
        guard tab != self.tab else { return }
        self.tab = tab
        keyed = open?.item
        if let store, store.inbox?.list != tab.list { store.openInbox(tab.list) }
        let shows = Self.shows(of: store, tab: tab, now: now(), calendar: calendar)
        if shows != self.shows { self.shows = shows }
        onList()
    }

    /// The thread the main surface shows now, opened from the Inbox, or none.
    public func opened(_ thread: InboxThread?) {
        open = thread
        keyed = thread?.item
    }

    /// A row clicked, or Return on the row the keys stand on: its thread opened.
    public func choose(_ id: String) {
        guard let row = rows.first(where: { $0.id == id }), !row.pending else { return }
        onChoose(row.opens, false)
    }

    /// The Inbox entered by the person (the rail, View ▸ Show Inbox, the jump field, Back and Forward): its list takes the keys.
    public func takeKeys() {
        keysAsked += 1
    }

    /// ↑ or ↓: the keys stand on row `id`.
    public func key(_ id: String) {
        keyed = id
    }

    /// Return: the row the keys stand on opened.
    public func openKeyed() {
        guard let keyed else { return }
        choose(keyed)
    }

    public func done(_ id: String) {
        takenOut.insert(id)
        store?.done(item: id)
    }

    public func snooze(_ id: String, _ way: Snooze) {
        store?.snooze(item: id, until: way.until(now: now(), calendar: calendar))
    }

    /// Reopen, on a row of the Done list: the item put back in the inbox, open.
    /// Act `id` (``InboxAct/id``) of item `item`'s chosen, from its row's actions or its menu.
    public func act(_ id: String, on item: String) {
        guard let act = rows.first(where: { $0.id == item })?.acts.first(where: { $0.id == id }) else { return }
        switch act {
        case .done: done(item)
        case .reopen: reopen(item)
        case let .snooze(way): snooze(item, way)
        }
    }

    /// Answer `id` (``InboxAnswer/id``) of item `item`'s ask, from its row: sent as the ask's card sends it, the item staying, nothing
    /// offered on it, until the server takes it out, and what became of it said where it failed (Ask again or Discard).
    public func answer(_ id: String, on item: String) {
        guard let given = rows.first(where: { $0.id == item })?.answers.first(where: { $0.id == id }) else { return }
        store?.answer(item: item, with: given.answer)
    }

    /// What item `item`'s row settles itself (``InboxAsk``) answered with `answer` (Edit first's, the post's words edited) or, for a
    /// paused agent, resumed: as the store settles it, the item staying until the server takes it out. Nothing while a write of it
    /// is under way or taken, or for a row no longer listed. Whether it was sent; an answer's `ended` is told, once, nil where the
    /// server took it, else why not in the server's words.
    @discardableResult
    public func settle(_ does: InboxAskAction.Does, on item: String, ended: (@MainActor (String?) -> Void)? = nil) -> Bool {
        guard let store, let row = rows.first(where: { $0.id == item }), let ask = row.ask, !row.pending else { return false }
        var told: (@MainActor (SailError?) -> Void)?
        if let ended {
            told = { (failure: SailError?) in
                let why: String? = failure.map { ChatWords.refusal($0) ?? $0.description }
                ended(why)
            }
        }
        switch (does, ask.asks) {
        case let (.answer(answer), .approval): return store.answer(item: item, with: answer, ended: told)
        case let (.edit(words), .approval(facts)):
            guard case .post = facts.asks, !words.isEmpty else { return false }
            return store.answer(item: item, with: .allowEdited(words), ended: told)
        case (.resume, .paused):
            store.resume(item: item)
            return true
        default: return false
        }
    }

    public func reopen(_ id: String) {
        takenOut.insert(id)
        store?.reopen(item: id)
    }

    /// Ask again, under a row whose write is not known to have been taken.
    public func again(_ id: String) {
        store?.retry(item: id)
    }

    /// Discard, under a row whose write was refused.
    public func discard(_ id: String) {
        store?.discard(item: id)
    }

    /// Show more pressed, or scrolled into sight: the next page asked, unless the last read of one failed, which Try again asks. The
    /// store reads each page once (``SessionStore/moreInbox()``): asked again while it is under way, nothing more is read.
    public func more() {
        guard let store, store.failed[.inboxPage(tab.list)] == nil else { return }
        store.moreInbox()
    }

    /// Try again: the read of the list that failed, or of its next page, asked again.
    public func tryAgain() {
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
    public var said: [String] {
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
            row(item, in: store, channel: channels[item.channelID] ?? InboxWords.someChannel, now: now, calendar: calendar)
        }
        return .items(tab == .open ? rows.filter { !$0.forReview } + rows.filter(\.forReview) : rows, more: held.more, failed: failed)
    }

    /// `item`'s row in `channel`, saying its words as `store` previews them (a mention in them by name: ``SessionStore/preview(_:in:)``),
    /// its times said as of `now` (one done, since it was done), its write as `store` holds it.
    private static func row(_ item: InboxItem, in store: SessionStore, channel: String, now: Date, calendar: Calendar) -> InboxRowFacts {
        let words = store.preview(item.text, in: item.channelID), outcome = store.outcome(ofItem: item.id), write = store.inboxWrites[item.id]
        let snoozed = item.snoozedUntil.map { InboxLine.Snoozed($0, now: now, calendar: calendar) }
        let kind: InboxKind? = if case let .known(kind) = item.kind { kind } else { nil }
        let done = item.state == .known(.done)
        let since = done ? item.doneAt ?? item.at : item.at
        let line = InboxLine(kind: kind, thread: item.threadTitle, text: words, channel: channel, snoozed: snoozed, time: Ago.short(now.timeIntervalSince(since)))
        let ask = done ? nil : InboxAsk(item, channel: channel)
        return InboxRowFacts(
            id: item.id, channel: item.channelID, thread: item.threadID, kind: kind, line: line, snoozed: item.state == .known(.snoozed), done: done,
            unread: item.unread == true, snoozes: done ? [] : Snooze.allCases.filter { $0 != .nextReply || item.snoozedUntil != .nextReply },
            pending: outcome == .underWay, outcome: outcome.flatMap(WriteOutcome.init),
            answers: ask == nil ? InboxAnswer.offered(kind: kind, options: item.options) : [], ask: ask, settling: outcome == .underWay ? write?.kind : nil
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
