import Foundation

/// The words of a channel's Environment, its page and its Change sheet, each once.
public enum EnvironmentWords {
    public static let repositories = "Repositories", sizeHead = "Size", template = "Template", agents = "Agents"
    public static let change = "Change", setUp = "Set up"
    /// The page's first read failed.
    public static let failed = "Sail can’t read the Environment"
    /// A channel with no Environment, and what that means to who may set it up and to anyone else.
    public static let notSetUp = "Not set up"
    public static let notSetUpBody = "This channel has no Environment yet, so its threads get no sandbox."
    public static let setsUp = notSetUpBody + " Set up its repositories and size; an admin then builds its template."
    public static let othersSetUp = notSetUpBody + " Any member of this channel who isn’t a viewer can set it up."
    public static let noRepositories = "No repositories", noSize = "No size set"
    /// What no size means to a new thread: a template is built only at a size and a thread's sandbox is made from it, so with
    /// none built there is no sandbox, and with one built before its size was taken away a new sandbox takes that one's size.
    public static let noSizeMeans = "A template is built only at a size, so threads here get no sandbox until one is set."
    public static let noSizeTakesTemplates = "New threads’ sandboxes take the size their template was built at."
    public static let cpu = "CPU", memory = "Memory", disk = "Disk"
    public static let version = "Version", savedBy = "Saved by", saved = "Saved", note = "Note", noneYet = "None yet"
    /// A size being applied to the sandboxes running.
    public static let applying = "Running sandboxes are taking the new size."
    public static let stale = "Repositories changed: build the template to include them.", askToBuild = "Ask an admin to build it."
    public static let missing = "Threads here get no sandbox until the template is built."
    public static let unavailable = "This server has no container engine, so it builds no templates.", noComputer = "Threads in this channel get no sandbox."
    public static let building = "Building the template", built = "The template is built", buildFailed = "The template did not finish"
    public static let keepsGoing = "You can close this; the build keeps going on the server."
    /// The Change sheet: its titles, what saving does, its primary in flight, and the stale refusal.
    public static let changeTitle = "Change Environment", setUpTitle = "Set up Environment", saveChanges = "Save changes", startOver = "Start over"
    public static let saving = "Saving", settingUp = "Setting up"
    public static let changedSince = "The Environment changed since you read it."

    /// A sandbox that kept its old size, with the server's reason.
    public static func kept(_ kept: ChannelEnvironment.Computer.Kept) -> String {
        "\(kept.workspace) kept its old size: \(kept.reason)"
    }

    /// How many sandboxes kept their old size, `others` beside the reader's own said by name.
    public static func kept(count: Int, others: Bool) -> String {
        let whose = others ? "other " : ""
        return count == 1 ? "1 \(whose)sandbox kept its old size." : "\(count) \(whose)sandboxes kept their old size."
    }

    /// New threads start from the template's `version` until another is built.
    public static func startsFrom(_ version: String) -> String {
        "New threads start from \(version) until it is built."
    }

    public static func newThreadsStart(_ version: String) -> String {
        "New threads start from \(version)."
    }

    /// Who is editing the template, `you` or by name, and since when.
    public static func editing(_ name: String, you: Bool, since clock: String) -> String {
        you ? "You have been editing this template since \(clock)." : "\(name) has been editing this template since \(clock)."
    }

    public static func onlyEditor(_ name: String) -> String {
        "Only \(name) can save or discard it."
    }

    public static func started(by name: String, at clock: String) -> String {
        "Started by \(name) at \(clock)"
    }

    /// What the stale refusal's line says: who changed it and when, where that is known, and what each choice does.
    public static func changedBy(_ name: String?, at clock: String?) -> String {
        let choices = "Save changes puts yours in place of theirs; Start over shows theirs."
        guard let name, let clock else { return choices }
        return "\(name) changed it at \(clock). " + choices
    }

    /// A repository's address as the page says it: less an `https://` scheme and a `.git` ending.
    public static func address(_ url: String) -> String {
        let bare = url.hasPrefix("https://") ? String(url.dropFirst(8)) : url
        return bare.hasSuffix(".git") ? String(bare.dropLast(4)) : bare
    }

    public static func cores(_ count: Int) -> String {
        count == 1 ? "1 core" : "\(count) cores"
    }

    /// A size the server spells ("8GB") as the page says it ("8 GB"); one it spells otherwise, as spelled.
    public static func size(_ spelled: String) -> String {
        ChannelEnvironment.Computer.gigabytes(spelled).map { "\($0) GB" } ?? spelled
    }

    /// The Agents section's row for the agent a new thread starts with, what it says with none, and the line under it.
    public static let defaultAgent = "Default agent", noDefaultAgent = "None"
    public static let defaultAgentMeans = "Answers a new thread unless its first message names another agent."

    /// A harness by the name a person reads; one this app does not know, by its id.
    public static func agent(_ harness: String) -> String {
        switch Member.Harness(rawValue: harness) {
        case .claudeCode?: "Claude Code"
        case .codex?: "Codex"
        case .antigravity?: "Antigravity"
        case nil: harness
        }
    }

    /// The day and time `date` was at, as of `now` where the person is: "Today at 14:02", "Yesterday at 09:30", "26 Nov at 14:02".
    public static func day(_ date: Date, now: Date, timeZone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        calendar.locale = Locale(identifier: "en_US_POSIX")
        let clock = TemplateBuild.clock(date, timeZone)
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        switch days {
        case 0: return "Today at \(clock)"
        case 1: return "Yesterday at \(clock)"
        default:
            let parts = calendar.dateComponents([.day, .month], from: date)
            return "\(parts.day ?? 1) \(calendar.shortMonthSymbols[max((parts.month ?? 1) - 1, 0)]) at \(clock)"
        }
    }
}
