import Foundation
import SailAPI

/// The words a routine's desk says of where its routine stands, from its latest run and when it next runs (WIRE.md 4zf, N3; the
/// run statuses of section 4v): one sentence, said the same wherever the desk is shown at rest.
public enum RoutineWords {
    /// Where `desk`'s routine stands as of `now`, its times as a clock reads in `calendar`'s time zone:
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
        if let next = desk.nextRunAt { return "Next check \(when(next))" }
        guard let run = desk.lastRun, run.status == "completed" else { return nil }
        return "Checked \(when(run.at))"
    }

    /// When `date` is, said after a verb: "at 08:30" on `now`'s day, "yesterday at 08:30", "tomorrow at 08:30", "on Monday at
    /// 08:30" within six days either side, else "on 28 Nov".
    static func when(_ date: Date, now: Date, calendar: Calendar) -> String {
        let clock = TemplateBuild.clock(date, calendar.timeZone)
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 0
        switch days {
        case 0: return "at \(clock)"
        case -1: return "yesterday at \(clock)"
        case 1: return "tomorrow at \(clock)"
        case -6 ... 6: return "on \(calendar.weekdaySymbols[calendar.component(.weekday, from: date) - 1]) at \(clock)"
        default: return "on \(calendar.component(.day, from: date)) \(calendar.shortMonthSymbols[calendar.component(.month, from: date) - 1])"
        }
    }
}
