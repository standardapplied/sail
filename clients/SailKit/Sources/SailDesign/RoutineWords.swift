import Foundation
import SailAPI

/// The words a routine's desk says of where its routine stands, from its latest run and when it next runs (WIRE.md 4zf, N3; the
/// run statuses of section 4v): said the same wherever the desk is shown at rest, the channel's row, the thread's line and People
/// and agents. Every time is said one way (``when(_:now:calendar:)``), by the clock of `calendar`'s zone in `calendar`'s locale.
public enum RoutineWords {
    public static let idle = "Idle"

    /// Where `desk`'s routine stands as of `now`:
    ///
    /// - a run under way, "Checking now"; one that waits on an approval, "Waiting on approval";
    /// - a quiet run (`noop`, `skipped_precheck`), "Checked at 08:30, nothing to report";
    /// - a run that failed, ran out of its daily spend, or was stopped, said with when;
    /// - else, when it runs next, "Next check at 14:00"; else a run that finished, "Checked at 08:30".
    ///
    /// Nil where none of that is known (no run and no next run, or a status this client does not know and no next run).
    public static func state(of desk: ChannelThread.Desk, now: Date, calendar: Calendar) -> String? {
        let when = { (date: Date) in Self.when(date, now: now, calendar: calendar) }
        if let run = desk.lastRun {
            switch run.status {
            case "queued", "running": return "Checking now"
            case "waiting_approval": return "Waiting on approval"
            case "noop", "skipped_precheck": return "Checked \(when(run.at)), nothing to report"
            case "failed": return "Last check failed \(when(run.at))"
            case "budget_exceeded": return "Stopped \(when(run.at)), daily spend reached"
            case "cancelled": return "Last check cancelled \(when(run.at))"
            default: break
            }
        }
        if let next = desk.nextRunAt { return nextCheck(next, now: now, calendar: calendar) }
        guard let run = desk.lastRun, run.status == "completed" else { return nil }
        return "Checked \(when(run.at))"
    }

    /// "Next check at 14:00", "Next check tomorrow at 08:30", "Next check on Monday at 08:30".
    public static func nextCheck(_ at: Date, now: Date, calendar: Calendar) -> String {
        "Next check \(when(at, now: now, calendar: calendar))"
    }

    /// A desk at rest on its thread's line: "Idle · next check at 14:00"; "Idle" where the server gives no next run. The server
    /// leaves the next run out while the routine is disabled and where no schedule runs it; it says nothing of which, so neither
    /// do these words.
    public static func idle(next: Date?, now: Date, calendar: Calendar) -> String {
        guard let next else { return idle }
        return idle + " · next check " + when(next, now: now, calendar: calendar)
    }

    /// When `date` is, said after a verb: "at 08:30" on `now`'s day (a time already past included, its news not yet heard),
    /// "yesterday at 08:30", "tomorrow at 08:30", "on Monday at 08:30" within six days either side, else "on 28 Nov at 08:30".
    static func when(_ date: Date, now: Date, calendar: Calendar) -> String {
        let style = Date.FormatStyle(locale: calendar.locale ?? .current, calendar: calendar, timeZone: calendar.timeZone)
        let clock = date.formatted(style.hour().minute())
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 0
        switch days {
        case 0: return "at \(clock)"
        case -1: return "yesterday at \(clock)"
        case 1: return "tomorrow at \(clock)"
        case -6 ... 6: return "on \(date.formatted(style.weekday(.wide))) at \(clock)"
        default: return "on \(date.formatted(style.day().month(.abbreviated))) at \(clock)"
        }
    }
}
