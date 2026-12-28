import SailAPI
import SailDesign
import SailPanels
import SailPhoneSession
import SailPhoneShell
import SailSession
import SailTouchChat
import SailTouchLook
import SwiftUI

/// Enrolling a machine (``RunnerEnrollDraft``), from Compute's "+": which kind (a Mac for any member; a cloud server too for an admin),
/// each with what it means, its name, and the ink Enroll, busy in place, the server's words under it. The phone enrolls a machine by
/// showing its token for the person to use on that machine: the answer's token is shown once on a sheet (``RunnerTokenSheet``) that
/// holds it alone; Done closes it, and with it the page, and from then the token is nowhere in the app.
struct RunnerEnrollScreen: View {
    let session: PhoneSession
    let launch: ConnectorsLaunch
    @State private var draft: RunnerEnrollDraft
    @State private var shown: RunnerTokenShown?
    @State private var launched = false
    @State private var asksLeave = false
    @State private var watcher = FormWatcher()
    @Environment(\.look) private var look
    @Environment(\.phoneShell) private var shell
    @Environment(\.dismiss) private var dismiss

    init(session: PhoneSession, standing: @escaping @MainActor () -> AgentsStanding, launch: ConnectorsLaunch) {
        self.session = session
        self.launch = launch
        _draft = State(initialValue: RunnerEnrollDraft(standing: standing()))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if draft.offered.count > 1 { kinds }
                TouchCardGroup(ruleInset: TouchCard.lead) {
                    FormField(label: ConnectorWords.name, text: $draft.name, prompt: draft.kind == .cloud ? "cloud-eu-2" : "Studio MacBook", id: "enroll-name")
                }
                .onPage(top: draft.offered.count > 1 ? Look.Space.xl : Look.Space.s)
                if draft.offered.count == 1 { PageNote(words: RunnerEnrollDraft.said(draft.kind)) }
                PagePrimary(words: ConnectorWords.enroll, busy: draft.step == .enrolling, busyWords: ConnectorWords.enrolling, enabled: draft.enrolls, id: "enroll-enroll", action: enroll)
                    .onPage(top: Look.Space.xl)
                if let refusal = draft.refusal { PageNote(words: refusal, error: true).accessibilityIdentifier("enroll-refused") }
            }
            .padding(.bottom, Look.Space.xxl)
            .easesSteps(on: draft.refusal)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Color(look.ground).ignoresSafeArea())
        .barTitle(ConnectorWords.enrollMachine)
        .navigationBarBackButtonHidden(draft.step == .enrolling)
        .sheet(item: $shown) { token in
            RunnerTokenSheet(token: token) {
                shown = nil
                shell?.releaseUnsaved(watcher)
                dismiss()
            }
        }
        .alert(ConnectorWords.leave, isPresented: $asksLeave) {
            Button(ConnectorWords.discard, role: .destructive) { discard() }
            Button(ConnectorWords.keepEditing, role: .cancel) { watcher.leave = nil }
        } message: {
            Text(ConnectorWords.leaveSaid)
        }
        .onAppear {
            guardTyped()
            launched(launch)
        }
        .onDisappear { shell?.releaseUnsaved(watcher) }
        .accessibilityIdentifier("enroll-page")
    }

    private var kinds: some View {
        TouchCardGroup(ruleInset: TouchCard.lead) {
            ForEach(draft.offered, id: \.self) { kind in
                Button { draft.kind = kind } label: {
                    HStack(spacing: Look.Space.m) {
                        TouchCardRow(RunnerEnrollDraft.title(kind), detail: RunnerEnrollDraft.said(kind))
                        if draft.kind == kind {
                            Image(systemName: Symbol.check.rawValue)
                                .sailSymbol(.m, weight: .semibold)
                                .foregroundStyle(Color(look.text))
                                .padding(.trailing, TouchCard.trail)
                                .accessibilityHidden(true)
                        }
                    }
                }
                .buttonStyle(TouchCardPress())
                .disabled(draft.step == .enrolling)
                .tip(RunnerEnrollDraft.title(kind))
                .accessibilityAddTraits(draft.kind == kind ? .isSelected : [])
                .accessibilityIdentifier("enroll-kind-" + kind.rawValue)
            }
        }
        .onPage()
    }

    private func enroll() {
        guard let enroll = draft.enroll() else { return }
        Task {
            if let answer = await session.store.enrollRunner(enroll) { shown = draft.enrolled(answer) } else { draft.unsent() }
        }
    }

    /// What a launch asked: a kind and a name, enrolled at once, for the token's sheet.
    private func launched(_ launch: ConnectorsLaunch) {
        guard !launched, let name = launch.enrolls else { return }
        launched = true
        if launch.enrollsCloud, draft.offered.contains(.cloud) { draft.kind = .cloud }
        draft.name = name
        enroll()
    }

    private func guardTyped() {
        watcher.page = .configure(.enroll)
        watcher.holds = { [draft = $draft] in draft.wrappedValue.holdsUnsaved }
        watcher.ask = { [asks = $asksLeave, draft = $draft, watcher] leave in
            guard draft.wrappedValue.step == .editing else { return }
            watcher.leave = leave
            asks.wrappedValue = true
        }
        shell?.guardUnsaved(watcher)
    }

    private func discard() {
        shell?.releaseUnsaved(watcher)
        if let leave = watcher.leave {
            watcher.leave = nil
            leave()
        } else {
            dismiss()
        }
    }
}

/// A machine's token, shown once (drawing `AgentWebhook`'s sheet, for a machine): Machine enrolled, that the token is shown once, the
/// token in the code face in a well with Copy, the address it connects to where the server gave one, that it is a credential, what to
/// do with it (WIRE.md 4o's words), and the ink Done. It is not swiped away: Done is the person's word that they have it. Copy is the
/// only way to copy the token (it cannot be selected), and while Sail is not in front (the app switcher's snapshot) the token is
/// covered.
struct RunnerTokenSheet: View {
    let token: RunnerTokenShown
    let done: () -> Void
    @State private var copied: String?
    @Environment(\.look) private var look
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(ConnectorWords.enrolled)
                .sailTitle(.heading)
                .foregroundStyle(Color(look.text))
                .accessibilityAddTraits(.isHeader)
            Text(ConnectorWords.tokenShownOnce)
                .sailText(.body)
                .foregroundStyle(Color(look.textSecondary))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, Look.Space.xs)
            well(ConnectorWords.token, token.token, secret: true, id: "enroll-token")
            if let address = token.connectURL { well(ConnectorWords.connectAddress, address, secret: false, id: "enroll-address") }
            Text(ConnectorWords.tokenIsCredential + " " + token.use)
                .sailText(.small)
                .foregroundStyle(Color(look.textTertiary))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, Look.Space.m)
            PagePrimary(words: ConnectorWords.done, busy: false, busyWords: ConnectorWords.done, id: "enroll-done", action: done)
                .padding(.top, Look.Space.xl)
        }
        .padding(.horizontal, Look.Space.xl)
        .padding(.top, Look.Space.xxl)
        .padding(.bottom, Look.Space.l)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .fittedSheet(first: Look.Size.bar * 9)
        .presentationDragIndicator(.hidden)
        .interactiveDismissDisabled()
        .presentationBackground(Color(look.surface))
        .accessibilityIdentifier("enroll-token-sheet")
    }

    /// What a well shows: a secret covered while Sail is not in front.
    static func shown(_ value: String, secret: Bool, phase: ScenePhase) -> String {
        guard secret, phase != .active else { return value }
        return String(repeating: "•", count: min(value.count, 24))
    }

    private func well(_ label: String, _ value: String, secret: Bool, id: String) -> some View {
        VStack(alignment: .leading, spacing: Look.Space.xs) {
            Text(label).sailText(.small).foregroundStyle(Color(look.textSecondary))
            HStack(alignment: .center, spacing: Look.Space.s) {
                Text(Self.shown(value, secret: secret, phase: scenePhase))
                    .sailMono(.code)
                    .foregroundStyle(Color(look.text))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier(id)
                RowButton(copied == id ? ConnectorWords.copied : ConnectorWords.copy) {
                    CredentialCopy.copy(value)
                    copied = id
                }
                .accessibilityIdentifier(id + "-copy")
            }
            .padding(Look.Space.m)
            .background(Color(look.fillWell), in: RoundedRectangle(cornerRadius: Look.Corner.box, style: .continuous))
        }
        .padding(.top, Look.Space.l)
    }
}
