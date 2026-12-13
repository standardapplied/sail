import AppKit
import SailAPI
import SailControls
import SailLook
import SailSession

/// The person's inbox in the Channels section (``InboxView``), live from the app's ``SessionStore``: the inbox the store holds open
/// (``SessionStore/openInbox()``) as its items show while their writes are on their way (``SessionStore/inboxItems()``), each row
/// saying what the item says, how long ago it came, its channel and what it asks, or until when it is snoozed. A row offers Mark
/// Done, but for an agent's question or approval, which the server refuses done, and each way to snooze it (an hour on, 9:00
/// tomorrow where the person is, the next reply; not the next reply again for one snoozed until it, which would change nothing;
/// another time is a new snooze), sent as the store sends them, the row dimmed while one is under way and its failure said under
/// it. No answer to an approval is offered: its thread's ask card answers it. While a page is left, Show More reads it, unless the
/// last read of one failed, which Try Again asks again; a failed read is said and asked again by Try Again. Clicking a row opens its
/// item's thread (``onOpen``). Signed out, it says the sign-in ended.
@MainActor
package final class InboxPane: NSView {
    /// How many times the inbox was drawn from the store: what a test holds a change's reach to.
    package private(set) var draws = 0

    var store: SessionStore?
    /// A row clicked: its item's thread opened, in its channel.
    var onOpen: @MainActor (_ channel: String, _ thread: String) -> Void = { _, _ in }
    /// The time the rows' times are said as of, and a snooze measured from.
    var now: @MainActor () -> Date = { Date() }
    /// Where the person is: the calendar a snooze until tomorrow and a snooze's time are told in, following the Mac's as it changes.
    var calendar = Calendar.autoupdatingCurrent

    var look: Look {
        didSet { inbox.look = look }
    }

    package let inbox: InboxView

    init(look: Look, mono: LabelFont, titleFont: TitleFont) {
        self.look = look
        inbox = InboxView(look: look, mono: mono, titleFont: titleFont)
        super.init(frame: .zero)
        addSubview(inbox)
        inbox.onOpen = { [weak self] id in self?.open(id) }
        inbox.onSnooze = { [weak self] id, way in
            guard let self else { return }
            store?.snooze(item: id, until: way.until(now: now(), calendar: calendar))
        }
        inbox.onDone = { [weak self] id in self?.store?.done(item: id) }
        inbox.onAgain = { [weak self] id in self?.store?.retry(item: id) }
        inbox.onDiscard = { [weak self] id in self?.store?.discard(item: id) }
        inbox.onMore = { [weak self] in self?.more() }
        inbox.onTryAgain = { [weak self] in self?.tryAgain() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override package var isFlipped: Bool {
        true
    }

    /// The inbox shown again from the store.
    func show() {
        draws += 1
        inbox.show(shows)
    }

    /// Item `id`'s thread opened, as the store shows it now.
    private func open(_ id: String) {
        guard let item = store?.inboxItems()?.first(where: { $0.id == id }) else { return }
        onOpen(item.channelID, item.threadID)
    }

    /// The next page asked, unless the last read of one failed: Try Again asks that.
    private func more() {
        guard let store, store.failed[.inboxPage] == nil else { return }
        store.moreInbox()
    }

    private func tryAgain() {
        guard let store else { return }
        store.retry(store.failed[.inbox] == nil ? .inboxPage : .inbox)
    }

    /// What the inbox shows of the store now.
    package var shows: InboxShows {
        guard let store else { return .reading }
        if store.connection == .signedOut { return .failed(.signIn(.ended)) }
        guard let held = store.inbox, let items = store.inboxItems(), let me = store.me else { return .reading }
        let failed = store.failed[.inbox] ?? store.failed[.inboxPage]
        if items.isEmpty, !held.isRead { return failed.map(InboxShows.failed) ?? .reading }
        if items.isEmpty, !held.more { return .empty }
        let channels = Dictionary(me.channels.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first }), now = now()
        return .items(items.map { row($0, channel: channels[$0.channelID] ?? InboxWords.someChannel, now: now, store: store) }, more: held.more, failed: failed)
    }

    /// `item`'s row in `channel`, its times said as of `now`.
    private func row(_ item: InboxItem, channel: String, now: Date, store: SessionStore) -> InboxRowFacts {
        let snoozed = item.snoozedUntil.map { TwoLineRow.Snoozed($0, now: now, calendar: calendar) }, ago = Ago.said(now.timeIntervalSince(item.at))
        let row: TwoLineRow = if case let .known(kind) = item.kind {
            .inbox(kind, text: item.text, channel: channel, ago: ago, snoozed: snoozed)
        } else {
            TwoLineRow(title: item.text.split(whereSeparator: \.isNewline).joined(separator: " "), time: ago, detail: ([ChannelRow.sign + " " + channel] + [snoozed?.said].compactMap(\.self)).joined(separator: " · "))
        }
        let outcome = store.outcome(ofItem: item.id)
        let snoozes = Snooze.allCases.filter { $0 != .nextReply || item.snoozedUntil != .nextReply }
        let marksDone = if case let .known(kind) = item.kind { kind.canBeMarkedDone } else { true }
        return InboxRowFacts(
            id: item.id, row: row, snoozed: item.state == .known(.snoozed), snoozes: snoozes, marksDone: marksDone, pending: outcome == .underWay,
            outcome: outcome.flatMap(WriteOutcome.init)
        )
    }

    override package func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        inbox.frame = bounds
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

extension TwoLineRow.Snoozed {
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
