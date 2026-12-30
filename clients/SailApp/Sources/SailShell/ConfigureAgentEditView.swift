import SailAPI
import SailControls
import SailDesign
import SailLook
import SailPanels
import SwiftUI

/// What the drive and VoiceOver find an agent's form's parts by.
extension ShellIDs {
    package static let agentEdit = "configure.agent.edit", agentDelete = "configure.agent.delete", agentDeleteRefusal = "configure.agent.delete.refusal"
    package static let agentNotice = "configure.agent.form.notice", agentAdvanced = "configure.agent.form.advanced"
    package static let agentAddTrigger = "configure.agent.form.trigger.add", agentTriggerDone = "configure.agent.form.trigger.done"
    package static let agentTriggerCancel = "configure.agent.form.trigger.cancel"
    package static let agentWebhookURL = "configure.agent.webhook.url", agentWebhookSecret = "configure.agent.webhook.secret"

    /// A field of the form, by what it holds.
    package static func agentField(_ name: String) -> String {
        "configure.agent.form." + name
    }

    /// A trigger's row, by its id, and what it offers: `on`, `edit`, `delete`.
    package static func agentTrigger(_ id: String, _ part: String? = nil) -> String {
        "configure.agent.form.trigger." + id + (part.map { "." + $0 } ?? "")
    }

    /// A channel granted, by what it grants and its channel.
    package static func agentGrant(_ id: String) -> String {
        "configure.agent.form.grant." + id
    }
}

/// A company agent's form as a page over Agents (``ConfigureAgentEdit``): Agents › New agent with Cancel and the ink Create agent,
/// or its name › Edit with Cancel and Save, busy in place, every field off while its write is under way. In the phone's order: who
/// it is (its name, its home channel, its instructions, what it is asked each run); its Triggers, each a row saying what the kit
/// says with its switch, Edit and Delete, entered in place under its row; what it May do (the channels it reads the knowledge of
/// and posts in, each granted one a row, one more added from a select; what it asks before); its spend a day; and Advanced, folded.
/// A refusal that names a field stands under it, any other over the form; another person's change is said over the form, the
/// person's own edits kept. An agent that exists ends with Delete agent, asked first. A webhook a save made is shown once, on its
/// own page, before anything else.
struct AgentEditPageView: View {
    @Bindable var edit: ConfigureAgentEdit
    let configure: ConfigureModel
    @State private var arrived = false

    var body: some View {
        if let webhook = edit.webhook {
            AgentWebhookPageView(made: webhook, crumb: crumb, done: edit.doneWithWebhook)
                .openedPageKeys(configure)
                .accessibilityIdentifier(ShellIDs.configureOpened(.agents))
        } else if let editor = edit.editor, editor.state == .shown, let form = editor.form {
            page(form, editor).transition(Kit.arrival(arrived)).accessibilityIdentifier(ShellIDs.configureOpened(.agents))
        } else {
            PageFrame(title, crumb: crumb) {
                if case let .failed(words, again)? = edit.editor?.state {
                    PageNotice(title: AgentWords.unread, words: words, failed: true, action: again ? AgentWords.tryAgain : nil, press: edit.editor?.tryAgain)
                } else {
                    Kit.Loader(Array(repeating: .page(glyph: false), count: 5), waitsOn: AgentWords.waitingOn, said: AgentWords.reading, identifier: ShellIDs.configureAgentLoader) { arrived = true }
                }
            }
            .openedPageKeys(configure)
            .accessibilityIdentifier(ShellIDs.configureOpened(.agents))
        }
    }

    /// The agent the form is of, once it exists.
    private var agent: (id: String, name: String)? {
        guard let form = edit.form, let id = form.id else { return nil }
        return (id, form.base.name)
    }

    private var title: String {
        agent == nil && configure.opened == .new ? AgentFormWords.newAgent : AgentFormWords.edit
    }

    /// The page it stands over: the agent's own, once it exists; else Agents.
    private var crumb: Kit.PlaceLine.Crumb {
        guard let agent else { return Kit.PlaceLine.Crumb(AgentWords.title, identifier: ShellIDs.configureCrumb) { configure.backToList() } }
        return Kit.PlaceLine.Crumb(agent.name, identifier: ShellIDs.configureCrumb) { configure.open(.row(agent.id)) }
    }

    private func leave() {
        if let agent { configure.open(.row(agent.id)) } else { configure.backToList() }
    }

    private func page(_ form: AgentForm, _ editor: AgentEditor) -> some View {
        let made = form.id != nil
        let acts = FormActs(
            made ? AgentFormWords.save : AgentFormWords.create, busy: form.saving ? (made ? AgentFormWords.saving : AgentFormWords.creating) : nil, enabled: edit.saves,
            cancel: FormWords.cancel, submit: edit.submit, cancelled: leave
        )
        return FormPage(title, crumb: crumb, acts: acts, refusal: form.refusal) {
            Group {
                VStack(alignment: .leading, spacing: Look.Space.xl) {
                    if let notice = form.notice {
                        Kit.Banner(title: notice, dismiss: editor.letGoNotice) {}.accessibilityIdentifier(ShellIDs.agentNotice)
                    }
                    identity(form, editor)
                }
                AgentTriggersSection(edit: edit, form: form, editor: editor)
                AgentMaySection(edit: edit, form: form)
                Kit.FormSection {
                    Kit.TextField(
                        AgentFormWords.spendADay, text: amount(.daily), placeholder: AgentFormWords.noLimit, helper: AgentFormWords.dailySaid, error: edit.amountProblem(.daily),
                        id: ShellIDs.agentField("daily")
                    )
                }
                AgentAdvancedSection(edit: edit, editor: editor, run: amount(.run))
            }
            .disabled(!form.mayEdit || editor.deleting)
            if made, form.mayEdit { delete(editor) }
        }
    }

    private func amount(_ which: ConfigureAgentEdit.Amount) -> Binding<String> {
        Binding(get: { edit.amount(which) }, set: { edit.type(which, $0) })
    }

    private func identity(_ form: AgentForm, _ editor: AgentEditor) -> some View {
        let values = form.values
        return Kit.FormSection {
            Kit.TextField(
                AgentFormWords.name, text: $edit.values.name, placeholder: AgentFormWords.namePrompt, error: edit.problem(.name), takesKeys: form.id == nil,
                id: ShellIDs.agentField("name")
            )
            Kit.FormField(AgentFormWords.home, error: edit.problem(.channel)) {
                Kit.Select(
                    AgentFormWords.home, editor.channels.map { (value: $0.id, title: "# " + $0.name) }, chosen: $edit.values.channelID,
                    placeholder: form.channelSaid(values.channelID) ?? AgentFormWords.chooseChannel, id: ShellIDs.agentField("home")
                )
            }
            Kit.TextArea(
                AgentFormWords.instructions, text: $edit.values.instructions, placeholder: AgentFormWords.instructionsPrompt, helper: Self.count(values.instructions),
                error: edit.problem(.instructions), id: ShellIDs.agentField("instructions")
            )
            Kit.TextArea(
                AgentFormWords.prompt, text: $edit.values.prompt, placeholder: AgentFormWords.promptPrompt, error: edit.problem(.prompt), id: ShellIDs.agentField("prompt")
            )
        }
    }

    /// How many characters the instructions have of how many they may, said as they near the most.
    static func count(_ instructions: String) -> String? {
        instructions.count >= AgentValues.countFrom ? AgentFormWords.length(instructions.count, of: AgentValues.mostInstructions) : nil
    }

    private func delete(_ editor: AgentEditor) -> some View {
        Kit.FormSection {
            VStack(alignment: .leading, spacing: Look.Space.s) {
                Kit.Button(editor.deleting ? AgentFormWords.deleting : AgentFormWords.deleteAgent, kind: .destructive, busy: editor.deleting, action: edit.askDelete)
                    .allowsHitTesting(!editor.deleting)
                    .disabled(edit.form?.saving == true)
                    .accessibilityIdentifier(ShellIDs.agentDelete)
                if let refusal = editor.deleteRefusal {
                    Kit.InlineError(refusal).accessibilityIdentifier(ShellIDs.agentDeleteRefusal)
                }
            }
        }
    }
}

/// What the agent may do: the channels it reads the knowledge of and posts in beyond its home, each granted one a row with Remove,
/// busy in place and the server's refusal under it, and one more added from a select of the person's channels not granted yet;
/// then what it asks before, with what the choice means under it. A list with no channel granted draws no rows.
private struct AgentMaySection: View {
    @Bindable var edit: ConfigureAgentEdit
    let form: AgentForm

    var body: some View {
        Kit.FormSection(AgentFormWords.may) {
            grants(AgentFormWords.readsIn, .knowledgeRead)
            grants(AgentFormWords.postsIn, .postMessage)
            Kit.FormField(AgentFormWords.asksBefore, helper: Self.said(form.values.approval), error: edit.problem(.approval)) {
                Kit.Select(
                    AgentFormWords.asksBefore, ApprovalPolicy.allCases.map { (value: Open.known($0), title: AgentFormWords.asks(.known($0))) },
                    chosen: Binding(get: { edit.values.approval }, set: { if let policy = $0 { edit.values.approval = policy } }),
                    placeholder: AgentFormWords.asks(form.values.approval), id: ShellIDs.agentField("asks")
                )
            }
        }
    }

    /// What the choice means, where the app knows the choice.
    static func said(_ policy: Open<ApprovalPolicy>) -> String? {
        if case let .known(policy) = policy { AgentFormWords.asksSaid(policy) } else { nil }
    }

    @ViewBuilder private func grants(_ label: String, _ action: RoutineGrant.Action) -> some View {
        let granted = edit.granted(action), grantable = edit.grantable(action)
        if !granted.isEmpty || !grantable.isEmpty {
            Kit.FormField(label) {
                VStack(alignment: .leading, spacing: Look.Space.s) {
                    if !granted.isEmpty {
                        PageSection {
                            ForEach(granted, id: \.row.id) { grant in
                                PageRow(grant.title, detail: form.id != nil && grant.row.pending ? AgentFormWords.notSavedYet : nil, failed: grant.row.refusal) {
                                    if grant.row.busy {
                                        Kit.BusyMark()
                                    } else {
                                        Kit.Button(AgentFormWords.remove, kind: .quiet, size: .small) { edit.grant(action, in: grant.row.channelID, false) }
                                            .accessibilityLabel(AgentFormWords.remove + " " + grant.title)
                                    }
                                }
                                .accessibilityIdentifier(ShellIDs.agentGrant(grant.row.id))
                            }
                        }
                    }
                    if !grantable.isEmpty {
                        Kit.Select(
                            label, grantable, chosen: Binding(get: { nil }, set: { if let channel = $0 { edit.grant(action, in: channel, true) } }),
                            placeholder: AgentFormWords.addChannel, id: ShellIDs.agentField(action.rawValue)
                        )
                    }
                }
            }
        }
    }
}

/// Advanced, folded until asked for (the kit's fold): what one run may spend, where each run writes, what runs it, its model, a
/// check run before each run, and whether it says nothing when there is nothing to report. A value the app does not know is said
/// as the server sent it, and not offered to change.
private struct AgentAdvancedSection: View {
    @Bindable var edit: ConfigureAgentEdit
    let editor: AgentEditor
    let run: Binding<String>
    @Environment(\.look) private var look

    var body: some View {
        Kit.Section(AgentFormWords.advanced, folded: Binding(get: { !edit.advanced }, set: { edit.advanced = !$0 }), identifier: ShellIDs.agentAdvanced) {
            VStack(alignment: .leading, spacing: FormMeasure.between) {
                Kit.TextField(AgentFormWords.runBudget, text: run, helper: AgentFormWords.runSaid, error: edit.amountProblem(.run), id: ShellIDs.agentField("run"))
                Kit.FormField(AgentFormWords.runsIn, error: edit.problem(.threadMode)) { threadMode }
                Kit.FormField(AgentFormWords.engine, error: edit.problem(.runtime) ?? edit.problem(.agent)) {
                    Kit.Select(AgentFormWords.engine, editor.engines, chosen: $edit.values.engine, placeholder: editor.engineSaid, id: ShellIDs.agentField("engine"))
                }
                Kit.TextField(
                    AgentFormWords.model, text: $edit.values.model, placeholder: AgentFormWords.modelPrompt, error: edit.problem(.model), id: ShellIDs.agentField("model")
                )
                Kit.TextField(
                    AgentFormWords.precheck, text: $edit.values.precheck, placeholder: AgentFormWords.precheckPrompt, helper: AgentFormWords.precheckSaid,
                    error: edit.problem(.precheck), code: true, id: ShellIDs.agentField("precheck")
                )
                Kit.FormField(error: edit.problem(.silent)) {
                    Kit.Switch(AgentFormWords.silent, on: $edit.values.silentOnNoop, id: ShellIDs.agentField("silent"))
                }
            }
            .padding(.horizontal, SectionMeasure.inset)
            .padding(.top, FormMeasure.underHead)
            .padding(.bottom, Look.Space.s)
        }
        .padding(.horizontal, -SectionMeasure.inset)
    }

    @ViewBuilder private var threadMode: some View {
        if case let .known(mode) = edit.values.threadMode {
            Kit.Segmented(
                AgentFormWords.runsIn, [Routine.ThreadMode.newThread, .reuseThread].map { (value: $0, title: AgentFormWords.threadMode(.known($0))) },
                chosen: Binding(get: { mode }, set: { edit.values.threadMode = .known($0) })
            )
            .accessibilityIdentifier(ShellIDs.agentField("runsIn"))
        } else {
            Text(AgentFormWords.threadMode(edit.values.threadMode)).font(.interface(.label)).foregroundStyle(Color(look.text))
        }
    }
}

/// A webhook trigger a save just made, shown once (``WebhookShown``): its name's crumb › Webhook added in the header with the ink
/// Done at its end, which is the person's word that they have the secret; then that it is shown once, where it is called (the route
/// said where the app does not know the server's address), and its secret with the header it is sent as, each to copy, the secret
/// concealed on the pasteboard. Leaving any other way asks first: Sail cannot show it again.
private struct AgentWebhookPageView: View {
    let made: WebhookShown
    let crumb: Kit.PlaceLine.Crumb
    let done: @MainActor () -> Void
    @Environment(\.look) private var look

    var body: some View {
        FormPage(AgentFormWords.webhookAdded, crumb: crumb, acts: FormActs(AgentFormWords.done, submit: done)) {
            Kit.FormSection(note: AgentFormWords.shownOnce) {
                if let address = made.address {
                    Kit.SecretRow(AgentFormWords.url, value: address, secret: false, id: ShellIDs.agentWebhookURL)
                } else {
                    Text(AgentFormWords.addressOnServer(made.id))
                        .font(.interface(.body))
                        .foregroundStyle(Color(look.textSecondary))
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier(ShellIDs.agentWebhookURL)
                }
                Kit.SecretRow(AgentFormWords.secretHeader(AgentFormWords.webhookHeader), value: made.secret.revealed, id: ShellIDs.agentWebhookSecret)
            }
        }
    }
}
