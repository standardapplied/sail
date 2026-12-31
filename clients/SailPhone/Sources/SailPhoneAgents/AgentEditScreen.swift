import SailAPI
import SailDesign
import SailPanels
import SailPhoneSession
import SailPhoneShell
import SailTouchChat
import SailTouchLook
import SwiftUI

/// What the edit page opens over itself: a trigger's sheet (a new one's where it names none), a pick, a field, the instructions'
/// editor.
enum AgentEditSheet: Identifiable, Equatable {
    case trigger(String?)
    case pick(AgentPick)
    case field(AgentFieldAsk)
    case instructions

    var id: String {
        switch self {
        case let .trigger(row): "trigger:" + (row ?? "new")
        case let .pick(pick): "pick:" + pick.rawValue
        case let .field(field): "field:" + field.rawValue
        case .instructions: "instructions"
        }
    }
}

/// A company agent's edit page, new or of one that exists (``AgentForm``, drawing `AgentEdit`): grouped cards on the page's ground:
/// who it is (Name, Home channel, Instructions, what it is asked each run); its Triggers, each a sentence, a row opening its sheet,
/// and Add a trigger; what it May do (read knowledge in, post in, what it asks before); its spend a day and Advanced. The bar: Back,
/// its name over its home channel, a More for its delete where it exists, and the filled ink check that saves, busy in place, quiet
/// until something is to save. Leaving with changes not saved asks first, whatever takes the page away (``UnsavedWork``). Another
/// person's change is told under the bar, the person's own edits kept; a refusal is said in the server's words where it is about.
struct AgentEditScreen: View {
    @State private var held: HeldAgentEdit
    @State private var sheet: AgentEditSheet?
    @State private var advanced = false
    @State private var asksDelete = false
    @State private var asksLeave = false
    @State private var moreShown = false
    /// Delete agent was chosen in the More: asked once the card is gone.
    @State private var wantsDelete = false
    @State private var watcher = EditWatcher()
    @State private var launched = false
    /// The skeleton of the first read showed, so what takes its place fades in.
    @State private var arrived = false
    let page: PhoneDestination
    let launch: AgentFormLaunch
    @Environment(\.look) private var look
    @Environment(\.phoneShell) private var shell
    @Environment(\.toasts) private var toasts
    @Environment(\.dismiss) private var dismiss

    /// `home` is the channel a new agent starts at home in.
    init(session: PhoneSession, agent: String?, home: String? = nil, reading: AgentsReading, launch: AgentFormLaunch) {
        let shown = launch.hidesAddress ? AgentsReading(standing: reading.standing, refresh: reading.refresh, server: { nil }) : reading
        _held = State(initialValue: HeldAgentEdit { AgentEditFeed(session: session, agent: agent, home: home, reading: shown) })
        page = home.map { .newAgent(channel: $0) } ?? .agentEdit(agent)
        self.launch = launch
    }

    private var editor: AgentEditor {
        held.feed.editor
    }

    var body: some View {
        framed
            .task {
                held.feed.start()
                guardChanges()
            }
            .onChange(of: editor.state == .shown) { _, shown in if shown { launchOnce() } }
            .onChange(of: editor.deleted) { _, gone in if gone { left() } }
            .onChange(of: editor.form?.saving == true) { _, _ in held.feed.settle(watcher) { asksLeave = true } }
            .onChange(of: editor.webhooks.count) { _, _ in held.feed.settle(watcher) { asksLeave = true } }
            .haptic(.done, trigger: AgentSave(editor), when: AgentSave.saved)
            .haptic(.done, trigger: editor.deleted) { _, gone in gone }
            .haptic(.refused, trigger: AgentSave(editor), when: AgentSave.refused)
            .onDisappear { if !shellHolds { shell?.releaseUnsaved(watcher) } }
            .accessibilityIdentifier("agent-edit-page")
    }

    /// The shell still holds this page (a page of its own was pushed over it): what it guards stays guarded.
    private var shellHolds: Bool {
        shell?.holds(page) == true
    }

    private var framed: some View {
        content
            .background(Color(look.ground).ignoresSafeArea())
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .navigationBarBackButtonHidden(true)
            .toolbar { bar }
            .touchMenuCard(isPresented: $moreShown, onDismiss: { if wantsDelete { (wantsDelete, asksDelete) = (false, true) } }) {
                AgentMoreMenu(name: title, detail: detail, deleting: editor.deleting, close: { moreShown = false }) {
                    wantsDelete = true
                    moreShown = false
                }
            }
            .navigationDestination(isPresented: $advanced) { AgentAdvancedPage(editor: editor, sheet: $sheet) }
            .sheet(item: $sheet) { asked in AgentEditSheets(editor: editor, sheet: asked, launch: launch) }
            .sheet(item: Binding(get: { editor.webhooks.first }, set: { _ in })) { made in
                AgentWebhookSheet(made: made) { editor.closeWebhook(made.id) }
            }
            .alert(FormWords.leave, isPresented: $asksLeave) {
                Button(FormWords.discard, role: .destructive) { discard() }
                Button(FormWords.keepEditing, role: .cancel) { watcher.stay() }
            } message: {
                Text(FormWords.leaveSaid)
            }
            .confirmationDialog(AgentFormWords.deleteAsk(editor.form?.base.name ?? ""), isPresented: $asksDelete, titleVisibility: .visible) {
                Button(AgentFormWords.deleteAgent, role: .destructive) { Task { await editor.delete() } }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(AgentFormWords.deleteSaid)
            }
    }

    @ViewBuilder private var content: some View {
        switch editor.state {
        case .reading:
            TouchLoader(Array(repeating: .page(glyph: false), count: 6), waitsOn: AgentWords.waitingOn, said: AgentWords.reading) { arrived = true }
                .padding(.horizontal, Look.Space.xl)
                .padding(.top, Look.Space.xl)
                .frame(maxHeight: .infinity, alignment: .top)
        case let .failed(words, again):
            AgentsFailed(words: words, again: again) { editor.tryAgain() }
                .frame(maxHeight: .infinity, alignment: .top)
                .transition(TouchLoader.arrival(arrived))
        case .shown:
            if let form = editor.form {
                AgentEditCards(editor: editor, form: form, sheet: $sheet, advanced: $advanced).transition(TouchLoader.arrival(arrived))
            }
        }
    }

    private var title: String {
        guard let form = editor.form, form.id != nil else { return AgentFormWords.newAgent }
        return form.base.name
    }

    /// Its home channel, under its name.
    private var detail: String? {
        guard let form = editor.form, form.id != nil else { return nil }
        return form.channelSaid(form.base.channelID)
    }

    @ToolbarContentBuilder private var bar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button(action: back) { BarSymbol.back.image }
                .disabled(editor.form?.saving == true)
                .tip("Back")
                .accessibilityLabel("Back")
                .accessibilityHint(editor.form?.saving == true ? AgentFormWords.saving : "")
                .accessibilityIdentifier("agent-edit-back")
        }
        BarTitleItem(title, detail: detail)
        if editor.form?.id != nil, editor.form?.mayEdit == true, editor.form?.saving != true {
            ToolbarItem(placement: .topBarTrailing) {
                Button { moreShown.toggle() } label: { BarSymbol.more.image }
                    .tip(AgentFormWords.more)
                    .accessibilityLabel(AgentFormWords.more)
                    .accessibilityIdentifier("agent-edit-more")
            }
            ToolbarSpacer(.fixed, placement: .topBarTrailing)
        }
        if editor.form?.mayEdit == true {
            ToolbarItem(placement: .topBarTrailing) {
                SaveDisc(busy: editor.form?.saving == true, ready: editor.form?.saves == true, identifier: "agent-save") { Task { await editor.save() } }
            }
            .sharedBackgroundVisibility(.hidden)
        }
    }

    // MARK: Leaving

    private func guardChanges() {
        held.feed.guarding(watcher, page: page) { [asks = $asksLeave] in asks.wrappedValue = true }
        shell?.guardUnsaved(watcher)
    }

    /// Back: never while a save is on its way (it waits, busy in place); with changes not saved, asked first.
    private func back() {
        guard editor.form?.saving != true else { return }
        if editor.unsaved { asksLeave = true } else { dismiss() }
    }

    private func discard() {
        shell?.releaseUnsaved(watcher)
        if !watcher.goOn() { dismiss() }
    }

    /// The agent is deleted: the page goes, its own page under it with it, and a toast says so (what it did is off-screen now).
    private func left() {
        shell?.releaseUnsaved(watcher)
        let name = editor.form?.base.name ?? ""
        shell?.pop(page)
        if let id = editor.id { shell?.pop(.agent(id)) }
        toasts?.show(AgentFormWords.deleted(name))
    }

    /// What the launch asks once the form shows, for a frame of each state.
    private func launchOnce() {
        guard !launched else { return }
        launched = true
        launch.apply(to: editor, sheet: &sheet, advanced: &advanced, asksDelete: &asksDelete)
    }
}

/// How the page's save stands, for its haptics (DESIGN-SYSTEM.md section 3.7, Haptics).
struct AgentSave: Equatable {
    let saving: Bool
    /// Something is still to save: after a save, what the server refused or never answered.
    let unsaved: Bool

    init(saving: Bool, unsaved: Bool) {
        self.saving = saving
        self.unsaved = unsaved
    }

    @MainActor init(_ editor: AgentEditor) {
        self.init(saving: editor.form?.saving == true, unsaved: editor.form?.changed == true)
    }

    /// A save ended with nothing left to save: the server took it all.
    static func saved(_ old: AgentSave, _ new: AgentSave) -> Bool {
        old.saving && !new.saving && !new.unsaved
    }

    /// A save ended with something the server did not take: its words are on the page now.
    static func refused(_ old: AgentSave, _ new: AgentSave) -> Bool {
        old.saving && !new.saving && new.unsaved
    }
}

/// The page's cards, drawn from the form as the editor holds it.
private struct AgentEditCards: View {
    let editor: AgentEditor
    let form: AgentForm
    @Binding var sheet: AgentEditSheet?
    @Binding var advanced: Bool
    @Environment(\.look) private var look
    @Environment(\.calendar) private var calendar

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                told
                identity
                TouchCardHead(AgentFormWords.triggers)
                triggers
                TouchCardHead(AgentFormWords.may)
                may
                spend.padding(.top, TouchCard.apart)
            }
            .padding(.horizontal, TouchCard.side)
            .padding(.top, Look.Space.s)
            .padding(.bottom, Look.Space.xxl)
        }
        .allowsHitTesting(form.mayEdit && !form.saving)
        .easesSteps(on: form.notice)
        .easesSteps(on: form.refusal)
    }

    /// Another person's change, and a refusal about no field, under the bar.
    @ViewBuilder private var told: some View {
        if let notice = form.notice {
            TouchNotice(notice, close: { editor.letGoNotice() })
                .padding(.bottom, Look.Space.s)
                .accessibilityIdentifier("agent-conflict")
        }
        if let refusal = form.refusal {
            TouchNotice(refusal.said, tone: .refused, remedy: refusal.remedy)
                .padding(.bottom, Look.Space.s)
                .accessibilityIdentifier("agent-save-refused")
        }
    }

    private var identity: some View {
        VStack(spacing: 0) {
            TouchCardGroup(ruleInset: TouchCard.lead) {
                AgentRow(AgentFormWords.name, value: form.values.name) { sheet = .field(.name) }
                    .accessibilityIdentifier("agent-name")
                AgentRow(AgentFormWords.home, value: form.channelSaid(form.values.channelID)) { sheet = .pick(.home) }
                    .accessibilityIdentifier("agent-home")
                AgentRow(AgentFormWords.instructions, value: AgentRow.firstLine(form.values.instructions)) { sheet = .instructions }
                    .accessibilityIdentifier("agent-instructions")
                AgentRow(AgentFormWords.prompt, value: AgentRow.firstLine(form.values.prompt)) { sheet = .field(.prompt) }
                    .accessibilityIdentifier("agent-prompt")
            }
            AgentRefusals(refused([.name, .channel, .instructions, .prompt]))
        }
    }

    private var triggers: some View {
        VStack(spacing: 0) {
            TouchCardGroup {
                ForEach(form.triggers.filter { !$0.deleting }) { row in
                    AgentTriggerRowView(row: row, line: form.line(row, calendar: calendar, now: Date())) {
                        sheet = .trigger(row.id)
                    }
                }
                Button { sheet = .trigger(nil) } label: {
                    TouchCardRow(AgentFormWords.addTrigger, height: TouchCard.line) { TouchCardGlyph(.plus) }
                }
                .buttonStyle(.row(.card))
                .accessibilityIdentifier("agent-add-trigger")
            }
            AgentRefusals(triggerRefusals)
        }
    }

    /// Each trigger's refusal, said with the trigger it is about.
    private var triggerRefusals: [FieldProblem] {
        form.triggers.compactMap { row in
            row.refusal.map { FieldProblem(form.line(row, calendar: calendar, now: Date()).title + ": " + $0.said, remedy: $0.remedy) }
        }
    }

    private var may: some View {
        VStack(spacing: 0) {
            TouchCardGroup(ruleInset: TouchCard.lead) {
                AgentRow(AgentFormWords.readsIn, value: granted(.knowledgeRead), busy: busy(.knowledgeRead)) { sheet = .pick(.reads) }
                    .accessibilityIdentifier("agent-reads")
                AgentRow(AgentFormWords.postsIn, value: granted(.postMessage), busy: busy(.postMessage)) { sheet = .pick(.posts) }
                    .accessibilityIdentifier("agent-posts")
                AgentRow(AgentFormWords.asksBefore, value: AgentFormWords.asks(form.values.approval)) { sheet = .pick(.asks) }
                    .accessibilityIdentifier("agent-asks")
            }
            AgentRefusals(grantRefusals + refused([.approval]))
        }
    }

    private func granted(_ action: RoutineGrant.Action) -> String? {
        let names = form.granted(action).map { row in FoundationWords.channel(row.channelName ?? form.channelNames[row.channelID] ?? "") }
        return names.isEmpty ? nil : names.joined(separator: ", ")
    }

    private func busy(_ action: RoutineGrant.Action) -> Bool {
        form.grants.contains { $0.action == action && $0.busy }
    }

    private var grantRefusals: [FieldProblem] {
        form.grants.compactMap { row in
            row.refusal.map { FieldProblem(FoundationWords.channel(row.channelName ?? form.channelNames[row.channelID] ?? "") + ": " + $0.said, remedy: $0.remedy) }
        }
    }

    private var spend: some View {
        VStack(spacing: 0) {
            TouchCardGroup(ruleInset: TouchCard.lead) {
                AgentRow(AgentFormWords.spendADay, value: AgentFormWords.budget(form.values.dailyBudgetCents, locale: .current)) { sheet = .field(.dailyBudget) }
                    .accessibilityIdentifier("agent-spend")
                AgentRow(AgentFormWords.advanced, value: nil) { advanced = true }
                    .accessibilityIdentifier("agent-advanced")
            }
            AgentRefusals(refused([.dailyBudget]))
        }
    }

    private func refused(_ fields: [AgentField]) -> [FieldProblem] {
        fields.compactMap { form.refusals[$0] }
    }
}
