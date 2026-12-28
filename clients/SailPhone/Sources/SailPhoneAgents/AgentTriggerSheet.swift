import SailAPI
import SailDesign
import SailPanels
import SailTouchChat
import SailTouchLook
import SwiftUI

/// Adding a trigger, or one opened to change (drawing `AgentWake`), on a fitted sheet: a new one's kind chosen first (Schedule, Event,
/// Webhook, By hand); a schedule's preset, its time and day where it has them, or its own cron checked for five fields, and its zone,
/// the person's by default; an event and its channel, a task's stage where it is about a task; a webhook's address once saved and how
/// its secret is changed; whether it is on. A trigger's kind never changes once made, so one opened offers only what may change, and
/// its delete (asked first). What it holds is the page's until the page saves.
struct AgentTriggerSheet: View {
    let editor: AgentEditor
    let row: String?
    let launch: AgentFormLaunch
    @State private var draft: TriggerDraft
    @State private var nested: Nested?
    @State private var asksDelete = false
    @Environment(\.look) private var look
    @Environment(\.dismiss) private var dismiss
    @Environment(\.toasts) private var toasts

    /// What the sheet opens over itself: the zone, the channel, the stage.
    enum Nested: String, Identifiable {
        case zone, channel, stage
        var id: String { rawValue }
    }

    init(editor: AgentEditor, row: String?, launch: AgentFormLaunch) {
        self.editor = editor
        self.row = row
        self.launch = launch
        let shown = row.flatMap { id in editor.form?.triggers.first { $0.id == id } }
        let made = TriggerDraft(kind: launch.triggerKind ?? .schedule, zone: TimeZone.current.identifier, channel: editor.values.channelID)
        _draft = State(initialValue: shown?.draft ?? launch.typed(made))
    }

    private var shown: AgentTriggerRow? {
        row.flatMap { id in editor.form?.triggers.first { $0.id == id } }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Look.Space.m) {
            Text(row == nil ? AgentFormWords.addTrigger : AgentFormWords.kind(draft.kind))
                .sailTitle(.heading)
                .foregroundStyle(Color(look.text))
                .accessibilityAddTraits(.isHeader)
            if row == nil { kinds }
            content
            if let problem { Text(problem).sailText(.small).foregroundStyle(Color(look.error)).fixedSize(horizontal: false, vertical: true) }
            Button(action: done) { Text(row == nil ? AgentFormWords.add : AgentFormWords.done).frame(maxWidth: .infinity) }
                .buttonStyle(CardButtonStyle(kind: .primary, look: look))
                .disabled(blocked)
                .accessibilityIdentifier("agent-trigger-done")
            if row != nil {
                Button(AgentFormWords.removeTrigger, role: .destructive) { asksDelete = true }
                    .sailText(.label)
                    .foregroundStyle(Color(look.error))
                    .frame(maxWidth: .infinity, minHeight: Look.Size.bar)
                    .accessibilityIdentifier("agent-trigger-delete")
            }
        }
        .padding(.horizontal, Look.Space.xl)
        .padding(.top, Look.Space.xl)
        .padding(.bottom, Look.Space.l)
        .easesSteps(on: draft)
        .fittedSheet(first: Look.Size.bar * 9)
        .presentationDragIndicator(.visible)
        .presentationBackground(Color(look.surface))
        .sheet(item: $nested) { which in nestedSheet(which) }
        .confirmationDialog(AgentFormWords.deleteTriggerAsk, isPresented: $asksDelete, titleVisibility: .visible) {
            Button(AgentFormWords.removeTrigger, role: .destructive) {
                if let row { editor.delete(trigger: row) }
                dismiss()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(AgentFormWords.deleteTriggerSaid)
        }
        .accessibilityIdentifier("agent-trigger-sheet")
    }

    /// A new trigger's kind, as the drawing's switch: one chosen, the rest quiet.
    private var kinds: some View {
        HStack(spacing: 0) {
            ForEach([RoutineTrigger.Kind.schedule, .event, .webhook, .manual], id: \.self) { kind in
                let on = draft.kind == kind
                Button { pick(kind) } label: {
                    Text(AgentFormWords.kind(kind))
                        .sailText(on ? .labelStrong : .label)
                        .foregroundStyle(Color(on ? look.text : look.textSecondary))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, minHeight: Look.Size.bar - Look.Space.s)
                        .background(on ? Color(look.surface) : .clear, in: RoundedRectangle(cornerRadius: Look.Corner.box, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(Look.Space.xs)
        .background(Color(look.fillWell), in: RoundedRectangle(cornerRadius: Look.Corner.panel, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("agent-trigger-kinds")
    }

    private func pick(_ kind: RoutineTrigger.Kind) {
        guard kind != draft.kind else { return }
        draft = TriggerDraft(kind: kind, zone: draft.zone, channel: draft.channelID ?? editor.values.channelID)
    }

    @ViewBuilder private var content: some View {
        switch draft.kind {
        case .schedule: schedule
        case .event: event
        case .webhook: webhook
        case .manual: quiet(AgentFormWords.byHandSaid)
        }
        if row != nil, shown?.origin != .own {
            AgentSwitchRow(title: AgentFormWords.kind(draft.kind) + " on", on: $draft.enabled)
                .padding(.horizontal, -TouchCard.lead)
                .accessibilityIdentifier("agent-trigger-enabled")
        }
    }

    // MARK: A schedule

    private var schedule: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(SchedulePreset.allCases, id: \.self) { preset in
                AgentCheckRow(title: AgentFormWords.preset(preset), on: draft.preset == preset) { draft.preset = preset }
            }
            if draft.preset == .custom {
                TextField(AgentFormWords.cronPrompt, text: $draft.cron)
                    .sailMono(.code)
                    .foregroundStyle(Color(look.text))
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .padding(.horizontal, Look.Space.m)
                    .frame(minHeight: Look.Size.bar)
                    .background(Color(look.fillWell), in: RoundedRectangle(cornerRadius: Look.Corner.box, style: .continuous))
                    .padding(.top, Look.Space.s)
                    .accessibilityLabel(AgentFormWords.cron)
                    .accessibilityIdentifier("agent-trigger-cron")
            }
            if draft.preset.asksTime {
                AgentValueRow(title: AgentFormWords.at) {
                    DatePicker(AgentFormWords.at, selection: time, displayedComponents: .hourAndMinute)
                        .labelsHidden()
                        .environment(\.timeZone, WallClock.zone)
                        .environment(\.calendar, WallClock.calendar)
                }
                .padding(.top, Look.Space.s)
            }
            if draft.preset == .weekly {
                AgentValueRow(title: AgentFormWords.day) {
                    Menu(Self.weekdays[draft.weekday]) {
                        ForEach(Array(Self.weekdays.enumerated()), id: \.offset) { day, name in Button(name) { draft.weekday = day } }
                    }
                    .sailText(.body)
                    .foregroundStyle(Color(look.text))
                }
            }
            Button { nested = .zone } label: {
                AgentValueRow(title: AgentFormWords.zone) {
                    Text(draft.zone).sailText(.body).foregroundStyle(Color(look.text)).lineLimit(1)
                    Image(systemName: Symbol.chevronTrailing.rawValue).sailSymbol(TouchCard.chevron, weight: .semibold).foregroundStyle(Color(look.textTertiary))
                }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("agent-trigger-zone")
        }
    }

    /// The time of day of a schedule: the draft's hour and minute on the picker's own clock (``WallClock``), never an instant read in
    /// the phone's zone or the trigger's, so what is shown is what is sent.
    private var time: Binding<Date> {
        Binding(
            get: { WallClock.date(hour: draft.hour, minute: draft.minute) },
            set: { picked in
                let shown = WallClock.time(of: picked)
                draft.hour = shown.hour
                draft.minute = shown.minute
            }
        )
    }

    static let weekdays = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]

    // MARK: An event

    private var event: some View {
        VStack(alignment: .leading, spacing: 0) {
            AgentCheckRow(title: AgentFormWords.threadAdded, on: draft.event == .known(.threadAdded)) { draft.event = .known(.threadAdded) }
            AgentCheckRow(title: AgentFormWords.taskChanged, on: draft.event == .known(.taskChanged)) { draft.event = .known(.taskChanged) }
            Button { nested = .channel } label: {
                AgentValueRow(title: AgentFormWords.channel) {
                    Text(channelName).sailText(.body).foregroundStyle(Color(look.text)).lineLimit(1)
                    Image(systemName: Symbol.chevronTrailing.rawValue).sailSymbol(TouchCard.chevron, weight: .semibold).foregroundStyle(Color(look.textTertiary))
                }
            }
            .buttonStyle(.plain)
            .padding(.top, Look.Space.s)
            .accessibilityIdentifier("agent-trigger-channel")
            if draft.event == .known(.taskChanged) {
                Button { nested = .stage } label: {
                    AgentValueRow(title: AgentFormWords.stage) {
                        Text(draft.stage.isEmpty ? AgentFormWords.anyStage : AgentFormWords.stageSaid(draft.stage)).sailText(.body).foregroundStyle(Color(look.text))
                        Image(systemName: Symbol.chevronTrailing.rawValue).sailSymbol(TouchCard.chevron, weight: .semibold).foregroundStyle(Color(look.textTertiary))
                    }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("agent-trigger-stage")
            }
        }
    }

    /// The event's channel as the row says it: none named is its home channel (the server's default), one the person is not in so said.
    private var channelName: String {
        guard let channel = draft.channelID ?? editor.values.channelID else { return AgentFormWords.homeChannel }
        return editor.form?.channelNames[channel].map { "# " + $0 } ?? AgentFormWords.notMember
    }

    // MARK: A webhook

    @ViewBuilder private var webhook: some View {
        if let shown, shown.saved != nil {
            let own = shown.origin == .own
            if let address = editor.address(of: shown.id, own: own) {
                AgentCopyBox(label: AgentFormWords.url, shown: address, copied: address, words: AgentFormWords.copyURL) { toasts?.show(AgentFormWords.copied) }
            }
            quiet(own ? AgentFormWords.ownWebhook : AgentFormWords.rotate)
        } else {
            quiet(AgentFormWords.webhookMade)
        }
    }

    private func quiet(_ words: String) -> some View {
        Text(words).sailText(.body).foregroundStyle(Color(look.textSecondary)).fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Done

    private var problem: String? {
        guard draft.kind == .schedule, draft.preset == .custom, draft.cron.isEmpty else {
            if let saved = shown?.saved { return draft.changeProblem(from: saved) }
            return draft.problem
        }
        return nil
    }

    private var blocked: Bool {
        draft.problem != nil || problem != nil
    }

    private func done() {
        guard !blocked else { return }
        if let row { editor.change(trigger: row, to: draft) } else { editor.add(draft) }
        dismiss()
    }

    @ViewBuilder private func nestedSheet(_ which: Nested) -> some View {
        switch which {
        case .zone:
            AgentChooser(title: AgentFormWords.zone, choices: TimeZone.knownTimeZoneIdentifiers.map { AgentChoice(id: $0, title: $0) }, many: false, chosen: [draft.zone]) { id, _ in
                draft.zone = id
                nested = nil
            }
        case .channel:
            AgentChooser(title: AgentFormWords.channel, choices: editor.channels.map { AgentChoice(id: $0.id, title: "# " + $0.name) }, many: false, chosen: Set(draft.channelID.map { [$0] } ?? [])) { id, _ in
                draft.channelID = id
                nested = nil
            }
        case .stage:
            let stages = [AgentChoice(id: "", title: AgentFormWords.anyStage)] + TaskStage.allCases.map { AgentChoice(id: $0.rawValue, title: $0.said) }
            AgentChooser(title: AgentFormWords.stage, choices: stages, many: false, chosen: [draft.stage]) { id, _ in
                draft.stage = id
                nested = nil
            }
        }
    }
}

/// A choice of the sheet, its words and a check at its end where it is the one chosen (its place held where it is not): a filled row
/// for the chosen, as the drawing has it.
struct AgentCheckRow: View {
    let title: String
    let on: Bool
    let action: () -> Void
    @Environment(\.look) private var look

    var body: some View {
        Button(action: action) {
            HStack {
                Text(title).sailText(on ? .labelStrong : .label).foregroundStyle(Color(look.text))
                Spacer(minLength: 0)
                Image(systemName: Symbol.check.rawValue)
                    .sailSymbol(.m, weight: .semibold)
                    .foregroundStyle(Color(look.text))
                    .opacity(on ? 1 : 0)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, Look.Space.m)
            .frame(maxWidth: .infinity, minHeight: Look.Size.bar)
            .background(on ? Color(look.fillWell) : .clear, in: RoundedRectangle(cornerRadius: Look.Corner.box, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// A row of the sheet: its title in the quiet ink, and what it holds after it.
struct AgentValueRow<Value: View>: View {
    let title: String
    @ViewBuilder let value: Value
    @Environment(\.look) private var look

    var body: some View {
        HStack(spacing: Look.Space.m) {
            Text(title).sailText(.body).foregroundStyle(Color(look.textSecondary)).frame(width: Look.Size.bar * 2, alignment: .leading)
            value
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Look.Space.m)
        .frame(maxWidth: .infinity, minHeight: Look.Size.bar)
        .contentShape(Rectangle())
    }
}

/// Words to copy in a well, the code face, cut in the middle, and a copy button beside them; its label over it.
struct AgentCopyBox: View {
    let label: String
    let shown: String
    let copied: String
    let words: String
    var secret = false
    let told: () -> Void
    @Environment(\.look) private var look

    var body: some View {
        VStack(alignment: .leading, spacing: Look.Space.xs) {
            Text(label).sailText(.small).foregroundStyle(Color(look.textSecondary))
            HStack(spacing: Look.Space.s) {
                Text(shown)
                    .sailMono(.code)
                    .foregroundStyle(Color(look.text))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityHidden(secret)
                Button(action: copy) {
                    Image(systemName: Symbol.copy.rawValue)
                        .sailSymbol(.m)
                        .foregroundStyle(Color(look.textSecondary))
                        .frame(minWidth: Look.Size.bar, minHeight: Look.Size.bar)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .tip(words)
                .accessibilityLabel(words)
            }
            .padding(.leading, Look.Space.m)
            .background(Color(look.fillWell), in: RoundedRectangle(cornerRadius: Look.Corner.box, style: .continuous))
        }
    }

    /// Copied to this device's pasteboard alone; a secret leaves it again after a while.
    private func copy() {
        var options: [UIPasteboard.OptionsKey: Any] = [.localOnly: true]
        var item: [String: Any] = [UIPasteboard.typeAutomatic: copied]
        if secret {
            options[.expirationDate] = Date().addingTimeInterval(AgentCopyBox.secretLasts)
            for marker in AgentCopyBox.secretMarkers { item[marker] = Data() }
        }
        UIPasteboard.general.setItems([item], options: options)
        told()
    }

    /// The markers that tell clipboard managers and the system a copy is a secret, to be kept out of their histories.
    static let secretMarkers = ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType"]

    /// How long a copied secret stays on the pasteboard.
    static let secretLasts: TimeInterval = 300
}
