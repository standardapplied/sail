import SailAPI
import SailDesign
import SailPanels
import SailPhoneSession
import SailPhoneShell
import SailSurface
import SailTouchChat
import SailTouchLook
import SailTouchTerminal
import SwiftUI

/// New workspace (``NewWorkspaceModel``), pushed over Terminals from its plus: a page with Back holding the title, then the channel it
/// belongs to, the template it is made from and the machine it runs on, each picked on a sheet and the last two shown only where there
/// is a choice; what a workspace is, in a line; and Create workspace, the page's primary, busy in place. A refusal is said under the
/// field it is about, or over Create. Leaving with what was typed asks first, whatever takes the page away (``UnsavedWork``). Created,
/// the page is the workspace's terminal: its loader while the sandbox starts, then the session in the page's place, so Back goes to the
/// list.
struct NewWorkspaceScreen: View {
    let hub: TerminalsHub
    let launch: NewWorkspaceLaunch
    @State private var feed: NewWorkspaceFeed
    @State private var picking: NewWorkspacePick?
    @State private var asksLeave = false
    @State private var launched = false
    @State private var watcher = EditWatcher()
    @Environment(\.look) private var look
    @Environment(\.phoneShell) private var shell

    init(session: PhoneSession, hub: TerminalsHub, launch: NewWorkspaceLaunch = NewWorkspaceLaunch()) {
        self.hub = hub
        self.launch = launch
        _feed = State(initialValue: NewWorkspaceFeed(session: session, hub: hub))
    }

    private var model: NewWorkspaceModel {
        feed.model
    }

    var body: some View {
        Group {
            if let terminal = feed.terminal { opening(terminal) } else { form }
        }
        .alert(FormWords.leave, isPresented: $asksLeave, presenting: model.leaving) { leaving in
            Button(leaving.leave, role: .destructive) { discard() }
            Button(leaving.stay, role: .cancel) { watcher.stay() }
        } message: { leaving in
            Text(leaving.said)
        }
        .haptic(.done, trigger: model.created) { _, made in made != nil }
        .haptic(.refused, trigger: writes, when: WritesStanding.refused)
        .onAppear {
            feed.onTerminal = { [weak shell] id in shell?.replace(.newWorkspace, with: .terminal(id)) }
            guardTyped()
            feed.appear()
        }
        .onDisappear {
            guard shell?.holds(.newWorkspace) != true else { return }
            feed.close()
            shell?.releaseUnsaved(watcher)
        }
        .onChange(of: hub.list.standing()) { _, _ in model.heard() }
        .onChange(of: model.created) { _, _ in
            (asksLeave, picking) = (false, nil)
            watcher.stay()
        }
        .onChange(of: model.templates.isEmpty || model.hosts.isEmpty, initial: true) { _, reading in if !reading { launchOnce() } }
        .accessibilityIdentifier("new-workspace")
    }

    /// The workspace's terminal while it cannot be shown yet: the terminal's own loader, or why, with Try again.
    private func opening(_ terminal: WorkspaceTerminal) -> some View {
        TerminalScreen(title: model.title, place: model.title, link: nil, phase: Self.life(terminal.stage), retry: { terminal.again() })
            .onChange(of: hub.creating == nil) { _, free in if free { terminal.hubIsFree() } }
    }

    static func life(_ stage: WorkspaceTerminal.Stage) -> TerminalLife {
        if case let .failed(why) = stage { .failed(why) } else { .connecting }
    }

    private var form: some View {
        @Bindable var model = model
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                TouchCardGroup(ruleInset: TouchCard.lead) {
                    FormField(
                        label: NewWorkspaceWords.title, text: $model.title, prompt: NewWorkspaceWords.titlePrompt, typing: .name, refusal: model.refusals[.title],
                        id: "new-workspace-title"
                    )
                }
                .onPage()
                .disabled(model.busy)
                TouchCardGroup(ruleInset: TouchCard.lead) {
                    ForEach(NewWorkspaceField.shown(model)) { field in
                        NewWorkspaceRow(field: field, refusal: model.refusals[field.pick.field]) { picking = field.pick }
                    }
                }
                .onPage(top: Look.Space.xl)
                .disabled(model.busy)
                PageNote(words: NewWorkspaceWords.said)
                if let refusal = model.refusal { PageNote(refusal).padding(.top, Look.Space.s).accessibilityIdentifier("new-workspace-refused") }
                PagePrimary(
                    words: NewWorkspaceWords.create, busy: model.busy, busyWords: NewWorkspaceWords.creating, enabled: model.creates, id: "new-workspace-create"
                ) { model.create() }
                    .onPage(top: Look.Space.xl)
            }
            .padding(.bottom, Look.Space.xxl)
            .easesSteps(on: writes)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Color(look.ground).ignoresSafeArea())
        .barTitle(NewWorkspaceWords.newWorkspace)
        .navigationBarBackButtonHidden(true)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button(action: leave) { BarSymbol.back.image }
                    .tip("Back")
                    .accessibilityLabel("Back")
                    .accessibilityIdentifier("new-workspace-back")
            }
        }
        .sheet(item: $picking) { pick in NewWorkspacePickSheet(model: model, pick: pick) }
    }

    /// The form's one write, and what of it is refused: by the field it is said under, or the whole form.
    private var writes: WritesStanding {
        let fields = model.refusals.keys.map { "\($0)" }
        return WritesStanding(busy: model.busy ? ["create"] : [], refused: Set(fields + (model.refusal == nil ? [] : ["form"])))
    }

    private func guardTyped() {
        watcher.page = .newWorkspace
        watcher.holds = { [model] in model.leaving != nil }
        watcher.ask = { [asks = $asksLeave] in
            asks.wrappedValue = true
            return true
        }
        shell?.guardUnsaved(watcher)
    }

    /// Back: off the path, which the shell asks of the form first where it holds what was typed.
    private func leave() {
        shell?.pop(.newWorkspace)
    }

    private func discard() {
        shell?.releaseUnsaved(watcher)
        watcher.goOn()
    }

    /// What the launch asks once there is something to choose from, for a frame of each state.
    private func launchOnce() {
        guard !launched, launch != NewWorkspaceLaunch() else { return }
        launched = true
        (model.title, model.template, model.host) = (launch.title, launch.template, launch.host)
        picking = launch.picks
        if launch.creates { model.create() }
        if launch.leaves { leave() }
    }
}

extension NewWorkspacePick {
    /// The field of the form it fills.
    var field: NewWorkspaceModel.Field {
        switch self {
        case .channel: .channel
        case .template: .template
        case .host: .host
        }
    }

    var title: String {
        switch self {
        case .channel: NewWorkspaceWords.channel
        case .template: NewWorkspaceWords.template
        case .host: NewWorkspaceWords.host
        }
    }
}

/// A field of the form that is picked: its words, and those of what it holds now.
struct NewWorkspaceField: Equatable, Identifiable {
    let pick: NewWorkspacePick
    let value: String?

    var id: String {
        pick.id
    }

    /// The fields drawn, in order: the channel always, the template and the machine where there is a choice.
    @MainActor static func shown(_ model: NewWorkspaceModel) -> [Self] {
        [
            Self(pick: .channel, value: model.channels.first { $0.id == model.channel }.map { FoundationWords.channel($0.name) }),
            model.templates.isEmpty ? nil : Self(pick: .template, value: model.templates.first { $0.id == model.template }?.title),
            model.hosts.isEmpty ? nil : Self(pick: .host, value: model.hosts.first { $0.id == model.host }?.title),
        ].compactMap(\.self)
    }
}

/// A picked field's row in the form's card: its name, what it holds and a chevron, the row the target; what was refused of it under it.
private struct NewWorkspaceRow: View {
    let field: NewWorkspaceField
    let refusal: FieldProblem?
    let open: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: open) { TouchCardRow(field.pick.title, value: field.value, opens: true) }
                .buttonStyle(.row(.card))
                .accessibilityIdentifier("new-workspace-" + field.pick.rawValue)
            if let refusal {
                TouchProblem(refusal.said, remedy: refusal.remedy)
                    .padding(.horizontal, TouchCard.lead)
                    .padding(.bottom, Look.Space.m)
            }
        }
    }
}

/// The pick sheet of a workspace's channel, template or machine, what it holds now checked.
struct NewWorkspacePickSheet: View {
    let model: NewWorkspaceModel
    let pick: NewWorkspacePick

    var body: some View {
        switch pick {
        case .channel:
            ChoiceSheet(
                title: pick.title, options: model.channels.map { ChoiceOption(choice: $0.id, title: FoundationWords.channel($0.name)) }, chosen: model.channel,
                id: "new-workspace-channels"
            ) { model.channel = $0 }
        case .template: choices(model.templates, chosen: model.template) { model.template = $0 }
        case .host: choices(model.hosts, chosen: model.host) { model.host = $0 }
        }
    }

    private func choices(_ choices: [NewWorkspaceModel.Choice], chosen: String?, pick picked: @escaping (String?) -> Void) -> some View {
        ChoiceSheet(
            title: pick.title, options: choices.map { ChoiceOption(choice: $0.id, title: $0.title, detail: $0.detail) }, chosen: .some(chosen),
            id: "new-workspace-\(pick.rawValue)s", pick: picked
        )
    }
}
