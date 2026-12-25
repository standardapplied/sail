import Foundation
import SailAPI
import SailPanels
import Testing

/// A schedule said in words only where the words mean exactly the times the server fires it: a table of crons, each said in words or
/// shown as it is, and for every one said in words its next fire times worked out from the words' meaning and from the cron as the
/// server's `CronField` reads it (a step counts from the field's start and stops at its end; 7 is Sunday; day of month and day of week
/// are either-or when both are restricted), compared.
@Suite struct ScheduleWordsTests {
    private static let london: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/London") ?? .current
        calendar.locale = Locale(identifier: "en_GB")
        return calendar
    }()

    /// Each cron, read in London by a person in London, and what it is said as: words, or nil for the cron shown as it is.
    private static let table: [(String, String?)] = [
        ("* * * * *", "Every minute"),
        ("*/1 * * * *", "Every minute"),
        ("*/2 * * * *", "Every 2 minutes"),
        ("*/5 * * * *", "Every 5 minutes"),
        ("*/10 * * * *", "Every 10 minutes"),
        ("*/12 * * * *", "Every 12 minutes"),
        ("*/15 * * * *", "Every 15 minutes"),
        ("*/20 * * * *", "Every 20 minutes"),
        ("*/30 * * * *", "Every 30 minutes"),
        ("*/45 * * * *", nil),
        ("*/7 * * * *", nil),
        ("*/40 * * * *", nil),
        ("*/59 * * * *", nil),
        ("0 * * * *", "Every hour"),
        ("15 * * * *", "Every hour, at 15 past"),
        ("0 */1 * * *", "Every hour"),
        ("0 */2 * * *", "Every 2 hours"),
        ("30 */2 * * *", "Every 2 hours, at 30 past"),
        ("0 */3 * * *", "Every 3 hours"),
        ("0 */4 * * *", "Every 4 hours"),
        ("0 */6 * * *", "Every 6 hours"),
        ("0 */8 * * *", "Every 8 hours"),
        ("0 */12 * * *", "Every 12 hours"),
        ("0 */10 * * *", nil),
        ("0 */5 * * *", nil),
        ("0 */7 * * *", nil),
        ("0 9 * * *", "Every day at 09:00"),
        ("30 8 * * 1-5", "Weekdays at 08:30"),
        ("0 10 * * 0,6", "Weekends at 10:00"),
        ("0 10 * * 6,7", "Weekends at 10:00"),
        ("0 9 * * 1", "Mondays at 09:00"),
        ("0 9 * * 7", "Sundays at 09:00"),
        ("0 9 * * 0", "Sundays at 09:00"),
        ("0 9 * * 1,4", "Mondays and Thursdays at 09:00"),
        ("0 9 * * 1,3,5", "Mondays, Wednesdays and Fridays at 09:00"),
        ("0 9 * * 0-6", "Every day at 09:00"),
        ("0 9 * * 1-7", "Every day at 09:00"),
        ("45 23 * * 5", "Fridays at 23:45"),
        ("0 0 * * *", "Every day at 00:00"),
        ("0 9 * * */2", nil),
        ("0 9 * * 1-5/2", nil),
        ("0 9 1 * *", nil),
        ("0 9 * 1 *", nil),
        ("0 9-17 * * *", nil),
        ("0,30 * * * *", nil),
        ("* 9 * * *", nil),
        ("0 9 * * MON", nil),
        ("0 9 * *", nil),
        ("0 */2 * * 1-5", nil),
    ]

    @Test func eachCronIsSaidPlainlyOrShownAsItIs() {
        for (cron, words) in Self.table {
            let line = ScheduleWords.schedule(cron, zone: "Europe/London", calendar: Self.london)
            if let words {
                #expect(line == .words(words), "\(cron)")
            } else {
                #expect(line == .cron(cron, zone: nil, off: false), "\(cron)")
            }
        }
    }

    /// For each cron said in words, its next 20 fire times from the words' meaning equal its next 20 from the cron.
    @Test func whatTheWordsMeanIsWhenTheServerFiresIt() throws {
        let start = 29_380_000
        var said = 0
        for (cron, _) in Self.table {
            guard let meaning = ScheduleWords.meaning(cron) else { continue }
            said += 1
            let reference = try #require(CronReference(cron), "\(cron) is not a cron the server takes")
            #expect(Self.next(20, after: start) { Self.fires(meaning, $0) } == Self.next(20, after: start, reference.fires), "\(cron)")
        }
        #expect(said >= 30)
    }

    @Test func aRuleTurnedOffIsMarkedOffInWordsAndAsACron() throws {
        #expect(ScheduleWords.schedule("0 9 * * *", zone: "Europe/London", calendar: Self.london, off: true) == .words("Every day at 09:00 · off"))
        #expect(ScheduleWords.schedule("*/45 * * * *", zone: "Europe/London", calendar: Self.london, off: true) == .cron("*/45 * * * *", zone: nil, off: true))
    }

    @Test func aZoneIsNamedTrulyFixedOffsetsByTheirOffsetFromUTC() {
        #expect(ScheduleWords.schedule("0 8 * * 1-5", zone: "UTC", calendar: Self.london) == .words("Weekdays at 08:00 UTC"))
        #expect(ScheduleWords.schedule("0 8 * * 1-5", zone: "America/New_York", calendar: Self.london) == .words("Weekdays at 08:00 New York time"))
        #expect(ScheduleWords.schedule("0 8 * * 1-5", zone: "Etc/GMT+5", calendar: Self.london) == .words("Weekdays at 08:00 UTC−5"))
        #expect(ScheduleWords.schedule("0 8 * * 1-5", zone: "Etc/GMT-3", calendar: Self.london) == .words("Weekdays at 08:00 UTC+3"))
        #expect(ScheduleWords.schedule("0 8 1 * *", zone: "Etc/GMT+5", calendar: Self.london) == .cron("0 8 1 * *", zone: "UTC−5", off: false))
    }

    /// A minute past the hour in a zone a part of an hour from the person's is said with its zone; on the hour, or in a zone whole
    /// hours away, it needs none.
    @Test func aMinutePastTheHourNamesItsZoneWhereTheClocksAreNotWholeHoursApart() {
        #expect(ScheduleWords.schedule("30 * * * *", zone: "Asia/Kolkata", calendar: Self.london) == .words("Every hour, at 30 past, Kolkata time"))
        #expect(ScheduleWords.schedule("15 * * * *", zone: "Asia/Kathmandu", calendar: Self.london) == .words("Every hour, at 15 past, Kathmandu time"))
        #expect(ScheduleWords.schedule("30 */2 * * *", zone: "Australia/Adelaide", calendar: Self.london) == .words("Every 2 hours, at 30 past, Adelaide time"))
        #expect(ScheduleWords.schedule("30 * * * *", zone: "America/St_Johns", calendar: Self.london) == .words("Every hour, at 30 past, St Johns time"))
        #expect(ScheduleWords.schedule("30 * * * *", zone: "America/New_York", calendar: Self.london) == .words("Every hour, at 30 past"))
        #expect(ScheduleWords.schedule("0 * * * *", zone: "Asia/Kolkata", calendar: Self.london) == .words("Every hour"))
        #expect(ScheduleWords.schedule("*/15 * * * *", zone: "Asia/Kolkata", calendar: Self.london) == .words("Every 15 minutes"))
    }

    /// Where the words of a minute past the hour name no zone, that minute is the minute the person's own clock shows at each of the
    /// next 20 fire times (worked out as instants in the cron's zone, read on a London clock).
    @Test func aMinuteSaidWithNoZoneIsTheMinuteThePersonsClockShows() throws {
        let start = try Date.ISO8601FormatStyle().parse("2026-12-24T00:00:00Z")
        for zone in ["Asia/Kolkata", "Asia/Kathmandu", "Australia/Adelaide", "America/St_Johns", "America/New_York", "Asia/Tokyo", "UTC"] {
            for minute in [15, 30, 45] {
                guard case let .words(words) = ScheduleWords.schedule("\(minute) * * * *", zone: zone, calendar: Self.london), !words.contains("time") else { continue }
                var cron = Calendar(identifier: .gregorian)
                cron.timeZone = try #require(TimeZone(identifier: zone))
                let first = try #require(cron.nextDate(after: start, matching: DateComponents(minute: minute), matchingPolicy: .strict))
                for hour in 0 ..< 20 {
                    let fire = first.addingTimeInterval(Double(hour) * 3600)
                    #expect(Self.london.component(.minute, from: fire) == minute, "\(minute) * * * * in \(zone) said \(words)")
                }
            }
        }
    }

    /// The zones the server takes (`ZoneId.of`) are read as it reads them; one this cannot read leaves the cron as it is, with the zone
    /// as the server holds it.
    @Test func aZoneIsReadAsTheServerReadsItOrShownAsItIs() {
        #expect(ScheduleWords.schedule("0 8 * * 1-5", zone: "Z", calendar: Self.london) == .words("Weekdays at 08:00 UTC"))
        #expect(ScheduleWords.schedule("0 8 * * 1-5", zone: "+05:30", calendar: Self.london) == .words("Weekdays at 08:00 UTC+5:30"))
        #expect(ScheduleWords.schedule("0 8 * * 1-5", zone: "UTC+05:00", calendar: Self.london) == .words("Weekdays at 08:00 UTC+5"))
        #expect(ScheduleWords.schedule("0 8 * * 1-5", zone: "GMT-03:00", calendar: Self.london) == .words("Weekdays at 08:00 UTC−3"))
        #expect(ScheduleWords.schedule("0 8 * * 1-5", zone: "-0330", calendar: Self.london) == .words("Weekdays at 08:00 UTC−3:30"))
        #expect(ScheduleWords.schedule("0 8 * * 1-5", zone: "Mars/Olympus", calendar: Self.london) == .cron("0 8 * * 1-5", zone: "Mars/Olympus", off: false))
        #expect(ScheduleWords.schedule("0 8 * * 1-5", zone: "+25:00", calendar: Self.london) == .cron("0 8 * * 1-5", zone: "+25:00", off: false))
    }

    /// The words kept for a row are worked out again when the person's zone or locale changes, not only the routines.
    @Test func theWordsKeptAreWorkedOutAgainForAnotherZoneOrLocale() throws {
        let routine = Routine(id: "r", name: "R", channelID: "c", trigger: .known(.schedule), schedule: "0 8 * * 1-5", timezone: "Europe/London", enabled: true)
        var book = ScheduleBook()
        #expect(book.words(for: [routine], calendar: Self.london)["r"] == "Weekdays at 08:00")
        _ = book.words(for: [routine], calendar: Self.london)
        #expect(book.workedOut == 1)
        var tokyo = Self.london
        tokyo.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        #expect(book.words(for: [routine], calendar: tokyo)["r"] == "Weekdays at 08:00 London time")
        var american = Self.london
        american.locale = Locale(identifier: "en_US")
        #expect(book.words(for: [routine], calendar: american)["r"]?.hasSuffix("AM") == true, "the American clock")
        #expect(book.workedOut == 3)
    }

    /// A row's schedule is the first that is on and is a schedule: never a rule turned off, an event or a webhook.
    @Test func aRowsScheduleIsTheFirstScheduleThatIsOn() throws {
        let made = Date(timeIntervalSince1970: 0)
        func rule(_ kind: RoutineTrigger.Kind, cron: String? = nil, on: Bool = true) -> RoutineTrigger {
            RoutineTrigger(id: "t\(kind)\(on)", routineID: "r", kind: .known(kind), enabled: on, scheduleCron: cron, timezone: "Europe/London",
                           eventType: kind == .event ? .known(.threadAdded) : nil, createdAt: made, updatedAt: made)
        }
        let rules = [rule(.event), rule(.webhook), rule(.schedule, cron: "0 7 * * *", on: false), rule(.schedule, cron: "0 9 * * 1")]
        let manual = Routine(id: "r", name: "R", channelID: "c", trigger: .known(.manual), enabled: true, triggers: rules)
        #expect(ScheduleWords.firstSchedule(of: manual, calendar: Self.london) == .words("Mondays at 09:00"))
        let eventsOnly = Routine(id: "r", name: "R", channelID: "c", trigger: .known(.manual), enabled: true, triggers: [rule(.event), rule(.webhook)])
        #expect(ScheduleWords.firstSchedule(of: eventsOnly, calendar: Self.london) == nil)
        let own = Routine(id: "r", name: "R", channelID: "c", trigger: .known(.schedule), schedule: "30 8 * * 1-5", timezone: "Europe/London", enabled: true, triggers: rules)
        #expect(ScheduleWords.firstSchedule(of: own, calendar: Self.london) == .words("Weekdays at 08:30"))
        #expect(ScheduleWords.lines(of: manual, channels: [:], calendar: Self.london).contains(.words("Every day at 07:00 · off")))
    }

    // MARK: Fire times, in a zone's wall clock, by whole minutes from 1970-01-01T00:00 (a Thursday)

    private static func next(_ count: Int, after start: Int, _ fires: (Int) -> Bool) -> [Int] {
        var found: [Int] = [], minute = start
        while found.count < count, minute < start + 60 * 24 * 7 * 30 {
            minute += 1
            if fires(minute) { found.append(minute) }
        }
        return found
    }

    /// What the words say, read as a person reads them: "every 45 minutes" is 45 minutes apart all day, not two times an hour.
    private static func fires(_ meaning: ScheduleWords.Meaning, _ minute: Int) -> Bool {
        let (m, h, weekday) = (minute % 60, minute / 60 % 24, (minute / 1440 + 4) % 7)
        switch meaning {
        case let .minutes(every): return minute % every == 0
        case let .hours(every, at): return m == at && (minute / 60) % every == 0
        case let .days(days, hour, at): return m == at && h == hour && days.contains(weekday)
        }
    }
}

/// A cron as the server's `CronField` and `CronSchedule` read it (sail-core, `ai.singlr.sail.routine`): each item `*`, `a`, `a-b`,
/// with `/step` from its start to the field's end (`a/step` runs to the end too); day of week 0 to 7, 7 folded to Sunday and `*`
/// ending at 6; day of month and day of week either-or when neither is a wildcard (`*` or `*/1`).
private struct CronReference {
    let minutes: Set<Int>, hours: Set<Int>, days: Set<Int>, months: Set<Int>, weekdays: Set<Int>
    let anyDay: Bool, anyWeekday: Bool

    init?(_ cron: String) {
        let fields = cron.split(whereSeparator: \.isWhitespace).map(String.init)
        guard fields.count == 5,
              let minutes = Self.field(fields[0], 0, 59, fold: false), let hours = Self.field(fields[1], 0, 23, fold: false),
              let days = Self.field(fields[2], 1, 31, fold: false), let months = Self.field(fields[3], 1, 12, fold: false),
              let weekdays = Self.field(fields[4], 0, 7, fold: true)
        else { return nil }
        (self.minutes, self.hours, self.days, self.months, self.weekdays) = (minutes, hours, days, months, weekdays)
        anyDay = ["*", "*/1"].contains(fields[2])
        anyWeekday = ["*", "*/1"].contains(fields[4])
    }

    /// Whether it fires at `minute` (whole minutes from 1970-01-01T00:00, a Thursday), reading only the clock and the weekday; a day
    /// of month or a month restricted is not one the words say, so it is read as never.
    func fires(_ minute: Int) -> Bool {
        let (m, h, weekday) = (minute % 60, minute / 60 % 24, (minute / 1440 + 4) % 7)
        guard minutes.contains(m), hours.contains(h), months.count == 12, anyDay else { return false }
        return anyWeekday || weekdays.contains(weekday)
    }

    private static func field(_ field: String, _ low: Int, _ high: Int, fold: Bool) -> Set<Int>? {
        var values = Set<Int>()
        for item in field.split(separator: ",", omittingEmptySubsequences: false).map(String.init) {
            let parts = item.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            guard (1 ... 2).contains(parts.count) else { return nil }
            let step = parts.count == 2 ? Int(parts[1]) : 1
            guard let step, (1 ... high).contains(step) else { return nil }
            let upper = fold ? 6 : high
            let range = parts[0]
            var start: Int, end: Int
            if range == "*" {
                (start, end) = (low, upper)
            } else if range.contains("-") {
                let ends = range.split(separator: "-", omittingEmptySubsequences: false).map { Int($0) }
                guard ends.count == 2, let first = ends[0], let last = ends[1], (low ... high).contains(first), (low ... high).contains(last), first <= last else { return nil }
                (start, end) = (first, last)
            } else {
                guard let one = Int(range), (low ... high).contains(one) else { return nil }
                start = parts.count == 2 && fold && one == 7 ? 0 : one
                end = parts.count == 2 ? upper : one
            }
            for value in stride(from: start, through: end, by: step) { values.insert(fold && value == 7 ? 0 : value) }
        }
        return values.isEmpty ? nil : values
    }
}
