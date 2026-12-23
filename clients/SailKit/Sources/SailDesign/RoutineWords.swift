import Foundation

/// How a routine's desk thread says where its routine stands between runs, from what the thread carries of it (`thread.routine`,
/// WIRE.md section 4zf, N3): idle, and when it next runs where the server gives that. The server leaves the next run out while
/// the routine is disabled and where no schedule runs it; it says nothing of which, so neither do these words.
public enum RoutineWords {
    public static let idle = "Idle"

    /// "Idle · next check at 14:00"; "Idle" where the server gives no next run.
    public static func idle(next: Date?, now: Date, calendar: Calendar, locale: Locale) -> String {
        guard let next else { return idle }
        return idle + " · " + nextCheck(next, now: now, calendar: calendar, locale: locale)
    }

    /// When the routine next runs, by the clock in `calendar`'s zone: "next check at 14:00" today (or a time already past, the
    /// run's news not yet heard), "next check tomorrow at 08:30", "next check Mon at 08:30" within the week, "next check 4 Jan at
    /// 08:30" past it.
    public static func nextCheck(_ at: Date, now: Date, calendar: Calendar, locale: Locale) -> String {
        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        let time = at.formatted(style.hour().minute())
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: at)).day ?? 0
        let day: String? = switch days {
        case ...0: nil
        case 1: "tomorrow"
        case 2 ... 6: at.formatted(style.weekday(.abbreviated))
        default: at.formatted(style.day().month(.abbreviated))
        }
        return "next check " + (day.map { $0 + " " } ?? "") + "at " + time
    }
}
