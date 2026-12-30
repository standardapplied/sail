import Foundation
import SailAPI
import SailDesign
import SailSession

/// What a company agent's edit page decides the same way on the Mac and the phone, whatever draws it: whether it may be left, what
/// runs the agent, how a budget and a time of day read as typed, and what a trigger being entered may become.
extension AgentEditor {
    /// A save on its way, or a secret it made not seen yet: the page may not go.
    public var busy: Bool {
        form?.saving == true || !webhooks.isEmpty
    }

    /// Something the person changed is not saved, and they may save it.
    public var unsaved: Bool {
        form?.changed == true && form?.mayEdit == true && !deleted
    }

    /// Leaving now would lose something, or cut a write short.
    public var holds: Bool {
        busy || unsaved
    }

    /// What may run the agent: each coding agent the agents' list names, then Helios.
    public var engines: [(value: AgentEngine, title: String)] {
        harnesses.map { (value: AgentEngine.harness($0.id), title: $0.name) } + [(value: .helios, title: AgentFormWords.runtime(.helios, harness: nil))]
    }

    /// What runs the agent as its row says it: Helios, or its coding agent by the name the agents' list gives it.
    public var engineSaid: String {
        let values = values
        guard values.runtime != .known(.helios) else { return AgentFormWords.runtime(.helios, harness: nil) }
        let named = values.agent.flatMap { agent in harnesses.first { $0.id == agent }?.name } ?? values.agent
        return AgentFormWords.runtime(.harness, harness: named)
    }
}

/// What runs a company agent: one of the coding agents, by its harness, or Helios.
public enum AgentEngine: Hashable, Sendable {
    case harness(String)
    case helios

    private static let prefix = "harness:"

    /// It as a pick sheet's choice names it.
    public var id: String {
        switch self {
        case let .harness(harness): Self.prefix + harness
        case .helios: RuntimeKind.helios.rawValue
        }
    }

    public init(id: String) {
        self = id == RuntimeKind.helios.rawValue ? .helios : .harness(String(id.dropFirst(Self.prefix.count)))
    }
}

extension AgentValues {
    /// What runs it; nil for a coding agent not chosen yet, or a runtime the app does not know.
    public var engine: AgentEngine? {
        get {
            switch runtime {
            case .known(.helios): .helios
            case .known(.harness): agent.map(AgentEngine.harness)
            case .unknown: nil
            }
        }
        set {
            switch newValue {
            case .helios?: runtime = .known(.helios)
            case let .harness(harness)?: (runtime, agent) = (.known(.harness), harness)
            case nil: break
            }
        }
    }

    /// Its spend a day as its field shows it to edit: empty for no limit.
    public func dailyTyped(locale: Locale) -> String {
        dailyBudgetCents > 0 ? Self.dollars(dailyBudgetCents, locale: locale) : ""
    }

    /// A run's budget as its field shows it to edit: empty where it has none.
    public func runTyped(locale: Locale) -> String {
        budgetCents.map { Self.dollars($0, locale: locale) } ?? ""
    }
}

extension AgentForm {
    /// Channel `id` as a row says it: "# deals", or that the person is not in it; nil for none.
    public func channelSaid(_ id: String?) -> String? {
        id.map { id in channelNames[id].map(FoundationWords.channel) ?? AgentFormWords.notMember }
    }
}

extension AgentFormWords {
    /// The channel an event's trigger hears, as its row says it: none named is the agent's home channel (the server's default),
    /// one the person is not in, or whose form is not read, so said.
    public static func heard(in channel: String?, of form: AgentForm?) -> String {
        guard let channel else { return homeChannel }
        return form?.channelSaid(channel) ?? notMember
    }
}

extension TriggerDraft {
    /// The kinds a new trigger is chosen among, in the order they are offered.
    public static let kinds: [RoutineTrigger.Kind] = [.schedule, .event, .webhook, .manual]

    /// A new trigger of `kind` in place of this one: its zone kept, and its channel, the agent's `home` where it had none.
    public func switched(to kind: RoutineTrigger.Kind, home: String?) -> Self {
        kind == self.kind ? self : Self(kind: kind, zone: zone, channel: channelID ?? home)
    }

    /// Why it cannot be taken as entered, said while it is entered: nothing of a custom cron not typed yet; else why it cannot be
    /// sent, as a change from `saved` where the server holds it.
    public func entryProblem(from saved: Self?) -> String? {
        if kind == .schedule, preset == .custom, cron.isEmpty { return nil }
        if let saved { return changeProblem(from: saved) }
        return problem
    }

    /// It may not be taken as entered: it cannot be sent, said or not.
    public func blocked(from saved: Self?) -> Bool {
        problem != nil || entryProblem(from: saved) != nil
    }
}

extension WallClock {
    /// A time of day as its field shows it to edit: "9:00", "17:30".
    public static func typed(hour: Int, minute: Int) -> String {
        "\(hour):" + (minute < 10 ? "0" : "") + "\(minute)"
    }

    /// The hour and minute typed: "9", "9:00", "17:30", "5:30 pm"; nil for anything that is no time of day.
    public static func read(_ typed: String) -> (hour: Int, minute: Int)? {
        var words = typed.trimmingCharacters(in: .whitespaces).lowercased()
        var half: Int?
        for (suffix, hours) in [("am", 0), ("pm", 12)] where words.hasSuffix(suffix) {
            half = hours
            words = String(words.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
        }
        let parts = words.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard (1 ... 2).contains(parts.count), let hour = digits(parts[0], most: 2) else { return nil }
        let minute = parts.count == 2 ? (parts[1].count == 2 ? digits(parts[1], most: 2) : nil) : 0
        guard let minute, minute < 60 else { return nil }
        guard let half else { return hour < 24 ? (hour, minute) : nil }
        return (1 ... 12).contains(hour) ? (hour % 12 + half, minute) : nil
    }

    private static func digits(_ words: String, most: Int) -> Int? {
        (1 ... most).contains(words.count) && words.allSatisfy { $0.isASCII && $0.isNumber } ? Int(words) : nil
    }
}

extension AgentFormWords {
    public static let create = "Create agent", creating = "Creating"
    public static let weekdays = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
    public static let kindOf = "Kind", repeats = "Repeats"
    public static let atSaid = "Like 9:00 or 17:30."
    public static let notATime = "Type a time like 17:30."
    public static let zoneSaid = "Like America/Chicago."
    public static let notAZone = "Type a zone's name, like UTC."
    public static let addChannel = "Add a channel", chooseChannel = "Choose a channel", remove = "Remove", delete = "Delete"
    public static let precheckPrompt = "test -s /tmp/queue"
    public static let instructionsPrompt = "What it knows and how it works, each time it runs"
    public static let secretLeave = FormLeaving(
        title: "Leave without the secret?", said: "Sail shows it once. Without it nothing can call this webhook: delete the trigger and add a webhook again.",
        leave: "Leave", stay: "Stay"
    )

    /// "Schedule on": a trigger's switch.
    public static func on(_ kind: RoutineTrigger.Kind) -> String {
        Self.kind(kind) + " on"
    }

    /// The stages a `task.changed` trigger is chosen among: any, then each column of the board.
    public static var stages: [(value: String, title: String)] {
        [(value: "", title: anyStage)] + TaskStage.allCases.map { (value: $0.rawValue, title: $0.said) }
    }

    /// The page's title for agent `name` being edited, as a place says it: "Edit Deal Desk".
    public static func editing(_ name: String) -> String {
        name.isEmpty ? edit : edit + " " + name
    }
}
