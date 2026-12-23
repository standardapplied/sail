import Foundation
import SailAPI
import SailDesign
import Testing

/// What a routine's desk says of where its routine stands (WIRE.md 4zf, N3; the run statuses of 4v), as of a Wednesday at 12:00 in
/// London, and that it is idle on its thread's line with when it next runs.
@Suite struct RoutineWordsTests {
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/London") ?? .gmt
        calendar.locale = Locale(identifier: "en_GB")
        return calendar
    }()

    /// Wednesday 2 December 2026, 12:00 in London.
    private static let now = Date(timeIntervalSince1970: 1_796_212_800)

    private func at(hours: Double) -> Date {
        Self.now.addingTimeInterval(hours * 3600)
    }

    private func at(days: Int, _ hour: Int, _ minute: Int) -> Date {
        let day = Self.calendar.date(byAdding: .day, value: days, to: Self.calendar.startOfDay(for: Self.now)) ?? Self.now
        return Self.calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day) ?? day
    }

    private func desk(_ status: String?, at run: Date? = nil, next: Date? = nil, quiet: ChannelThread.Desk.QuietBefore? = nil) -> ChannelThread.Desk {
        let last = status.map { ChannelThread.Desk.Run(status: Open(rawValue: $0), at: run ?? at(hours: -3.5)) }
        return ChannelThread.Desk(id: "r", slug: "s", name: "Chief of Staff", lastRun: last, nextRunAt: next, quietBefore: quiet)
    }

    private func said(_ status: String?, at run: Date? = nil, next: Date? = nil, quiet: ChannelThread.Desk.QuietBefore? = nil) -> String? {
        RoutineWords.state(of: desk(status, at: run, next: next, quiet: quiet), now: Self.now, calendar: Self.calendar)
    }

    private func line(_ status: String?, at run: Date? = nil, next: Date? = nil) -> String {
        RoutineWords.line(of: desk(status, at: run, next: next), now: Self.now, calendar: Self.calendar)
    }

    @Test func aQuietRunSaysWhenItCheckedAndThatNothingCameOfItThoughItRunsAgain() {
        #expect(said("noop") == "Checked at 08:30, nothing to report")
        #expect(said("skipped_precheck", next: at(hours: 2)) == "Checked at 08:30, nothing to report")
    }

    @Test func aRoutineAtRestSaysWhenItNextChecks() {
        #expect(said(nil, next: at(hours: 2)) == "Next check at 14:00")
        #expect(said("completed", next: at(hours: 2)) == "Next check at 14:00")
        #expect(said("completed", next: at(hours: 20.5)) == "Next check tomorrow at 08:30")
        #expect(said(nil, next: at(hours: 24 * 5)) == "Next check on Monday at 12:00")
        #expect(said(nil, next: at(hours: 24 * 9)) == "Next check on 11 Dec at 12:00")
    }

    @Test func aRunUnderWayOrWaitingSaysSo() {
        #expect(said("queued", next: at(hours: 2)) == "Checking now")
        #expect(said("running") == "Checking now")
        #expect(said("waiting_approval") == "Waiting on approval")
    }

    @Test func aRunThatEndedBadlySaysHowAndWhenThoughItRunsAgain() {
        #expect(said("failed", next: at(hours: 2)) == "Last check failed at 08:30")
        #expect(said("budget_exceeded", at: at(hours: -24)) == "Stopped yesterday at 12:00, daily spend reached")
        #expect(said("cancelled") == "Last check cancelled at 08:30")
    }

    /// A disabled routine has no next run: a finished one says when it checked, and nothing known says nothing.
    @Test func aRoutineWithNoNextRunSaysItsLastFinishedCheckOrNothing() {
        #expect(said("completed") == "Checked at 08:30")
        #expect(said(nil) == nil)
        #expect(said("a_status_to_come") == nil)
        #expect(said("a_status_to_come", next: at(hours: 2)) == "Next check at 14:00")
    }

    /// A next run at or before now is one the server has not yet told of starting: no next run is said of it, today's or yesterday's.
    @Test func aNextRunNotAfterNowIsSaidAsNone() {
        #expect(said(nil, next: at(hours: -0.2)) == nil)
        #expect(said(nil, next: Self.now) == nil)
        #expect(said("completed", next: at(hours: -24)) == "Checked at 08:30")
        #expect(said("noop", next: at(hours: -1)) == "Checked at 08:30, nothing to report")
        #expect(RoutineWords.idle(next: at(hours: -0.2), now: Self.now, calendar: Self.calendar) == "Idle")
        #expect(RoutineWords.idle(next: at(hours: -24), now: Self.now, calendar: Self.calendar) == "Idle")
    }

    /// The recorded desk (`wire-next/routine-desk-thread.json`): no run yet, its next on Monday 30 November at 08:30 UTC, said on
    /// the Friday before.
    @Test func theRecordedDeskSaysWhenItNextChecks() {
        let desk = ChannelThread.Desk(id: "r", slug: "deal-chief", name: "Chief of Staff", nextRunAt: Date(timeIntervalSince1970: 1_796_027_400))
        #expect(RoutineWords.state(of: desk, now: Date(timeIntervalSince1970: 1_795_780_800), calendar: Self.calendar) == "Next check on Monday at 08:30")
    }

    // MARK: The next check, by its day

    private func next(_ date: Date) -> String {
        RoutineWords.nextCheck(date, now: Self.now, calendar: Self.calendar)
    }

    @Test func aNextRunTodayIsSaidByItsClock() {
        #expect(next(at(days: 0, 14, 0)) == "Next check at 14:00")
        #expect(next(at(days: 0, 8, 30)) == "Next check at 08:30")
    }

    @Test func aNextRunOnALaterDaySaysWhichDay() {
        #expect(next(at(days: 1, 8, 30)) == "Next check tomorrow at 08:30")
        #expect(next(at(days: 3, 8, 30)) == "Next check on Saturday at 08:30")
        #expect(next(at(days: 6, 8, 30)) == "Next check on Tuesday at 08:30")
        #expect(next(at(days: 7, 8, 30)) == "Next check on 9 Dec at 08:30")
    }

    /// The clock follows the person's locale: a twelve-hour clock where theirs reads so.
    @Test func theClockIsReadAsThePersonsLocaleReadsIt() {
        var american = Self.calendar
        american.locale = Locale(identifier: "en_US")
        let said = RoutineWords.nextCheck(at(days: 0, 14, 0), now: Self.now, calendar: american)
        #expect(said.hasPrefix("Next check at 2:00") && said.hasSuffix("PM"), "\(said)")
    }

    // MARK: The thread's line

    @Test func anIdleDeskSaysWhenItNextRunsAndNothingMoreWhereTheServerGivesNone() {
        #expect(RoutineWords.idle(next: at(days: 0, 14, 0), now: Self.now, calendar: Self.calendar) == "Idle · next check at 14:00")
        #expect(RoutineWords.idle(next: at(days: 1, 8, 30), now: Self.now, calendar: Self.calendar) == "Idle · next check tomorrow at 08:30")
        #expect(RoutineWords.idle(next: nil, now: Self.now, calendar: Self.calendar) == "Idle")
    }

    /// The thread's line says what the channel's pinned row says where the last run did not end at rest; at rest, idle and when next.
    @Test func aDesksLineSaysWhatItsPinnedRowSaysUnlessItIsAtRest() {
        #expect(line("failed", next: at(hours: 2)) == "Last check failed at 08:30")
        #expect(line("budget_exceeded", at: at(hours: -24), next: at(hours: 2)) == "Stopped yesterday at 12:00, daily spend reached")
        #expect(line("waiting_approval", next: at(hours: 2)) == "Waiting on approval")
        #expect(line("cancelled") == "Last check cancelled at 08:30")
        #expect(line("running", next: at(hours: 2)) == "Checking now")
        #expect(line("noop", next: at(hours: 2)) == "Idle · next check at 14:00")
        #expect(line("completed", next: at(hours: 20.5)) == "Idle · next check tomorrow at 08:30")
        #expect(line("skipped_precheck") == "Idle")
        #expect(line(nil, next: at(hours: 2)) == "Idle · next check at 14:00")
        #expect(line("a_status_to_come", next: at(hours: -1)) == "Idle")
    }

    // MARK: Quiet checks folded (WIRE.md 4zh, O1)

    private func quiet(_ count: Int, since: Date, calendar: Calendar = Self.calendar) -> String {
        RoutineWords.quiet(.init(count: count, since: since), now: Self.now, calendar: calendar)
    }

    @Test func quietChecksSayHowManySinceWhen() {
        #expect(quiet(1, since: at(days: 0, 9, 15)) == "1 quiet check since 09:15")
        #expect(quiet(3, since: at(days: -1, 18, 0)) == "3 quiet checks since yesterday")
        #expect(quiet(6, since: at(days: -5, 14, 0)) == "6 quiet checks since Friday")
        #expect(quiet(6, since: at(days: -6, 14, 0)) == "6 quiet checks since Thursday")
        #expect(quiet(40, since: at(days: -12, 8, 30)) == "40 quiet checks since 20 Nov")
    }

    /// A since today is said by the clock of the person's locale.
    @Test func aQuietSinceTodayIsReadAsThePersonsLocaleReadsIt() {
        var american = Self.calendar
        american.locale = Locale(identifier: "en_US")
        let said = quiet(2, since: at(days: 0, 9, 15), calendar: american)
        #expect(said.hasPrefix("2 quiet checks since 9:15") && said.hasSuffix("AM"), "\(said)")
    }

    /// The pinned row folds the quiet checks into its line where the latest run was one of them and there were more than it alone.
    @Test func aPinnedRowFoldsTheQuietChecksSinceTheLastLoudRunIntoItsLine() {
        #expect(said("noop", next: at(hours: 2), quiet: .init(count: 6, since: at(days: -5, 14, 0))) == "6 quiet checks since Friday")
        #expect(said("skipped_precheck", quiet: .init(count: 2, since: at(days: 0, 8, 0))) == "2 quiet checks since 08:00")
        #expect(said("noop", quiet: .init(count: 1, since: at(hours: -3.5))) == "Checked at 08:30, nothing to report", "the latest alone is said as itself")
        #expect(said("running", quiet: .init(count: 3, since: at(days: -1, 9, 0))) == "Checking now", "a run under way says so")
        #expect(said("waiting_approval", quiet: .init(count: 3, since: at(days: -1, 9, 0))) == "Waiting on approval")
    }

    /// The thread's line stays at rest: the transcript says the quiet checks.
    @Test func aDesksLineAtRestDoesNotSayTheQuietChecks() {
        let folded = desk("noop", next: at(hours: 2), quiet: .init(count: 6, since: at(days: -5, 14, 0)))
        #expect(RoutineWords.line(of: folded, now: Self.now, calendar: Self.calendar) == "Idle · next check at 14:00")
    }
}
