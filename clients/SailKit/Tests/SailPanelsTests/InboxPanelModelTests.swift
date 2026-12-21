import Foundation
import SailAPI
import SailDesign
@testable import SailPanels
import Testing

/// The Inbox's side panel's model alone, its rows given (which row the keys stand on, Return, and which thread opens as the item
/// open leaves), and how a snooze's time is said and measured.
@MainActor
@Suite struct InboxPanelModelTests {
    /// Where the person is: the calendar a snooze's day and time are told in.
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        calendar.locale = Locale(identifier: "en_GB")
        return calendar
    }()

    static func instant(_ words: String) -> Date? {
        let format = ISO8601DateFormatter()
        format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = format.date(from: words) { return date }
        format.formatOptions = [.withInternetDateTime]
        return format.date(from: words)
    }

    /// A row of the model alone: `id` of `kind` in thread `t<id>`.
    static func facts(_ id: String, _ kind: InboxKind = .ask, pending: Bool = false) -> InboxRowFacts {
        InboxRowFacts(
            id: id, channel: "c", thread: "t\(id)", kind: kind, line: InboxLine(kind: kind, thread: nil, text: id, channel: "app", snoozed: nil, time: "1 min"), snoozed: false,
            snoozes: Snooze.allCases, pending: pending
        )
    }

    /// The model alone with `rows`, and what it asked to open, in order.
    static func model(_ rows: [InboxRowFacts]) -> (InboxPanelModel, Opens) {
        let model = InboxPanelModel(), opens = Opens()
        model.onChoose = { thread, byItself in
            opens.asked.append(thread)
            opens.byItself.append(byItself)
            model.opened(thread)
        }
        model.show(.items(rows, more: false, failed: nil), count: rows.count)
        return (model, opens)
    }

    final class Opens {
        var asked: [InboxThread?] = []
        var byItself: [Bool] = []
    }

    /// A click or Return opens a row's thread; ↑ and ↓ move only the keys, over every row but one whose write is under way, and
    /// Return then opens the row they stand on; a row under way opens nothing.
    @Test func theKeysWalkTheRowsAndReturnOpens() {
        let (model, opens) = Self.model([Self.facts("a"), Self.facts("b", pending: true), Self.facts("c")])
        #expect(model.walked == ["a", "c"] && model.open == nil && model.chosen == nil && model.keyed == nil)
        model.choose("a")
        #expect(opens.asked == [InboxThread(item: "a", channel: "c", thread: "ta")] && model.chosen == "a" && model.keyed == "a")
        model.key("c")
        #expect(model.keyed == "c" && model.chosen == "a" && opens.asked.count == 1, "the keys move, nothing opens")
        model.openKeyed()
        #expect(opens.asked.last == InboxThread(item: "c", channel: "c", thread: "tc") && model.chosen == "c")
        model.choose("b")
        #expect(opens.asked.count == 2 && model.chosen == "c", "a row under way opens nothing")
    }

    /// The item open leaving the list opens the row now in its place, the last where it was last, and none once the list is empty;
    /// a mention whose thread's reading took it out stays open, unless the person marked it done; a read under way or failed moves
    /// nothing, nor one that does not hold the item open before.
    @Test func theItemOpenLeavingOpensTheNext() {
        let (model, opens) = Self.model([Self.facts("a"), Self.facts("b"), Self.facts("c")])
        model.choose("b")
        model.show(.items([Self.facts("a"), Self.facts("c")], more: false, failed: nil), count: 2)
        #expect(model.open?.item == "c" && opens.asked.count == 2, "the row in its place")
        #expect(opens.byItself == [false, true], "a choice is the person's, the row in its place the list's own")
        model.show(.items([Self.facts("a")], more: false, failed: nil), count: 1)
        #expect(model.open?.item == "a", "the last, where it was last")
        model.show(.reading, count: 1)
        #expect(model.open?.item == "a" && opens.asked.count == 3, "a read under way moves nothing")
        model.show(.items([Self.facts("a")], more: false, failed: nil), count: 1)
        model.show(.empty, count: 0)
        #expect(model.open == nil && opens.asked.last == .some(nil), "none once the list is empty")

        let (read, readOpens) = Self.model([Self.facts("m", .mention), Self.facts("n", .mention)])
        read.choose("m")
        read.show(.items([Self.facts("n", .mention)], more: false, failed: nil), count: 1)
        #expect(read.open?.item == "m" && read.chosen == nil && readOpens.asked.count == 1, "its reading took it out: its thread stays")
        read.choose("n")
        read.done("n")
        read.show(.empty, count: 0)
        #expect(read.open == nil && readOpens.asked.last == .some(nil), "marked done, it goes")

        let (pending, pendingOpens) = Self.model([Self.facts("a"), Self.facts("b"), Self.facts("c", pending: true), Self.facts("d")])
        pending.choose("b")
        pending.show(.items([Self.facts("a"), Self.facts("c", pending: true), Self.facts("d")], more: false, failed: nil), count: 3)
        #expect(pending.open?.item == "d" && pendingOpens.asked.count == 2, "a row under way is passed over")
        pending.show(.items([Self.facts("a"), Self.facts("c", pending: true)], more: false, failed: nil), count: 2)
        #expect(pending.open?.item == "a", "none after it: the last before it")

        let (unsaved, unsavedOpens) = Self.model([Self.facts("a"), Self.facts("b")])
        unsaved.holdsUnsaved = { true }
        unsaved.choose("a")
        unsaved.show(.items([Self.facts("b")], more: false, failed: nil), count: 1)
        #expect(unsaved.open?.item == "a" && unsavedOpens.asked.count == 1, "a thread holding unsaved text stays")
    }

    /// A snooze's time is said by itself today, after "tomorrow at" tomorrow and after its day at a later one; a snooze until
    /// tomorrow ends at 9:00 of the next day where the person is, whatever their zone and on the day the clocks go forward, and one
    /// for an hour an hour on.
    @Test func aSnoozesTimeIsSaidAndMeasuredWhereThePersonIs() throws {
        func zoned(_ zone: String) throws -> Calendar {
            var calendar = Self.calendar
            calendar.timeZone = try #require(TimeZone(identifier: zone))
            return calendar
        }
        let london = try zoned("Europe/London"), newYork = try zoned("America/New_York")
        let now = try #require(Self.instant("2026-12-14T22:30:00Z"))
        func said(_ hours: Double, _ calendar: Calendar) -> String {
            InboxLine.Snoozed(.instant(now.addingTimeInterval(hours * 3600)), now: now, calendar: calendar).said
        }
        #expect(said(1, london) == "Snoozed until 23:30")
        #expect(said(10.5, london) == "Snoozed until tomorrow at 9:00")
        #expect(said(58.5, london) == "Snoozed until Thu 17 Dec at 9:00")
        #expect(said(1, newYork) == "Snoozed until 18:30", "17:30 in New York, an hour on")
        #expect(InboxLine.Snoozed(.nextReply, now: now, calendar: london) == .nextReply)
        #expect(Snooze.tomorrow.until(now: now, calendar: london) == .instant(try #require(Self.instant("2026-12-15T09:00:00Z"))))
        #expect(Snooze.tomorrow.until(now: now, calendar: newYork) == .instant(try #require(Self.instant("2026-12-15T14:00:00Z"))), "9:00 in New York")
        let beforeTheClocksGoForward = try #require(Self.instant("2027-03-14T03:00:00Z"))
        #expect(
            Snooze.tomorrow.until(now: beforeTheClocksGoForward, calendar: newYork) == .instant(try #require(Self.instant("2027-03-14T13:00:00Z"))),
            "22:00 on 13 Mar in New York: 9:00 on the 14th is in summer time"
        )
        let nightTheyGoForward = try #require(Self.instant("2027-03-14T06:30:00Z"))
        #expect(Snooze.hour.until(now: nightTheyGoForward, calendar: newYork) == .instant(try #require(Self.instant("2027-03-14T07:30:00Z"))), "an hour on, not a clock hour")
        #expect(Snooze.nextReply.until(now: now, calendar: london) == .nextReply)
    }
}
