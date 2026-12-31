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

/// One connector's page (drawing `ConnectorPage`, ``ConnectorPageModel``), pushed from its row on Connectors: its name and whose it
/// is in the bar; where its sign-in lapsed, Needs you in flare with why, and Sign in again for one who manages it, busy in place, the
/// server's or the provider's words under it; what agents may do with each of its tools, each opening a pick that is sent at once
/// (busy in place, refused in its words under its row); who it is signed in as, and Test the connection, its answer in place; and in
/// the bar's More, Edit and Delete (asked first). One who does not manage it sees the page with nothing to press. It holds both lists
/// of connectors while it shows, so a change on the server reaches it; one deleted says so.
struct ConnectorScreen: View {
    let session: PhoneSession
    let id: String
    let standing: @MainActor () -> AgentsStanding
    let launch: ConnectorsLaunch
    @State private var holds: ConfigureHolds
    @State private var signIn: ConnectorSignIn
    @State private var policyWrite: ToolPolicyWrite?
    @State private var test = ConnectorTestState.idle
    @State private var picking: ConnectorPageModel.ToolRow?
    /// The page as it was drawn when a tool's pick opened: what someone else changed since is judged against it.
    @State private var pickedFrom: ConnectorPageModel?
    /// A pick of a tool someone else changed since the page was drawn, waiting on the person's word to replace theirs.
    @State private var replacing: Replacing?
    @State private var asksDelete = false
    @State private var deleteRefusal: String?
    @State private var launched = false
    @Environment(\.look) private var look
    @Environment(\.phoneShell) private var shell
    @Environment(\.toasts) private var toasts
    @Environment(\.dismiss) private var dismiss

    init(
        session: PhoneSession, id: String, standing: @escaping @MainActor () -> AgentsStanding, presenter: @MainActor () -> any WebSignInPresenter,
        launch: ConnectorsLaunch
    ) {
        self.session = session
        self.id = id
        self.standing = standing
        self.launch = launch
        _holds = State(initialValue: ConfigureHolds(store: session.store, kinds: ConfigurePanelModel.Page.connectors.foundations))
        _signIn = State(initialValue: ConnectorSignIn(door: .store(session.store), presenter: presenter()))
    }

    var body: some View {
        Watching(session, [.connectors, .me]) { store in
            content(model(store), writing: store.writing(connector: id))
        }
        .background(Color(look.ground).ignoresSafeArea())
        .onAppear { holds.appear() }
        .onDisappear {
            holds.disappear()
            signIn.pageWentAway()
        }
        .accessibilityIdentifier("connector-page")
    }

    private func model(_ store: SessionStore) -> ConnectorPageModel {
        let names = Dictionary((store.me?.channels ?? []).map { (channel: Channel) in (channel.id, channel.name) }, uniquingKeysWith: { first, _ in first })
        let foundations = store.foundations
        return ConnectorPageModel(
            id, read: foundations.connectors, personal: foundations.personalConnectors, standing: standing(), channelNames: names, policyWrite: policyWrite, test: test,
            me: Myself(store, standing: standing())
        )
    }

    @ViewBuilder private func content(_ page: ConnectorPageModel, writing: Bool) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Group {
                    switch page.state {
                    case .reading: EmptyView()
                    case let .failed(words, again):
                        ConfigureLack(title: FoundationWords.unread(FoundationWords.connectors), words: words, retry: again ? { session.store.readFoundationsAgain() } : nil)
                    case .gone: ConfigureLack(title: ConnectorWords.gone, words: ConnectorWords.goneSaid)
                    case .shown: shown(page, writing: writing)
                    }
                }
                .configureLoader(reading: page.state == .reading, rows: 4, said: FoundationWords.reading(FoundationWords.connectors))
            }
            .padding(.bottom, Look.Space.xxl)
            .easesSteps(on: page)
        }
        .scrollBounceBehavior(.basedOnSize)
        .barTitle(page.title.isEmpty ? ConfigurePlace.connector(id).title : page.title, detail: page.whose.isEmpty ? nil : page.whose)
        .toolbar {
            if page.manages {
                ToolbarItem(placement: .topBarTrailing) { more(page, writing: writing) }
            }
        }
        .sheet(item: $picking) { row in
            ChoiceSheet(
                title: row.title, options: row.picks.map { .init(choice: $0, title: ConnectorWords.said($0)) }, chosen: row.policy, id: "connector-pick"
            ) { policy in pick(row.id, policy, page: pickedFrom ?? page) }
        }
        .confirmationDialog(replacing?.who ?? "", isPresented: Binding(get: { replacing != nil }, set: { if !$0 { replacing = nil } }), titleVisibility: .visible) {
            Button(ConnectorWords.replace, role: .destructive) { if let replacing { send(replacing.tool, replacing.policy, replacing.change) } }
            Button("Cancel", role: .cancel) { replacing = nil }
        } message: {
            Text(ConnectorWords.replaceAsk + " " + ConnectorWords.replaceSaid)
        }
        .confirmationDialog(ConnectorWords.deleteAsk, isPresented: $asksDelete, titleVisibility: .visible) {
            Button(ConnectorWords.delete, role: .destructive) { delete(page) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(ConnectorWords.deleteSaid)
        }
        .onChange(of: page.state == .shown, initial: true) { _, shown in if shown { launched(page) } }
        .feels(signIn.stage)
    }

    @ViewBuilder private func shown(_ page: ConnectorPageModel, writing: Bool) -> some View {
        if page.needsYou { needsYou(page, writing: writing) }
        TouchCardHead(ConnectorWords.whatAgentsMay).padding(.horizontal, TouchCard.side)
        TouchCardGroup(ruleInset: TouchCard.lead) {
            ForEach(page.tools) { row in toolRow(row, manages: page.manages, writing: writing) }
        }
        .padding(.horizontal, TouchCard.side)
        if let refused = page.tools.first(where: { $0.refusal != nil })?.refusal { PageNote(words: refused, error: true).accessibilityIdentifier("connector-pick-refused") }
        if let others = page.othersSaid { PageNote(words: others) }
        if page.signedInAs != nil || page.manages { account(page, writing: writing) }
        if let deleteRefusal { PageNote(words: deleteRefusal, error: true).accessibilityIdentifier("connector-delete-refused") }
        if let foot = page.foot { PageNote(words: foot).padding(.top, Look.Space.xs) }
    }

    /// Needs you, in flare, with why; Sign in again for one who manages it, busy in place, what was said of it under it. The shared
    /// card holds it.
    private func needsYou(_ page: ConnectorPageModel, writing: Bool) -> some View {
        TouchCardGroup(ruleInset: TouchCard.lead) { needsYouContent(page, writing: writing) }
            .onPage()
            .accessibilityIdentifier("connector-needs-you")
    }

    private func needsYouContent(_ page: ConnectorPageModel, writing: Bool) -> some View {
        VStack(alignment: .leading, spacing: Look.Space.m) {
            HStack(alignment: .firstTextBaseline, spacing: Look.Space.s) {
                NeedsYouWords().sailText(.label.weighted(.semibold))
                Text(FoundationWords.signInEnded).sailText(.small).foregroundStyle(Color(look.textSecondary))
            }
            .accessibilityElement(children: .combine)
            if page.signsInAgain {
                PagePrimary(words: ConnectorWords.signInAgain, busy: signIn.stage.busy, busyWords: ConnectorWords.signingIn, enabled: !writing, id: "connector-sign-in-again") {
                    signInAgain(page)
                }
                if case let .refused(words) = signIn.stage {
                    Text(words).sailText(.small).foregroundStyle(Color(look.error)).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("connector-sign-in-refused")
                }
            }
        }
        .padding(TouchCard.lead)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func toolRow(_ row: ConnectorPageModel.ToolRow, manages: Bool, writing: Bool) -> some View {
        let label = TouchCardRow(row.title, detail: row.detail, value: row.busy ? nil : row.said, opens: manages) {
            EmptyView()
        }
        if manages {
            Button {
                pickedFrom = model(session.store)
                picking = row
            } label: {
                label.overlay(alignment: .trailing) {
                    if row.busy { TouchBusyMark().padding(.trailing, TouchCard.trail + Look.Space.l) }
                }
            }
            .buttonStyle(.row(.card))
            .disabled(writing)
            .accessibilityValue(row.busy ? ConnectorWords.saving : row.said)
            .accessibilityIdentifier("connector-tool-" + row.id)
        } else {
            label.accessibilityElement(children: .combine).accessibilityIdentifier("connector-tool-" + row.id)
        }
    }

    /// Signed in as, where the server says, and Test the connection with its answer in place, for one who manages it.
    private func account(_ page: ConnectorPageModel, writing: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            TouchCardGroup(ruleInset: TouchCard.lead) {
                if let account = page.signedInAs {
                    TouchCardRow(ConnectorWords.signedInAs, value: account, cut: .middle).accessibilityElement(children: .combine)
                }
                if page.manages {
                    Button { runTest() } label: {
                        TouchCardRow(ConnectorWords.test, value: page.test == .testing ? ConnectorWords.testing : nil)
                    }
                    .buttonStyle(.row(.card))
                    .disabled(page.test == .testing || writing)
                    .accessibilityIdentifier("connector-test")
                }
            }
            .onPage(top: Look.Space.xl)
            switch page.test {
            case let .worked(words): PageNote(words: words).accessibilityIdentifier("connector-test-worked")
            case let .failed(words): PageNote(words: words, error: true).accessibilityIdentifier("connector-test-failed")
            case .idle, .testing: EmptyView()
            }
        }
    }

    private func more(_ page: ConnectorPageModel, writing: Bool) -> some View {
        Menu {
            Button(ConnectorWords.edit, symbol: Symbol.pencil) { shell?.push(.configure(.editConnector(id))) }
                .accessibilityIdentifier("connector-edit")
            Button(ConnectorWords.delete, symbol: Symbol.trash, role: .destructive) { asksDelete = true }
                .accessibilityIdentifier("connector-delete")
        } label: {
            BarSymbol.more.image.busy(writing && page.test != .testing && policyWrite == nil, side: TouchBusyMark.bar)
        }
        .disabled(writing)
        .tip(ConnectorWords.more)
        .accessibilityLabel(ConnectorWords.more)
        .accessibilityIdentifier("connector-more")
    }

    /// A pick, judged against the page as it was drawn when the pick opened and the connector as the store holds it now.
    private func pick(_ tool: String, _ policy: ToolPolicy, page: ConnectorPageModel) {
        pickedFrom = nil
        switch page.pick(tool, to: policy, writing: session.store.writing(connector: id), fresh: held()) {
        case let .send(change)?: send(tool, policy, change)
        case let .asks(who, change)?: replacing = Replacing(who: who, tool: tool, policy: policy, change: change)
        case nil: break
        }
    }

    /// The connector as the store holds it now.
    private func held() -> Connector? {
        let foundations = session.store.foundations
        return foundations.connectors?.value?.first { $0.id == id } ?? foundations.personalConnectors?.value?.first { $0.id == id }
    }

    private func send(_ tool: String, _ policy: ToolPolicy, _ change: ConnectorChange) {
        replacing = nil
        guard let connector = held() else { return }
        policyWrite = ToolPolicyWrite(tool: tool, policy: policy)
        Task {
            let answer = await session.store.changeConnector(id, change, personal: connector.personal)
            switch answer {
            case let .failure(error)?:
                policyWrite?.refusal = ConnectorWords.refusal(error, to: Myself(session.store, standing: standing()))
                Haptic.play(.refused)
            case .success?, nil:
                policyWrite = nil
            }
        }
    }

    private func runTest() {
        guard let connector = held() else { return }
        test = .testing
        Task {
            let answer = await session.store.testConnector(id, personal: connector.personal)
            test = answer.map(ConnectorTestState.landed) ?? .idle
            switch test {
            case .worked: Haptic.play(.done)
            case .failed: Haptic.play(.refused)
            case .idle, .testing: break
            }
        }
    }

    private func signInAgain(_ page: ConnectorPageModel) {
        guard let connector = page.connector, case let .known(provider) = connector.provider else { return }
        Task { await signIn.begin(.again(id, provider: provider), personal: connector.personal) }
    }

    private func delete(_ page: ConnectorPageModel) {
        guard let connector = page.connector else { return }
        deleteRefusal = nil
        Task {
            switch await session.store.deleteConnector(id, personal: connector.personal) {
            case .success?:
                Haptic.play(.done)
                toasts?.show("Deleted \(connector.name)")
                dismiss()
            case let .failure(error)?:
                deleteRefusal = ConnectorWords.refusal(error)
                Haptic.play(.refused)
            case nil: break
            }
        }
    }

    /// What a launch asked once the connector shows: its tool's pick, its test, its delete asked, its sign-in.
    private func launched(_ page: ConnectorPageModel) {
        guard !launched else { return }
        launched = true
        if let tool = launch.picking { picking = page.tools.first { $0.id == tool } }
        if launch.tests { runTest() }
        if launch.asksDelete { asksDelete = true }
        if launch.signsIn, page.signsInAgain { signInAgain(page) }
    }
}

/// A pick of a tool someone else changed since the page was drawn: who changed it, and what is sent once the person says replace.
private struct Replacing: Equatable {
    let who: String
    let tool: String
    let policy: ToolPolicy
    let change: ConnectorChange
}
