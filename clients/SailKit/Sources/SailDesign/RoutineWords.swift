import Foundation
import SailAPI

/// The words a routine's desk says of where its routine stands, from its latest run, when it next runs and the quiet checks it
/// folded (WIRE.md 4zf, N3; the run statuses of section 4v; 4zh, O1): said the same wherever the desk is shown, the channel's pinned
/// row (``state(of:now:calendar:)``), the thread's line (``line(of:now:calendar:)``), which says the same but at rest, its
/// transcript's quiet lines (``quiet(_:now:calendar:)``), and People and agents. Every time is said one way (``when(_:now:calendar:)``,
/// and after "since", ``since(_:now:calendar:)``), by the clock of `calendar`'s zone in `calendar`'s locale. A next run at or before
/// `now` is one whose start the server has not told yet, and is said as none.
public enum RoutineWords {
    public static let idle = "Idle"

    /// Where `desk`'s routine stands as of `now`:
    ///
    /// - a run under way, "Checking now"; one that waits on an approval, "Waiting on approval";
    /// - a quiet run (`noop`, `skipped_precheck`), "Checked at 08:30, nothing to report"; where it was one of more quiet checks
    ///   since the newest loud run, those folded, "6 quiet checks since Friday";
    /// - a run that failed, ran out of its daily spend, or was stopped, said with when;
    /// - else, when it runs next, "Next check at 14:00"; else a run that finished, "Checked at 08:30".
    ///
    /// Nil where none of that is known (no run and no next run, or a status this client does not know and no next run).
    public static func state(of desk: ChannelThread.Desk, now: Date, calendar: Calendar) -> String? {
        if let run = desk.lastRun, endedQuiet(run.status), let folded = desk.quietBefore, folded.count > 1 { return quiet(folded, now: now, calendar: calendar) }
        if let run = desk.lastRun, let said = said(run, now: now, calendar: calendar) { return said }
        if let next = next(desk, after: now) { return nextCheck(next, now: now, calendar: calendar) }
        guard let run = desk.lastRun, run.status == .known(.completed) else { return nil }
        return "Checked \(when(run.at, now: now, calendar: calendar))"
    }

    /// A desk on its thread's line: what ``state(of:now:calendar:)`` says of a run under way, waiting, or ended badly; else, at rest
    /// (a run finished or quiet, none yet, or one of a status this client does not know), ``idle(next:now:calendar:)``.
    public static func line(of desk: ChannelThread.Desk, now: Date, calendar: Calendar) -> String {
        if let run = desk.lastRun, !rests(run.status), let said = said(run, now: now, calendar: calendar) { return said }
        return idle(next: desk.nextRunAt, now: now, calendar: calendar)
    }

    /// "Next check at 14:00", "Next check tomorrow at 08:30", "Next check on Monday at 08:30".
    public static func nextCheck(_ at: Date, now: Date, calendar: Calendar) -> String {
        "Next check \(when(at, now: now, calendar: calendar))"
    }

    /// A desk at rest on its thread's line: "Idle · next check at 14:00"; "Idle" where the server gives no next run after `now`. The
    /// server leaves the next run out while the routine is disabled and where no schedule runs it; it says nothing of which, so
    /// neither do these words.
    public static func idle(next: Date?, now: Date, calendar: Calendar) -> String {
        guard let next, next > now else { return idle }
        return idle + " · next check " + when(next, now: now, calendar: calendar)
    }

    /// Quiet checks a routine folded, and since when: "1 quiet check since 14:02", "6 quiet checks since Friday", "40 quiet checks
    /// since 20 Nov".
    public static func quiet(_ folded: ChannelThread.Desk.QuietBefore, now: Date, calendar: Calendar) -> String {
        "\(folded.count) quiet check\(folded.count == 1 ? "" : "s") since \(since(folded.since, now: now, calendar: calendar))"
    }

    /// What `run` says of itself, with when it ended; nil for a run that finished or a status this client does not know.
    private static func said(_ run: ChannelThread.Desk.Run, now: Date, calendar: Calendar) -> String? {
        let ended = when(run.at, now: now, calendar: calendar)
        return switch run.status {
        case .known(.queued), .known(.running): "Checking now"
        case .known(.waitingApproval): "Waiting on approval"
        case .known(.noop), .known(.skippedPrecheck): "Checked \(ended), nothing to report"
        case .known(.failed): "Last check failed \(ended)"
        case .known(.budgetExceeded): "Stopped \(ended), daily spend reached"
        case .known(.cancelled): "Last check cancelled \(ended)"
        case .known(.completed), .unknown: nil
        }
    }

    /// Whether a run of `status` ended quiet: it found nothing to do.
    private static func endedQuiet(_ status: Open<ChannelThread.Desk.Run.Status>) -> Bool {
        status == .known(.noop) || status == .known(.skippedPrecheck)
    }

    /// Whether a run of `status` left its routine at rest: finished, quiet, or of a status this client does not know.
    private static func rests(_ status: Open<ChannelThread.Desk.Run.Status>) -> Bool {
        switch status {
        case .known(.completed), .known(.noop), .known(.skippedPrecheck), .unknown: true
        case .known(.queued), .known(.running), .known(.waitingApproval), .known(.failed), .known(.budgetExceeded), .known(.cancelled): false
        }
    }

    /// `desk`'s next run where it is after `now`.
    private static func next(_ desk: ChannelThread.Desk, after now: Date) -> Date? {
        desk.nextRunAt.flatMap { $0 > now ? $0 : nil }
    }

    /// When `date` is, said after a verb: "at 08:30" on `now`'s day,
    /// "yesterday at 08:30", "tomorrow at 08:30", "on Monday at 08:30" within six days either side, else "on 28 Nov at 08:30".
    public static func when(_ date: Date, now: Date, calendar: Calendar) -> String {
        let (day, clock) = Day.of(date, now: now, calendar: calendar)
        return switch day {
        case .same: "at \(clock)"
        case let .beside(word): "\(word) at \(clock)"
        case let .named(name): "on \(name) at \(clock)"
        }
    }

    /// When `date` was, said after "since": by its clock on `now`'s day, "14:02"; else by its day alone, "yesterday", "Friday" within
    /// six days, else "20 Nov".
    static func since(_ date: Date, now: Date, calendar: Calendar) -> String {
        let (day, clock) = Day.of(date, now: now, calendar: calendar)
        return switch day {
        case .same: clock
        case let .beside(word), let .named(word): word
        }
    }

    /// The day a time is on as `now`'s says it, with its clock: the same day; the day either side ("yesterday", "tomorrow"); or one
    /// named, by its weekday within six days either side ("Monday"), else by its date ("28 Nov").
    private enum Day {
        case same
        case beside(String)
        case named(String)

        static func of(_ date: Date, now: Date, calendar: Calendar) -> (day: Day, clock: String) {
            let style = Date.FormatStyle(locale: calendar.locale ?? .current, calendar: calendar, timeZone: calendar.timeZone)
            let clock = date.formatted(style.hour().minute())
            let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 0
            let day: Day = switch days {
            case 0: .same
            case -1: .beside("yesterday")
            case 1: .beside("tomorrow")
            case -6 ... 6: .named(date.formatted(style.weekday(.wide)))
            default: .named(date.formatted(style.day().month(.abbreviated)))
            }
            return (day, clock)
        }
    }
}
