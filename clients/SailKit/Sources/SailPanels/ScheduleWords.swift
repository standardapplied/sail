import Foundation
import SailAPI

/// What wakes a company agent, in plain words: its schedule as a person says it ("Weekdays at 08:30", "Every day at 9:00", "Mondays
/// at 08:30", "Every 15 minutes", "Every 2 hours"), in the zone its cron is read in, named where it is not the person's own; an event
/// ("When a thread starts in # sales", "When a task moves to review in # sales"); a webhook; a person's hand. A cron this cannot say
/// plainly is shown as it is, so nothing is guessed.
public enum ScheduleWords {
    /// What a line says: words, or a cron said as it is (`cron`, which the page sets in the mono face).
    public enum Line: Equatable, Sendable {
        case words(String)
        case cron(String, zone: String?)
    }

    /// `cron` (five fields: minute, hour, day of month, month, day of week) read in `zone` as `calendar` (whose zone is the person's)
    /// says a time.
    public static func schedule(_ cron: String, zone: String?, calendar: Calendar) -> Line {
        let fields = cron.split(whereSeparator: \.isWhitespace).map(String.init)
        let named = zone.flatMap(TimeZone.init(identifier:))
        let shown = named.flatMap { $0.identifier == calendar.timeZone.identifier ? nil : $0 }
        guard fields.count == 5, fields[2] == "*", fields[3] == "*" else { return .cron(cron, zone: shown.map(zoneName)) }
        let (minute, hour, weekday) = (fields[0], fields[1], fields[4])
        if weekday == "*", hour == "*", let every = step(minute) { return .words(every == 1 ? "Every minute" : "Every \(every) minutes") }
        if weekday == "*", let at = Int(minute), let every = step(hour), (0 ..< 60).contains(at) {
            return .words(every == 1 ? "Every hour" : "Every \(every) hours")
        }
        guard let at = Int(minute), let hours = Int(hour), (0 ..< 60).contains(at), (0 ..< 24).contains(hours), let days = days(weekday) else {
            return .cron(cron, zone: shown.map(zoneName))
        }
        let clock = time(hour: hours, minute: at, zone: named ?? calendar.timeZone, calendar: calendar)
        let suffix = shown.map { " " + zoneName($0) } ?? ""
        return .words("\(days) at \(clock)\(suffix)")
    }

    /// The lines of what wakes `routine`, in order: its own schedule, then each rule (a rule turned off said so), then a mention,
    /// which wakes every company agent that is on. `channels` names a channel by its id.
    public static func lines(of routine: Routine, channels: [String: String], calendar: Calendar) -> [Line] {
        var lines: [Line] = []
        if routine.trigger == .known(.schedule), let cron = routine.schedule {
            lines.append(schedule(cron, zone: routine.timezone, calendar: calendar))
        } else if routine.trigger == .known(.webhook) {
            lines.append(.words(webhook))
        }
        for trigger in routine.triggers ?? [] {
            guard let line = line(of: trigger, channels: channels, calendar: calendar) else { continue }
            lines.append(trigger.enabled ? line : off(line))
        }
        if routine.enabled { lines.append(.words(AgentWords.mentioned)) }
        return lines
    }

    public static let webhook = "When its webhook is called", byHand = "When run by hand"

    private static func line(of trigger: RoutineTrigger, channels: [String: String], calendar: Calendar) -> Line? {
        switch trigger.kind {
        case .known(.schedule): trigger.scheduleCron.map { schedule($0, zone: trigger.timezone, calendar: calendar) }
        case .known(.event): .words(event(trigger, channels: channels))
        case .known(.webhook): .words(webhook)
        case .known(.manual): .words(byHand)
        case .unknown: nil
        }
    }

    /// "When a thread starts in # sales", "When a task moves to review", "When a task changes".
    private static func event(_ trigger: RoutineTrigger, channels: [String: String]) -> String {
        let place = trigger.eventChannelID.flatMap { channels[$0] }.map { " in # " + $0 } ?? ""
        switch trigger.eventType {
        case .known(.threadAdded)?: return "When a thread starts" + place
        case .known(.taskChanged)?:
            let stage = trigger.eventStage.map { " to " + $0.replacingOccurrences(of: "_", with: " ") } ?? ""
            return (stage.isEmpty ? "When a task changes" : "When a task moves" + stage) + place
        case .unknown?, nil: return "When something happens" + place
        }
    }

    private static func off(_ line: Line) -> Line {
        switch line {
        case let .words(words): .words(words + " · off")
        case .cron: line
        }
    }

    /// `*/N` or `*` as a step: N, or 1.
    private static func step(_ field: String) -> Int? {
        if field == "*" { return 1 }
        guard field.hasPrefix("*/"), let every = Int(field.dropFirst(2)), every > 0 else { return nil }
        return every
    }

    /// The days a weekday field names, as a person says them: "Every day", "Weekdays", "Weekends", "Mondays", "Mondays and
    /// Thursdays"; nil for one this cannot say.
    private static func days(_ field: String) -> String? {
        if field == "*" { return "Every day" }
        var named = Set<Int>()
        for part in field.split(separator: ",") {
            let ends = part.split(separator: "-").compactMap { Int($0) }
            guard ends.count == (part.contains("-") ? 2 : 1), ends.allSatisfy({ (0 ... 7).contains($0) }) else { return nil }
            let first = ends[0], last = ends.last ?? first
            guard first <= last else { return nil }
            for day in first ... last { named.insert(day % 7) }
        }
        switch named {
        case Set(0 ... 6): return "Every day"
        case Set(1 ... 5): return "Weekdays"
        case [0, 6]: return "Weekends"
        default:
            let names = named.sorted { ($0 + 6) % 7 < ($1 + 6) % 7 }.map { weekdays[$0] }
            guard let last = names.last else { return nil }
            return names.count == 1 ? last : names.dropLast().joined(separator: ", ") + " and " + last
        }
    }

    /// A zone as a schedule names it: "UTC" for the universal one (which the system calls GMT), else by its city, "London time".
    private static func zoneName(_ zone: TimeZone) -> String {
        if zone.secondsFromGMT() == 0, ["UTC", "GMT", "Etc/UTC", "Etc/GMT"].contains(zone.identifier) { return "UTC" }
        guard let city = zone.identifier.split(separator: "/").last, zone.identifier.contains("/") else { return zone.identifier }
        return city.replacingOccurrences(of: "_", with: " ") + " time"
    }

    private static let weekdays = ["Sundays", "Mondays", "Tuesdays", "Wednesdays", "Thursdays", "Fridays", "Saturdays"]

    /// `hour:minute` as `calendar`'s locale says a time of day, read in `zone`.
    private static func time(hour: Int, minute: Int, zone: TimeZone, calendar: Calendar) -> String {
        var zoned = calendar
        zoned.timeZone = zone
        let day = zoned.date(from: DateComponents(year: 2026, month: 1, day: 5, hour: hour, minute: minute)) ?? Date(timeIntervalSince1970: 0)
        let style = Date.FormatStyle(locale: calendar.locale ?? .current, calendar: zoned, timeZone: zone)
        return day.formatted(style.hour().minute())
    }
}
