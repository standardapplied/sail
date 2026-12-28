import SailAPI
import SailDesign
import SailPanels
import SailTouchChat
import SailTouchLook
import SwiftUI

/// The sheet the edit page asked for, over the editor it changes.
struct AgentEditSheets: View {
    let editor: AgentEditor
    let sheet: AgentEditSheet
    let launch: AgentFormLaunch

    var body: some View {
        switch sheet {
        case let .trigger(row): AgentTriggerSheet(editor: editor, row: row, launch: launch)
        case let .pick(pick): AgentPickSheet(editor: editor, pick: pick)
        case let .field(field): AgentFieldSheet(editor: editor, field: field, launched: launch.field == field.rawValue ? launch.typed : nil)
        case .instructions: AgentInstructionsEditor(editor: editor)
        }
    }
}

/// One choice of a pick sheet: what it is, a quiet line under it where it says more.
struct AgentChoice: Identifiable, Equatable {
    let id: String
    let title: String
    var detail: String?
}

/// A pick sheet: a channel for its home, the channels it may read the knowledge of or post in (several, each its own grant, chosen and
/// let go here and saved with the page), what it asks before, where it runs, its engine. The person's channels only (WIRE.md 4zzd: a
/// grant or a home needs an active member); a grant made by someone else in a channel the person is not in is listed to take off.
struct AgentPickSheet: View {
    let editor: AgentEditor
    let pick: AgentPick
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        AgentChooser(title: title, choices: choices, many: many, chosen: chosen) { id, on in
            choose(id, on)
            if !many { dismiss() }
        }
        .accessibilityIdentifier("agent-pick-" + pick.rawValue)
    }

    private var many: Bool {
        pick == .reads || pick == .posts
    }

    private var title: String {
        switch pick {
        case .home: AgentFormWords.home
        case .reads: AgentFormWords.readsIn
        case .posts: AgentFormWords.postsIn
        case .asks: AgentFormWords.asksBefore
        case .runsIn: AgentFormWords.runsIn
        case .engine: AgentFormWords.engine
        }
    }

    private var action: RoutineGrant.Action {
        pick == .reads ? .knowledgeRead : .postMessage
    }

    private var choices: [AgentChoice] {
        switch pick {
        case .home: return editor.channels.map { AgentChoice(id: $0.id, title: "# " + $0.name) }
        case .reads, .posts:
            let mine = editor.channels.map { AgentChoice(id: $0.id, title: "# " + $0.name) }
            let others = (editor.form?.granted(action) ?? []).filter { row in !mine.contains { $0.id == row.channelID } }
            return mine + others.map { AgentChoice(id: $0.channelID, title: "# " + ($0.channelName ?? $0.channelID)) }
        case .asks:
            return ApprovalPolicy.allCases.map { AgentChoice(id: $0.rawValue, title: AgentFormWords.asks(.known($0)), detail: AgentFormWords.asksSaid($0)) }
        case .runsIn:
            return [Routine.ThreadMode.newThread, .reuseThread].map { AgentChoice(id: $0.rawValue, title: AgentFormWords.threadMode(.known($0))) }
        case .engine:
            let harnesses = editor.harnesses.map { AgentChoice(id: Self.harness + $0.id, title: $0.name) }
            return harnesses + [AgentChoice(id: RuntimeKind.helios.rawValue, title: AgentFormWords.runtime(.helios, harness: nil))]
        }
    }

    private static let harness = "harness:"

    private var chosen: Set<String> {
        let values = editor.values
        switch pick {
        case .home: return Set(values.channelID.map { [$0] } ?? [])
        case .reads, .posts: return Set((editor.form?.granted(action) ?? []).map(\.channelID))
        case .asks: return [values.approval.rawValue]
        case .runsIn: return [values.threadMode.rawValue]
        case .engine:
            if values.runtime == .known(.helios) { return [RuntimeKind.helios.rawValue] }
            return Set(values.agent.map { [Self.harness + $0] } ?? [])
        }
    }

    private func choose(_ id: String, _ on: Bool) {
        switch pick {
        case .home: editor.values.channelID = id
        case .reads, .posts: editor.grant(action, in: id, on)
        case .asks: editor.values.approval = Open(rawValue: id)
        case .runsIn: editor.values.threadMode = Open(rawValue: id)
        case .engine:
            if id == RuntimeKind.helios.rawValue {
                editor.values.runtime = .known(.helios)
            } else {
                editor.values.runtime = .known(.harness)
                editor.values.agent = String(id.dropFirst(Self.harness.count))
            }
        }
    }
}

/// A sheet's list to choose from, as the app's pick lists are: no rules between rows, the chosen ones checked, a search field where
/// there are more than a few; one choice puts the sheet away, several are each chosen or let go in place.
struct AgentChooser: View {
    let title: String
    let choices: [AgentChoice]
    let many: Bool
    let chosen: Set<String>
    let choose: (String, Bool) -> Void
    @State private var query = ""
    @Environment(\.look) private var look

    static let searchFrom = 8

    var body: some View {
        let shown = query.isEmpty ? choices : choices.filter { $0.title.localizedCaseInsensitiveContains(query) }
        VStack(alignment: .leading, spacing: 0) {
            SheetTitle(title)
                .padding(.horizontal, Look.Space.l)
                .padding(.bottom, Look.Space.s)
            if choices.count > Self.searchFrom {
                AgentSearchLine(query: $query)
                    .padding(.horizontal, Look.Space.l)
                    .padding(.bottom, Look.Space.s)
            }
            List(shown) { choice in
                let on = chosen.contains(choice.id)
                Button { choose(choice.id, !on || !many) } label: {
                    HStack(spacing: Look.Space.s) {
                        VStack(alignment: .leading, spacing: TouchCard.between) {
                            Text(choice.title).sailText(on ? .labelStrong : .label).foregroundStyle(Color(look.text)).lineLimit(1)
                            if let detail = choice.detail {
                                Text(detail).sailText(.small).foregroundStyle(Color(look.textSecondary)).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        Spacer(minLength: 0)
                        Image(systemName: Symbol.check.rawValue)
                            .sailSymbol(.m, weight: .semibold)
                            .foregroundStyle(Color(look.text))
                            .opacity(on ? 1 : 0)
                            .accessibilityHidden(true)
                    }
                    .padding(.vertical, Look.Space.xs)
                    .frame(maxWidth: .infinity, minHeight: Look.Size.bar, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
                .pickRow(on: look.surface)
            }
            .pickList(on: look.surface)
        }
        .background(Color(look.surface))
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Color(look.surface))
    }
}

/// A sheet's search field: a glass, the words, a well behind them.
struct AgentSearchLine: View {
    @Binding var query: String
    @Environment(\.look) private var look

    var body: some View {
        HStack(spacing: Look.Space.s) {
            Image(systemName: Symbol.lens.rawValue)
                .sailSymbol(.m)
                .foregroundStyle(Color(look.textTertiary))
                .accessibilityHidden(true)
            TextField("Search", text: $query)
                .sailText(.label)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
        }
        .padding(.horizontal, Look.Space.m)
        .padding(.vertical, Look.Space.s)
        .background(Color(look.fillWell), in: RoundedRectangle(cornerRadius: Look.Corner.panel))
    }
}

/// A field asked on a fitted sheet: its name, what it is asked each run (several lines), a spend a day or a run's budget in dollars
/// (empty for no limit a day), its model, its check (the code face). Done takes what is typed; where it is no amount, Done waits.
struct AgentFieldSheet: View {
    let editor: AgentEditor
    let field: AgentFieldAsk
    /// What the launch typed in it, for a frame.
    var launched: String?
    @State private var typed = ""
    @FocusState private var focused: Bool
    @Environment(\.look) private var look
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale

    var body: some View {
        VStack(alignment: .leading, spacing: Look.Space.m) {
            Text(title).sailTitle(.heading).foregroundStyle(Color(look.text)).accessibilityAddTraits(.isHeader)
            if let said { Text(said).sailText(.small).foregroundStyle(Color(look.textSecondary)).fixedSize(horizontal: false, vertical: true) }
            entry
                .focused($focused)
                .foregroundStyle(Color(look.text))
                .autocorrectionDisabled(field != .prompt && field != .name)
                .textInputAutocapitalization(field == .precheck || field == .model ? .never : .sentences)
                .padding(.horizontal, Look.Space.m)
                .padding(.vertical, Look.Space.s)
                .frame(minHeight: Look.Size.bar)
                .background(Color(look.fillWell), in: RoundedRectangle(cornerRadius: Look.Corner.box, style: .continuous))
                .accessibilityLabel(title)
                .accessibilityIdentifier("agent-field")
            Text(problem ?? " ")
                .sailText(.small)
                .foregroundStyle(Color(look.error))
                .accessibilityHidden(problem == nil)
            Button(action: done) { Text(AgentFormWords.done).frame(maxWidth: .infinity) }
                .buttonStyle(CardButtonStyle(kind: .primary, look: look))
                .disabled(problem != nil)
                .accessibilityIdentifier("agent-field-done")
        }
        .padding(.horizontal, Look.Space.xl)
        .padding(.top, Look.Space.xl)
        .padding(.bottom, Look.Space.l)
        .fittedSheet(first: Look.Size.bar * 5)
        .presentationDragIndicator(.visible)
        .presentationBackground(Color(look.surface))
        .onAppear {
            typed = launched ?? Self.shown(field, editor.values, locale: locale)
            focused = true
        }
    }

    @ViewBuilder private var entry: some View {
        switch field {
        case .prompt:
            TextField(AgentFormWords.promptPrompt, text: $typed, axis: .vertical).sailText(.body).lineLimit(3 ... 8)
        case .precheck:
            TextField("test -s /tmp/queue", text: $typed).sailMono(.code).submitLabel(.done).onSubmit(done)
        case .dailyBudget, .budget:
            TextField(field == .dailyBudget ? AgentFormWords.noLimit : "", text: $typed).sailText(.body).keyboardType(.decimalPad)
        case .name:
            TextField(AgentFormWords.namePrompt, text: $typed).sailText(.body).submitLabel(.done).onSubmit(done)
        case .model:
            TextField(AgentFormWords.modelPrompt, text: $typed).sailText(.body).submitLabel(.done).onSubmit(done)
        }
    }

    private var title: String {
        switch field {
        case .name: AgentFormWords.name
        case .prompt: AgentFormWords.prompt
        case .dailyBudget: AgentFormWords.spendADay
        case .budget: AgentFormWords.runBudget
        case .model: AgentFormWords.model
        case .precheck: AgentFormWords.precheck
        }
    }

    private var said: String? {
        switch field {
        case .precheck: AgentFormWords.precheckSaid
        case .dailyBudget: AgentFormWords.dailySaid
        case .budget: AgentFormWords.runSaid
        case .name, .prompt, .model: nil
        }
    }

    /// Why what is typed cannot be taken: an amount that is none, nothing for a spend a day (empty is no limit), a run's budget the
    /// server holds emptied, a model's name too long.
    private var problem: String? {
        switch field {
        case .dailyBudget: AgentValues.daily(typed, locale: locale).problem
        case .budget: AgentValues.perRun(typed, locale: locale, held: editor.form?.base.budgetCents).problem
        case .model: typed.count > AgentValues.mostModel ? AgentFormWords.modelTooLong : nil
        case .name, .prompt, .precheck: nil
        }
    }

    static func shown(_ field: AgentFieldAsk, _ values: AgentValues, locale: Locale) -> String {
        switch field {
        case .name: values.name
        case .prompt: values.prompt
        case .dailyBudget: values.dailyBudgetCents > 0 ? AgentValues.dollars(values.dailyBudgetCents, locale: locale) : ""
        case .budget: values.budgetCents.map { AgentValues.dollars($0, locale: locale) } ?? ""
        case .model: values.model
        case .precheck: values.precheck
        }
    }

    private func done() {
        guard problem == nil else { return }
        switch field {
        case .name: editor.values.name = typed
        case .prompt: editor.values.prompt = typed
        case .dailyBudget:
            if case let .cents(cents) = AgentValues.daily(typed, locale: locale) { editor.values.dailyBudgetCents = cents } else { editor.values.dailyBudgetCents = 0 }
        case .budget:
            if case let .cents(cents) = AgentValues.perRun(typed, locale: locale, held: editor.form?.base.budgetCents) { editor.values.budgetCents = cents }
        case .model: editor.values.model = typed
        case .precheck: editor.values.precheck = typed
        }
        dismiss()
    }
}
