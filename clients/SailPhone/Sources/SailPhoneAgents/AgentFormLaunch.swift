import Foundation
import SailAPI
import SailPanels

/// What the one who composes the app asks an agent's edit page to open with, for a frame of each of its states. The app itself asks
/// nothing.
public struct AgentFormLaunch: Equatable, Sendable {
    /// A new agent's page filled as the drawing has it: name, home, instructions, what it is asked, three triggers, grants, a spend;
    /// with ``cron``, its schedule that cron and no webhook (whose sheet would stand over what its save said).
    public var fills = false
    /// The check pressed once the page shows (after it is filled).
    public var saves = false
    /// The trigger sheet up, a new trigger of this kind: `schedule`, `event`, `webhook`, `manual`; `cron`, a custom cron with
    /// ``cron`` typed.
    public var trigger: String?
    /// A filled page's schedule as this custom cron (with ``fills``), or the cron typed on the sheet (with `trigger` `cron`).
    public var cron: String?
    /// A pick up: `home`, `reads`, `posts`, `asks`.
    public var pick: String?
    public var advanced = false
    public var asksDelete = false
    /// The person changes what it is asked, then another person's change is read.
    public var conflicts = false
    /// A trigger's sheet up on the one of this id (an agent that exists).
    public var opensTrigger: String?
    /// A trigger added by hand and not saved yet (an agent that exists).
    public var addsTrigger = false
    /// A field's sheet up (`dailyBudget`, `budget`, …), with ``typed`` in it.
    public var field: String?
    public var typed: String?
    /// The server's address not known: a webhook's sheet says its route instead.
    public var hidesAddress = false

    public init() {}

    /// The kind of trigger the sheet opens on.
    var triggerKind: RoutineTrigger.Kind? {
        guard let trigger else { return nil }
        return trigger == "cron" ? .schedule : RoutineTrigger.Kind(rawValue: trigger)
    }

    /// A new trigger as the launch has it typed.
    func typed(_ draft: TriggerDraft) -> TriggerDraft {
        guard trigger == "cron" else { return draft }
        var typed = draft
        typed.preset = .custom
        typed.cron = cron ?? ""
        return typed
    }

    @MainActor
    func apply(to editor: AgentEditor, sheet: inout AgentEditSheet?, advanced shows: inout Bool, asksDelete asks: inout Bool) {
        if fills { fill(editor) }
        if saves { Task { await editor.save() } }
        if conflicts {
            editor.values.prompt = "Lead with renewals due this week."
            editor.tryAgain()
        }
        if addsTrigger { editor.add(TriggerDraft(kind: .manual, zone: TimeZone.current.identifier, channel: nil)) }
        if trigger != nil { sheet = .trigger(nil) }
        if let opensTrigger { sheet = .trigger(opensTrigger) }
        if let field, let asked = AgentFieldAsk(rawValue: field) { sheet = .field(asked) }
        if let pick, let picked = AgentPick(rawValue: pick) { sheet = .pick(picked) }
        shows = advanced
        asks = asksDelete
    }

    @MainActor
    private func fill(_ editor: AgentEditor) {
        let channels = editor.channels
        guard let home = channels.first(where: { $0.name == "app" }) ?? channels.first else { return }
        editor.values.name = "Deal Desk"
        editor.values.channelID = home.id
        editor.values.instructions = "You keep every renewal moving. Start from the account's last two quotes."
        editor.values.prompt = "Review the renewals due this week and draft the follow-ups."
        editor.values.dailyBudgetCents = 2000
        var weekdays = TriggerDraft(kind: .schedule, zone: "America/Chicago", channel: nil)
        if let cron {
            weekdays.preset = .custom
            weekdays.cron = cron
        }
        editor.add(weekdays)
        editor.add(TriggerDraft(kind: .event, zone: "UTC", channel: home.id))
        if cron == nil { editor.add(TriggerDraft(kind: .webhook, zone: "UTC", channel: nil)) }
        for channel in channels.filter({ $0.name == "design" || $0.name == "infra" }) { editor.grant(.knowledgeRead, in: channel.id, true) }
        if let notes = channels.first(where: { $0.name == "release-notes" }) { editor.grant(.postMessage, in: notes.id, true) }
    }
}
