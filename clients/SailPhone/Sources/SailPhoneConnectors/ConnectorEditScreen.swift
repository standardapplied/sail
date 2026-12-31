import SailAPI
import SailDesign
import SailPanels
import SailPhoneConfigure
import SailPhoneSession
import SailPhoneShell
import SailSession
import SailTouchChat
import SailTouchLook
import SwiftUI

/// The form of an HTTP API or an MCP server's connector (``ConnectorDraft``), new from a preset of the catalog or edited from its page's
/// More: a page with Back whose bar saves from a filled ink check, busy in place, quiet until valid and changed; leaving with what was
/// typed asks first, whatever takes the page away (the shell asks it, ``UnsavedWork``). Its cards: whose (made new; a channel's names its
/// channel), its name and its slug, then its provider's fields, the key write-only. A refusal is said under the field it names, or under
/// the form. Made, the page becomes the connector's page; edited, it goes back to it.
struct ConnectorEditScreen: View {
    enum Mode: Hashable {
        case edit(String)
        /// `home`: the channel it is added from, whose it starts as.
        case new(Connector.Provider, preset: String?, home: String? = nil)

        /// Where the form stands.
        var place: ConfigurePlace {
            switch self {
            case let .edit(id): .editConnector(id)
            case let .new(_, preset, home): .addConnector(preset ?? "", channel: home)
            }
        }
    }

    let session: PhoneSession
    let mode: Mode
    let standing: @MainActor () -> AgentsStanding
    let launch: ConnectorsLaunch
    /// The preset a new connector starts from, where the catalog gave one.
    var preset: Plugin?
    @State private var holds: ConfigureHolds?
    @State private var draft: ConnectorDraft?
    @State private var choosing: Choosing?
    @State private var asksLeave = false
    @State private var asksReplace = false
    /// Their change as it stood when Replace was asked: confirmed against another, it is asked again.
    @State private var askedOver: ConnectorNotice?
    @State private var asksUseTheirs = false
    @State private var watcher = EditWatcher()
    @Environment(\.look) private var look
    @Environment(\.phoneShell) private var shell
    @Environment(\.dismiss) private var dismiss

    /// The pick up over the form: whose, or which channel.
    enum Choosing: String, Identifiable {
        case whose, channel

        var id: String {
            rawValue
        }
    }

    var body: some View {
        Watching(session, [.connectors, .me]) { store in
            page(store)
        }
        .background(Color(look.ground).ignoresSafeArea())
        .navigationBarBackButtonHidden(true)
        .toolbar { bar }
        .alert(FormWords.leave, isPresented: $asksLeave) {
            Button(FormWords.discard, role: .destructive) { discard() }
            Button(FormWords.keepEditing, role: .cancel) { watcher.stay() }
        } message: {
            Text(FormWords.leaveSaid)
        }
        .sheet(item: $choosing) { choosing in sheet(choosing) }
        .confirmationDialog(askedOver?.words ?? "", isPresented: $asksReplace, titleVisibility: .visible) {
            Button(ConnectorWords.replace, role: .destructive, action: replace)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(ConnectorWords.replaceAsk + " " + ConnectorWords.replaceSaid)
        }
        .confirmationDialog(ConnectorWords.useTheirs + "?", isPresented: $asksUseTheirs, titleVisibility: .visible) {
            Button(ConnectorWords.useTheirs, role: .destructive) { draft?.useTheirs() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(ConnectorWords.useTheirsNote)
        }
        .onAppear {
            guardTyped()
            if case .edit = mode, holds == nil { holds = ConfigureHolds(store: session.store, kinds: ConfigurePanelModel.Page.connectors.foundations) }
            holds?.appear()
        }
        .onDisappear {
            holds?.disappear()
            shell?.releaseUnsaved(watcher)
        }
        .accessibilityIdentifier("connector-form")
    }

    @ViewBuilder private func page(_ store: SessionStore) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Group {
                    if let draft { form(draft, channels: store.me?.channels ?? []) }
                }
                .configureLoader(reading: draft == nil, rows: 3, said: FoundationWords.reading(FoundationWords.connectors))
            }
            .padding(.bottom, Look.Space.xxl)
            .easesSteps(on: draft?.refusal)
        }
        .scrollDismissesKeyboard(.interactively)
        .onChange(of: Self.held(store, mode: mode), initial: true) { _, connector in arrive(connector) }
    }

    /// The connector edited, as the store holds it.
    static func held(_ store: SessionStore, mode: Mode) -> Connector? {
        guard case let .edit(id) = mode else { return nil }
        return store.foundations.connectors?.value?.first { $0.id == id } ?? store.foundations.personalConnectors?.value?.first { $0.id == id }
    }

    /// The connector as the store holds it: the form opens from it, and, open, takes in someone else's change (``ConnectorDraft/arrived(_:)``).
    private func arrive(_ connector: Connector?) {
        guard draft == nil else {
            if let connector { draft?.arrived(connector) }
            return
        }
        switch mode {
        case .edit:
            guard let connector else { return }
            draft = ConnectorDraft(editing: connector, standing: standing())
            draft?.me = Myself(session.store, standing: standing())
        case let .new(provider, _, home):
            var made = ConnectorDraft(new: provider, preset: preset, standing: standing(), home: home)
            if let typed = launch.typed {
                made.name = typed
                if provider == .customMCP { made.address = "https://mcp.example.com/sse" }
                if provider == .httpAPI, made.hosts.isEmpty { made.hosts = "api.example.com" }
            }
            draft = made
        }
    }

    @ViewBuilder private func form(_ draft: ConnectorDraft, channels: [Channel]) -> some View {
        let binding = Binding<ConnectorDraft>(get: { self.draft ?? draft }, set: { self.draft = $0 })
        if draft.asksWhose {
            TouchCardGroup(ruleInset: TouchCard.lead) {
                Button { choosing = .whose } label: { TouchCardRow(ConnectorWords.whose, value: draft.whose.said, opens: draft.offered.count > 1) }
                    .buttonStyle(.row(.card))
                    .disabled(draft.offered.count < 2)
                    .accessibilityIdentifier("connector-form-whose")
                if case let .channel(id) = draft.whose {
                    Button { choosing = .channel } label: {
                        TouchCardRow(ConnectorWords.channel, value: id.flatMap { id in channels.first { $0.id == id }.map { FoundationWords.channel($0.name) } } ?? ConnectorWords.pickChannel, opens: true)
                    }
                    .buttonStyle(.row(.card))
                    .accessibilityIdentifier("connector-form-channel")
                }
            }
            .onPage()
            if let refused = draft.refusals[.channel] { PageNote(refused) }
        }
        TouchCardGroup(ruleInset: TouchCard.lead) {
            FormField(label: ConnectorWords.name, text: binding.name, prompt: ConnectorWords.newConnector, refusal: draft.refusals[.name], id: "connector-form-name")
            if !draft.slug.isEmpty || draft.refusals[.slug] != nil {
                VStack(alignment: .leading, spacing: TouchCard.between) {
                    Text(draft.slug).sailMono(.code).foregroundStyle(Color(look.textTertiary))
                    if let refused = draft.refusals[.slug] { TouchProblem(refused.said, remedy: refused.remedy) }
                }
                .padding(.horizontal, TouchCard.lead)
                .padding(.vertical, Look.Space.s)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("connector-form-slug")
            }
        }
        .onPage(top: draft.editing == nil ? Look.Space.xl : Look.Space.s)
        .disabled(draft.step == .saving)
        if draft.fields.count > 1 { fields(draft, binding: binding).disabled(draft.step == .saving) }
        if let notice = draft.notice {
            TouchNotice(notice.words) {
                NoticeAction(ConnectorWords.useTheirs, quiet: true) { asksUseTheirs = true }
                    .disabled(!draft.usesTheirs)
                    .accessibilityIdentifier("connector-form-use-theirs")
            }
            .onPage()
            .accessibilityIdentifier("connector-form-notice")
        }
        if let refusal = draft.refusal { PageNote(refusal).accessibilityIdentifier("connector-form-refused") }
    }

    private func fields(_ draft: ConnectorDraft, binding: Binding<ConnectorDraft>) -> some View {
        TouchCardGroup(ruleInset: TouchCard.lead) {
            if draft.fields.contains(.address) {
                FormField(label: ConnectorWords.address, text: binding.address, prompt: ConnectorWords.addressPrompt, mono: true, refusal: draft.refusals[.address], id: "connector-form-address")
            }
            if draft.fields.contains(.hosts) {
                FormField(label: ConnectorWords.hosts, text: binding.hosts, prompt: ConnectorWords.hostsPrompt, mono: true, refusal: draft.refusals[.hosts], id: "connector-form-hosts")
                FormField(label: ConnectorWords.header, text: binding.header, prompt: ConnectorWords.headerPrompt, mono: true, refusal: draft.refusals[.header], id: "connector-form-header")
                FormField(label: ConnectorWords.scheme, text: binding.scheme, prompt: ConnectorWords.schemePrompt, mono: true, refusal: draft.refusals[.scheme], id: "connector-form-scheme")
            }
            FormField(
                label: ConnectorWords.key, text: binding.key, prompt: draft.keyPrompt, secret: true, refusal: draft.refusals[.key], id: "connector-form-key"
            )
        }
        .onPage(top: Look.Space.xl)
    }

    @ViewBuilder private func sheet(_ choosing: Choosing) -> some View {
        switch choosing {
        case .whose:
            ChoiceSheet(
                title: ConnectorWords.whose, options: (draft?.offered ?? []).map { .init(choice: $0.kind, title: $0.said) }, chosen: draft?.whose.kind, id: "connector-whose"
            ) { picked in draft?.whose = picked }
        case .channel:
            let channels = session.store.me?.channels ?? []
            ChoiceSheet(title: ConnectorWords.pickChannel, options: channels.map { .init(choice: $0.id, title: FoundationWords.channel($0.name)) }, chosen: Self.channel(draft?.whose), id: "connector-channel") {
                picked in draft?.whose = .channel(picked)
            }
        }
    }

    static func channel(_ whose: ConnectorWhose?) -> String? {
        if case let .channel(id)? = whose { return id }
        return nil
    }

    @ToolbarContentBuilder private var bar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button(action: leave) { BarSymbol.back.image }
                .tip("Back")
                .accessibilityLabel("Back")
                .accessibilityIdentifier("connector-form-back")
        }
        BarTitleItem(draft?.editing == nil ? (preset?.name ?? ConnectorWords.newConnector) : ConnectorWords.edit, detail: draft?.editing?.name)
        if draft?.allowed == true {
            ToolbarItem(placement: .topBarTrailing) {
                SaveDisc(busy: draft?.step == .saving, ready: draft?.saves == true, identifier: "connector-form-save", action: save)
            }
            .sharedBackgroundVisibility(.hidden)
        }
    }

    /// The check: past someone else's change, asked first.
    private func save() {
        guard let notice = draft?.notice else { return send(replacing: nil) }
        (askedOver, asksReplace) = (notice, true)
    }

    /// Replace: sent where their change still stands as it was asked over, else asked again.
    private func replace() {
        if draft?.notice == askedOver { send(replacing: askedOver) } else { Task { save() } }
    }

    private func send(replacing notice: ConnectorNotice?) {
        guard var held = draft, let write = held.save(replacing: notice) else { return }
        draft = held
        Task {
            switch write {
            case let .create(create, personal):
                let answer = await session.store.createConnector(create, personal: personal)
                landed(answer) { made in
                    shell?.releaseUnsaved(watcher)
                    shell?.replace(.configure(mode.place), with: .configure(.connector(made.id)))
                }
            case let .change(id, change, personal):
                let answer = await session.store.changeConnector(id, change, personal: personal)
                landed(answer) { _ in
                    shell?.releaseUnsaved(watcher)
                    dismiss()
                }
            }
        }
    }

    private func landed(_ answer: Result<Connector, SailError>?, then: (Connector) -> Void) {
        switch answer {
        case let .success(connector)?:
            draft?.saved(connector)
            Haptic.play(.done)
            then(connector)
        case let .failure(error)?:
            draft?.refused(error)
            Haptic.play(.refused)
        case nil: draft?.unsent()
        }
    }

    private func guardTyped() {
        watcher.page = .configure(mode.place)
        watcher.holds = { [draft = $draft] in draft.wrappedValue?.holdsUnsaved == true && draft.wrappedValue?.step == .editing }
        watcher.ask = { [asks = $asksLeave] in
            asks.wrappedValue = true
            return true
        }
        shell?.guardUnsaved(watcher)
    }

    private func leave() {
        if draft?.holdsUnsaved == true { asksLeave = true } else { dismiss() }
    }

    private func discard() {
        shell?.releaseUnsaved(watcher)
        if !watcher.goOn() { dismiss() }
    }
}
