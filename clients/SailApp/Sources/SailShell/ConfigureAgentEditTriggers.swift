import SailAPI
import SailControls
import SailDesign
import SailLook
import SailPanels
import SwiftUI

/// An agent's triggers on its form: each a row saying what the kit says of it (``AgentForm/line(_:calendar:now:)``: its sentence,
/// and under it where, when it runs next, that it is off or not saved yet), with its switch, Edit and Delete at its end, busy in
/// place, and the server's refusal of it under it. Edit opens the row in place, under it, as Add a trigger opens a new one at the
/// list's foot (``AgentTriggerEntryView``); one is entered at a time. An agent with no trigger draws no rows.
struct AgentTriggersSection: View {
    @Bindable var edit: ConfigureAgentEdit
    let form: AgentForm
    let editor: AgentEditor
    @Environment(\.calendar) private var calendar

    var body: some View {
        let rows = form.triggers.filter { !$0.deleting }, entry = edit.entry
        Kit.FormSection(AgentFormWords.triggers) {
            if !rows.isEmpty || entry != nil {
                PageSection {
                    ForEach(rows) { row in
                        AgentTriggerRowView(edit: edit, row: row, line: form.line(row, calendar: calendar, now: edit.now()), entering: entry != nil)
                        if let entry, entry.row == row.id { entering(entry) }
                    }
                    if let entry, entry.row == nil { entering(entry) }
                }
            }
            if form.mayEdit, entry == nil {
                Kit.Button(AgentFormWords.addTrigger, size: .small) { edit.enter(trigger: nil) }.accessibilityIdentifier(ShellIDs.agentAddTrigger)
            }
        }
    }

    private func entering(_ entry: TriggerEntry) -> some View {
        AgentTriggerEntryView(entry: Binding(get: { edit.entry ?? entry }, set: { edit.entry = $0 }), edit: edit, form: form, editor: editor)
    }
}

/// A trigger's row: its sentence over its quiet line, and at its end its switch (none for the agent's own schedule or webhook, which
/// is only deleted), Edit and Delete, plain labels; the spinner in their place while its write is on its way; none of them while a
/// trigger is being entered. The server's refusal of it stands under its words.
private struct AgentTriggerRowView: View {
    let edit: ConfigureAgentEdit
    let row: AgentTriggerRow
    let line: (title: String, detail: String?)
    let entering: Bool

    var body: some View {
        PageRow(line.title, detail: line.detail, failed: row.refusal) {
            if row.busy {
                Kit.BusyMark()
            } else if !entering {
                HStack(spacing: Look.Space.s) {
                    if row.origin != .own {
                        Kit.Switch("", on: Binding(get: { row.draft.enabled }, set: { edit.turn(trigger: row.id, on: $0) }), id: ShellIDs.agentTrigger(row.id, "on"))
                            .fixedSize()
                            .accessibilityLabel(AgentFormWords.on(row.draft.kind))
                    }
                    Kit.Button(AgentFormWords.edit, kind: .quiet, size: .small) { edit.enter(trigger: row.id) }
                        .accessibilityIdentifier(ShellIDs.agentTrigger(row.id, "edit"))
                    Kit.Button(AgentFormWords.delete, kind: .quiet, size: .small) { edit.askDelete(trigger: row.id) }
                        .accessibilityIdentifier(ShellIDs.agentTrigger(row.id, "delete"))
                }
            }
        }
        .accessibilityIdentifier(ShellIDs.agentTrigger(row.id))
    }
}

/// A trigger being entered, in place under its row or at the list's foot (``TriggerEntry``): a new one's kind first (Schedule, Event,
/// Webhook, By hand); a schedule's repeat, its time of day and its day where it has them or its own cron, and its zone; an event, its
/// channel, and a task's stage where it is about a task; a webhook's address once the server holds it and how its secret is changed;
/// what running by hand means. A kind never changes once made, so one opened offers only what may change. Done, or Return in a field,
/// gives it to the form, which holds it until the form is saved; Cancel lets it go.
private struct AgentTriggerEntryView: View {
    @Binding var entry: TriggerEntry
    let edit: ConfigureAgentEdit
    let form: AgentForm
    let editor: AgentEditor
    @Environment(\.look) private var look

    var body: some View {
        VStack(alignment: .leading, spacing: FormMeasure.between) {
            if entry.row == nil {
                Kit.FormField(AgentFormWords.kindOf) {
                    Kit.Segmented(
                        AgentFormWords.kindOf, TriggerDraft.kinds.map { (value: $0, title: AgentFormWords.kind($0)) },
                        chosen: Binding(get: { entry.draft.kind }, set: { edit.pick($0) })
                    )
                    .accessibilityIdentifier(ShellIDs.agentField("trigger.kind"))
                }
            }
            switch entry.draft.kind {
            case .schedule: schedule
            case .event: event
            case .webhook: webhook
            case .manual: quiet(AgentFormWords.byHandSaid)
            }
            HStack(spacing: Look.Space.s) {
                Kit.Button(entry.row == nil ? AgentFormWords.add : AgentFormWords.done, size: .small) { edit.takeEntry() }
                    .disabled(entry.entered == nil)
                    .accessibilityIdentifier(ShellIDs.agentTriggerDone)
                Kit.Button(FormWords.cancel, kind: .quiet, size: .small) { edit.entry = nil }.accessibilityIdentifier(ShellIDs.agentTriggerCancel)
            }
        }
        .padding(.leading, RowStyle.list.leading)
        .padding(.trailing, RowStyle.list.trailing)
        .padding(.vertical, Look.Space.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(look.fillWell))
        .onSubmit { edit.takeEntry() }
        .submitScope()
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var schedule: some View {
        let draft = entry.draft
        HStack(alignment: .top, spacing: Look.Space.l) {
            Kit.FormField(AgentFormWords.repeats) {
                Kit.Select(
                    AgentFormWords.repeats, SchedulePreset.allCases.map { (value: $0, title: AgentFormWords.preset($0)) },
                    chosen: Binding(get: { entry.draft.preset }, set: { if let preset = $0 { entry.draft.preset = preset } }), id: ShellIDs.agentField("trigger.repeats")
                )
            }
            if draft.preset == .weekly {
                Kit.FormField(AgentFormWords.day) {
                    Kit.Select(
                        AgentFormWords.day, AgentFormWords.weekdays.enumerated().map { (value: $0.offset, title: $0.element) },
                        chosen: Binding(get: { entry.draft.weekday }, set: { if let day = $0 { entry.draft.weekday = day } }), id: ShellIDs.agentField("trigger.day")
                    )
                }
            }
        }
        if draft.preset == .custom {
            Kit.TextField(
                AgentFormWords.cron, text: $entry.draft.cron, placeholder: AgentFormWords.cronPrompt, error: entry.problem.map { FieldProblem($0) }, code: true, id: ShellIDs.agentField("trigger.cron")
            )
        }
        HStack(alignment: .top, spacing: Look.Space.l) {
            if draft.preset.asksTime {
                Kit.TextField(AgentFormWords.at, text: $entry.time, helper: AgentFormWords.atSaid, error: entry.timeProblem.map { FieldProblem($0) }, id: ShellIDs.agentField("trigger.at"))
            }
            Kit.TextField(
                AgentFormWords.zone, text: $entry.draft.zone, helper: AgentFormWords.zoneSaid, error: entry.zoneProblem.map { FieldProblem($0) }, code: true, id: ShellIDs.agentField("trigger.zone")
            )
        }
    }

    @ViewBuilder private var event: some View {
        let draft = entry.draft
        Kit.FormField(AgentFormWords.event) {
            if case .unknown = draft.event {
                quiet(AgentFormWords.event(draft.event, stage: nil))
            } else {
                Kit.Segmented(
                    AgentFormWords.event, [(value: Open.known(RoutineTrigger.Event.threadAdded), title: AgentFormWords.threadAdded), (value: .known(.taskChanged), title: AgentFormWords.taskChanged)],
                    chosen: $entry.draft.event
                )
                .accessibilityIdentifier(ShellIDs.agentField("trigger.event"))
            }
        }
        Kit.FormField(AgentFormWords.channel) {
            Kit.Select(
                AgentFormWords.channel, editor.channels.map { (value: $0.id, title: FoundationWords.channel($0.name)) }, chosen: $entry.draft.channelID,
                placeholder: AgentFormWords.heard(in: draft.channelID ?? form.values.channelID, of: form), id: ShellIDs.agentField("trigger.channel")
            )
        }
        if draft.event == .known(.taskChanged) {
            Kit.FormField(AgentFormWords.stage, error: entry.problem.map { FieldProblem($0) }) {
                Kit.Select(
                    AgentFormWords.stage, AgentFormWords.stages, chosen: Binding(get: { entry.draft.stage }, set: { if let stage = $0 { entry.draft.stage = stage } }),
                    placeholder: AgentFormWords.stageSaid(draft.stage), id: ShellIDs.agentField("trigger.stage")
                )
            }
        }
    }

    @ViewBuilder private var webhook: some View {
        if let row = entry.row, entry.saved != nil {
            if let address = editor.address(of: row, own: entry.own) {
                Kit.SecretRow(AgentFormWords.url, value: address, id: ShellIDs.agentWebhookURL)
            }
            quiet(entry.own ? AgentFormWords.ownWebhook : AgentFormWords.rotate)
        } else {
            quiet(AgentFormWords.webhookMade)
        }
    }

    private func quiet(_ words: String) -> some View {
        Text(words).font(.interface(.small)).foregroundStyle(Color(look.textSecondary)).fixedSize(horizontal: false, vertical: true)
    }
}
