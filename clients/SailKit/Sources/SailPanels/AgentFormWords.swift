import Foundation
import SailAPI
import SailDesign

/// The words of a company agent's edit page and its trigger sheet, the same on the Mac and the phone (GREENFIELD-UNIFICATION's
/// vocabulary: Agents and their Triggers).
public enum AgentFormWords {
    public static let newAgent = "New agent", save = "Save", saving = "Saving", edit = "Edit"
    public static let name = "Name", home = "Home channel", instructions = "Instructions", prompt = "Each run"
    public static let namePrompt = "What people call it", promptPrompt = "What it is asked each time it runs"
    public static let triggers = "Triggers", addTrigger = "Add a trigger", editTrigger = "Trigger"
    public static let may = "May", readsIn = "Read knowledge in", postsIn = "Post in", asksBefore = "Asks before"
    public static let spendADay = "Spend a day", noLimit = "No limit", advanced = "Advanced"
    public static let runBudget = "A run's budget", runsIn = "Where it runs", engine = "Engine", model = "Model"
    public static let precheck = "Check first", precheckSaid = "A command run before each run: when it prints nothing, the run is skipped."
    public static let silent = "Say nothing when there is nothing to report"
    public static let modelPrompt = "The server's default"
    public static let dailySaid = "In dollars, over the server's day (UTC). Empty for no limit."
    public static let runSaid = "In dollars: the most one run may spend."
    public static let notAnAmount = "Type an amount in dollars, like 20 or 12.50, up to 1,000,000."
    public static let zeroDaily = "Enter an amount, or leave it empty for no limit."
    public static let zeroRun = "Enter an amount more than nothing."
    public static let runKept = "A run's budget once set cannot be taken off here: enter an amount."
    public static let webhookMade = "Sail makes its address and secret when you save."
    public static let byHandSaid = "It runs when someone presses Run now on its page."
    public static let deleteTriggerAsk = "Delete this trigger?"
    public static let deleteTriggerSaid = "It stops waking the agent once you save."
    public static let deleteAgent = "Delete agent", deleting = "Deleting"
    public static let more = "More", done = "Done", add = "Add", adding = "Adding"
    public static let removeTrigger = "Delete trigger"

    /// The page's title where the agent has no name yet.
    public static let untitled = "New agent"

    /// "Delete Deal Desk?" and what goes with it.
    public static func deleteAsk(_ name: String) -> String {
        "Delete \(name.isEmpty ? "this agent" : name)?"
    }

    /// The toast once it is deleted.
    public static func deleted(_ name: String) -> String {
        "Deleted " + (name.isEmpty ? "the agent" : name)
    }

    public static let deleteSaid = "It stops running and its triggers and grants go with it. The threads it wrote in stay."

    /// The kinds of trigger, as the sheet's switch names them.
    public static func kind(_ kind: RoutineTrigger.Kind) -> String {
        switch kind {
        case .schedule: "Schedule"
        case .event: "Event"
        case .webhook: "Webhook"
        case .manual: "By hand"
        }
    }

    public static func preset(_ preset: SchedulePreset) -> String {
        switch preset {
        case .hourly: "Every hour"
        case .daily: "Every day"
        case .weekdays: "Weekdays"
        case .weekly: "Every week"
        case .custom: "Custom cron"
        }
    }

    public static let at = "At", day = "On", zone = "Time zone", cron = "Cron", cronPrompt = "minute hour day month weekday"
    public static let event = "When", channel = "In", stage = "Stage", anyStage = "Any stage"
    public static let threadAdded = "A thread is added", taskChanged = "A task changes"
    /// The words of an event trigger's row.
    public static func event(_ event: Open<RoutineTrigger.Event>?, stage: String?) -> String {
        switch event {
        case .known(.threadAdded)?: return threadAdded
        case .known(.taskChanged)?:
            guard let stage, !stage.isEmpty else { return taskChanged }
            return "A task moves to " + stageSaid(stage).lowercased()
        case .unknown?, nil: return "Something happens"
        }
    }

    /// A task's stage as its board column names it, or as the server sent it where the app does not know it.
    public static func stageSaid(_ stage: String) -> String {
        TaskStage(rawValue: stage)?.said ?? stage.replacingOccurrences(of: "_", with: " ")
    }

    public static func inChannel(_ name: String) -> String {
        "In # " + name
    }

    public static let webhook = "Webhook", byHand = "By hand", off = "Off"
    public static let notSavedYet = "Not saved yet", notKnownSaved = "Not known to have saved: Sail checks when it reads the agent again."
    public static let secretLost = "Its secret was not received. Delete it and add it again."
    public static let createNotKnown = "The server's answer did not come, so Sail does not know whether the agent was made. Save again: Sail looks for it first."
    public static let homeChannel = "Its home channel", notMember = "A channel you are not in"
    public static func addressOnServer(_ trigger: String) -> String {
        "Call it at POST /v1/webhooks/triggers/" + trigger + " on your server."
    }

    public static let webhookAdded = "Webhook added", shownOnce = "Copy the secret now. Sail shows it once."
    public static let url = "URL", copyURL = "Copy URL", copySecret = "Copy secret", copied = "Copied"
    public static func secretHeader(_ header: String) -> String {
        "Secret, sent as " + header
    }

    public static let webhookHeader = "X-Sail-Webhook-Secret"
    public static let rotate = "To change its secret, delete this trigger and add a webhook again."
    public static let ownWebhook = "Called at its own address. To change its secret, add a webhook trigger and delete this one."
    public static let cronFields = "A cron has five fields: minute, hour, day of month, month, day of week."
    public static let stageTooLong = "A stage is at most 64 characters."
    public static let stageKept = "To take the stage off, delete this trigger and add it again."

    /// What it asks before, in a person's words (`approval_policy`, WIRE.md 4p, 4v; `ask_blueprint` from MAIN-LOOP's plan approvals).
    public static func asks(_ policy: Open<ApprovalPolicy>) -> String {
        switch policy {
        case .known(.auto): "Nothing"
        case .known(.askBlueprint): "Starting a plan"
        case .known(.askOutbound): "Sending outside Sail"
        case .known(.askAll): "Everything it does"
        case let .unknown(word): word
        }
    }

    /// The line under each choice of what it asks before.
    public static func asksSaid(_ policy: ApprovalPolicy) -> String {
        switch policy {
        case .auto: "It acts without asking."
        case .askBlueprint: "It asks before it starts several threads at once."
        case .askOutbound: "It asks before it posts in another channel or sends anything out."
        case .askAll: "It asks before every act."
        }
    }

    public static func threadMode(_ mode: Open<Routine.ThreadMode>) -> String {
        switch mode {
        case .known(.newThread): "A new thread each run"
        case .known(.reuseThread): "Its own desk thread"
        case let .unknown(word): word
        }
    }

    public static func runtime(_ kind: RuntimeKind, harness: String?) -> String {
        switch kind {
        case .harness: harness ?? "Coding agent"
        case .helios: "Helios"
        }
    }

    /// Money a day or a run: "No limit" for none.
    public static func budget(_ cents: Int?, locale: Locale) -> String {
        guard let cents, cents > 0 else { return noLimit }
        return AgentWords.money(cents, locale: locale)
    }

    /// How many characters the instructions have, said before the limit is reached: "31,200 of 32,000".
    public static func length(_ count: Int, of most: Int) -> String {
        count.formatted() + " of " + most.formatted()
    }

    public static let instructionsTooLong = "Instructions are at most 32,000 characters."
    public static let modelTooLong = "A model's name is at most 128 characters."
    public static let nameNeeded = "It needs a name.", promptNeeded = "Say what it is asked each run.", homeNeeded = "Choose its home channel."
    public static let slugNeeded = "Its name needs a letter or a number."

    /// Someone changed the agent while the page was open: who, where the server names them, and what: "Someone changed this agent: its
    /// name and its triggers."
    public static func changed(by who: String?, fields: [String]) -> String {
        let named = (who ?? "Someone") + " changed this agent"
        guard let last = fields.last else { return named + "." }
        let listed = fields.count == 1 ? last : fields.dropLast().joined(separator: ", ") + " and " + last
        return named + ": " + listed + "."
    }

    public static let discard = "Discard changes", keepEditing = "Keep editing", leave = "Discard changes?"
    public static let leaveSaid = "What you changed here is not saved."
}

extension AgentFormWords {
    /// A trigger's row as the page says it: its sentence ("Weekdays at 9:00", "A thread is added", "Webhook", "By hand"), and under it
    /// where it is ("In # deals"), when a saved schedule runs next, or that it is off. A cron words cannot say is shown as it is.
    public static func line(_ row: AgentTriggerRow, channels: [String: String], home: String? = nil, calendar: Calendar, now: Date) -> (title: String, detail: String?) {
        let draft = row.draft
        let off = draft.enabled ? nil : AgentFormWords.off
        switch draft.kind {
        case .schedule:
            let cron = draft.schedule ?? ""
            let title: String = switch ScheduleWords.schedule(cron, zone: draft.zone, calendar: calendar) {
            case let .words(words): words
            case let .cron(cron, zone, _): [cron, zone].compactMap(\.self).joined(separator: " ")
            }
            let next = row.pending ? nil : row.nextRunAt.flatMap { $0 > now ? AgentWords.nextRun($0, now: now, calendar: calendar) : nil }
            return (title, off ?? next)
        case .event:
            let place = (draft.channelID ?? home).flatMap { channels[$0] }.map(inChannel)
            let detail = [place, off].compactMap(\.self).joined(separator: " · ")
            return (event(draft.event, stage: draft.stage), detail.isEmpty ? nil : detail)
        case .webhook:
            return (webhook, off)
        case .manual:
            return (byHand, off)
        }
    }
}
