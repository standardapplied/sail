import Foundation
import Testing
@testable import SailPhoneChannels

/// When a screen that says the day in its words of times is drawn again: at the start of the next day by the person's clock, its
/// first moment where the clocks skip midnight.
struct DayTurnTests {
    private func calendar(_ zone: String) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone) ?? .gmt
        return calendar
    }

    private func at(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0, _ second: Int = 0, in calendar: Calendar) throws -> Date {
        try #require(calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second)))
    }

    @Test func theDayTurnsAtTheNextMidnight() throws {
        let london = calendar("Europe/London")
        let midnight = try at(2026, 12, 3, 0, in: london)
        #expect(DayTurn.day(after: try at(2026, 12, 2, 12, in: london), calendar: london) == midnight)
        #expect(DayTurn.day(after: try at(2026, 12, 2, 23, 59, 59, in: london), calendar: london) == midnight)
        #expect(DayTurn.day(after: midnight, calendar: london) == (try at(2026, 12, 4, 0, in: london)))
        #expect(DayTurn.day(after: try at(2026, 3, 28, 18, in: london), calendar: london) == (try at(2026, 3, 29, 0, in: london)), "the night the clocks go forward")
        #expect(DayTurn.day(after: try at(2026, 10, 25, 12, in: london), calendar: london) == (try at(2026, 10, 26, 0, in: london)), "a day of 25 hours, the clocks gone back")
    }

    /// São Paulo's clocks went from midnight to one on 4 November 2018: that day began at one.
    @Test func aDayWhoseMidnightTheClocksSkipTurnsAtItsFirstMoment() throws {
        let paulo = calendar("America/Sao_Paulo")
        let turned = DayTurn.day(after: try at(2018, 11, 3, 12, in: paulo), calendar: paulo)
        #expect(paulo.dateComponents([.day, .hour, .minute], from: turned) == DateComponents(day: 4, hour: 1, minute: 0))
    }
}
