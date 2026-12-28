import Foundation
import SailAPI

/// The schedules the trigger sheet offers, each mapped to five cron fields on the client (WIRE.md 4zzd AE2: the server takes no
/// `@daily` macros), and Custom cron for any other.
public enum SchedulePreset: String, CaseIterable, Sendable {
    case hourly, daily, weekdays, weekly, custom

    /// Whether the time of day is asked.
    public var asksTime: Bool {
        self == .daily || self == .weekdays || self == .weekly
    }
}

/// One trigger as the sheet edits it, and as the page holds it until it is saved: its kind (which never changes once made), a
/// schedule's preset, time, day and zone or its own cron, an event, its channel and stage, and whether it is on. What it sends is
/// worked out here: the cron a preset means, the fields a create sends, and only the fields a change changed.
public struct TriggerDraft: Equatable, Sendable {
    public let kind: RoutineTrigger.Kind
    public var preset = SchedulePreset.weekdays
    public var hour = 9
    public var minute = 0
    /// The day of a weekly schedule, 0 Sunday.
    public var weekday = 1
    public var cron = ""
    public var zone: String
    public var event = Open<RoutineTrigger.Event>.known(.threadAdded)
    public var channelID: String?
    /// A `task.changed` event's stage, "" for any.
    public var stage = ""
    public var enabled = true

    /// A new trigger of `kind`, a schedule's zone the person's (`zone`), an event's channel the agent's home.
    public init(kind: RoutineTrigger.Kind, zone: String, channel: String?) {
        self.kind = kind
        self.zone = zone
        channelID = channel
    }

    /// A trigger as the server holds it, of a kind the app knows (nil for another): a schedule opened on the preset its cron means
    /// exactly, else on Custom cron with its cron.
    public init?(_ trigger: RoutineTrigger, zone fallback: String) {
        guard case let .known(kind) = trigger.kind else { return nil }
        self.init(kind: kind, zone: trigger.timezone ?? fallback, channel: trigger.eventChannelID)
        enabled = trigger.enabled
        if let cron = trigger.scheduleCron { read(cron) }
        if let event = trigger.eventType { self.event = event }
        stage = trigger.eventStage ?? ""
    }

    /// A routine's own schedule (`trigger_kind: schedule`), or its own webhook.
    init(own settings: RoutineSettings, zone fallback: String) {
        let webhook = settings.trigger == .known(.webhook)
        self.init(kind: webhook ? .webhook : .schedule, zone: settings.timezone ?? fallback, channel: nil)
        if let cron = settings.schedule { read(cron) }
    }

    /// The preset, time and day `cron` means, or Custom cron holding it as it is.
    private mutating func read(_ cron: String) {
        self.cron = cron
        preset = .custom
        let fields = cron.split(whereSeparator: \.isWhitespace).map(String.init)
        guard fields.count == 5, fields[2] == "*", fields[3] == "*" else { return }
        if fields[0] == "0", fields[1] == "*", fields[4] == "*" {
            preset = .hourly
            return
        }
        guard let minute = Int(fields[0]), let hour = Int(fields[1]), (0 ..< 60).contains(minute), (0 ..< 24).contains(hour) else { return }
        (self.minute, self.hour) = (minute, hour)
        switch fields[4] {
        case "*": preset = .daily
        case "1-5": preset = .weekdays
        default:
            guard let day = Int(fields[4]), (0 ... 7).contains(day), fields[4].count == 1 else { return }
            weekday = day % 7
            preset = .weekly
        }
    }

    /// The five cron fields it sends: the preset's, or the custom cron as typed (spaces trimmed); nil for a kind with no schedule.
    public var schedule: String? {
        guard kind == .schedule else { return nil }
        let at = "\(minute) \(hour)"
        switch preset {
        case .hourly: return "0 * * * *"
        case .daily: return at + " * * *"
        case .weekdays: return at + " * * 1-5"
        case .weekly: return at + " * * \(weekday)"
        case .custom: return cron.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
    }

    /// Why it cannot be sent yet, in words; nil where it can. A custom cron is checked for five fields before it is sent (the server
    /// says what else is wrong with it, in its words); an event needs its channel; a stage is at most 64 characters.
    public var problem: String? {
        switch kind {
        case .schedule:
            guard preset == .custom else { return nil }
            return cron.split(whereSeparator: \.isWhitespace).count == 5 ? nil : AgentFormWords.cronFields
        case .event:
            return stage.count > Self.longestStage ? AgentFormWords.stageTooLong : nil
        case .webhook, .manual:
            return nil
        }
    }

    /// The longest stage the server takes.
    public static let longestStage = 64

    /// The stage sent: of `task.changed` alone, none for any.
    private var sentStage: String? {
        event == .known(.taskChanged) && !stage.isEmpty ? stage : nil
    }

    /// What its create sends: its kind and what that kind holds.
    public var created: TriggerFields {
        var fields = TriggerFields()
        fields.kind = kind
        switch kind {
        case .schedule:
            fields.schedule = schedule
            fields.timezone = zone
        case .event:
            fields.event = event
            fields.eventChannelID = channelID
            fields.eventStage = sentStage
        case .webhook, .manual:
            break
        }
        if !enabled { fields.enabled = false }
        return fields
    }

    /// What its change sends, from `old` as the server holds it: each field that differs, nothing else; never its kind.
    public func changes(from old: Self) -> TriggerFields {
        var fields = TriggerFields()
        if enabled != old.enabled { fields.enabled = enabled }
        switch kind {
        case .schedule:
            if schedule != old.schedule { fields.schedule = schedule }
            if zone != old.zone { fields.timezone = zone }
        case .event:
            if event != old.event { fields.event = event }
            if channelID != old.channelID { fields.eventChannelID = channelID }
            if let stage = sentStage, stage != old.sentStage { fields.eventStage = stage }
        case .webhook, .manual:
            break
        }
        return fields
    }

    /// Why a change from `old` cannot be sent: a stage taken off, which the wire cannot clear.
    public func changeProblem(from old: Self) -> String? {
        if let problem { return problem }
        return old.sentStage != nil && sentStage == nil && kind == .event ? AgentFormWords.stageKept : nil
    }
}

/// A schedule's time of day as the system's time picker takes it: an hour and a minute on a clock, not an instant. The picker is driven
/// in one fixed zone (``zone``, UTC, which keeps no daylight saving) on one fixed day, both here, so what it shows is the hour and minute
/// the draft holds whatever the phone's zone, the trigger's zone, or a zone the phone cannot read; the trigger's zone is sent as it is.
public enum WallClock {
    /// The zone the picker is driven in.
    public static let zone = TimeZone(secondsFromGMT: 0) ?? .gmt

    /// The calendar the picker is driven with.
    public static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar
    }

    /// The instant the picker shows `hour`:`minute` at.
    public static func date(hour: Int, minute: Int) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 1, day: 5, hour: hour, minute: minute)) ?? Date(timeIntervalSince1970: 0)
    }

    /// The hour and minute the picker shows at `date`.
    public static func time(of date: Date) -> (hour: Int, minute: Int) {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return (parts.hour ?? 0, parts.minute ?? 0)
    }
}
