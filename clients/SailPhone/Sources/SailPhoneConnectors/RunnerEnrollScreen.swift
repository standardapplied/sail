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
    @State private var watcher = EditWatcher()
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
                if offersKinds { kinds }
                TouchCardGroup(ruleInset: TouchCard.lead) {
                    FormField(label: ConnectorWords.name, text: $draft.name, prompt: RunnerEnrollDraft.namePrompt(draft.kind), id: "enroll-name")
                }
                .onPage(top: offersKinds ? Look.Space.xl : Look.Space.s)
                if draft.offered.count == 1 { PageNote(words: RunnerEnrollDraft.said(draft.kind)) }
                PagePrimary(words: ConnectorWords.enroll, busy: draft.step == .enrolling, busyWords: ConnectorWords.enrolling, enabled: draft.enrolls, id: "enroll-enroll", action: enroll)
                    .onPage(top: Look.Space.xl)
                if let refusal = draft.refusal { PageNote(refusal).accessibilityIdentifier("enroll-refused") }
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
        .alert(FormWords.leave, isPresented: $asksLeave) {
            Button(FormWords.discard, role: .destructive) { discard() }
            Button(FormWords.keepEditing, role: .cancel) { watcher.stay() }
        } message: {
            Text(FormWords.leaveSaid)
        }
        .onAppear {
            guardTyped()
            launched(launch)
        }
        .onDisappear { shell?.releaseUnsaved(watcher) }
        .accessibilityIdentifier("enroll-page")
    }

    /// More than one kind of runner may be enrolled here, so the page asks which.
    private var offersKinds: Bool {
        draft.offered.count > 1
    }

    private var kinds: some View {
        TouchCardGroup(ruleInset: TouchCard.lead) {
            ForEach(draft.offered, id: \.self) { kind in
                Button { draft.kind = kind } label: {
                    HStack(spacing: Look.Space.m) {
                        TouchCardRow(RunnerEnrollDraft.title(kind), detail: RunnerEnrollDraft.said(kind))
                        if draft.kind == kind {
                            Image(Symbol.check)
                                .sailSymbol(.m, weight: .semibold)
                                .foregroundStyle(Color(look.text))
                                .padding(.trailing, TouchCard.trail)
                                .accessibilityHidden(true)
                        }
                    }
                }
                .buttonStyle(.row(.card))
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
            guard let answer = await session.store.enrollRunner(enroll) else { return draft.unsent() }
            shown = draft.enrolled(answer)
            Haptic.play(shown == nil ? .refused : .done)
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
        watcher.ask = { [asks = $asksLeave, draft = $draft] in
            guard draft.wrappedValue.step == .editing else { return false }
            asks.wrappedValue = true
            return true
        }
        shell?.guardUnsaved(watcher)
    }

    private func discard() {
        shell?.releaseUnsaved(watcher)
        if !watcher.goOn() { dismiss() }
    }
}

/// A machine's token, shown once (drawing `AgentWebhook`'s sheet, for a machine): Machine enrolled, that the token is shown once, the
/// server's command where it gave one (the token in it masked, ``RunnerTokenShown/maskedCommand``), else the token masked
/// (``RunnerTokenShown/masked``) and the address it connects to, each in the code face in a well with Copy, which takes it whole, that it is a credential, what to do with it (WIRE.md 4o's words), and the ink Done. It is not swiped
/// away: Done is the person's word that they have it. Copy is the only way to copy what holds the token (it cannot be selected), and while Sail
/// is not in front (the app switcher's snapshot) the token is covered.
struct RunnerTokenSheet: View {
    let token: RunnerTokenShown
    let done: () -> Void
    @Environment(\.look) private var look

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(ConnectorWords.enrolled)
                .sailTitle(.heading)
                .foregroundStyle(Color(look.text))
                .accessibilityAddTraits(.isHeader)
            Text(token.shownOnce)
                .sailText(.body)
                .foregroundStyle(Color(look.textSecondary))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, Look.Space.xs)
            if let commandWell {
                commandWell.padding(.top, Look.Space.l)
            } else {
                tokenWell.padding(.top, Look.Space.l)
                if let address = token.connectURL {
                    CopyWell(label: ConnectorWords.connectAddress, shown: address, value: address, secret: false, id: "enroll-address").padding(.top, Look.Space.l)
                }
            }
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
        .sailSheet(.fitted(first: Look.Size.bar * 9), grabber: false)
        .interactiveDismissDisabled()
        .accessibilityIdentifier("enroll-token-sheet")
    }

    /// The command's well, where the server gave a command: what it draws, and what its Copy takes.
    var commandWell: CopyWell? {
        guard let command = token.command, let masked = token.maskedCommand else { return nil }
        return CopyWell(label: ConnectorWords.command, shown: masked, value: command, secret: true, id: "enroll-command")
    }

    /// The token's well: what it draws, and what its Copy takes.
    var tokenWell: CopyWell {
        CopyWell(label: ConnectorWords.token, shown: token.masked, value: token.token, secret: true, id: "enroll-token")
    }
}
