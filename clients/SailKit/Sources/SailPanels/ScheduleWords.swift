import Foundation
import SailAPI

/// What wakes a company agent, in plain words: its schedule as a person says it ("Weekdays at 08:30", "Every day at 9:00", "Mondays
/// at 08:30", "Every 15 minutes", "Every 2 hours"), in the zone its cron is read in, named where it is not the person's own; an event
/// ("When a thread starts in # sales", "When a task moves to review in # sales"); a webhook; a person's hand. A cron is said in words
/// only where the words mean exactly the times the server fires it (its `CronField`: a step counts from the field's start and stops at
/// its end, so `*/45` fires at :00 and :45, never "every 45 minutes"); any other is shown as it is, so nothing is guessed.
public enum ScheduleWords {
    /// What a line says: words, or a cron said as it is (`cron`, which the page sets in the mono face); either marked off where its
    /// rule is turned off.
    public enum Line: Equatable, Sendable {
        case words(String)
        case cron(String, zone: String?, off: Bool)
    }

    /// What a cron the words can say means, in its own zone: every `n` minutes from :00 (`n` dividing 60); every `n` hours from 00:00 at
    /// minute `minute` (`n` dividing 24); or at `hour`:`minute` on the weekdays `days` (0 Sunday).
    public enum Meaning: Equatable, Sendable {
        case minutes(Int)
        case hours(Int, minute: Int)
        case days(Set<Int>, hour: Int, minute: Int)
    }

    /// What `cron` (five fields: minute, hour, day of month, month, day of week) means where words can say it exactly; nil otherwise.
    public static func meaning(_ cron: String) -> Meaning? {
        let fields = cron.split(whereSeparator: \.isWhitespace).map(String.init)
        guard fields.count == 5, fields[2] == "*", fields[3] == "*" else { return nil }
        let (minute, hour, weekday) = (fields[0], fields[1], fields[4])
        if hour == "*", weekday == "*", let every = step(minute, dividing: 60) { return .minutes(every) }
        if weekday == "*", let at = Int(minute), (0 ..< 60).contains(at), let every = step(hour, dividing: 24) { return .hours(every, minute: at) }
        guard let at = Int(minute), let hours = Int(hour), (0 ..< 60).contains(at), (0 ..< 24).contains(hours), let days = days(weekday) else { return nil }
        return .days(days, hour: hours, minute: at)
    }

    /// `cron` read in `zone` as `calendar` (whose zone is the person's) says a time; `off` where its rule is turned off. A zone is read
    /// as the server reads it (an IANA name, `Z`, `+05:30`, `UTC+05:00`, `GMT-3`); one this cannot read leaves the cron as it is, with the
    /// zone as the server holds it. A minute past the hour is said with its zone where the person's clock and the zone's are not whole
    /// hours apart (Kolkata's :30 is London's :00).
    public static func schedule(_ cron: String, zone: String?, calendar: Calendar, off: Bool = false) -> Line {
        let read = zone.map(timeZone)
        if let zone, read == .some(nil) { return .cron(cron, zone: zone, off: off) }
        let named = read ?? nil
        let shown = named.flatMap { $0.identifier == calendar.timeZone.identifier ? nil : $0 }
        guard let meaning = meaning(cron) else { return .cron(cron, zone: shown.map(zoneName), off: off) }
        let suffix = shown.map { " " + zoneName($0) } ?? ""
        let words: String = switch meaning {
        case let .minutes(every): every == 1 ? "Every minute" : "Every \(every) minutes"
        case let .hours(every, minute):
            (every == 1 ? "Every hour" : "Every \(every) hours") + (minute == 0 ? "" : ", at \(minute) past")
                + (minute != 0 && shown.map { halfApart($0, calendar.timeZone) } == true ? "," + suffix : "")
        case let .days(days, hour, minute):
            "\(said(days)) at \(time(hour: hour, minute: minute, zone: named ?? calendar.timeZone, calendar: calendar))\(suffix)"
        }
        return .words(off ? words + " · off" : words)
    }

    /// A zone as the server's `ZoneId.of` takes it: an IANA name; `Z`; an offset `+05:30`, `-0330`, `+5`, alone or after `UTC`, `GMT`
    /// or `UT`. Nil for one this cannot read.
    static func timeZone(_ zone: String) -> TimeZone? {
        if let named = TimeZone(identifier: zone), !zone.hasPrefix("+"), !zone.hasPrefix("-") { return named }
        var rest = Substring(zone)
        for prefix in ["UTC", "GMT", "UT"] where rest.hasPrefix(prefix) {
            rest = rest.dropFirst(prefix.count)
            break
        }
        if rest.isEmpty || rest == "Z" { return TimeZone(secondsFromGMT: 0) }
        guard let sign = rest.first, sign == "+" || sign == "-" else { return nil }
        let digits = rest.dropFirst()
        let parts = digits.split(separator: ":", omittingEmptySubsequences: false)
        let (hours, minutes): (Int?, Int?) = switch (parts.count, digits.count) {
        case (2, _): (Int(parts[0]), Int(parts[1]))
        case (1, 1 ... 2): (Int(digits), 0)
        case (1, 4): (Int(digits.prefix(2)), Int(digits.suffix(2)))
        default: (nil, nil)
        }
        guard let hours, let minutes, (0 ... 18).contains(hours), (0 ..< 60).contains(minutes) else { return nil }
        let seconds = (hours * 3600 + minutes * 60) * (sign == "-" ? -1 : 1)
        return TimeZone(secondsFromGMT: seconds)
    }

    /// Whether two zones' clocks now stand a part of an hour apart, so a minute past the hour in one is another minute in the other.
    private static func halfApart(_ one: TimeZone, _ other: TimeZone) -> Bool {
        (one.secondsFromGMT() - other.secondsFromGMT()) % 3600 != 0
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
            if let line = line(of: trigger, channels: channels, calendar: calendar) { lines.append(line) }
        }
        if routine.enabled { lines.append(.words(AgentWords.mentioned)) }
        return lines
    }

    /// The first schedule that wakes `routine`, its own or a rule's that is on, in words where words can say it, else as its cron;
    /// nil where no schedule wakes it (events, webhooks and mentions are not schedules).
    public static func firstSchedule(of routine: Routine, calendar: Calendar) -> Line? {
        if routine.trigger == .known(.schedule), let cron = routine.schedule { return schedule(cron, zone: routine.timezone, calendar: calendar) }
        let rule = (routine.triggers ?? []).first { $0.enabled && $0.kind == .known(.schedule) && $0.scheduleCron != nil }
        return rule.flatMap { rule in rule.scheduleCron.map { schedule($0, zone: rule.timezone, calendar: calendar) } }
    }

    public static let webhook = "When its webhook is called", byHand = "When run by hand"
    /// After a cron whose rule is turned off.
    public static let off = "· off"

    private static func line(of trigger: RoutineTrigger, channels: [String: String], calendar: Calendar) -> Line? {
        let off = !trigger.enabled
        let mark = off ? " · off" : ""
        switch trigger.kind {
        case .known(.schedule): return trigger.scheduleCron.map { schedule($0, zone: trigger.timezone, calendar: calendar, off: off) }
        case .known(.event): return .words(event(trigger, channels: channels) + mark)
        case .known(.webhook): return .words(webhook + mark)
        case .known(.manual): return .words(byHand + mark)
        case .unknown: return nil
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

    /// `*` (1), or `*/N` where N divides `whole` evenly (so the step never restarts short at the field's end): N; nil otherwise.
    private static func step(_ field: String, dividing whole: Int) -> Int? {
        if field == "*" { return 1 }
        guard field.hasPrefix("*/"), let every = Int(field.dropFirst(2)), every > 0, every < whole, whole % every == 0 else { return nil }
        return every
    }

    /// The weekdays a weekday field names (0 Sunday, 7 folded to it), from numbers and ranges alone; nil for one with a step or a name.
    private static func days(_ field: String) -> Set<Int>? {
        if field == "*" { return Set(0 ... 6) }
        var named = Set<Int>()
        for part in field.split(separator: ",", omittingEmptySubsequences: false) {
            let ends = part.split(separator: "-", omittingEmptySubsequences: false).map { Int($0) }
            guard (1 ... 2).contains(ends.count), let first = ends[0], let last = ends.last ?? nil, (0 ... 7).contains(first), (0 ... 7).contains(last), first <= last else {
                return nil
            }
            for day in first ... last { named.insert(day % 7) }
        }
        return named.isEmpty ? nil : named
    }

    /// The days as a person says them: "Every day", "Weekdays", "Weekends", "Mondays", "Mondays and Thursdays".
    private static func said(_ days: Set<Int>) -> String {
        switch days {
        case Set(0 ... 6): return "Every day"
        case Set(1 ... 5): return "Weekdays"
        case [0, 6]: return "Weekends"
        default:
            let names = days.sorted { ($0 + 6) % 7 < ($1 + 6) % 7 }.map { weekdays[$0] }
            guard let last = names.last else { return "" }
            return names.count == 1 ? last : names.dropLast().joined(separator: ", ") + " and " + last
        }
    }

    /// A zone as a schedule names it: "UTC" for the universal one (which the system calls GMT); a fixed offset (`Etc/GMT+5`, whose
    /// sign POSIX inverts) by its true offset from UTC, "UTC−5"; any other by its city, "London time".
    static func zoneName(_ zone: TimeZone) -> String {
        if zone.secondsFromGMT() == 0, ["UTC", "GMT", "Etc/UTC", "Etc/GMT", "Etc/UCT", "Etc/Zulu"].contains(zone.identifier) { return "UTC" }
        if zone.identifier.hasPrefix("Etc/") || zone.identifier.hasPrefix("GMT") { return offset(zone.secondsFromGMT()) }
        guard zone.identifier.contains("/"), let city = zone.identifier.split(separator: "/").last else { return zone.identifier }
        return city.replacingOccurrences(of: "_", with: " ") + " time"
    }

    /// "UTC+5", "UTC−3", "UTC+5:30".
    private static func offset(_ seconds: Int) -> String {
        let minutes = abs(seconds) / 60
        let sign = seconds < 0 ? "−" : "+"
        return "UTC" + sign + String(minutes / 60) + (minutes % 60 == 0 ? "" : String(format: ":%02d", minutes % 60))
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

/// Each routine's first schedule as its row says it, worked out once and kept until the routines, the person's zone or their locale
/// change: a list of hundreds of agents redrawn for an event works out no words.
public struct ScheduleBook: Sendable {
    private var key: Key?
    private var kept: [String: String] = [:]
    /// How many times the words were worked out, which a test reads.
    public private(set) var workedOut = 0

    private struct Key: Equatable, Sendable {
        let routines: [Routine]?
        let zone: String
        let locale: String
    }

    public init() {}

    public mutating func words(for routines: [Routine]?, calendar: Calendar) -> [String: String] {
        let now = Key(routines: routines, zone: calendar.timeZone.identifier, locale: (calendar.locale ?? .current).identifier)
        guard now != key else { return kept }
        workedOut += 1
        kept = [:]
        for routine in routines ?? [] {
            if let said = AgentsFacts.said(ScheduleWords.firstSchedule(of: routine, calendar: calendar)) { kept[routine.id] = said }
        }
        key = now
        return kept
    }
}
