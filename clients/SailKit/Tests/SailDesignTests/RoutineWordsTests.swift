import Foundation
import SailDesign
import Testing

/// A routine's desk says it is idle, and when its routine next runs where the server gives that (WIRE.md N3).
@Suite struct RoutineWordsTests {
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/London") ?? .gmt
        return calendar
    }()

    private static let locale = Locale(identifier: "en_GB")
    /// Monday 30 November 2026, 09:12 in London.
    private static let now = Date(timeIntervalSince1970: 1_796_029_920)

    private func at(days: Int, _ hour: Int, _ minute: Int) -> Date {
        let day = Self.calendar.date(byAdding: .day, value: days, to: Self.calendar.startOfDay(for: Self.now)) ?? Self.now
        return Self.calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day) ?? day
    }

    private func next(_ date: Date) -> String {
        RoutineWords.nextCheck(date, now: Self.now, calendar: Self.calendar, locale: Self.locale)
    }

    @Test func aNextRunTodayIsSaidByItsClock() {
        #expect(next(at(days: 0, 14, 0)) == "next check at 14:00")
        #expect(next(at(days: 0, 8, 30)) == "next check at 08:30", "a run already due whose news is not yet heard")
    }

    @Test func aNextRunOnALaterDaySaysWhichDay() {
        #expect(next(at(days: 1, 8, 30)) == "next check tomorrow at 08:30")
        #expect(next(at(days: 3, 8, 30)) == "next check Thu at 08:30")
        #expect(next(at(days: 6, 8, 30)) == "next check Sun at 08:30")
        #expect(next(at(days: 7, 8, 30)) == "next check 7 Dec at 08:30")
    }

    @Test func anIdleDeskSaysWhenItNextRunsAndNothingMoreWhereTheServerGivesNone() {
        #expect(RoutineWords.idle(next: at(days: 0, 14, 0), now: Self.now, calendar: Self.calendar, locale: Self.locale) == "Idle · next check at 14:00")
        #expect(RoutineWords.idle(next: nil, now: Self.now, calendar: Self.calendar, locale: Self.locale) == "Idle")
    }
}
